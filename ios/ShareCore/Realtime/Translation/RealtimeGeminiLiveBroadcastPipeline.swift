#if os(iOS)
    import AVFoundation
    import CoreMedia
    import Foundation

    /// A broadcast upload extension pipeline that turns app audio into the shared broadcast state.
    public protocol RealtimeBroadcastPipeline: AnyObject, Sendable {
        var onFailure: ((Error) -> Void)? { get set }
        func start(
            sourceLanguage: SourceLanguageOption,
            targetLanguage: TargetLanguageOption,
            translatesText: Bool
        ) async throws
        func append(_ sampleBuffer: CMSampleBuffer)
        func setPaused(_ isPaused: Bool)
        func stop() async
    }

    extension RealtimeLocalSpeechTranslationPipeline: RealtimeBroadcastPipeline {}

    /// Runs Gemini Live Translate inside the broadcast extension. A socket client fits the extension's
    /// memory limit, so iPhone Audio does not depend on the host app staying alive.
    public final class RealtimeGeminiLiveBroadcastPipeline: RealtimeBroadcastPipeline, @unchecked Sendable {
        public var onFailure: ((Error) -> Void)?

        private static let audioLevelReportInterval = 8
        /// Snapshots re-encode the whole transcript, so text-only changes are coalesced to this cadence.
        private static let snapshotSaveInterval: TimeInterval = 0.5

        private let stateStore: RealtimeBroadcastStateStore
        private let stateLock = NSLock()
        private let snapshotSaveQueue = DispatchQueue(label: "TLingo.RealtimeGeminiLiveBroadcastPipeline.snapshot")
        private var state: RealtimeBroadcastState
        private var translator: RealtimeGeminiLiveTranslator?
        private var activeRecognitionSessionID = UUID()
        private var transcript = RealtimeGeminiLiveTranscript()
        private var historySessionBuilder = RealtimeHistorySessionBuilder()
        private var sourceLanguage: SourceLanguageOption?
        private var targetLanguage: TargetLanguageOption?
        private var scriptConverter: ChineseScriptConverter?
        private var settleTask: Task<Void, Never>?
        private var isStarted = false
        private var isPaused = false
        private var isStopping = false
        private var lastSnapshotSaveAt = Date.distantPast
        private var isSnapshotSaveScheduled = false

        public init(stateStore: RealtimeBroadcastStateStore, sessionID: String) {
            self.stateStore = stateStore
            state = RealtimeBroadcastState(sessionID: (UUID(uuidString: sessionID) ?? UUID()).uuidString, phase: .idle)
        }

        /// Gemini Live always translates; transcription-only never routes here.
        public func start(
            sourceLanguage: SourceLanguageOption,
            targetLanguage: TargetLanguageOption,
            translatesText _: Bool
        ) async throws {
            Self.log("gemini start requested source=\(sourceLanguage.rawValue) target=\(targetLanguage.rawValue)")
            let recognitionSessionID = UUID()
            let translator = RealtimeGeminiLiveTranslator(
                targetLanguageCode: targetLanguage.rawValue,
                sourceLanguageCode: sourceLanguage == .auto ? nil : sourceLanguage.rawValue,
                playsSpeech: false,
                delegate: self
            )
            let canStart = stateLock.withLock {
                guard !isStopping else { return false }
                activeRecognitionSessionID = recognitionSessionID
                self.translator = translator
                self.sourceLanguage = sourceLanguage
                self.targetLanguage = targetLanguage
                scriptConverter = RealtimeGeminiLiveTranscript.sourceScriptConverter(for: sourceLanguage)
                transcript.reset()
                historySessionBuilder.start(at: Date(), requestID: UUID(uuidString: state.sessionID) ?? UUID())
                return true
            }
            guard canStart else { return }
            updateState { resetState(&$0) }

            do {
                try await translator.start(sessionID: recognitionSessionID)
            } catch {
                guard isCurrent(recognitionSessionID) else { return }
                fail(error)
                throw error
            }
            let isPaused = stateLock.withLock {
                guard recognitionSessionID == activeRecognitionSessionID, !isStopping else { return nil as Bool? }
                isStarted = true
                return self.isPaused
            }
            guard let isPaused else {
                await translator.stop()
                return
            }
            translator.setPaused(isPaused)
            updateState { state in
                state.phase = isPaused ? .paused : .broadcasting
                state.isRecognitionReady = true
            }
            Self.log("gemini start succeeded paused=\(isPaused)")
        }

        public func append(_ sampleBuffer: CMSampleBuffer) {
            let translator = stateLock.withLock { isStarted && !isPaused && !isStopping ? self.translator : nil }
            guard let translator else { return }
            if incrementAudioSampleCount(level: realtimeAudioLevel(from: sampleBuffer)) == 1 {
                updateState { $0.phase = .broadcasting }
            }
            translator.append(sampleBuffer)
        }

        public func setPaused(_ isPaused: Bool) {
            Self.log("gemini pause set paused=\(isPaused)")
            let translator = stateLock.withLock {
                self.isPaused = isPaused
                if isPaused {
                    historySessionBuilder.pause()
                } else {
                    historySessionBuilder.resume()
                }
                return self.translator
            }
            translator?.setPaused(isPaused)
            updateState { state in
                guard state.phase != .failed, state.phase != .stopped, state.phase != .stopping else { return }
                state.phase = isPaused ? .paused : .broadcasting
                syncHistorySession(into: &state, force: true)
            }
        }

        public func stop() async {
            Self.log("gemini stop requested")
            let translator = stateLock.withLock {
                isStopping = true
                isStarted = false
                settleTask?.cancel()
                settleTask = nil
                activeRecognitionSessionID = UUID()
                defer { self.translator = nil }
                return self.translator
            }
            await translator?.stop()
            updateState(immediately: true) { state in
                // The lifecycle owner publishes the terminal snapshot after this drain returns.
                transcript.settle()
                applyTranscript(into: &state)
                state.phase = .stopping
                syncHistorySession(into: &state, force: true)
            }
        }

        private func resetState(_ state: inout RealtimeBroadcastState) {
            state.phase = .waiting
            state.sourceText = ""
            state.translatedText = ""
            state.translationSourceText = ""
            state.sourceSegments = []
            state.sentencePairs = []
            state.pendingSourceText = ""
            state.pendingTranslatedText = ""
            state.audioSampleCount = 0
            state.audioLevel = nil
            state.latency = RealtimeLatency()
            state.errorMessage = nil
            state.stopRequested = false
            state.isRecognitionReady = false
            state.realtimeHistorySession = nil
        }

        private func isCurrent(_ sessionID: UUID) -> Bool {
            stateLock.withLock { sessionID == activeRecognitionSessionID && !isStopping }
        }

        private func handleSource(_ text: String) {
            updateState { state in
                transcript.appendSource(scriptConverter.flatMap { try? $0.convert(text) } ?? text)
                applyTranscript(into: &state)
            }
            scheduleSettle()
        }

        private func handleTranslation(_ text: String) {
            updateState { state in
                transcript.appendTranslation(text)
                applyTranscript(into: &state)
            }
            scheduleSettle()
        }

        private func scheduleSettle() {
            stateLock.withLock {
                settleTask?.cancel()
                settleTask = Task { [weak self] in
                    try? await Task.sleep(for: RealtimeGeminiLiveTranscript.settleDelay)
                    if self?.stateLock.withLock({ self?.transcript.pendingTranslationEndsSentence }) == false {
                        try? await Task.sleep(for: RealtimeGeminiLiveTranscript.unfinishedSettleDelay)
                    }
                    guard !Task.isCancelled else { return }
                    self?.updateState { state in
                        guard let self else { return }
                        transcript.settle()
                        applyTranscript(into: &state)
                    }
                }
            }
        }

        /// Call with `stateLock` held.
        private func applyTranscript(into state: inout RealtimeBroadcastState) {
            state.sourceText = transcript.sourceText
            state.translationSourceText = transcript.committedSource
            state.sourceSegments = transcript.pairs.map(\.original)
            state.pendingSourceText = transcript.pendingSource
            // Captions expect one committed translation per line to match each pair.
            state.translatedText = transcript.pairs.map(\.translation).joined(separator: "\n")
            state.pendingTranslatedText = transcript.pendingTranslation
            state.sentencePairs = transcript.pairs
            historySessionBuilder.noteSource(
                committedCount: transcript.pairs.count,
                hasText: !transcript.pendingSource.isEmpty
            )
            syncHistorySession(into: &state)
        }

        /// Call with `stateLock` held.
        private func syncHistorySession(into state: inout RealtimeBroadcastState, force: Bool = false) {
            guard let sourceLanguage, let targetLanguage else { return }
            historySessionBuilder.sync(pairs: transcript.pairs)
            if !force, state.realtimeHistorySession?.segments == historySessionBuilder.segments {
                return
            }
            let provider = RealtimeTranslationProvider.geminiLiveTranslate
            state.realtimeHistorySession = historySessionBuilder.makeSession(
                inputSource: String(localized: "iPhone Audio"),
                sourceLanguage: sourceLanguage.englishName,
                targetLanguage: targetLanguage.englishName,
                modelID: provider.modelID,
                modelDisplayName: provider.model.displayName
            )
        }

        private func fail(_ error: Error) {
            Self.log("gemini fail error=\(RealtimeSessionStore.realtimeErrorDescription(for: error))")
            updateState { state in
                state.phase = .stopping
                state.errorMessage = RealtimeSessionStore.realtimeErrorDescription(for: error)
            }
            onFailure?(error)
        }

        private func incrementAudioSampleCount(level: Float?) -> Int {
            stateLock.lock()
            state.audioSampleCount += 1
            let count = state.audioSampleCount
            guard count == 1 || count % Self.audioLevelReportInterval == 0 else {
                stateLock.unlock()
                return count
            }
            state.audioLevel = level
            let sessionID = state.sessionID
            stateLock.unlock()

            stateStore.markProducerAlive(sessionID: sessionID, audioSampleCount: count, audioLevel: level)
            return count
        }

        private func updateState(immediately: Bool = false, _ update: (inout RealtimeBroadcastState) -> Void) {
            stateLock.withLock {
                let previous = (state.phase, state.isRecognitionReady, state.errorMessage)
                update(&state)
                state.lastUpdatedAt = Date()
                // Lifecycle changes publish at once; the host and the stop drain wait on them.
                let isLifecycleChange = previous != (state.phase, state.isRecognitionReady, state.errorMessage)
                saveSnapshotLocked(immediately: immediately || isLifecycleChange)
            }
        }

        /// Call with `stateLock` held. A deferred save writes the state current when it fires.
        private func saveSnapshotLocked(immediately: Bool) {
            let delay = Self.snapshotSaveInterval - Date().timeIntervalSince(lastSnapshotSaveAt)
            if immediately || delay <= 0 {
                lastSnapshotSaveAt = Date()
                stateStore.save(state)
                return
            }
            guard !isSnapshotSaveScheduled else { return }
            isSnapshotSaveScheduled = true
            snapshotSaveQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                stateLock.withLock {
                    self.isSnapshotSaveScheduled = false
                    self.lastSnapshotSaveAt = Date()
                    self.stateStore.save(self.state)
                }
            }
        }

        private static func log(_ message: String) {
            RealtimeLog.log("broadcast", message)
        }
    }

    extension RealtimeGeminiLiveBroadcastPipeline: RealtimeGeminiLiveTranslatorDelegate {
        func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveSource text: String
        ) {
            guard isCurrent(sessionID) else { return }
            handleSource(text)
        }

        func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveTranslation text: String
        ) {
            guard isCurrent(sessionID) else { return }
            handleTranslation(text)
        }

        func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID _: UUID,
            didReceiveSpeech _: AVAudioPCMBuffer
        ) {}

        func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didUpdateLatency latency: RealtimeLatency
        ) {
            guard isCurrent(sessionID) else { return }
            // Published with the next text change, so silence does not re-encode the transcript.
            stateLock.withLock { state.latency = latency }
        }

        func realtimeGeminiLiveTranslator(_: RealtimeGeminiLiveTranslator, sessionID: UUID, didFail error: Error) {
            guard isCurrent(sessionID) else { return }
            fail(error)
        }
    }
#endif
