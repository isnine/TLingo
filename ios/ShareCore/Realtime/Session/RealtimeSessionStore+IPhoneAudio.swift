#if os(iOS)
    import AVFoundation
    import Foundation
    import UIKit

    /// iPhone Audio: a ReplayKit broadcast extension captures the sound and reports through shared state.
    extension RealtimeSessionStore {
        func startIPhoneAudioBroadcastSession() async {
            logRealtime(
                """
                start requested source=\(preferences.realtimeSourceLanguage.rawValue) \
                target=\(preferences.realtimeTargetLanguage.rawValue)
                """,
                stage: "broadcast"
            )
            if !preferences.realtimeTranslationProvider.streamsSpeechTranslation,
               preferences.realtimeRecognitionModelID == RecognitionModelDescriptor.geminiTranscribeLive.id,
               !StoreManager.shared.isPremium
            {
                handleStartFailure(RealtimeGeminiLiveError.premiumRequired)
                return
            }
            // Runs first so a missing language pack surfaces as the alert that offers the download.
            do {
                try await ensureAppleTranslateLanguagesInstalledIfNeeded()
            } catch {
                logRealtime("languagePreflightFailed error=\(Self.describe(error))", stage: "broadcast")
                handleStartFailure(error)
                return
            }
            if let failure = await RealtimeIPhoneAudioPreflight.evaluate(
                sourceLanguage: preferences.realtimeSourceLanguage,
                targetLanguage: preferences.realtimeTargetLanguage,
                requiresTranslation: preferences.realtimeTranslationProvider.usesAppleTextTranslation,
                requiresSpeechRecognition: RealtimeIPhoneAudioPreflight.requiresSpeechRecognition(preferences: preferences)
            ) {
                logRealtime("preflightFailed error=\(Self.describe(failure))", stage: "broadcast")
                handleStartFailure(failure)
                return
            }

            resetTranscript()
            isPaused = false
            errorMessage = nil
            startFailureAlert = nil
            audioLevel = nil
            audioSampleCount = 0
            isIPhoneAudioCaptureReady = false

            let sessionID = UUID().uuidString
            broadcastStateStore?.reset(sessionID: sessionID, phase: .waiting)
            RealtimeAudioRelay.removeStaleSessions(keeping: nil)
            usesHostRecognitionRelay = false
            if let relayModel = await hostRelayRecognitionModel() {
                let recognitionSessionID = activeSessionID
                logRealtime("host recognition loading model=\(relayModel.id) session=\(sessionID)", stage: "relay")
                do {
                    _ = try await startRecognition(sessionID: recognitionSessionID)
                } catch {
                    logRealtime("host recognition load failed error=\(Self.describe(error))", stage: "relay")
                    handleStartFailure(error)
                    return
                }
                guard shouldAcceptRealtimeCallback(sessionID: recognitionSessionID) else {
                    logRealtime("host recognition abandoned reason=sessionChanged", stage: "relay")
                    await activeRecognizer.stop()
                    return
                }
                if let reader = RealtimeAudioRelayReader(sessionID: sessionID) {
                    usesHostRecognitionRelay = true
                    broadcastStateStore?.update(sessionID: sessionID, synchronize: true) { state in
                        state.usesHostRecognition = true
                    }
                    broadcastStateStore?.markHostAlive(sessionID: sessionID)
                    startRealtimeHistorySessionIfNeeded()
                    startHostRecognitionRelay(reader: reader)
                    logRealtime("host recognition ready model=\(relayModel.id) session=\(sessionID)", stage: "relay")
                } else {
                    logRealtime("host recognition unavailable reason=noRelayReader; extension recognizes", stage: "relay")
                    await activeRecognizer.stop()
                }
            } else {
                logRealtime("host recognition off model=\(preferences.realtimeRecognitionModelID)", stage: "relay")
            }
            isRunning = true
            statusText = String(localized: "Waiting for iPhone Audio broadcast")
            lastBroadcastStateLogSignature = nil
            lastAppliedBroadcastSourceSegments = []
            logRealtime("waiting session=\(sessionID)", stage: "broadcast")
            startBroadcastStatePolling(sessionID: sessionID)
        }

        func startBroadcastStatePolling(sessionID: String) {
            stopBroadcastStatePolling()
            broadcastStatePollingTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.pollBroadcastState(sessionID: sessionID)
                    do {
                        try await Task.sleep(for: .milliseconds(500))
                    } catch {
                        return
                    }
                }
            }
        }

        func stopBroadcastStatePolling() {
            broadcastStatePollingTask?.cancel()
            broadcastStatePollingTask = nil
        }

        func waitForIPhoneAudioBroadcastStop(sessionID: String?) async {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while isRunning, inputSource == .iphoneAudio, ContinuousClock.now < deadline {
                if let state = broadcastStateStore?.load(), state.sessionID == sessionID {
                    switch state.phase {
                    case .stopped, .failed:
                        applyBroadcastState(state)
                        return
                    default:
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        func pollBroadcastState(sessionID: String) {
            guard isRunning, inputSource == .iphoneAudio else {
                stopBroadcastStatePolling()
                return
            }
            guard !isDrainingHostRecognitionRelay else { return }
            if usesHostRecognitionRelay {
                broadcastStateStore?.markHostAlive(sessionID: sessionID)
            }

            guard let state = broadcastStateStore?.load(),
                  state.sessionID == sessionID
            else {
                statusText = String(localized: "Waiting for iPhone Audio broadcast")
                return
            }
            if Self.isIPhoneAudioBroadcastWaitTimedOut(state) {
                broadcastStateStore?.update(synchronize: true) { state in
                    guard state.sessionID == sessionID,
                          Self.isIPhoneAudioBroadcastWaitTimedOut(state)
                    else {
                        return
                    }
                    state.phase = .stopped
                    state.stopRequested = false
                }
                if let state = broadcastStateStore?.load(),
                   state.sessionID == sessionID,
                   state.phase == .stopped
                {
                    endIPhoneAudioBroadcastSession(status: String(localized: "Stopped"))
                }
                return
            }

            applyBroadcastState(state)
        }

        func applyBroadcastState(_ state: RealtimeBroadcastState) {
            if usesHostRecognitionRelay, !state.usesHostRecognition, hostRecognitionRelayTask != nil {
                handOffHostRecognitionToExtension(state: state)
                return
            }
            // Polling mostly delivers heartbeats; skip transcript work and
            // `@Published` writes when the text did not move. Relayed sessions keep the host transcript.
            let transcriptChanged = !usesHostRecognitionRelay && (
                sourceText != state.sourceText
                    || translationSourceText != state.translationSourceText
                    || pendingSourceText != state.pendingSourceText
                    || translatedText != state.translatedText
                    || pendingTranslatedText != state.pendingTranslatedText
                    || sentencePairs != state.sentencePairs
                    || lastAppliedBroadcastSourceSegments != state.sourceSegments
            )
            if !usesHostRecognitionRelay {
                assignIfChanged(&sourceText, state.sourceText)
                assignIfChanged(&latency, state.latency)
            }
            if transcriptChanged {
                lastAppliedBroadcastSourceSegments = state.sourceSegments
                assignIfChanged(&translationSourceText, state.translationSourceText)
                assignIfChanged(
                    &presentationSourceSegments,
                    state.sourceSegments.isEmpty
                        ? RealtimeTranscriptSegmenter.segments(from: state.translationSourceText)
                        : state.sourceSegments
                )
                assignIfChanged(&pendingSourceText, state.pendingSourceText)
                assignIfChanged(&translatedText, state.translatedText)
                assignIfChanged(&pendingTranslatedText, state.pendingTranslatedText)
                assignIfChanged(&sentencePairs, state.sentencePairs)
            }
            assignIfChanged(&audioSampleCount, state.audioSampleCount)
            // The relay reports levels from the audio itself, far more often than this poll.
            if !usesHostRecognitionRelay {
                audioLevel = state.audioLevel
            }
            assignIfChanged(&errorMessage, state.errorMessage)
            assignIfChanged(&isIPhoneAudioCaptureReady, state.isRecognitionReady)
            if !usesHostRecognitionRelay {
                latestBroadcastRealtimeHistorySession = state.realtimeHistorySession
            }
            autosaveRealtimeHistoryIfNeeded()
            if transcriptChanged {
                refreshCaptionLines(event: "broadcastState")
            }
            logBroadcastStateIfNeeded(state)

            if state.isStale(), state.phase != .stopped, state.phase != .failed {
                if Self.isStaleActiveIPhoneAudioBroadcast(state) {
                    let alert = Self.iPhoneAudioBroadcastFailureAlert(for: state)
                    endIPhoneAudioBroadcastSession(status: String(localized: "Error"), alert: alert)
                } else {
                    statusText = String(localized: "Waiting for iPhone Audio broadcast")
                }
                return
            }

            switch state.phase {
            case .idle, .waiting:
                statusText = String(localized: "Waiting for iPhone Audio broadcast")
            case .broadcasting:
                statusText = state.audioSampleCount == 0
                    ? String(localized: "Broadcasting, no app audio detected")
                    : String(localized: "Broadcasting iPhone Audio")
            case .recognizing:
                statusText = String(localized: "Recognizing iPhone Audio")
            case .translating:
                statusText = String(localized: "Translating")
            case .paused:
                statusText = String(localized: "iPhone Audio broadcast paused")
            case .stopping:
                statusText = String(localized: "Stopping iPhone Audio")
            case .stopped:
                endIPhoneAudioBroadcastSession(status: String(localized: "Stopped"))
            case .failed:
                let alert = Self.iPhoneAudioBroadcastFailureAlert(for: state)
                endIPhoneAudioBroadcastSession(status: String(localized: "Error"), alert: alert)
            }
        }

        func hostRelayRecognitionModel() async -> RecognitionModelDescriptor? {
            // Gemini Live runs in the extension, which relays nothing.
            guard !preferences.realtimeTranslationProvider.streamsSpeechTranslation else { return nil }
            let model = RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
            guard model.runtime == .fluidAudio else { return nil }
            guard await RecognitionModelStore.shared.isModelCached(model) else {
                logRealtime("host recognition off reason=modelNotCached model=\(model.id)", stage: "relay")
                return nil
            }
            return model
        }

        /// Feeds relayed extension audio to the local recognizer off the main actor.
        func startHostRecognitionRelay(reader: RealtimeAudioRelayReader) {
            hostRecognitionRelayReader = reader
            let recognizer = activeRecognizer
            let recorder = audioHistoryRecorder
            hostRecognitionRelayTask = Task.detached(priority: .userInitiated) { [weak self] in
                var bufferCount = 0
                func deliver(_ buffer: AVAudioPCMBuffer) {
                    let duration = Double(buffer.frameLength) / RealtimeAudioRelay.sampleRate
                    guard duration <= RealtimeSessionStore.hostRecognitionRelayMaximumChunkDuration else {
                        RealtimeLog.warn("relay", "host dropped stalled chunk seconds=\(String(format: "%.1f", duration))")
                        return
                    }
                    bufferCount += 1
                    if bufferCount == 1 {
                        RealtimeLog.log("relay", "host first audio chunk seconds=\(String(format: "%.2f", duration))")
                    }
                    recognizer.append(buffer)
                    recorder.append(buffer)
                    let level = realtimeAudioLevel(from: buffer)
                    Task { @MainActor [weak self] in
                        guard let self, isRunning, usesHostRecognitionRelay else { return }
                        audioLevel = level
                    }
                }
                RealtimeLog.log("relay", "host reader started")
                while !Task.isCancelled {
                    if let buffer = reader.readAvailable() {
                        deliver(buffer)
                    }
                    try? await Task.sleep(for: RealtimeSessionStore.hostRecognitionRelayPollInterval)
                }
                // Audio written before the stop still reaches the recognizer.
                if let buffer = reader.readAvailable() {
                    deliver(buffer)
                }
                let totalSeconds = Double(reader.totalSampleCount) / RealtimeAudioRelay.sampleRate
                RealtimeLog.log(
                    "relay",
                    "host reader stopped chunks=\(bufferCount) totalSeconds=\(String(format: "%.1f", totalSeconds))"
                )
            }
        }

        /// Stops reading relayed audio, then finishes recognition and translation like a microphone stop.
        func drainHostRecognitionRelay() async {
            if let existingDrainTask = hostRecognitionRelayDrainTask {
                await existingDrainTask.value
                return
            }
            guard let task = hostRecognitionRelayTask else { return }
            hostRecognitionRelayTask = nil
            isDrainingHostRecognitionRelay = true
            let drainTask = Task { @MainActor [self] in
                defer {
                    hostRecognitionRelayDrainTask = nil
                    isDrainingHostRecognitionRelay = false
                }
                logRealtime("host drain begin sourceLen=\(sourceText.count) pairs=\(sentencePairs.count)", stage: "relay")
                task.cancel()
                await task.value
                await activeRecognizer.stop()
                await callbackDrain.wait()
                finalizePendingRecognition()
                await translationScheduler.settle()
                audioHistoryRecorder.finish()
                hostRecognitionRelayReader?.removeAll()
                hostRecognitionRelayReader = nil
                logRealtime("host drain end sourceLen=\(sourceText.count) pairs=\(sentencePairs.count)", stage: "relay")
            }
            hostRecognitionRelayDrainTask = drainTask
            await drainTask.value
        }

        /// The extension stopped seeing host heartbeats and recognizes locally now. Save what the host
        /// recognized as its own history entry, then show the extension's transcript.
        func handOffHostRecognitionToExtension(state: RealtimeBroadcastState) {
            guard !isDrainingHostRecognitionRelay else { return }
            logRealtime(
                "host lost ownership phase=\(state.phase.rawValue) extensionSourceLen=\(state.sourceText.count); draining",
                stage: "relay"
            )
            isDrainingHostRecognitionRelay = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await drainHostRecognitionRelay()
                saveRealtimeHistoryIfPossible(generateTitle: true)
                usesHostRecognitionRelay = false
                logRealtime("host handed off to extension", stage: "relay")
            }
        }

        /// Ends the session, first draining host recognition when relayed audio was in use.
        func endIPhoneAudioBroadcastSession(status: String, alert: RealtimeStartFailureAlert? = nil) {
            let finish = { [self] in
                finishIPhoneAudioBroadcastSession(status: status)
                if let alert {
                    handleErrorMessage(alert.message)
                    startFailureAlert = alert
                }
            }
            guard hostRecognitionRelayTask != nil || hostRecognitionRelayDrainTask != nil else {
                finish()
                return
            }
            guard !isDrainingHostRecognitionRelay else { return }
            isDrainingHostRecognitionRelay = true
            stopBroadcastStatePolling()
            logRealtime("session ending status=\(status); draining host recognition", stage: "relay")
            Task { @MainActor [weak self] in
                await self?.drainHostRecognitionRelay()
                finish()
            }
        }

        func finishIPhoneAudioBroadcastSession(status: String) {
            hostRecognitionRelayDrainTask?.cancel()
            hostRecognitionRelayDrainTask = nil
            isDrainingHostRecognitionRelay = false
            if let task = hostRecognitionRelayTask {
                logRealtime("finish without drain; stopping host recognition", stage: "relay")
                task.cancel()
                hostRecognitionRelayTask = nil
                hostRecognitionRelayReader?.removeAll()
                hostRecognitionRelayReader = nil
                let recognizer = activeRecognizer
                Task { await recognizer.stop() }
            }
            saveRealtimeHistoryIfPossible(generateTitle: true)
            TranslationHistoryService.shared.activeRealtimeRequestID = nil
            usesHostRecognitionRelay = false
            stopBroadcastStatePolling()
            isRunning = false
            isStopping = false
            activeSessionID = UUID()
            drainingSessionID = nil
            isPaused = false
            audioLevel = nil
            audioSampleCount = 0
            isIPhoneAudioCaptureReady = false
            statusText = status
            logRealtime("finished status=\(status)", stage: "broadcast")
        }

        func logBroadcastStateIfNeeded(_ state: RealtimeBroadcastState) {
            let signature = [
                state.sessionID,
                state.phase.rawValue,
                "\(state.sourceText.count)",
                "\(state.translationSourceText.count)",
                "\(state.pendingSourceText.count)",
                "\(state.translatedText.count)",
                "\(state.pendingTranslatedText.count)",
                "\(state.sentencePairs.count)",
                state.errorMessage ?? "",
            ].joined(separator: "|")
            guard signature != lastBroadcastStateLogSignature else { return }
            lastBroadcastStateLogSignature = signature
            logRealtime(
                """
                state session=\(state.sessionID) phase=\(state.phase.rawValue) \
                sourceLen=\(state.sourceText.count) stableLen=\(state.translationSourceText.count) \
                pendingLen=\(state.pendingSourceText.count) translatedLen=\(state.translatedText.count) \
                pendingTranslationLen=\(state.pendingTranslatedText.count) pairs=\(state.sentencePairs.count) \
                audioSamples=\(state.audioSampleCount) error=\(state.errorMessage ?? "")
                """,
                stage: "broadcast"
            )
        }

        nonisolated static func iPhoneAudioBroadcastFailureAlert(
            for state: RealtimeBroadcastState,
            referenceDate: Date = Date()
        ) -> RealtimeStartFailureAlert {
            RealtimeStartFailureAlert(
                title: "iPhone Audio Failed",
                message: iPhoneAudioBroadcastFailureMessage(for: state, referenceDate: referenceDate)
            )
        }

        nonisolated static func isStaleActiveIPhoneAudioBroadcast(_ state: RealtimeBroadcastState) -> Bool {
            if state.audioSampleCount > 0 {
                return true
            }

            switch state.phase {
            case .broadcasting, .recognizing, .translating, .paused, .stopping, .failed:
                return true
            case .idle, .waiting, .stopped:
                return false
            }
        }

        nonisolated static func isIPhoneAudioBroadcastWaitTimedOut(
            _ state: RealtimeBroadcastState,
            referenceDate: Date = Date(),
            timeout: TimeInterval = broadcastPickerWaitTimeout
        ) -> Bool {
            state.phase == .waiting &&
                state.audioSampleCount == 0 &&
                referenceDate.timeIntervalSince(state.lastUpdatedAt) >= timeout
        }

        nonisolated static func iPhoneAudioBroadcastFailureMessage(
            for state: RealtimeBroadcastState,
            referenceDate: Date
        ) -> String {
            if let errorMessage = state.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !errorMessage.isEmpty
            {
                return errorMessage
            }

            if state.isStale(referenceDate: referenceDate) {
                let elapsed = max(0, Int(referenceDate.timeIntervalSince(state.lastUpdatedAt).rounded()))
                return """
                The iPhone Audio broadcast stopped reporting status after \(elapsed) seconds. \
                Last phase: \(state.phase.rawValue). Audio samples received: \(state.audioSampleCount). \
                iOS may have terminated the broadcast upload extension before it could return an error.
                """
            }

            return """
            The iPhone Audio broadcast stopped without reporting a detailed error. \
            Last phase: \(state.phase.rawValue). Audio samples received: \(state.audioSampleCount).
            """
        }
    }
#endif
