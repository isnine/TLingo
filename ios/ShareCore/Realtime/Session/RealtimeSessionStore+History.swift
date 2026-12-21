import Foundation

/// Saves the running session to history.
extension RealtimeSessionStore {
    /// Returns why saving failed; nil when the session was saved or there was nothing to save.
    @discardableResult
    func saveRealtimeHistoryIfPossible(generateTitle: Bool = false) -> (any Error)? {
        if let session = currentRealtimeHistorySession() {
            do {
                try saveRealtimeHistorySession(session, event: "saved")
            } catch {
                return error
            }
            if generateTitle {
                generateRealtimeHistoryTitleIfNeeded(for: session)
            }
            return nil
        }
        #if os(iOS)
            if inputSource == .iphoneAudio {
                logRealtime("history skipped reason=missingBroadcastRealtimeSession")
                return nil
            }
        #endif

        guard let snapshot = Self.historySnapshot(
            sourceText: sourceText,
            translatedText: translatedText,
            pendingTranslatedText: pendingTranslatedText,
            checkpoint: &historyCheckpoint
        ) else {
            logRealtime(
                """
                history skipped sourceLen=\(sourceText.count) translatedLen=\(translatedText.count) \
                pendingTranslationLen=\(pendingTranslatedText.count)
                """
            )
            return nil
        }

        do {
            try TranslationHistoryService.shared.saveThrowing(
                requestID: UUID(),
                sourceText: snapshot.sourceText,
                resultText: snapshot.translatedText,
                actionName: TranslationRecord.realtimeActionName,
                targetLanguage: preferences.realtimeTargetLanguage.englishName,
                modelID: preferences.realtimeTranslationProvider.modelID,
                modelDisplayName: preferences.realtimeTranslationProvider.model.displayName,
                duration: 0
            )
            historyCheckpoint.acknowledge(snapshot)
            logRealtime(
                """
                history saved sourceLen=\(snapshot.sourceText.count) translatedLen=\(snapshot.translatedText.count)
                """
            )
            return nil
        } catch {
            logRealtime("history save failed error=\(Self.describe(error))")
            return error
        }
    }

    func autosaveRealtimeHistoryIfNeeded(now: Date = Date()) {
        guard isRunning else { return }
        // Throttle before building the session: this runs on every recognition update.
        if let lastRealtimeHistoryAutosaveAt {
            let delay = Self.realtimeHistoryAutosaveInterval - now.timeIntervalSince(lastRealtimeHistoryAutosaveAt)
            if delay > 0 {
                if realtimeHistoryAutosaveTask == nil {
                    scheduleRealtimeHistoryAutosave(after: delay)
                }
                return
            }
        }

        guard let session = currentRealtimeHistorySession(),
              session.segments != lastRealtimeHistoryAutosaveSegments ||
              session.audioRecordings != lastRealtimeHistoryAutosaveRecordings ||
              session.tracks != lastRealtimeHistoryAutosaveTracks
        else {
            return
        }

        // The next update retries, and stopping reports a failure that lasts.
        try? saveRealtimeHistorySession(session, at: now, event: "autosaved")
    }

