#if os(iOS)
    import AVFoundation
    import Combine
    import os
    import ShareCore
    import WatchConnectivity

    private nonisolated let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "WatchBridge")

    /// Runs realtime sessions on audio streamed from the watch; every reply carries the latest captions.
    @MainActor
    final class WatchRealtimeBridge: NSObject {
        static let shared = WatchRealtimeBridge()

        /// Chunks held for an earlier one that has not arrived before its gap is filled with silence.
        private static let reorderLimit = 60
        private static let maximumSilentChunks = 20
        private static let captionPushInterval = 150
        private static let runningTimeout: TimeInterval = 60
        private static let pausedTimeout: TimeInterval = 600

        private lazy var store = RealtimeSessionStore.shared
        private let preferences = AppPreferences.shared
        private let keepAlive = BackgroundAudioKeepAlive()
        private var sessionID: UUID?
        private var isStartingSession = false
        private var previousInputSource = RealtimeAudioInputSource.default
        private var errorMessage: String?
        private var reportsStoreFailure = false
        private var nextSequence = 0
        private var pendingAudio: [Int: Data] = [:]
        private var lastRequestAt = Date()
        private var watchdog: Task<Void, Never>?
        private var runningObserver: AnyCancellable?
        private var captionObserver: AnyCancellable?
        private var revision = 0
        private var knownPairCount = 0
        private var statusTask: Task<Void, Never>?

        func activate() {
            guard WCSession.isSupported() else { return }
            WCSession.default.delegate = self
            WCSession.default.activate()
        }

        private func handle(_ request: WatchRealtimeRequest) -> WatchRealtimeReply {
            if request.sessionID != nil, request.sessionID == sessionID {
                lastRequestAt = Date()
                knownPairCount = request.knownPairCount
            }
            switch request.kind {
            case .status:
                break
            case .start:
                if let id = request.sessionID {
                    startSession(id)
                }
            case .audio where request.sessionID == sessionID:
                receiveAudio(request)
            case .pause where request.sessionID == sessionID:
                store.pause()
            case .resume where request.sessionID == sessionID:
                if store.isPaused {
                    store.togglePaused()
                }
            case .stop where request.sessionID == sessionID:
                stopSession()
            case .selectModel:
                selectModel(request)
            case .audio, .pause, .resume, .stop:
                break
            }
            return reply(knownPairCount: request.knownPairCount)
        }

        private func selectModel(_ request: WatchRealtimeRequest) {
            guard !isStartingSession, !store.isStarting, !store.isRunning, !store.isStopping else { return }
            if let id = request.translationID, let provider = RealtimeTranslationProvider(rawValue: id) {
                preferences.setRealtimeTranslationProvider(provider)
            }
            if let id = request.recognitionID {
                preferences.setRealtimeRecognitionModelID(id)
            }
            store.languageSelectionDidChange()
        }

        private func models() async -> WatchRealtimeModels {
            let source = RealtimeAudioInputSource.appleWatch
            let provider = preferences.realtimeTranslationProvider
            let isPremium = StoreManager.shared.isPremium
            var models = WatchRealtimeModels(
                recognitionID: recognitionModel.id,
                translationID: provider.rawValue,
                recognition: [],
                translation: source.supportedTranslationProviders
                    .filter { isPremium || !$0.requiresPremium }
                    .map { .init(id: $0.rawValue, title: $0.title) }
            )
            guard !provider.streamsSpeechTranslation else { return models }
            var candidates = source.supportedRecognitionModels.filter(RecognitionModelStore.isSelectable)
            if isPremium, RealtimeGeminiTranscribeStatus.latest?.enabled == true {
                candidates.append(.geminiTranscribeLive)
            }
            for model in candidates where model.supports(sourceLanguage: preferences.realtimeSourceLanguage) {
                if await RecognitionModelStore.shared.isModelCached(model) {
                    models.recognition.append(.init(id: model.id, title: model.title))
                }
            }
            if RealtimeGeminiTranscribeStatus.latest == nil, statusTask == nil {
                statusTask = Task {
                    _ = await RealtimeGeminiTranscribeStatus.refresh()
                    statusTask = nil
                }
            }
            return models
        }

        private var recognitionModel: RecognitionModelDescriptor {
            RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
        }

        private func startSession(_ id: UUID) {
            guard id != sessionID else { return }
            errorMessage = nil
            reportsStoreFailure = false
            guard !isStartingSession, !store.isStarting, !store.isRunning || store.isStopping else {
                errorMessage = String(localized: "Realtime is already running on iPhone.")
                return
            }
            guard store.hasRequiredLanguageSelection else {
                errorMessage = String(localized: "Choose source and target languages to start")
                return
            }
            sessionID = id
            isStartingSession = true
            reportsStoreFailure = true
            nextSequence = 0
            pendingAudio = [:]
            knownPairCount = 0
            observeSessionEnd()
            observeCaptions()
            keepAlive.setActive(true)
            startWatchdog()
            logger.info("watch session start")
            Task {
                while store.isStopping {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if store.inputSource != .appleWatch {
                    previousInputSource = store.inputSource
                }
                store.inputSource = .appleWatch
                if sessionID == id {
                    await store.start()
                }
                if sessionID == nil, store.isRunning {
                    await store.stop()
                }
                isStartingSession = false
                if !store.isRunning {
                    finishSession()
                }
            }
        }

        private func stopSession() {
            drainAudio(all: true)
            reportsStoreFailure = false
            if isStartingSession {
                // The start task stops the session once it is up.
                sessionID = nil
            }
            Task { await store.stop() }
        }

        private func observeSessionEnd() {
            runningObserver = store.$isRunning
                .filter { !$0 }
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self, !isStartingSession, !store.isRunning, sessionID != nil else { return }
                    finishSession()
                }
        }

        /// Sends new captions right away instead of with the reply to the next audio message.
        private func observeCaptions() {
            captionObserver = Publishers.Merge4(
                store.$sentencePairs.map { _ in },
                store.$pendingSourceText.map { _ in },
                store.$pendingTranslatedText.map { _ in },
                store.$captionLines.map { _ in }
            )
            .throttle(for: .milliseconds(Self.captionPushInterval), scheduler: RunLoop.main, latest: true)
            // @Published emits before the new value is stored.
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.pushCaptions()
            }
        }

        private func pushCaptions() {
            guard sessionID != nil, store.isRunning, !isStartingSession, WCSession.default.isReachable,
                  let data = try? reply(knownPairCount: knownPairCount).encoded()
            else { return }
            WCSession.default.sendMessageData(data, replyHandler: nil) { error in
                logger.debug("caption push failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        private func finishSession() {
            logger.info("watch session end")
            runningObserver = nil
            captionObserver = nil
            watchdog?.cancel()
            sessionID = nil
            pendingAudio = [:]
            keepAlive.setActive(false)
            if store.inputSource == .appleWatch {
                store.inputSource = previousInputSource
            }
        }

        /// Ends a session whose watch went away, so the silent engine does not run forever.
        private func startWatchdog() {
            lastRequestAt = Date()
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, !Task.isCancelled else { return }
                    let timeout = store.isPaused ? Self.pausedTimeout : Self.runningTimeout
                    if Date().timeIntervalSince(lastRequestAt) > timeout {
                        logger.info("watch session timed out")
                        stopSession()
                        return
                    }
                }
            }
        }

        private func receiveAudio(_ request: WatchRealtimeRequest) {
            var sequence = request.sequence
            var audio = request.audio[...]
            while !audio.isEmpty {
                if sequence >= nextSequence {
                    pendingAudio[sequence] = Data(audio.prefix(WatchRealtimeAudio.chunkByteCount))
                }
                audio = audio.dropFirst(WatchRealtimeAudio.chunkByteCount)
                sequence += 1
            }
            drainAudio(all: false)
        }

        private func drainAudio(all: Bool) {
            while let first = pendingAudio.keys.min() {
                if first > nextSequence {
                    guard all || pendingAudio.count > Self.reorderLimit else { return }
                    let missing = min(first - nextSequence, Self.maximumSilentChunks)
                    logger.info("watch audio gap chunks=\(first - self.nextSequence)")
                    append(Data(count: missing * WatchRealtimeAudio.chunkByteCount))
                }
                append(pendingAudio.removeValue(forKey: first) ?? Data())
                nextSequence = first + 1
            }
        }

        private func append(_ data: Data) {
            let frameCount = data.count / MemoryLayout<Int16>.size
            guard frameCount > 0,
                  let format = AVAudioFormat(
                      commonFormat: .pcmFormatInt16,
                      sampleRate: WatchRealtimeAudio.sampleRate,
                      channels: 1,
                      interleaved: false
                  ),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
                  let samples = buffer.int16ChannelData?[0]
            else { return }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            data.withUnsafeBytes { bytes in
                UnsafeMutableRawBufferPointer(start: samples, count: frameCount * MemoryLayout<Int16>.size)
                    .copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes.prefix(frameCount * MemoryLayout<Int16>.size)))
            }
            store.appendAppleWatchAudio(buffer)
        }

        private func reply(knownPairCount: Int) -> WatchRealtimeReply {
            var reply = WatchRealtimeReply()
            revision += 1
            reply.revision = revision
            reply.sessionID = sessionID
            reply.sourceLanguage = preferences.realtimeSourceLanguage.primaryLabel
            reply.targetLanguage = preferences.realtimeTargetLanguage.nativeName
            let provider = preferences.realtimeTranslationProvider
            reply.modelTitle = provider.streamsSpeechTranslation ? provider.title : recognitionModel.title
            guard sessionID != nil else {
                let failure = reportsStoreFailure ? store.startFailureAlert?.message : nil
                reply.errorMessage = errorMessage ?? failure?.components(separatedBy: "\n\n").first
                return reply
            }
            guard store.isRunning, !isStartingSession else {
                reply.phase = .starting
                return reply
            }
            reply.phase = store.isPaused ? .paused : .running
            guard provider.performsTranslation else {
                reply.pendingSource = store.captionLines.suffix(8).map(\.text).joined(separator: " ")
                return reply
            }
            let pairs = store.sentencePairs
            // The last pairs can still be revised, so they are always resent.
            reply.pairOffset = max(0, min(knownPairCount, pairs.count) - 2, pairs.count - 20)
            reply.pairs = pairs[reply.pairOffset...].map { .init(source: $0.original, translation: $0.translation) }
            reply.pendingSource = store.pendingSourceText
            reply.pendingTranslation = store.pendingTranslatedText
            return reply
        }
    }

    extension WatchRealtimeBridge: WCSessionDelegate {
        nonisolated func session(
            _: WCSession,
            activationDidCompleteWith _: WCSessionActivationState,
            error: Error?
        ) {
            if let error {
                logger.error("activation failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        nonisolated func sessionDidBecomeInactive(_: WCSession) {}

        nonisolated func sessionDidDeactivate(_ session: WCSession) {
            session.activate()
        }

        nonisolated func session(
            _: WCSession,
            didReceiveMessageData messageData: Data,
            replyHandler: @escaping (Data) -> Void
        ) {
            nonisolated(unsafe) let replyHandler = replyHandler
            Task { @MainActor in
                do {
                    let request = try WatchRealtimeRequest(data: messageData)
                    var reply = handle(request)
                    if request.sessionID == nil {
                        reply.models = await models()
                    }
                    try replyHandler(reply.encoded())
                } catch {
                    logger.error("message failed: \(error.localizedDescription, privacy: .public)")
                    replyHandler(Data())
                }
            }
        }
    }
#endif
