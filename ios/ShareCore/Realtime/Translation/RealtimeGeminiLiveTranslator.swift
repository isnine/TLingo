#if os(iOS)
    import AVFoundation
    import CoreMedia
    import DeviceCheck
    import Foundation

    protocol RealtimeGeminiLiveTranslatorDelegate: AnyObject {
        func realtimeGeminiLiveTranslator(_ translator: RealtimeGeminiLiveTranslator, sessionID: UUID, didReceiveSource text: String)
        func realtimeGeminiLiveTranslator(
            _ translator: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveTranslation text: String
        )
        func realtimeGeminiLiveTranslator(
            _ translator: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveSpeech buffer: AVAudioPCMBuffer
        )
        func realtimeGeminiLiveTranslator(_ translator: RealtimeGeminiLiveTranslator, sessionID: UUID, didFail error: Error)
    }

    enum RealtimeGeminiLiveError: LocalizedError {
        case premiumRequired
        case unavailable
        case setupFailed
        case connectionClosed(String?)

        var errorDescription: String? {
            switch self {
            case .premiumRequired:
                return String(localized: "Gemini Live Translate requires TLingo Premium.")
            case .unavailable:
                return String(localized: "Gemini Live Translate is unavailable. Try again later.")
            case .setupFailed:
                return String(localized: "Could not connect to Gemini Live Translate.")
            case let .connectionClosed(reason):
                let message = String(localized: "Gemini Live Translate disconnected.")
                guard let reason, !reason.isEmpty else { return message }
                return "\(message) \(reason)"
            }
        }
    }

    /// Streams microphone audio to Gemini Live over a single-use token minted by the Worker; the
    /// server returns the source transcript, its translation and, optionally played, translated speech.
    final class RealtimeGeminiLiveTranslator: RealtimeRecognizer, @unchecked Sendable {
        private struct Credential: Decodable {
            let token: String
            let websocketURL: URL
            let model: String
        }

        private struct ServerMessage: Decodable {
            struct Empty: Decodable {}
            struct Transcription: Decodable {
                let text: String?
            }

            struct Part: Decodable {
                struct InlineData: Decodable {
                    let data: String
                }

                let inlineData: InlineData?
            }

            struct ModelTurn: Decodable {
                let parts: [Part]?
            }

            struct Content: Decodable {
                let inputTranscription: Transcription?
                let outputTranscription: Transcription?
                let modelTurn: ModelTurn?
            }

            let setupComplete: Empty?
            let serverContent: Content?
            let goAway: Empty?
        }

        private static let tokenPath = "/realtime/gemini-live/token"
        /// 100 ms of 16 kHz Int16 mono, the chunk size Gemini recommends.
        private static let chunkByteCount = 3200
        /// Caps audio held while reconnecting.
        private static let maximumBufferedByteCount = 32000 * 10
        /// Audio quieter than this for `silenceHoldFrameCount` frames is not sent, since Gemini bills streamed seconds.
        private static let silenceLevel: Float = -55
        /// Gemini only flushes a translation's tail while audio keeps arriving.
        private static let silenceHoldFrameCount = 16000 * 5
        private static let maximumReconnectAttempts = 3
        private static let speechFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)

        let sampleRate = 16000

        private weak var delegate: RealtimeGeminiLiveTranslatorDelegate?
        private let targetLanguageCode: String
        private let playsSpeech: Bool
        private let converter = RealtimePCMBufferConverter()
        private let lock = NSLock()
        private var socket: URLSessionWebSocketTask?
        private var model = ""
        private var sessionID = UUID()
        private var bufferedAudio = Data()
        private var silentFrameCount = 0
        private var isStreamPaused = false
        private var isPaused = false
        private var isStopped = true
        private var isReconnecting = false
        private var reconnectAttempts = 0

        init(targetLanguageCode: String, playsSpeech: Bool, delegate: RealtimeGeminiLiveTranslatorDelegate) {
            self.targetLanguageCode = targetLanguageCode
            self.playsSpeech = playsSpeech
            self.delegate = delegate
        }

        func start(model _: RecognitionModelDescriptor, locale _: Locale, sessionID: UUID) async throws {
            try await start(sessionID: sessionID)
        }

        func start(sessionID: UUID) async throws {
            lock.withLock {
                self.sessionID = sessionID
                isStopped = false
                bufferedAudio.removeAll()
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
            socket?.cancel(with: .normalClosure, reason: nil)
        }

        private func connect(sessionID: UUID) async throws {
            let credential = try await Self.fetchCredential(targetLanguageCode: targetLanguageCode)
            guard var components = URLComponents(url: credential.websocketURL, resolvingAgainstBaseURL: false) else {
                throw RealtimeGeminiLiveError.setupFailed
            }
            components.queryItems = [URLQueryItem(name: "access_token", value: credential.token)]
            guard let url = components.url else { throw RealtimeGeminiLiveError.setupFailed }

            let task = URLSession.shared.webSocketTask(with: url)
            task.resume()
            do {
                // The token locks the full setup; the server ignores anything else sent here.
                let setup = try JSONSerialization.data(withJSONObject: ["setup": ["model": credential.model]])
                try await task.send(.string(String(decoding: setup, as: UTF8.self)))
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
                model = credential.model
                isReconnecting = false
                return true
            }
            guard isCurrent else {
                task.cancel(with: .normalClosure, reason: nil)
                return
            }
            RealtimeLog.log("gemini", "connected model=\(credential.model) target=\(targetLanguageCode)")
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
                    RealtimeLog.log("gemini", "goAway received; reconnecting")
                    task.cancel(with: .normalClosure, reason: nil)
                    await handleDisconnect(of: task, sessionID: sessionID, error: nil)
                    return
                }
                guard let content = decoded.serverContent else { continue }
                lock.withLock { reconnectAttempts = 0 }
                if let text = content.inputTranscription?.text, !text.isEmpty {
                    delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveSource: text)
                }
                if let text = content.outputTranscription?.text, !text.isEmpty {
                    delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveTranslation: text)
                }
                if playsSpeech {
                    for part in content.modelTurn?.parts ?? [] {
                        if let data = part.inlineData.flatMap({ Data(base64Encoded: $0.data) }),
                           let buffer = Self.speechBuffer(from: data)
                        {
                            delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveSpeech: buffer)
                        }
                    }
                }
            }
        }

        /// Gemini Live ends connections periodically; a fresh token resumes the stream.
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
                delegate?.realtimeGeminiLiveTranslator(
                    self,
                    sessionID: sessionID,
                    didFail: error ?? RealtimeGeminiLiveError.connectionClosed(nil)
                )
                return
            }
            RealtimeLog.warn("gemini", "disconnected error=\(error.map { String(describing: $0) } ?? "-"); reconnecting")
            do {
                try await connect(sessionID: sessionID)
            } catch {
                guard lock.withLock({ !isStopped && self.sessionID == sessionID }) else { return }
                delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didFail: error)
            }
        }

        private func send(_ text: String, on socket: URLSessionWebSocketTask) {
            socket.send(.string(text)) { error in
                if let error {
                    RealtimeLog.warn("gemini", "send failed error=\(error.localizedDescription)")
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

        private static func speechBuffer(from data: Data) -> AVAudioPCMBuffer? {
            let frameCount = data.count / MemoryLayout<Int16>.size
            guard frameCount > 0,
                  let speechFormat,
                  let buffer = AVAudioPCMBuffer(pcmFormat: speechFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                  let channel = buffer.floatChannelData?[0]
            else { return nil }
            data.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for index in 0 ..< frameCount {
                    channel[index] = Float(Int16(littleEndian: samples[index])) / Float(Int16.max)
                }
            }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            return buffer
        }

        private static func fetchCredential(targetLanguageCode: String) async throws -> Credential {
            var request = URLRequest(url: CloudServiceConstants.endpoint.appendingPathComponent("realtime/gemini-live/token"))
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            CloudAuthHelper.applyAuth(to: &request, path: tokenPath)
            CloudAuthHelper.applyPremiumProof(to: &request)
            #if DEBUG
                // Local StoreKit transactions are not App Store signed; the Worker accepts development builds instead.
                if let token = try? await DCDevice.current.generateToken() {
                    request.setValue(token.base64EncodedString(), forHTTPHeaderField: "X-TLingo-Development-Device")
                }
            #endif
            request.httpBody = try JSONEncoder().encode(["targetLanguageCode": targetLanguageCode])
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try response.asHTTP(or: URLError(.badServerResponse))
            switch http.statusCode {
            case 200:
                return try JSONDecoder().decode(Credential.self, from: data)
            case 403:
                throw RealtimeGeminiLiveError.premiumRequired
            default:
                throw RealtimeGeminiLiveError.unavailable
            }
        }
    }
#endif
