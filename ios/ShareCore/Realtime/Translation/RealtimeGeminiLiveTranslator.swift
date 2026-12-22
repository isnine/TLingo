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
    func realtimeGeminiLiveTranslator(
        _ translator: RealtimeGeminiLiveTranslator,
        sessionID: UUID,
        didUpdateLatency latency: RealtimeLatency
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

struct RealtimeGeminiTranscription: Decodable {
    let text: String?
    let languageCode: String?
}

struct RealtimeGeminiUsage: Decodable {
    struct ModalityCount: Decodable {
        let modality: String?
        let tokenCount: Int?
    }

    let promptTokensDetails: [ModalityCount]?

    var audioTokenCount: Int {
        promptTokensDetails?.filter { $0.modality == "AUDIO" }.compactMap(\.tokenCount).reduce(0, +) ?? 0
    }
}

/// Socket limits shared by the Gemini Live clients.
private enum RealtimeGeminiSocketLimits {
    /// 100 ms of 16 kHz Int16 mono, the chunk size Gemini recommends.
    static let chunkByteCount = 3200
    /// Caps audio held while reconnecting.
    static let maximumBufferedByteCount = 32000 * 10
    /// Audio quieter than this for `silenceHoldFrameCount` frames is not sent, since Gemini bills streamed seconds.
    static let silenceLevel: Float = -60
    /// Gemini only flushes a translation's tail while audio keeps arriving.
    static let silenceHoldFrameCount = 16000 * 5
    static let maximumReconnectAttempts = 3
    static let stableConnectionDuration: TimeInterval = 60
}

/// Streams 16 kHz microphone audio to a Gemini Live socket opened with a single-use token minted by
/// the Worker, and reconnects with a fresh token when the server ends the connection.
class RealtimeGeminiSocketClient<Content: Decodable>: @unchecked Sendable {
    struct Connection {
        let url: URL
        let model: String
        let setup: [String: Any]
    }

    private struct ServerMessage: Decodable {
        struct Empty: Decodable {}

        let setupComplete: Empty?
        let serverContent: Content?
        let goAway: Empty?
        let usageMetadata: RealtimeGeminiUsage?
    }

    static var audioStreamEndMessage: String { #"{"realtimeInput":{"audioStreamEnd":true}}"# }

    let sampleRate = 16000
    let lock = NSLock()
    private let logTag: String
    private let logsGoAway: Bool
    private let converter = RealtimePCMBufferConverter()
    private var socket: URLSessionWebSocketTask?
    private var sessionID = UUID()
    private var bufferedAudio = Data()
    private var silentFrameCount = 0
    private var isStreamPaused = false
    private var isPaused = false
    private var isStopped = true
    private var isReconnecting = false
    private var reconnectAttempts = 0
    private var connectedAt = Date.distantPast
    /// Guarded by `lock`.
    var latencyMeter = RealtimeGeminiLiveLatencyMeter()

    init(logTag: String, logsGoAway: Bool = false) {
        self.logTag = logTag
        self.logsGoAway = logsGoAway
    }

    /// Fetches a fresh single-use connection; subclasses override.
    func fetchConnection() async throws -> Connection {
        throw RealtimeGeminiLiveError.setupFailed
    }

    /// Appended to the `connected` log line.
    var connectionLogDetail: String { "" }

    /// Called off the main actor for each server content message.
    func handle(_: Content, sessionID _: UUID) {}

    /// Called off the main actor with the audio tokens a response consumed.
    func handleProcessedAudio(tokenCount _: Int, sessionID _: UUID) {}

    func reportFailure(_: Error, sessionID _: UUID) {}

    /// Starts a session; `reset` runs under `lock` with the session state.
    func startStreaming(sessionID: UUID, reset: () -> Void = {}) async throws {
        lock.withLock {
            self.sessionID = sessionID
            isStopped = false
            isReconnecting = false
            reconnectAttempts = 0
            silentFrameCount = 0
            isStreamPaused = false
            bufferedAudio.removeAll()
            reset()
        }
        try await connect(sessionID: sessionID)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let pcmBuffer = converter?.pcmBuffer(from: sampleBuffer) else { return }
        append(pcmBuffer)
    }

    func append(_ pcmBuffer: AVAudioPCMBuffer) {
        typealias Limits = RealtimeGeminiSocketLimits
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
            if bufferedAudio.count > Limits.maximumBufferedByteCount {
                bufferedAudio.removeFirst(bufferedAudio.count - Limits.maximumBufferedByteCount)
            }
            guard let current = self.socket, !isReconnecting else { return }
            socket = current
            while bufferedAudio.count >= Limits.chunkByteCount {
                chunks.append(bufferedAudio.prefix(Limits.chunkByteCount))
                bufferedAudio.removeFirst(Limits.chunkByteCount)
            }
            if (level ?? -160) < Limits.silenceLevel {
                silentFrameCount += Int(buffer.frameLength)
            } else {
                silentFrameCount = 0
                isStreamPaused = false
            }
            if silentFrameCount >= Limits.silenceHoldFrameCount {
                chunks.removeAll()
                endsStream = !isStreamPaused
                isStreamPaused = true
            }
            if !chunks.isEmpty {
                let sentFrameCount = chunks.count * Limits.chunkByteCount / MemoryLayout<Int16>.size
                latencyMeter.noteSent(
                    duration: Double(sentFrameCount) / Double(sampleRate),
                    at: ProcessInfo.processInfo.systemUptime
                )
            }
        }
        guard let socket else { return }
        for chunk in chunks {
            send(Self.audioMessage(chunk), on: socket)
        }
        if endsStream {
            send(Self.audioStreamEndMessage, on: socket)
        }
    }

    func setPaused(_ isPaused: Bool) {
        let socket = lock.withLock { () -> URLSessionWebSocketTask? in
            self.isPaused = isPaused
            bufferedAudio.removeAll()
            return isPaused ? self.socket : nil
        }
        if let socket {
            send(Self.audioStreamEndMessage, on: socket)
        }
    }

    /// Marks the session stopped and hands back the socket for the subclass to close.
    func stopStreaming() -> URLSessionWebSocketTask? {
        lock.withLock { () -> URLSessionWebSocketTask? in
            isStopped = true
            bufferedAudio.removeAll()
            defer { self.socket = nil }
            return self.socket
        }
    }

    func send(_ text: String, on socket: URLSessionWebSocketTask) {
        let logTag = logTag
        socket.send(.string(text)) { error in
            if let error {
                RealtimeLog.warn(logTag, "send failed error=\(error.localizedDescription)")
            }
        }
    }

    private func connect(sessionID: UUID) async throws {
        let connection = try await fetchConnection()
        let task = URLSession.shared.webSocketTask(with: connection.url)
        task.resume()
        do {
            let setup = try JSONSerialization.data(withJSONObject: ["setup": connection.setup])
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
            isReconnecting = false
            connectedAt = Date()
            latencyMeter.beginConnection()
            return true
        }
        guard isCurrent else {
            task.cancel(with: .normalClosure, reason: nil)
            return
        }
        RealtimeLog.log(logTag, "connected model=\(connection.model)\(connectionLogDetail)")
        Task { [weak self] in
            await self?.receive(on: task, sessionID: sessionID)
        }
    }

    private func receive(on task: URLSessionWebSocketTask, sessionID: UUID) async {
        var hasLoggedUnreadableMessage = false
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                await handleDisconnect(of: task, sessionID: sessionID, error: Self.closeError(of: task) ?? error)
                return
            }
            guard let decoded = Self.decode(message) else {
                if !hasLoggedUnreadableMessage {
                    hasLoggedUnreadableMessage = true
                    RealtimeLog.warn(logTag, "server sent a message this version cannot read")
                }
                continue
            }
            if decoded.goAway != nil {
                if logsGoAway {
                    RealtimeLog.log(logTag, "goAway received; reconnecting")
                }
                task.cancel(with: .normalClosure, reason: nil)
                await handleDisconnect(of: task, sessionID: sessionID, error: nil)
                return
            }
            if let content = decoded.serverContent {
                lock.withLock { reconnectAttempts = 0 }
                handle(content, sessionID: sessionID)
            }
            if let tokenCount = decoded.usageMetadata?.audioTokenCount, tokenCount > 0 {
                handleProcessedAudio(tokenCount: tokenCount, sessionID: sessionID)
            }
        }
    }

    /// Gemini Live ends connections periodically; a fresh token resumes the stream. A failed attempt, such as
    /// a short network drop, is retried before the session is given up.
    private func handleDisconnect(of task: URLSessionWebSocketTask, sessionID: UUID, error: Error?) async {
        let isCurrent = lock.withLock { () -> Bool in
            guard !isStopped, self.sessionID == sessionID, socket === task else { return false }
            socket = nil
            isReconnecting = true
            // Gemini also ends connections nobody spoke on, so a long pause must not use up the retries.
            if Date().timeIntervalSince(connectedAt) > RealtimeGeminiSocketLimits.stableConnectionDuration {
                reconnectAttempts = 0
            }
            return true
        }
        guard isCurrent else { return }
        var lastError: Error = error ?? RealtimeGeminiLiveError.connectionClosed(nil)
        while let attempt = nextReconnectAttempt(sessionID: sessionID) {
            RealtimeLog.warn(logTag, "disconnected error=\(Self.logDescription(of: lastError)); reconnecting attempt=\(attempt)")
            do {
                try await Task.sleep(for: .seconds(attempt - 1))
                try await connect(sessionID: sessionID)
                return
            } catch RealtimeGeminiLiveError.premiumRequired {
                lastError = RealtimeGeminiLiveError.premiumRequired
                break
            } catch {
                lastError = error
            }
        }
        guard lock.withLock({ !isStopped && self.sessionID == sessionID }) else { return }
        RealtimeLog.warn(logTag, "gave up reconnecting error=\(Self.logDescription(of: lastError))")
        reportFailure(lastError, sessionID: sessionID)
    }

    /// Counts attempts since the last content or stable connection; `nil` ends the retries.
    private func nextReconnectAttempt(sessionID: UUID) -> Int? {
        lock.withLock {
            guard !isStopped, self.sessionID == sessionID,
                  reconnectAttempts < RealtimeGeminiSocketLimits.maximumReconnectAttempts
            else { return nil }
            reconnectAttempts += 1
            return reconnectAttempts
        }
    }

    /// Socket errors carry the URL, and with it the access token, in their full description.
    private static func logDescription(of error: Error) -> String {
        (error as? RealtimeGeminiLiveError).map { String(describing: $0) } ?? error.logSummary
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

    /// POSTs `body` to the Worker's token endpoint at `path` and returns the 200 response body.
    static func requestToken(path: String, body: Data, timeout: TimeInterval = 15) async throws -> Data {
        var request = URLRequest.cloudWorker(path)
        request.timeoutInterval = timeout
        CloudAuthHelper.applyPremiumProof(to: &request)
        #if DEBUG
            // Local StoreKit transactions are not App Store signed; the Worker accepts development builds instead.
            if let token = try? await DCDevice.current.generateToken() {
                request.setValue(token.base64EncodedString(), forHTTPHeaderField: "X-TLingo-Development-Device")
            }
        #endif
        request.httpBody = body
        do {
            // Not `NetworkSession`: its request log would keep the token this returns.
            return try await URLSession.shared.successfulData(for: request)
        } catch let error as HTTPStatusError {
            RealtimeLog.warn("gemini", "token request failed path=\(path) status=\(error.statusCode)")
            throw error.statusCode == 403 ? RealtimeGeminiLiveError.premiumRequired : .unavailable
        }
    }

    /// The token's socket URL with the token as its `access_token` query.
    static func socketURL(_ websocketURL: URL, token: String) throws -> URL {
        guard var components = URLComponents(url: websocketURL, resolvingAgainstBaseURL: false) else {
            throw RealtimeGeminiLiveError.setupFailed
        }
        components.queryItems = [URLQueryItem(name: "access_token", value: token)]
        guard let url = components.url else { throw RealtimeGeminiLiveError.setupFailed }
        return url
    }
}

