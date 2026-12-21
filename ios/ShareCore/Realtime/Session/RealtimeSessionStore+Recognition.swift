import AVFoundation
import Foundation

/// Audio input and speech recognition.
extension RealtimeSessionStore {
    public func languageSelectionDidChange() {
        logRealtime(
            """
            languageSelectionDidChange provider=\(preferences.realtimeTranslationProvider.rawValue) \
            source=\(preferences.realtimeSourceLanguage.rawValue) target=\(preferences.realtimeTargetLanguage.rawValue)
            """
        )
        cancelTranslationWork()
        errorMessage = nil
        translationState.resetTranslationResults()
        scheduleTranslation()
    }

    func speechLocale() -> Locale {
        switch preferences.realtimeSourceLanguage {
        case .auto:
            return RecognitionModelStore.selectableDescriptor(
                forModelID: preferences.realtimeRecognitionModelID
            ) == .cohereTranscribe2Nano
                ? Locale(identifier: "und")
                : Locale(identifier: "en-US")
        default:
            return Locale(identifier: preferences.realtimeSourceLanguage.rawValue)
        }
    }

    #if os(iOS)
        func registerSessionLifecycle() {
            // Recording continues while the device is locked: History and audio files use the
            // default protection class, which stays readable after the first unlock.
            sessionLifecycleObservers = [
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                          let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                    else {
                        return
                    }
                    let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume)
                    Task { @MainActor in
                        self?.handleAudioSessionInterruption(type, shouldResume: shouldResume)
                    }
                },
            ]
        }

        /// A call, Siri or alarm pauses a long session instead of ending it, and resumes it when
        /// the system says so. Without that hint it stays paused until the user resumes.
        func handleAudioSessionInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool) {
            guard isRunning, inputSource == .microphone else { return }
            switch type {
            case .began:
                guard !isPaused else { return }
                pause()
                isPausedForAudioInterruption = true
                logRealtime("audio interruption began; paused")
            case .ended:
                guard isPausedForAudioInterruption, isPaused else { return }
                isPausedForAudioInterruption = false
                logRealtime("audio interruption ended shouldResume=\(shouldResume)")
                if shouldResume {
                    togglePaused()
                }
            @unknown default:
                break
            }
        }
    #endif

    func startRecognition(sessionID: UUID) async throws -> Int {
        recognitionAudioPosition = 0
        #if os(macOS)
            for configuration in laneConfigurations where !configuration.translationProvider.streamsSpeechTranslation {
                let model = configuration.recognitionModel
                if model.runtime == .mossOffline {
                    guard importedAudioURL != nil else {
                        throw RealtimeRecognizerError.unsupportedModel(model.id)
                    }
                    #if arch(arm64) && canImport(MLXAudioCore) && canImport(MLXAudioSTT)
                        guard await RealtimeHistoryMOSSReconstructor.shared.isModelCached() else {
                            throw RealtimePipelineError.modelNotDownloaded(model.title)
                        }
                    #else
                        throw RealtimeRecognizerError.unsupportedModel(model.id)
                    #endif
                    continue
                }
                guard await RecognitionModelStore.shared.isModelCached(model) else {
                    throw RealtimePipelineError.modelNotDownloaded(model.title)
                }
            }
            try await realtimePipelineCoordinator.start(
                configurations: laneConfigurations,
                primaryLaneID: primaryLaneID,
                sourceLanguage: preferences.realtimeSourceLanguage,
                targetLanguage: preferences.realtimeTargetLanguage,
                captionDisplayMode: captionDisplayMode,
                importedAudioURL: importedAudioURL,
                serializesMOSS: Self.shouldSerializeMOSS(configurations: laneConfigurations) ||
                    realtimeMemoryPressureLevel.isElevated
            )
            if importedAudioURL == nil, laneConfigurations.contains(where: \.usesGeminiTranscribe) {
                startGeminiTranscribeIdleWatch()
            }
            return 16000
        #else
            await activeRecognizer.stop()

            if preferences.realtimeTranslationProvider.streamsSpeechTranslation {
                return try await startGeminiLiveTranslation(sessionID: sessionID)
            }

            switch preferences.realtimeRecognitionEngine {
            case .appleSpeech:
                var model = RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
                if !(await RecognitionModelStore.shared.isModelCached(model)) {
                    model = .appleSpeech
                }
                if preferences.realtimeRecognitionModelID != model.id {
                    preferences.setRealtimeRecognitionModelID(model.id)
                }
                statusText = Self.loadingRecognitionModelStatus(modelTitle: model.title)
                loadingRecognitionModelTitle = model.title
                defer { loadingRecognitionModelTitle = nil }
                switch model.runtime {
                case .appleSpeech:
                    try await transcriber.start(model: model, locale: speechLocale(), sessionID: sessionID)
                    activeRecognizer.set(transcriber)
                    return transcriber.sampleRate
                case .fluidAudio:
                    #if arch(arm64) && canImport(FluidAudio)
                        if let progress = await CohereTranscribeService.shared.loadProgress() {
                            recognitionModelLoad = progress
                        }
                        defer { recognitionModelLoad = nil }
                        let recognizer = RealtimeFluidAudioRecognizer(delegate: self)
                        try await recognizer.start(model: model, locale: speechLocale(), sessionID: sessionID)
                        activeRecognizer.set(recognizer)
                        return recognizer.sampleRate
                    #else
                        throw RealtimeRecognizerError.unsupportedModel(model.id)
                    #endif
                case .geminiTranscribeLive:
                    guard StoreManager.shared.isPremium else {
                        throw RealtimeGeminiLiveError.premiumRequired
                    }
                    statusText = String(localized: "Connecting to \(model.title)...")
                    let recognizer = RealtimeGeminiTranscribeRecognizer(delegate: self)
                    try await recognizer.start(model: model, locale: speechLocale(), sessionID: sessionID)
                    activeRecognizer.set(recognizer)
                    startGeminiTranscribeIdleWatch()
                    return recognizer.sampleRate
                case .coreML, .mossOffline, .onnx:
                    throw RealtimeRecognizerError.unsupportedModel(model.id)
                }
            }
        #endif
    }

    public static func loadingRecognitionModelStatus(modelTitle: String) -> String {
        String(localized: "Loading \(modelTitle) to recognize speech...")
    }

    #if os(macOS)
        func startLiveCaptureBeforeRecognition() async throws {
            realtimePipelineAudioFanout.beginStartupBuffering()
            startRealtimeHistorySessionIfNeeded()
            statusText = String(localized: "Starting \(inputSource.title)...")
            switch inputSource {
            case .macAudio:
                try await systemAudioCapture.start(sampleRate: 16000)
            case .microphone:
                try await microphoneAudioCapture.start(
                    sampleRate: 16000,
                    allowsPlayback: false
                )
            }
            await startSecondaryAudioRecordingIfNeeded(sampleRate: 16000)
        }

        func startImportedAudioTask(url: URL, sessionID: UUID) {
            let fanout = realtimePipelineAudioFanout
            let recorder = audioHistoryRecorder
            importedAudioTask = Task.detached(priority: .userInitiated) { [store = self] in
                do {
                    try await RealtimeImportedAudioReader.run(
                        url: url,
                        isPaused: {
                            await store.isPaused
                        },
                        onBuffer: { buffer in
                            let completedAudioSegment = recorder.append(buffer)
                            fanout.append(buffer)
                            let level = realtimeAudioLevel(from: buffer)
                            Task { @MainActor in
                                guard store.shouldAcceptRealtimeCallback(sessionID: sessionID)
                                else {
                                    return
                                }
                                store.updateAudioSampleCount(
                                    store.audioSampleCount + Int(buffer.frameLength),
                                    level: level
                                )
                                if completedAudioSegment {
                                    store.autosaveRealtimeHistoryIfNeeded()
                                }
                            }
                        },
                        onTrailingSilence: { buffer in
                            fanout.append(buffer)
                        }
                    )
                    try Task.checkCancellation()
                    await store.realtimePipelineCoordinator.finishImportedAudioInputAndWaitForOfflineRecognition()
                    try Task.checkCancellation()
                    await store.finishImportedAudioIfCurrent(sessionID: sessionID)
                } catch is CancellationError {
                    return
                } catch {
                    await store.handleImportedAudioFailure(error, sessionID: sessionID)
                }
            }
        }

        func finishImportedAudioIfCurrent(sessionID: UUID) async {
            guard shouldAcceptRealtimeCallback(sessionID: sessionID),
                  isImportedAudioSession
            else {
                return
            }
            importedAudioTask = nil
            await stop()
        }

        func handleImportedAudioFailure(_ error: Error, sessionID: UUID) async {
            guard shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
            importedAudioTask = nil
            await stop()
            handleStartFailure(error)
        }

        func startSecondaryAudioRecordingIfNeeded(sampleRate: Int) async {
            guard let secondarySource = secondaryAudioSource else { return }

            do {
                switch secondarySource {
                case .macAudio:
                    try await secondarySystemAudioCapture.start(sampleRate: sampleRate)
                case .microphone:
                    try await secondaryMicrophoneAudioCapture.start(sampleRate: sampleRate)
                }
                logRealtime("secondary audio recording started source=\(secondarySource.rawValue)")
            } catch {
                secondaryAudioHistoryRecorder.finish()
                secondaryAudioSource = nil
                logRealtime(
                    "secondary audio recording skipped source=\(secondarySource.rawValue) error=\(Self.describe(error))"
                )
            }
        }

        func handleSecondaryAudioFailure(_ error: Error, source: RealtimeAudioInputSource) async {
            guard secondaryAudioSource == source else { return }
            secondaryAudioHistoryRecorder.finish()
            secondaryAudioSource = nil
            switch source {
            case .macAudio:
                await secondarySystemAudioCapture.stop()
            case .microphone:
                secondaryMicrophoneAudioCapture.stop()
            }
            logRealtime("secondary audio recording stopped source=\(source.rawValue) error=\(Self.describe(error))")
            autosaveRealtimeHistoryIfNeeded()
        }
    #endif

    func handleRecognized(_ result: RealtimeRecognitionResult) {
        beginCaptionTrace(
            "asr",
            "state=\(result.state) at=\(result.audioOffset.map { String(format: "%.2fs", $0) } ?? "-") " +
                "text=\(RealtimeLog.text(result.text, limit: 64))"
        )
        defer { captionUpdateCause = "-" }
        let previousSegments = translationState.sourceSegments
        let previousPairCount = sentencePairs.count
        let previousDisplayedTranslationLength = translatedText.count + pendingTranslatedText.count
        let recognizedSourceText = transcriptAccumulator.append(result, afterLongSilence: false)
        if sourceText != recognizedSourceText {
            sourceText = recognizedSourceText
        }
        updateTranslationSources()
        #if os(iOS)
            latency.noteRecognition(result, capturedAudioDuration: activeRecognizer.appendedAudioDuration)
        #endif
        let recognitionTimings = result.snapshot.map(Self.recognitionTimings(in:)) ?? []
        recognitionAudioPosition = max(
            recognitionAudioPosition,
            result.audioOffset ?? recognitionTimings.last?.endTime ?? 0
        )
        if usesRealtimeSessionHistory {
            historySessionBuilder.noteSource(
                committedCount: translationState.sourceSegments.count,
                hasText: !translationState.pendingSourceText.isEmpty
            )
            historySessionBuilder.noteRecognition(timings: recognitionTimings)
        }
        Self.logSourceSegmentChange(
            from: previousSegments,
            to: translationState.sourceSegments,
            pending: translationState.pendingSourceText,
            result: result
        )
        statusText = result
            .confidence > 0 ? String(localized: "Recognizing") : String(localized: "Listening to \(inputSource.title)")
        scheduleTranslation()
        let displayedTranslationLength = translatedText.count + pendingTranslatedText.count
        if displayedTranslationLength < previousDisplayedTranslationLength {
            RealtimeLog.warn(
                "align",
                """
                translation shrank len=\(previousDisplayedTranslationLength)->\(displayedTranslationLength) \
                pairs=\(previousPairCount)->\(sentencePairs.count) \
                segs=\(previousSegments.count)->\(translationState.sourceSegments.count)
                """
            )
        }
    }

    /// Word timings when the recognizer reports them; otherwise each timed segment is one span.
    static func recognitionTimings(
        in snapshot: RealtimeRecognitionSnapshot
    ) -> [RealtimeRecognitionTokenTiming] {
        guard snapshot.tokenTimings.isEmpty else { return snapshot.tokenTimings }
        let cutoff = (snapshot.audioOffset ?? snapshot.stableSegments.last?.endOffset ?? 0) - 300
        return (snapshot.stableSegments.filter { $0.endOffset >= cutoff } + [snapshot.pendingSegment].compactMap(\.self)).map {
            RealtimeRecognitionTokenTiming(
                token: $0.text,
                startTime: $0.startOffset,
                endTime: $0.endOffset,
                confidence: 0.5
            )
        }
    }

    func finalizePendingRecognition() {
        #if os(iOS)
            if preferences.realtimeTranslationProvider.streamsSpeechTranslation {
                settleGeminiLiveTranscript()
                return
            }
        #endif
        let pending = transcriptAccumulator.pendingSentenceText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty else { return }

        assignIfChanged(&sourceText, transcriptAccumulator.commitPartial())
        updateTranslationSources()
        scheduleTranslation()
    }

    func updateAudioSampleCount(_ count: Int, level: Float?) {
        audioSampleCount = count
        audioLevel = level
    }
}
