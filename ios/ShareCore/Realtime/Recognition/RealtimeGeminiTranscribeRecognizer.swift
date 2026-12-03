#if os(iOS)
    import AVFoundation
    import CoreMedia
    import DeviceCheck
    import Foundation

    protocol RealtimeGeminiTranscribeRecognizerDelegate: AnyObject {
        func realtimeGeminiTranscribeRecognizer(
            _ recognizer: RealtimeGeminiTranscribeRecognizer,
            sessionID: UUID,
            didRecognize result: RealtimeRecognitionResult
        )
        func realtimeGeminiTranscribeRecognizer(
            _ recognizer: RealtimeGeminiTranscribeRecognizer,
            sessionID: UUID,
            didFail error: Error
        )
    }

    /// Streams microphone audio to Gemini Live Transcribe over a single-use token minted by the Worker.
    final class RealtimeGeminiTranscribeRecognizer: RealtimeRecognizer, @unchecked Sendable {
        private struct Credential {
            let websocketURL: URL
            let model: String
            let sendsSetup: Bool
        }

        private struct TokenResponse: Decodable {
            let token: String
            let websocketURL: URL
            let model: String
        }

        private struct ServerMessage: Decodable {
            struct Empty: Decodable {}
            struct Transcription: Decodable {
                let text: String?
            }

            struct Content: Decodable {
                let inputTranscription: Transcription?
                let interimInputTranscription: Transcription?
            }

            let setupComplete: Empty?
            let serverContent: Content?
            let goAway: Empty?
        }

        private static let tokenPath = "/realtime/gemini-transcribe/token"
        private static let chunkByteCount = 3200
        private static let maximumBufferedByteCount = 32000 * 10
        private static let silenceLevel: Float = -55
        private static let silenceHoldFrameCount = 16000 * 5
        private static let maximumReconnectAttempts = 3

        let sampleRate = 16000

        private weak var delegate: RealtimeGeminiTranscribeRecognizerDelegate?
        private let converter = RealtimePCMBufferConverter()
        private let lock = NSLock()
        private var socket: URLSessionWebSocketTask?
        private var sessionID = UUID()
        private var bufferedAudio = Data()
        private var silentFrameCount = 0
        private var isStreamPaused = false
        private var isPaused = false
        private var isStopped = true
        private var isReconnecting = false
        private var reconnectAttempts = 0
        private var finalTexts: [String] = []
        private var interimText = ""

        init(delegate: RealtimeGeminiTranscribeRecognizerDelegate) {
            self.delegate = delegate
        }

        func start(model _: RecognitionModelDescriptor, locale _: Locale, sessionID: UUID) async throws {
            lock.withLock {
                self.sessionID = sessionID
                isStopped = false
                bufferedAudio.removeAll()
                finalTexts.removeAll()
                interimText = ""
            }
            try await connect(sessionID: sessionID)
        }

        func append(_ sampleBuffer: CMSampleBuffer) {
            guard let pcmBuffer = converter?.pcmBuffer(from: sampleBuffer) else { return }
            append(pcmBuffer)
        }

        func append(_ pcmBuffer: AVAudioPCMBuffer) {
            guard let buffer = converter?.pcmBuffer(from: pcmBuffer),
                  let samples = buffer.int16ChannelData?[0]
            else { return }
            let data = Data(bytes: samples, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
            let level = realtimeAudioLevel(from: buffer)
            var chunks: [Data] = []
            var endsStream = false
            var socket: URLSessionWebSocketTask?
            lock.withLock {
                guard !isStopped, !isPaused else { return }
                bufferedAudio.append(data)
                if bufferedAudio.count > Self.maximumBufferedByteCount {
                    bufferedAudio.removeFirst(bufferedAudio.count - Self.maximumBufferedByteCount)
                }
                guard let current = self.socket, !isReconnecting else { return }
                socket = current
                while bufferedAudio.count >= Self.chunkByteCount {
                    chunks.append(bufferedAudio.prefix(Self.chunkByteCount))
                    bufferedAudio.removeFirst(Self.chunkByteCount)
                }
                if (level ?? -160) < Self.silenceLevel {
                    silentFrameCount += Int(buffer.frameLength)
                } else {
                    silentFrameCount = 0
                    isStreamPaused = false
                }
                if silentFrameCount >= Self.silenceHoldFrameCount {
                    chunks.removeAll()
                    endsStream = !isStreamPaused
                    isStreamPaused = true
                }
            }
            guard let socket else { return }
            for chunk in chunks {
                send(Self.audioMessage(chunk), on: socket)
            }
            if endsStream {
                send(#"{"realtimeInput":{"audioStreamEnd":true}}"#, on: socket)
            }
        }

        func setPaused(_ isPaused: Bool) {
            let socket = lock.withLock { () -> URLSessionWebSocketTask? in
                self.isPaused = isPaused
                bufferedAudio.removeAll()
                return isPaused ? self.socket : nil
            }
            if let socket {
                send(#"{"realtimeInput":{"audioStreamEnd":true}}"#, on: socket)
            }
        }

        func stop() async {
            let socket = lock.withLock { () -> URLSessionWebSocketTask? in
                isStopped = true
                bufferedAudio.removeAll()
                defer { self.socket = nil }
                return self.socket
            }
            if let socket {
                send(#"{"realtimeInput":{"audioStreamEnd":true}}"#, on: socket)
                try? await Task.sleep(for: .milliseconds(300))
                socket.cancel(with: .normalClosure, reason: nil)
            }
        }

        private func connect(sessionID: UUID) async throws {
            let credential = try await Self.fetchCredential()
            let task = URLSession.shared.webSocketTask(with: credential.websocketURL)
            task.resume()
            do {
                var setup: [String: Any] = ["model": credential.model]
                if credential.sendsSetup {
                    setup["generationConfig"] = ["responseModalities": ["TEXT"]]
                    setup["inputAudioTranscription"] = ["languageCodes": [String]()]
                }
                let data = try JSONSerialization.data(withJSONObject: ["setup": setup])
                try await task.send(.string(String(decoding: data, as: UTF8.self)))
                guard try Self.decode(await task.receive())?.setupComplete != nil else {
                    throw RealtimeGeminiLiveError.setupFailed
                }
            } catch {
                task.cancel(with: .goingAway, reason: nil)
                throw Self.closeError(of: task) ?? error
            }

            let isCurrent = lock.withLock { () -> Bool in
                guard !isStopped, self.sessionID == sessionID else { return false }
                socket = task
                isReconnecting = false
                return true
            }
            guard isCurrent else {
                task.cancel(with: .normalClosure, reason: nil)
                return
            }
            RealtimeLog.log("gemini-transcribe", "connected model=\(credential.model)")
            Task { [weak self] in
                await self?.receive(on: task, sessionID: sessionID)
            }
        }

        private func receive(on task: URLSessionWebSocketTask, sessionID: UUID) async {
            while true {
                let message: URLSessionWebSocketTask.Message
                do {
                    message = try await task.receive()
                } catch {
                    await handleDisconnect(of: task, sessionID: sessionID, error: Self.closeError(of: task) ?? error)
                    return
                }
                guard let decoded = Self.decode(message) else { continue }
                if decoded.goAway != nil {
                    task.cancel(with: .normalClosure, reason: nil)
                    await handleDisconnect(of: task, sessionID: sessionID, error: nil)
                    return
                }
                guard let content = decoded.serverContent else { continue }
                lock.withLock { reconnectAttempts = 0 }
                let interim = content.interimInputTranscription?.text
                let final = content.inputTranscription?.text
                guard interim?.isEmpty == false || final?.isEmpty == false else { continue }
                // Interim text is a sliding window that rewrites earlier words, so the caption is sent as a
                // snapshot of the finals plus the latest window instead of a growing partial.
                let snapshot = lock.withLock { () -> RealtimeRecognitionSnapshot in
                    if let final, !final.isEmpty {
                        finalTexts.append(final)
                        interimText = ""
                    } else if let interim {
                        interimText = interim
                    }
                    return RealtimeRecognitionSnapshot(
                        stableText: finalTexts.joined(separator: "\n\n"),
                        volatileText: interimText
                    )
                }
                delegate?.realtimeGeminiTranscribeRecognizer(
                    self,
                    sessionID: sessionID,
                    didRecognize: RealtimeRecognitionResult(snapshot: snapshot, confidence: 1)
                )
            }
        }

        private func handleDisconnect(of task: URLSessionWebSocketTask, sessionID: UUID, error: Error?) async {
            let shouldReconnect = lock.withLock { () -> Bool? in
                guard !isStopped, self.sessionID == sessionID, socket === task else { return nil }
                socket = nil
                isReconnecting = true
                reconnectAttempts += 1
                return reconnectAttempts <= Self.maximumReconnectAttempts
            }
            guard let shouldReconnect else { return }
            guard shouldReconnect else {
                delegate?.realtimeGeminiTranscribeRecognizer(
                    self,
                    sessionID: sessionID,
                    didFail: error ?? RealtimeGeminiLiveError.connectionClosed(nil)
                )
                return
            }
            RealtimeLog.warn("gemini-transcribe", "disconnected error=\(error.map { String(describing: $0) } ?? "-"); reconnecting")
            do {
                try await connect(sessionID: sessionID)
            } catch {
                guard lock.withLock({ !isStopped && self.sessionID == sessionID }) else { return }
                delegate?.realtimeGeminiTranscribeRecognizer(self, sessionID: sessionID, didFail: error)
            }
        }

        private func send(_ text: String, on socket: URLSessionWebSocketTask) {
            socket.send(.string(text)) { error in
                if let error {
                    RealtimeLog.warn("gemini-transcribe", "send failed error=\(error.localizedDescription)")
                }
            }
        }

        private static func audioMessage(_ chunk: Data) -> String {
            #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""# + chunk.base64EncodedString() + #""}}}"#
        }

        private static func decode(_ message: URLSessionWebSocketTask.Message) -> ServerMessage? {
            let data: Data
            switch message {
            case let .string(text):
                data = Data(text.utf8)
            case let .data(value):
                data = value
            @unknown default:
                return nil
            }
            return try? JSONDecoder().decode(ServerMessage.self, from: data)
        }

        private static func closeError(of task: URLSessionWebSocketTask) -> Error? {
            guard task.closeCode != .invalid, task.closeCode != .normalClosure else { return nil }
            return RealtimeGeminiLiveError.connectionClosed(task.closeReason.map { String(decoding: $0, as: UTF8.self) })
        }

        private static func fetchCredential() async throws -> Credential {
            #if DEBUG
                if let key = ProcessInfo.processInfo.environment["TLINGO_DEBUG_GEMINI_API_KEY"], !key.isEmpty,
                   var components = URLComponents(
                       string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
                   )
                {
                    components.queryItems = [URLQueryItem(name: "key", value: key)]
                    if let url = components.url {
                        return Credential(websocketURL: url, model: "models/gemini-3.5-transcribe-live", sendsSetup: true)
                    }
                }
            #endif
            var request = URLRequest(url: CloudServiceConstants.endpoint.appendingPathComponent("realtime/gemini-transcribe/token"))
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            CloudAuthHelper.applyAuth(to: &request, path: tokenPath)
            CloudAuthHelper.applyPremiumProof(to: &request)
            #if DEBUG
                if let token = try? await DCDevice.current.generateToken() {
                    request.setValue(token.base64EncodedString(), forHTTPHeaderField: "X-TLingo-Development-Device")
                }
            #endif
            request.httpBody = Data("{}".utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try response.asHTTP(or: URLError(.badServerResponse))
            switch http.statusCode {
            case 200:
                let token = try JSONDecoder().decode(TokenResponse.self, from: data)
                guard var components = URLComponents(url: token.websocketURL, resolvingAgainstBaseURL: false) else {
                    throw RealtimeGeminiLiveError.setupFailed
                }
                components.queryItems = [URLQueryItem(name: "access_token", value: token.token)]
                guard let url = components.url else { throw RealtimeGeminiLiveError.setupFailed }
                return Credential(websocketURL: url, model: token.model, sendsSetup: false)
            case 403:
                throw RealtimeGeminiLiveError.premiumRequired
            default:
                throw RealtimeGeminiLiveError.unavailable
            }
        }
    }
#endif