/// Server content of a Gemini Live Translate session.
struct RealtimeGeminiLiveContent: Decodable {
    struct Part: Decodable {
        struct InlineData: Decodable {
            let data: String
        }

        let inlineData: InlineData?
    }

    struct ModelTurn: Decodable {
        let parts: [Part]?
    }

    let inputTranscription: RealtimeGeminiTranscription?
    let outputTranscription: RealtimeGeminiTranscription?
    let modelTurn: ModelTurn?
}

private let realtimeGeminiLiveSpeechFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)

/// Streams microphone audio to Gemini Live; the server returns the source transcript, its
/// translation and, optionally played, translated speech.
final class RealtimeGeminiLiveTranslator: RealtimeGeminiSocketClient<RealtimeGeminiLiveContent>,
    RealtimeRecognizer, @unchecked Sendable
{
    private struct TokenRequest: Encodable {
        let targetLanguageCode: String
        let sourceLanguageCode: String?
        let customVocabulary: [String]?
        let appLanguageCode: String
        let preferredLanguageCodes: [String]
    }

    private struct Credential: Decodable {
        let token: String
        let websocketURL: URL
        let model: String
    }

    private weak var delegate: RealtimeGeminiLiveTranslatorDelegate?
    private let targetLanguageCode: String
    private let sourceLanguageCode: String?
    private let playsSpeech: Bool
    /// Guarded by `lock`.
    private var detectedLanguageCode: String?

    init(
        targetLanguageCode: String,
        sourceLanguageCode: String?,
        playsSpeech: Bool,
        delegate: RealtimeGeminiLiveTranslatorDelegate
    ) {
        self.targetLanguageCode = targetLanguageCode
        self.sourceLanguageCode = sourceLanguageCode
        self.playsSpeech = playsSpeech
        self.delegate = delegate
        super.init(logTag: "gemini", logsGoAway: true)
    }

    func start(model _: RecognitionModelDescriptor, locale _: Locale, sessionID: UUID) async throws {
        try await start(sessionID: sessionID)
    }

    func start(sessionID: UUID) async throws {
        try await startStreaming(sessionID: sessionID)
    }

    func stop() async {
        stopStreaming()?.cancel(with: .normalClosure, reason: nil)
    }

    override var connectionLogDetail: String { " source=\(sourceLanguageCode ?? "auto") target=\(targetLanguageCode)" }

    override func fetchConnection() async throws -> Connection {
        let customWords = RealtimeCustomWords.load()
        let request = TokenRequest(
            targetLanguageCode: targetLanguageCode,
            sourceLanguageCode: sourceLanguageCode,
            customVocabulary: customWords.isEmpty ? nil : customWords,
            appLanguageCode: TargetLanguageOption.appLanguageIdentifier,
            preferredLanguageCodes: Locale.preferredLanguages
        )
        let body = try JSONEncoder().encode(request)
        let data = try await Self.requestToken(path: "/realtime/gemini-live/token", body: body)
        let credential = try JSONDecoder().decode(Credential.self, from: data)
        // The token locks the full setup; the server ignores anything else sent here.
        return try Connection(
            url: Self.socketURL(credential.websocketURL, token: credential.token),
            model: credential.model,
            setup: ["model": credential.model]
        )
    }

    override func handleProcessedAudio(tokenCount: Int, sessionID: UUID) {
        updateLatency(sessionID: sessionID) { $0.noteProcessed(audioTokenCount: tokenCount) }
    }

    private func updateLatency(sessionID: UUID, _ update: (inout RealtimeGeminiLiveLatencyMeter) -> Void) {
        let latency = lock.withLock {
            update(&latencyMeter)
            return latencyMeter.latency
        }
        delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didUpdateLatency: latency)
    }

    override func handle(_ content: RealtimeGeminiLiveContent, sessionID: UUID) {
        // Transcriptions arrive for every stretch of audio, with no text when nobody speaks.
        if content.inputTranscription != nil {
            lock.withLock { latencyMeter.noteSource(at: ProcessInfo.processInfo.systemUptime) }
        }
        if content.outputTranscription != nil {
            updateLatency(sessionID: sessionID) { $0.noteTranslation(at: ProcessInfo.processInfo.systemUptime) }
        }
        if let text = content.inputTranscription?.text, !text.isEmpty {
            logDetectedLanguage(content.inputTranscription?.languageCode, text: text)
            delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveSource: text)
        }
        if let text = content.outputTranscription?.text, !text.isEmpty {
            delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveTranslation: text)
        }
        guard playsSpeech else { return }
        for part in content.modelTurn?.parts ?? [] {
            if let data = part.inlineData.flatMap({ Data(base64Encoded: $0.data) }),
               let buffer = Self.speechBuffer(from: data)
            {
                delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didReceiveSpeech: buffer)
            }
        }
    }

    private func logDetectedLanguage(_ code: String?, text: String) {
        let isChanged = lock.withLock {
            defer { detectedLanguageCode = code }
            return detectedLanguageCode != code
        }
        guard isChanged else { return }
        RealtimeLog.log(
            "gemini",
            "detected=\(code ?? "-") source=\(sourceLanguageCode ?? "auto") text=\(RealtimeLog.text(text))"
        )
    }

    override func reportFailure(_ error: Error, sessionID: UUID) {
        delegate?.realtimeGeminiLiveTranslator(self, sessionID: sessionID, didFail: error)
    }

    private static func speechBuffer(from data: Data) -> AVAudioPCMBuffer? {
        let frameCount = data.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let speechFormat = realtimeGeminiLiveSpeechFormat,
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
}
