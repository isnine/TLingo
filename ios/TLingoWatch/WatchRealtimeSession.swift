import AVFoundation
import Observation
import os
import WatchConnectivity

private nonisolated let logger = Logger(subsystem: "com.zanderwang.AITranslator.watchkitapp", category: "Realtime")

@MainActor
@Observable
final class WatchRealtimeSession: NSObject {
    private typealias Chunk = (sequence: Int, audio: Data)

    static let levelHistoryCount = 16
    private static let maximumBufferedChunks = 100
    private static let slowReplyDuration = Duration.milliseconds(500)
    private static let maximumInFlight = 3

    private(set) var phase = WatchRealtimeReply.Phase.idle
    private(set) var pairs: [WatchRealtimeReply.Pair] = []
    private(set) var pendingSource = ""
    private(set) var pendingTranslation = ""
    private(set) var isReconnecting = false
    private(set) var errorMessage: String?
    private(set) var languages = UserDefaults.standard.string(forKey: "languages") ?? ""
    private(set) var modelTitle = UserDefaults.standard.string(forKey: "modelTitle") ?? ""
    private(set) var models: WatchRealtimeModels?
    /// Recent microphone levels from 0 to 1, oldest first.
    private(set) var inputLevels = [Float](repeating: 0, count: WatchRealtimeSession.levelHistoryCount)

    @ObservationIgnored private let recorder = WatchAudioRecorder()
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var isAccepted = false
    @ObservationIgnored private var nextSequence = 0
    @ObservationIgnored private var outbox: [Chunk] = []
    @ObservationIgnored private var droppedChunks = 0
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private var lastRevision = 0
    /// Bumped by every user command, so replies to earlier requests cannot undo it.
    @ObservationIgnored private var commandEpoch = 0
    @ObservationIgnored private var selectionEpoch = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    var isActive: Bool {
        phase != .idle
    }

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            guard AVAudioSession.InterruptionType(rawValue: value) == .began else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    // MARK: - Commands

    func start() async {
        guard phase == .idle else { return }
        errorMessage = nil
        phase = .starting
        let id = UUID()
        sessionID = id
        let isPermitted = await AVAudioApplication.requestRecordPermission()
        guard sessionID == id else { return }
        guard isPermitted else {
            fail(String(localized: "Allow microphone access in Settings."))
            return
        }
        isAccepted = false
        isReconnecting = false
        lastRevision = 0
        nextSequence = 0
        outbox = []
        droppedChunks = 0
        inFlight = 0
        pairs = []
        pendingSource = ""
        pendingTranslation = ""
        inputLevels = [Float](repeating: 0, count: Self.levelHistoryCount)
        commandEpoch += 1
        guard startRecorder() else { return }
        do {
            let reply = try await send(.init(kind: .start, sessionID: id))
            guard sessionID == id else { return }
            isAccepted = true
            apply(reply)
            pump()
            startPolling()
        } catch {
            guard sessionID == id else { return }
            logger.error("start failed: \(error.localizedDescription, privacy: .public)")
            fail(String(localized: "Can't reach iPhone."))
        }
    }

    func pause() {
        guard phase == .running || phase == .starting else { return }
        recorder.stop()
        phase = .paused
        command(.pause)
    }

    func resume() {
        guard phase == .paused, startRecorder() else { return }
        phase = .running
        command(.resume)
    }