    func scheduleRealtimeHistoryAutosave(after delay: TimeInterval) {
        realtimeHistoryAutosaveTask?.cancel()
        realtimeHistoryAutosaveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded(.up))))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.realtimeHistoryAutosaveTask = nil
            self?.autosaveRealtimeHistoryIfNeeded()
        }
    }

    func saveRealtimeHistorySession(
        _ session: RealtimeHistorySession,
        at date: Date = Date(),
        event: String
    ) throws {
        realtimeHistoryAutosaveTask?.cancel()
        realtimeHistoryAutosaveTask = nil
        do {
            try TranslationHistoryService.shared.saveRealtimeSession(session)
            lastRealtimeHistoryAutosaveAt = date
            lastRealtimeHistoryAutosaveSegments = session.segments
            lastRealtimeHistoryAutosaveRecordings = session.audioRecordings
            lastRealtimeHistoryAutosaveTracks = session.tracks
        } catch {
            logRealtime("history session save failed event=\(event) error=\(Self.describe(error))")
            throw error
        }
    }

    func generateRealtimeHistoryTitleIfNeeded(for session: RealtimeHistorySession) {
        #if os(macOS)
            guard preferences.hasAcceptedDataSharing else { return }
        #endif
        let requestID = session.requestID
        guard session.generatedTitle == nil,
              !realtimeHistoryTitleRequestIDs.contains(requestID),
              !session.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return
        }

        realtimeHistoryTitleRequestIDs.insert(requestID)
        realtimeHistoryTitleTasks[requestID] = Task { @MainActor [weak self] in
            defer {
                self?.realtimeHistoryTitleTasks[requestID] = nil
            }
            do {
                guard let title = try await RealtimeHistoryTitleGenerator.generateTitle(for: session.sourceText) else {
                    return
                }
                try TranslationHistoryService.shared.updateRealtimeGeneratedTitle(
                    requestID: requestID,
                    title: title
                )
                self?.logRealtime("history title generated request=\(requestID.uuidString.prefix(8))")
            } catch {
                self?.logRealtime("history title generation failed error=\(Self.describe(error))")
            }
        }
    }

    func currentRealtimeHistorySession() -> RealtimeHistorySession? {
        #if os(iOS)
            if inputSource == .iphoneAudio, !usesHostRecognitionRelay {
                guard [.appleTranslator, .transcriptionOnly, .geminiLiveTranslate]
                    .contains(preferences.realtimeTranslationProvider)
                else {
                    return nil
                }
                var session = latestBroadcastRealtimeHistorySession
                session?.inputSourceID = historyInputSourceID(for: inputSource)
                return session
            }
        #endif

        guard usesRealtimeSessionHistory else { return nil }
        syncRealtimeHistorySession()
        #if os(macOS)
            let primaryConfiguration = primaryLaneConfiguration
            let modelID = primaryConfiguration?.translationProvider.modelID ??
                preferences.realtimeTranslationProvider.modelID
            let modelDisplayName = primaryConfiguration?.translationProvider.model.displayName ??
                preferences.realtimeTranslationProvider.model.displayName
        #else
            let modelID = preferences.realtimeTranslationProvider.modelID
            let modelDisplayName = preferences.realtimeTranslationProvider.model.displayName
        #endif
        #if os(macOS)
            let tracks = realtimePipelineCoordinator.tracks
            let transcriptionModels = tracks.map {
                RealtimeHistoryTranscriptionModel(
                    source: activeHistoryAudioSource,
                    modelID: $0.recognitionModelID,
                    modelDisplayName: $0.recognitionModelDisplayName
                )
            }
            let historyPrimaryTrackID: UUID? = primaryLaneID
        #else
            let tracks: [RealtimeHistoryTrack] = []
            let transcriptionModels: [RealtimeHistoryTranscriptionModel] = []
            let historyPrimaryTrackID: UUID? = nil
        #endif
        var session = historySessionBuilder.makeSession(
            inputSource: activeHistoryAudioSource.title,
            sourceLanguage: preferences.realtimeSourceLanguage.englishName,
            targetLanguage: preferences.realtimeTargetLanguage.englishName,
            modelID: modelID,
            modelDisplayName: modelDisplayName,
            transcriptionModels: transcriptionModels,
            tracks: tracks,
            primaryTrackID: historyPrimaryTrackID
        )
        session?.audioRecordings = audioHistoryRecordingsSnapshot()
        session?.inputSourceID = activeHistoryInputSourceID
        return session
    }

    func historyInputSourceID(for inputSource: RealtimeAudioInputSource) -> RealtimeHistoryInputSource {
        switch inputSource {
        #if os(macOS)
            case .macAudio:
                return .macAudio
        #endif
        case .microphone:
            return .microphone
        #if os(iOS)
            case .iphoneAudio:
                return .iphoneAudio
            case .appleWatch:
                return .microphone
        #endif
        }
    }

    func resetRealtimeHistoryAutosave() {
        realtimeHistoryAutosaveTask?.cancel()
        realtimeHistoryAutosaveTask = nil
        lastRealtimeHistoryAutosaveAt = nil
        lastRealtimeHistoryAutosaveSegments = nil
        lastRealtimeHistoryAutosaveRecordings = nil
        lastRealtimeHistoryAutosaveTracks = nil
    }

    var usesRealtimeSessionHistory: Bool {
        #if os(macOS)
            return !laneConfigurations.isEmpty
        #else
            return true
        #endif
    }

    func startRealtimeHistorySessionIfNeeded() {
        resetRealtimeHistoryAutosave()
        if usesRealtimeSessionHistory {
            historySessionBuilder.start(recognitionTimelineBase: recognitionAudioPosition)
            TranslationHistoryService.shared.activeRealtimeRequestID = historySessionBuilder.requestID
            audioHistoryRecorder.start(
                requestID: historySessionBuilder.requestID,
                source: activeHistoryAudioSource
            )
            #if os(macOS)
                if let secondarySource = secondaryHistoryInputSource {
                    secondaryAudioSource = secondarySource
                    secondaryAudioHistoryRecorder.start(
                        requestID: historySessionBuilder.requestID,
                        source: historyAudioSource(for: secondarySource)
                    )
                } else {
                    secondaryAudioSource = nil
                    secondaryAudioHistoryRecorder.reset()
                }
            #else
                secondaryAudioHistoryRecorder.reset()
            #endif
        } else {
            TranslationHistoryService.shared.activeRealtimeRequestID = nil
            historySessionBuilder.reset()
            audioHistoryRecorder.reset()
            secondaryAudioHistoryRecorder.reset()
            #if os(macOS)
                secondaryAudioSource = nil
            #endif
        }
    }

    func audioHistoryRecordingsSnapshot() -> [RealtimeHistoryAudioRecording] {
        [
            audioHistoryRecorder.snapshot(),
            secondaryAudioHistoryRecorder.snapshot(),
        ]
        .compactMap { $0 }
        .sorted { $0.source.rawValue < $1.source.rawValue }
    }

    func historyAudioSource(for inputSource: RealtimeAudioInputSource) -> RealtimeHistoryAudioSource {
        switch inputSource {
        #if os(macOS)
            case .macAudio:
                return .macAudio
        #endif
        case .microphone:
            return .microphone
        #if os(iOS)
            case .iphoneAudio, .appleWatch:
                return .microphone
        #endif
        }
    }

    var activeHistoryAudioSource: RealtimeHistoryAudioSource {
        #if os(macOS)
            isImportedAudioSession ? .importedAudio : historyAudioSource(for: inputSource)
        #else
            historyAudioSource(for: inputSource)
        #endif
    }

    var activeHistoryInputSourceID: RealtimeHistoryInputSource {
        #if os(macOS)
            isImportedAudioSession ? .importedAudio : historyInputSourceID(for: inputSource)
        #else
            historyInputSourceID(for: inputSource)
        #endif
    }

    #if os(macOS)
        var secondaryHistoryInputSource: RealtimeAudioInputSource? {
            guard !isImportedAudioSession, preferences.realtimeDualInputHistoryRecordingEnabled else { return nil }
            switch inputSource {
            case .macAudio:
                return .microphone
            case .microphone:
                return .macAudio
            }
        }
    #endif

    func syncRealtimeHistorySession() {
        guard usesRealtimeSessionHistory else { return }
        #if os(iOS)
            if !preferences.realtimeTranslationProvider.performsTranslation {
                historySessionBuilder.sync(pairs: translationState.sourceOnlyPairs, allowsUntranslated: true)
                return
            }
        #endif
        historySessionBuilder.sync(pairs: realtimeHistoryPairs())
    }

    func realtimeHistoryPairs() -> [SentencePair] {
        return Self.historyPairs(
            sentencePairs: sentencePairs,
            pendingSourceText: pendingSourceText,
            pendingTranslatedText: pendingTranslatedText,
            sourceText: sourceText,
            translatedText: translatedText
        )
    }

    nonisolated static func transcriptSegments(from text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    nonisolated static func historySnapshot(
        sourceText: String,
        translatedText: String,
        pendingTranslatedText: String,
        checkpoint: inout RealtimeHistoryCheckpoint
    ) -> RealtimeHistorySnapshot? {
        let historyTranslatedText = joinedHistoryText(translatedText, pendingTranslatedText)
        return checkpoint.snapshot(sourceText: sourceText, translatedText: historyTranslatedText)
    }

    nonisolated static func historyPairs(
        sentencePairs: [SentencePair],
        pendingSourceText: String,
        pendingTranslatedText: String,
        sourceText: String,
        translatedText: String
    ) -> [SentencePair] {
        var pairs = sentencePairs
        let pendingSource = pendingSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingTranslation = pendingTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingSource.isEmpty, !pendingTranslation.isEmpty {
            pairs.append(SentencePair(original: pendingSource, translation: pendingTranslation))
        }

        if !pairs.isEmpty {
            return pairs
        }

        let source = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translation.isEmpty, !source.isEmpty else { return [] }
        return [SentencePair(original: source, translation: translation)]
    }

    nonisolated static func joinedHistoryText(_ translatedText: String, _ pendingTranslatedText: String) -> String {
        let translated = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = pendingTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (translated.isEmpty, pending.isEmpty) {
        case (true, true):
            return ""
        case (true, false):
            return pending
        case (false, true):
            return translated
        case (false, false):
            if translated == pending || translated.hasSuffix("\n\n\(pending)") {
                return translated
            }
            return "\(translated)\n\n\(pending)"
        }
    }
}