    func stop() {
        guard let id = sessionID else {
            phase = .idle
            return
        }
        let remaining = isAccepted ? outbox : []
        endLocally()
        Task {
            var remaining = remaining
            while !remaining.isEmpty {
                let batch = Self.takeBatch(from: &remaining)
                _ = try? await send(Self.audioRequest(batch, sessionID: id, knownPairCount: 0))
            }
            for _ in 0 ..< 5 {
                if (try? await send(.init(kind: .stop, sessionID: id))) != nil {
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            logger.error("stop never reached the iPhone")
        }
    }

    func refresh() async {
        let epoch = selectionEpoch
        guard let reply = try? await send(.init(kind: .status)), phase == .idle else { return }
        updateSettings(reply)
        if epoch == selectionEpoch {
            models = reply.models
        }
    }

    func selectModel(recognitionID: String? = nil, translationID: String? = nil) async {
        errorMessage = nil
        selectionEpoch += 1
        let epoch = selectionEpoch
        if let recognitionID {
            models?.recognitionID = recognitionID
        }
        if let translationID {
            models?.translationID = translationID
        }
        let request = WatchRealtimeRequest(kind: .selectModel, recognitionID: recognitionID, translationID: translationID)
        guard let reply = try? await send(request) else {
            if epoch == selectionEpoch {
                await refresh()
            }
            return
        }
        guard epoch == selectionEpoch, phase == .idle else { return }
        updateSettings(reply)
        models = reply.models
    }

    private func command(_ kind: WatchRealtimeRequest.Kind) {
        commandEpoch += 1
        let epoch = commandEpoch
        let id = sessionID
        Task {
            while sessionID == id, commandEpoch == epoch {
                if let reply = try? await send(.init(kind: kind, sessionID: id, knownPairCount: pairs.count)) {
                    if commandEpoch == epoch {
                        apply(reply)
                    }
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Audio

    private func startRecorder() -> Bool {
        let id = sessionID
        do {
            try recorder.start { [weak self] chunk in
                DispatchQueue.main.async {
                    guard let self, self.sessionID == id else { return }
                    self.enqueue(chunk)
                }
            } onLevel: { [weak self] rms in
                // -60 dB is silence, -20 dB is loud speech close to the watch.
                let level = Float(min(1, max(0, (20 * log10(max(rms, 1e-6)) + 60) / 40)))
                DispatchQueue.main.async {
                    guard let self, self.sessionID == id else { return }
                    self.inputLevels = Array(self.inputLevels.dropFirst()) + [level]
                }
            }
            return true
        } catch {
            logger.error("recorder failed: \(error.localizedDescription, privacy: .public)")
            // The microphone tap and the audio session may already be active.
            recorder.stop()
            if isAccepted {
                errorMessage = error.localizedDescription
            } else {
                fail(error.localizedDescription)
            }
            return false
        }
    }

    private func enqueue(_ chunk: Data) {
        outbox.append((nextSequence, chunk))
        nextSequence += 1
        if outbox.count > Self.maximumBufferedChunks {
            outbox.removeFirst()
            droppedChunks += 1
            if droppedChunks == 1 || droppedChunks.isMultiple(of: Self.maximumBufferedChunks) {
                logger.error("iPhone unreachable, dropped \(self.droppedChunks, privacy: .public) audio chunks")
            }
        }
        pump()
    }

    private func pump() {
        while isAccepted, !isReconnecting, inFlight < Self.maximumInFlight, !outbox.isEmpty {
            let batch = Self.takeBatch(from: &outbox)
            inFlight += 1
            Task { await deliver(batch) }
        }
    }

    /// Consecutive chunks from the front of `outbox`.
    private static func takeBatch(from outbox: inout [Chunk]) -> [Chunk] {
        var batch: [Chunk] = []
        while let next = outbox.first, batch.count < WatchRealtimeAudio.maximumChunksPerMessage,
              batch.last.map({ $0.sequence + 1 == next.sequence }) ?? true
        {
            batch.append(outbox.removeFirst())
        }
        return batch
    }

    private static func audioRequest(_ batch: [Chunk], sessionID: UUID?, knownPairCount: Int) -> WatchRealtimeRequest {
        WatchRealtimeRequest(
            kind: .audio,
            sessionID: sessionID,
            sequence: batch[0].sequence,
            audio: batch.reduce(into: Data()) { $0.append($1.audio) },
            knownPairCount: knownPairCount
        )
    }

    private func deliver(_ batch: [Chunk]) async {
        let id = sessionID
        let epoch = commandEpoch
        let sentAt = ContinuousClock.now
        do {
            let reply = try await send(Self.audioRequest(batch, sessionID: id, knownPairCount: pairs.count))
            let elapsed = ContinuousClock.now - sentAt
            if elapsed > Self.slowReplyDuration {
                logger.info("slow audio reply \(String(describing: elapsed), privacy: .public)")
            }
            guard sessionID == id else { return }
            inFlight -= 1
            isReconnecting = false
            apply(reply, keepsPhase: epoch != commandEpoch)
            pump()
        } catch {
            guard sessionID == id else { return }
            inFlight -= 1
            outbox = (outbox + batch).sorted { $0.sequence < $1.sequence }
            isReconnecting = true
            guard retryTask == nil else { return }
            logger.error("audio send failed: \(error.localizedDescription, privacy: .public)")
            retryTask = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                retryTask = nil
                guard sessionID == id, !outbox.isEmpty else { return }
                inFlight += 1
                await deliver(Self.takeBatch(from: &outbox))
            }
        }
    }

    /// Captions normally arrive with audio replies; this covers a paused session.
    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard phase == .paused else { continue }
                let epoch = commandEpoch
                if let reply = try? await send(.init(
                    kind: .status,
                    sessionID: sessionID,
                    knownPairCount: pairs.count
                )), epoch == commandEpoch {
                    apply(reply)
                }
            }
        }
    }

    // MARK: - Replies

    private func apply(_ reply: WatchRealtimeReply, keepsPhase: Bool = false) {
        updateSettings(reply)
        guard let sessionID else { return }
        guard reply.sessionID == sessionID else {
            endLocally()
            errorMessage = reply.errorMessage
            return
        }
        guard reply.revision > lastRevision else { return }
        lastRevision = reply.revision
        if reply.phase != .starting {
            if reply.pairOffset <= pairs.count {
                pairs = Array(pairs.prefix(reply.pairOffset)) + reply.pairs
            } else {
                pairs = reply.pairs
            }
            pendingSource = reply.pendingSource
            pendingTranslation = reply.pendingTranslation
        }
        guard !keepsPhase else { return }
        switch (phase, reply.phase) {
        case (.running, .paused), (.starting, .paused):
            recorder.stop()
            phase = .paused
        case (.paused, .running):
            if startRecorder() {
                phase = .running
            }
        case (.starting, .running):
            phase = .running
        default:
            break
        }
    }

    private func updateSettings(_ reply: WatchRealtimeReply) {
        languages = "\(reply.sourceLanguage) → \(reply.targetLanguage)"
        modelTitle = reply.modelTitle
        UserDefaults.standard.set(languages, forKey: "languages")
        UserDefaults.standard.set(modelTitle, forKey: "modelTitle")
    }

    private func fail(_ message: String) {
        endLocally()
        errorMessage = message
    }

    private func endLocally() {
        recorder.stop()
        pollTask?.cancel()
        retryTask?.cancel()
        retryTask = nil
        commandEpoch += 1
        sessionID = nil
        isAccepted = false
        isReconnecting = false
        phase = .idle
    }

    private nonisolated func send(_ request: WatchRealtimeRequest) async throws -> WatchRealtimeReply {
        let data = try request.encoded()
        let replyData = try await withCheckedThrowingContinuation { continuation in
            WCSession.default.sendMessageData(data) {
                continuation.resume(returning: $0)
            } errorHandler: {
                continuation.resume(throwing: $0)
            }
        }
        return try WatchRealtimeReply(data: replyData)
    }
}

extension WatchRealtimeSession: WCSessionDelegate {
    nonisolated func session(
        _: WCSession,
        activationDidCompleteWith _: WCSessionActivationState,
        error: Error?
    ) {
        if let error {
            logger.error("activation failed: \(error.localizedDescription, privacy: .public)")
        }
        Task { @MainActor in await refresh() }
    }

    /// Captions the iPhone pushes as soon as they change.
    nonisolated func session(_: WCSession, didReceiveMessageData messageData: Data) {
        guard let reply = try? WatchRealtimeReply(data: messageData) else {
            logger.error("unreadable push from iPhone, \(messageData.count, privacy: .public) bytes")
            return
        }
        Task { @MainActor in
            guard isAccepted, reply.sessionID != nil, reply.sessionID == sessionID else { return }
            apply(reply, keepsPhase: true)
        }
    }
}
