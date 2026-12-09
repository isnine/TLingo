#if os(macOS)
    import Foundation

    @MainActor
    final class RealtimeLaneRuntime {
        private struct RecognitionMetadata {
            let id: UUID
            let text: String
            let offset: TimeInterval
            let duration: TimeInterval
            let speakerID: String?
        }

        let configuration: RealtimeLaneConfiguration
        private(set) var snapshot: RealtimeLaneSnapshot
        var onChange: (() -> Void)?

        private let sourceLanguage: SourceLanguageOption
        private let targetLanguage: TargetLanguageOption
        private let audioSource: RealtimeHistoryAudioSource?
        private let displayMode: () -> RealtimeCaptionDisplayMode
        private let elapsed: () -> TimeInterval
        private let now: () -> Date
        private let translationExecutor: (RealtimeTextTranslationRequest) async throws -> ModelExecutionResult
        private let recognitionBaseline: RealtimeRecognitionSnapshot?
        private var transcriptAccumulator = RealtimeTranscriptAccumulator()
        private var translationState = RealtimeIncrementalTranslationState()
        private var historyBuilder = RealtimeHistorySessionBuilder()
        private var sourceOnlyHistory: [RealtimeHistoryTrackSegment] = []
        private var recognitionSegments: [RealtimeRecognitionSegment] = []
        private var recognitionTimings: [RealtimeRecognitionTokenTiming] = []
        private var pendingRecognitionSegment: RealtimeRecognitionSegment?
        private var pairedHistoryIDsByRecognitionPart: [String: UUID] = [:]
        private let translationScheduler = RealtimeTranslationScheduler()
        private var currentEventOffset: TimeInterval
        private var trackUpdatedAt: Date?
        private var latencyContextsByTranslationKey: [String: (
            recognitionLatency: TimeInterval,
            recognizedAt: Date
        )] = [:]
        private var isTranslationDisabled = false
        private var hasSuccessfulTranslation = false
        private var captionClearAnchor: RealtimeCaptionDisplayClearAnchor = .empty
        private var speechTranscript = RealtimeGeminiLiveTranscript()
        private var speechSettleTask: Task<Void, Never>?

        private var streamsSpeechTranslation: Bool {
            configuration.translationProvider.streamsSpeechTranslation
        }

        init(
            configuration: RealtimeLaneConfiguration,
            sourceLanguage: SourceLanguageOption,
            targetLanguage: TargetLanguageOption,
            audioSource: RealtimeHistoryAudioSource? = nil,
            startedOffset: TimeInterval,
            recognitionBaseline: RealtimeRecognitionSnapshot? = nil,
            displayMode: @escaping () -> RealtimeCaptionDisplayMode,
            elapsed: @escaping () -> TimeInterval,
            now: @escaping () -> Date = Date.init,
            translationExecutor: ((RealtimeTextTranslationRequest) async throws -> ModelExecutionResult)? = nil
        ) {
            self.configuration = configuration
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.audioSource = audioSource
            self.displayMode = displayMode
            self.elapsed = elapsed
            self.now = now
            self.recognitionBaseline = recognitionBaseline
            self.translationExecutor = translationExecutor ?? RealtimeTranslationService.translate
            currentEventOffset = startedOffset
            snapshot = RealtimeLaneSnapshot(
                configuration: configuration,
                phase: .loading,
                startedOffset: startedOffset
            )
            historyBuilder.start(
                at: Date(timeIntervalSinceReferenceDate: 0),
                requestID: configuration.id,
                recognitionTimelineBase: startedOffset
            )
            configureTranslationScheduler()
        }

        func markListening() {
            snapshot.phase = .listening
            publish()
        }

        func markRecognizing() {
            snapshot.phase = .recognizing
            publish()
        }

        func receiveRecognition(_ result: RealtimeRecognitionResult) {
            guard let result = resultAfterActivation(result) else { return }
            let recognizedAt = now()
            let capturedAudioOffset = elapsed()
            trackUpdatedAt = recognizedAt
            currentEventOffset = max(snapshot.startedOffset, result.audioOffset ?? elapsed())
            if let recognitionSnapshot = result.snapshot {
                recognitionSegments = recognitionSnapshot.stableSegments
                pendingRecognitionSegment = recognitionSnapshot.pendingSegment
                recognitionTimings = recognitionSnapshot.tokenTimings.filter {
                    $0.startTime >= snapshot.startedOffset
                }
                historyBuilder.noteRecognition(timings: recognitionTimings)
            }
            let snapshotSourceText = transcriptAccumulator.append(result, afterLongSilence: false)
            snapshot.sourceText = snapshotSourceText
            let committedCount: Int
            if !configuration.translationProvider.performsTranslation {
                committedCount = result.snapshot?.stableSegments.count
                    ?? RealtimeTranscriptSegmenter.segments(from: transcriptAccumulator.committedText).count
            } else {
                translationState.updateSources(from: transcriptAccumulator)
                committedCount = translationState.sourceSegments.count
            }
            historyBuilder.noteSource(
                committedCount: committedCount,
                hasText: !snapshotSourceText.isEmpty,
                at: Date(timeIntervalSinceReferenceDate: currentEventOffset - snapshot.startedOffset)
            )
            snapshot.phase = .recognizing
            updateRecognitionLatency(capturedAudioOffset: capturedAudioOffset)

            if !configuration.translationProvider.performsTranslation {
                syncIndependentSourceHistory()
                refreshSourceOnlyPresentation()
                return
            }

            scheduleTranslation(latencyContext: latestTranslationLatencyContext(
                recognizedAt: recognizedAt,
                capturedAudioOffset: capturedAudioOffset,
                fallbackEndOffset: result.audioOffset
            ))
            syncApplePresentation()
        }

        func receiveSpeechTranslation(_ update: RealtimeSpeechTranslationUpdate) {
            trackUpdatedAt = now()
            currentEventOffset = max(snapshot.startedOffset, elapsed())
            switch update {
            case let .source(text):
                let converter = RealtimeGeminiLiveTranscript.sourceScriptConverter(for: sourceLanguage)
                speechTranscript.appendSource(converter.flatMap { try? $0.convert(text) } ?? text)
                snapshot.phase = .recognizing
            case let .translation(text):
                speechTranscript.appendTranslation(text)
                snapshot.phase = .translating
            }
            scheduleSpeechSettle()
            syncSpeechTranslationPresentation()
        }

        /// Live recognition latency: how far the captured audio clock is ahead of the newest recognized text.
        private func updateRecognitionLatency(capturedAudioOffset: TimeInterval) {
            guard audioSource != .importedAudio,
                  let end = (pendingRecognitionSegment ?? recognitionSegments.last)?.endOffset
            else { return }
            let latency = RealtimeLaneLatency(
                recognitionLatency: capturedAudioOffset - end,
                translationLatency: snapshot.latency?.translationMilliseconds.map { TimeInterval($0) / 1000 }
            )
            snapshot.latency = latency
        }

        func setPaused(_ isPaused: Bool) {
            snapshot.phase = isPaused ? .paused : .listening
            publish()
        }

        func refreshPresentation() {
            if streamsSpeechTranslation {
                syncSpeechTranslationPresentation()
            } else if !configuration.translationProvider.performsTranslation {
                refreshSourceOnlyPresentation()
            } else {
                syncApplePresentation()
            }
        }

        func clearCaptionDisplay() {
            let allLines = if streamsSpeechTranslation {
                speechTranslationCaptionLines()
            } else if configuration.translationProvider.performsTranslation {
                appleCaptionLines()
            } else {
                sourceOnlyCaptionLines()
            }
            captionClearAnchor = RealtimeCaptionDisplayClearAnchor(lines: allLines)
            snapshot.captionLines = []
            publish()
        }

        func fail(_ error: Error) {
            snapshot.phase = .failed
            snapshot.errorMessage = (error as NSError).localizedDescription
            snapshot.endedOffset = elapsed()
            snapshot.latency = nil
            trackUpdatedAt = now()
            cancelTranslationWork()
            speechSettleTask?.cancel()
            speechSettleTask = nil
            publish()
        }

        func stop() async {
            transcriptAccumulator.commitPartial()
            if streamsSpeechTranslation {
                settleSpeechTranscript()
            } else if !configuration.translationProvider.performsTranslation {
                syncIndependentSourceHistory()
                refreshSourceOnlyPresentation()
            } else {
                translationState.updateSources(from: transcriptAccumulator)
                let requests = translationState.makeFinalTranslationRequests(
                    provider: configuration.translationProvider,
                    sourceLanguage: sourceLanguage,
                    source: sourceLanguage.localeLanguage,
                    targetLanguage: targetLanguage
                )
                translationScheduler.enqueueFinal(requests)
                await translationScheduler.settle()
                syncApplePresentation()
            }
            snapshot.phase = snapshot.errorMessage == nil ? .stopped : .failed
            snapshot.endedOffset = elapsed()
            snapshot.latency = nil
            trackUpdatedAt = now()
            publish()
        }

        func trackSnapshot() -> RealtimeHistoryTrack {
            let segments: [RealtimeHistoryTrackSegment]
            if !configuration.translationProvider.performsTranslation {
                segments = sourceOnlyHistory
            } else {
                var recognitionMetadata = Dictionary(
                    grouping: structuredRecognitionMetadata(),
                    by: { Self.normalizedSourceKey($0.text) }
                )
                let offsets = historyBuilder.segments.map { $0.offset + snapshot.startedOffset }
                let trackEnd = snapshot.endedOffset ?? currentEventOffset
                segments = historyBuilder.segments.enumerated().map { index, segment in
                    let key = Self.normalizedSourceKey(segment.sourceText)
                    let metadata = recognitionMetadata[key]?.first
                    recognitionMetadata[key] = recognitionMetadata[key].map {
                        Array($0.dropFirst())
                    }
                    let nextOffset = offsets.indices.contains(index + 1) ? offsets[index + 1] : trackEnd
                    return RealtimeHistoryTrackSegment(
                        id: metadata?.id ?? segment.id,
                        offset: metadata?.offset ?? offsets[index],
                        duration: metadata?.duration ?? max(0.5, nextOffset - offsets[index]),
                        speakerID: metadata?.speakerID,
                        sourceText: segment.sourceText,
                        translatedText: segment.translatedText,
                        relation: .paired
                    )
                }
            }
            return RealtimeHistoryTrack(
                id: configuration.id,
                audioSource: audioSource,
                startedOffset: snapshot.startedOffset,
                endedOffset: snapshot.endedOffset,
                recognitionModelID: configuration.recognitionModel.id,
                recognitionModelDisplayName: configuration.recognitionModel.title,
                translationProviderID: configuration.translationProvider.rawValue,
                translationProviderDisplayName: configuration.translationProvider.title,
                segments: segments,
                updatedAt: trackUpdatedAt
            )
        }

        static func shouldDisableTranslation(
            after error: Error,
            hasSuccessfulTranslation: Bool
        ) -> Bool {
            !hasSuccessfulTranslation && AppleTranslationErrorFormatter.isLanguagePackMissing(error)
        }
    }

    @MainActor
    private extension RealtimeLaneRuntime {
        private func scheduleTranslation(
            latencyContext: (
                source: String,
                recognitionLatency: TimeInterval,
                recognizedAt: Date
            )?
        ) {
            guard !isTranslationDisabled else { return }
            if languagesMatch {
                translationState.applySameLanguageTranslation()
                syncApplePresentation()
                return
            }

            // Re-apply cached translations to revised segments before any new request lands.
            translationState.updateCachedSentencePairs(
                provider: configuration.translationProvider,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )
            let finalRequests = translationState.makeFinalTranslationRequests(
                provider: configuration.translationProvider,
                sourceLanguage: sourceLanguage,
                source: sourceLanguage.localeLanguage,
                targetLanguage: targetLanguage
            )
            if let latencyContext,
               let request = finalRequests.last(where: { $0.translationText == latencyContext.source })
            {
                latencyContextsByTranslationKey[request.cacheKey] = (
                    recognitionLatency: latencyContext.recognitionLatency,
                    recognizedAt: latencyContext.recognizedAt
                )
            }
            translationScheduler.enqueueFinal(finalRequests)

            guard let partialRequest = translationState.makePartialTranslationRequest(
                provider: configuration.translationProvider,
                sourceLanguage: sourceLanguage,
                source: sourceLanguage.localeLanguage,
                targetLanguage: targetLanguage
            ) else {
                if translationState.pendingSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    translationScheduler.cancelPartial()
                }
                return
            }
            translationScheduler.submitPartial(partialRequest)
        }

        private var languagesMatch: Bool {
            guard let source = sourceLanguage.localeLanguage else { return false }
            return RealtimeLanguageMatcher.matches(source, targetLanguage.localeLanguage)
        }

        private func configureTranslationScheduler() {
            translationScheduler.handlers = .init(
                translate: { [weak self] request in
                    guard let self else { throw CancellationError() }
                    return try await translationExecutor(request)
                },
                finalResult: { [weak self] request, result in
                    guard let self else { return }
                    hasSuccessfulTranslation = true
                    snapshot.errorMessage = nil
                    let applied = translationState.applyFinalTranslationSuccess(result, request: request)
                    if applied, let context = latencyContextsByTranslationKey.removeValue(forKey: request.cacheKey) {
                        snapshot.latency = RealtimeLaneLatency(
                            recognitionLatency: context.recognitionLatency,
                            translationLatency: now().timeIntervalSince(context.recognizedAt)
                        )
                    } else {
                        latencyContextsByTranslationKey.removeValue(forKey: request.cacheKey)
                    }
                    syncApplePresentation()
                },
                finalFailure: { [weak self] request, error in
                    guard let self else { return }
                    latencyContextsByTranslationKey.removeValue(forKey: request.cacheKey)
                    translationState.finishFinalTranslationRequest(request)
                    handleTranslationFailure(error)
                    syncApplePresentation()
                },
                finalCancelled: { [weak self] request in
                    self?.latencyContextsByTranslationKey.removeValue(forKey: request.cacheKey)
                },
                partialResult: { [weak self] request, result in
                    guard let self else { return }
                    hasSuccessfulTranslation = true
                    snapshot.errorMessage = nil
                    _ = translationState.applyPartialTranslationSuccess(result, request: request)
                    syncApplePresentation()
                },
                partialFailure: { [weak self] _, error in
                    guard let self else { return }
                    handleTranslationFailure(error)
                    syncApplePresentation()
                },
                isDisabled: { [weak self] in self?.isTranslationDisabled ?? true },
                now: now
            )
        }

        private func handleTranslationFailure(_ error: Error) {
            snapshot.errorMessage = AppleTranslationErrorFormatter.describe(
                error,
                source: sourceLanguage.localeLanguage,
                target: targetLanguage
            )
            snapshot.latency = nil
            guard Self.shouldDisableTranslation(
                after: error,
                hasSuccessfulTranslation: hasSuccessfulTranslation
            ) else { return }
            isTranslationDisabled = true
            translationScheduler.dropPending()
            translationState.cancelQueuedFinalTranslationRequests()
        }

        private func latestTranslationLatencyContext(
            recognizedAt: Date,
            capturedAudioOffset: TimeInterval,
            fallbackEndOffset: TimeInterval?
        ) -> (
            source: String,
            recognitionLatency: TimeInterval,
            recognizedAt: Date
        )? {
            guard audioSource != .importedAudio,
                  let source = translationState.sourceSegments.last
            else {
                return nil
            }
            let metadata = structuredRecognitionMetadata()
            let key = Self.normalizedSourceKey(source)
            let endOffset = metadata.last(where: {
                Self.normalizedSourceKey($0.text) == key
            }).map { $0.offset + $0.duration } ?? fallbackEndOffset
            guard let endOffset else { return nil }
            return (
                source: source,
                recognitionLatency: max(0, capturedAudioOffset - endOffset),
                recognizedAt: recognizedAt
            )
        }

        private func appleCaptionLines() -> [RealtimeCaptionLine] {
            RealtimeCaptionDisplay.resolvedLines(
                pairs: translationState.sentencePairs,
                translatedSourceSegments: translationState.sourceSegments,
                translatedSource: translationState.translationSourceText,
                translatedText: translationState.translatedText,
                pendingSource: translationState.pendingSourceText,
                pendingTranslation: translationState.pendingTranslatedText,
                sourceText: transcriptAccumulator.visibleText,
                mode: displayMode()
            )
        }

        private func sourceOnlyCaptionLines() -> [RealtimeCaptionLine] {
            var structuredLines = recognitionSegments.map {
                RealtimeCaptionLine(
                    id: "recognition-\($0.id.uuidString)",
                    kind: .source,
                    text: $0.text
                )
            }
            if let pendingRecognitionSegment {
                structuredLines.append(RealtimeCaptionLine(
                    id: "recognition-pending-\(pendingRecognitionSegment.id.uuidString)",
                    kind: .source,
                    text: pendingRecognitionSegment.text,
                    isPending: true
                ))
            }
            return structuredLines.isEmpty
                ? RealtimeCaptionDisplay.resolvedLines(
                    pairs: [],
                    translatedSource: transcriptAccumulator.committedText,
                    translatedText: "",
                    pendingSource: transcriptAccumulator.partialText,
                    pendingTranslation: "",
                    sourceText: transcriptAccumulator.visibleText,
                    mode: .sourceOnly
                )
                : structuredLines
        }

        private func syncApplePresentation() {
            snapshot.sourceText = transcriptAccumulator.visibleText
            snapshot.translatedText = translationState.translatedText
            snapshot.pendingSourceText = translationState.pendingSourceText
            snapshot.pendingTranslatedText = translationState.pendingTranslatedText
            snapshot.sentencePairs = translationState.sentencePairs
            snapshot.captionLines = RealtimeCaptionDisplay.displayWindow(
                RealtimeCaptionDisplay.linesVisibleAfterClear(appleCaptionLines(), anchor: captionClearAnchor),
                limit: 160
            )
            historyBuilder.sync(
                pairs: translationState.sentencePairs,
                at: Date(timeIntervalSinceReferenceDate: currentEventOffset - snapshot.startedOffset)
            )
            publish()
        }

        private func speechTranslationCaptionLines() -> [RealtimeCaptionLine] {
            let pairs = speechTranscript.pairs
            return RealtimeCaptionDisplay.resolvedLines(
                pairs: pairs,
                translatedSourceSegments: pairs.map(\.original),
                translatedSource: speechTranscript.committedSource,
                translatedText: pairs.map(\.translation).joined(separator: "\n"),
                pendingSource: speechTranscript.pendingSource,
                pendingTranslation: speechTranscript.pendingTranslation,
                sourceText: speechTranscript.sourceText,
                mode: displayMode()
            )
        }

        private func syncSpeechTranslationPresentation() {
            let pairs = speechTranscript.pairs
            snapshot.sourceText = speechTranscript.sourceText
            // Captions expect one committed translation per line to match each pair.
            snapshot.translatedText = pairs.map(\.translation).joined(separator: "\n")
            snapshot.pendingSourceText = speechTranscript.pendingSource
            snapshot.pendingTranslatedText = speechTranscript.pendingTranslation
            snapshot.sentencePairs = pairs
            snapshot.captionLines = RealtimeCaptionDisplay.displayWindow(
                RealtimeCaptionDisplay.linesVisibleAfterClear(speechTranslationCaptionLines(), anchor: captionClearAnchor),
                limit: 160
            )
            let eventDate = Date(timeIntervalSinceReferenceDate: currentEventOffset - snapshot.startedOffset)
            historyBuilder.noteSource(
                committedCount: pairs.count,
                hasText: !speechTranscript.pendingSource.isEmpty,
                at: eventDate
            )
            historyBuilder.sync(pairs: pairs, at: eventDate)
            publish()
        }

        private func scheduleSpeechSettle() {
            speechSettleTask?.cancel()
            speechSettleTask = Task { [weak self] in
                try? await Task.sleep(for: RealtimeGeminiLiveTranscript.settleDelay)
                if self?.speechTranscript.pendingTranslationEndsSentence == false {
                    try? await Task.sleep(for: RealtimeGeminiLiveTranscript.unfinishedSettleDelay)
                }
                guard !Task.isCancelled else { return }
                self?.settleSpeechTranscript()
            }
        }

        private func settleSpeechTranscript() {
            speechSettleTask?.cancel()
            speechSettleTask = nil
            speechTranscript.settle()
            syncSpeechTranslationPresentation()
        }

        private func refreshSourceOnlyPresentation() {
            snapshot.translatedText = ""
            snapshot.pendingSourceText = transcriptAccumulator.partialText
            snapshot.pendingTranslatedText = ""
            snapshot.sentencePairs = []
            snapshot.captionLines = RealtimeCaptionDisplay.displayWindow(
                RealtimeCaptionDisplay.linesVisibleAfterClear(sourceOnlyCaptionLines(), anchor: captionClearAnchor),
                limit: 160
            )
            publish()
        }

        private func syncIndependentSourceHistory() {
            if !recognitionSegments.isEmpty {
                sourceOnlyHistory = recognitionSegments.map {
                    RealtimeHistoryTrackSegment(
                        id: $0.id,
                        offset: $0.startOffset,
                        duration: max(0.5, $0.endOffset - $0.startOffset),
                        speakerID: $0.speakerID,
                        sourceText: $0.text,
                        relation: .sourceOnly
                    )
                }
                return
            }
            syncIndependentHistory(
                texts: historySegments(from: transcriptAccumulator.committedText),
                relation: .sourceOnly,
                into: &sourceOnlyHistory
            )
            // Only rematch the recognizer's current timing window; older repeated phrases
            // must keep their previously recorded positions.
            guard let coveredStart = recognitionTimings.first?.startTime,
                  let firstMatchableIndex = sourceOnlyHistory.firstIndex(where: { $0.offset >= coveredStart })
            else { return }
            let offsets = RealtimeHistorySessionBuilder.spokenOffsets(
                for: sourceOnlyHistory.dropFirst(firstMatchableIndex).map(\.sourceText),
                timings: recognitionTimings,
                timelineBase: 0
            )
            for (index, offset) in offsets.enumerated() {
                if let offset {
                    sourceOnlyHistory[firstMatchableIndex + index].offset = offset
                }
            }
        }

        private func historySegments(from text: String) -> [String] {
            RealtimeTranscriptSegmenter.segments(from: text).flatMap { segment in
                let words = segment.split(whereSeparator: \.isWhitespace)
                let hasSentenceTerminator = segment.contains { ".!?。！？".contains($0) }
                guard !hasSentenceTerminator, words.count > 24 else { return [segment] }
                return stride(from: 0, to: words.count, by: 24).map { start in
                    words[start ..< min(start + 24, words.count)].joined(separator: " ")
                }
            }
        }

        private func structuredRecognitionMetadata() -> [RecognitionMetadata] {
            recognitionSegments.flatMap { segment in
                let parts = RealtimeTranscriptSegmenter.segments(from: segment.text)
                let texts = parts.isEmpty ? [segment.text] : parts
                let totalWeight = max(1, texts.reduce(0) { $0 + max(1, $1.count) })
                let totalDuration = max(0.5, segment.endOffset - segment.startOffset)
                var offset = segment.startOffset
                return texts.enumerated().map { index, text in
                    let duration = totalDuration * Double(max(1, text.count)) / Double(totalWeight)
                    defer { offset += duration }
                    let key = "\(segment.id.uuidString):\(index)"
                    let id = index == 0
                        ? segment.id
                        : pairedHistoryIDsByRecognitionPart[key, default: UUID()]
                    if index > 0 {
                        pairedHistoryIDsByRecognitionPart[key] = id
                    }
                    return RecognitionMetadata(
                        id: id,
                        text: text,
                        offset: offset,
                        duration: duration,
                        speakerID: segment.speakerID
                    )
                }
            }
        }

        private func resultAfterActivation(_ result: RealtimeRecognitionResult) -> RealtimeRecognitionResult? {
            guard let recognitionSnapshot = result.snapshot else { return result }
            if !recognitionSnapshot.stableSegments.isEmpty || recognitionSnapshot.pendingSegment != nil {
                if snapshot.startedOffset <= 0 {
                    return result
                }
                let stableSegments = recognitionSnapshot.stableSegments.filter {
                    $0.startOffset >= snapshot.startedOffset
                }
                let pendingSegment = recognitionSnapshot.pendingSegment.flatMap {
                    $0.startOffset >= snapshot.startedOffset ? $0 : nil
                }
                guard !stableSegments.isEmpty || pendingSegment != nil else { return nil }
                return RealtimeRecognitionResult(
                    snapshot: RealtimeRecognitionSnapshot(
                        stableSegments: stableSegments,
                        pendingSegment: pendingSegment,
                        tokenTimings: recognitionSnapshot.tokenTimings,
                        audioOffset: recognitionSnapshot.audioOffset,
                        isTerminal: recognitionSnapshot.isTerminal
                    ),
                    confidence: result.confidence
                )
            }

            guard let recognitionBaseline else { return result }
            let stableText = Self.suffix(
                after: recognitionBaseline.stableText,
                in: recognitionSnapshot.stableText
            )
            let volatileText: String
            if stableText.isEmpty,
               recognitionSnapshot.stableText == recognitionBaseline.stableText
            {
                volatileText = Self.suffix(
                    after: recognitionBaseline.volatileText,
                    in: recognitionSnapshot.volatileText
                )
            } else {
                volatileText = recognitionSnapshot.volatileText
            }
            guard !stableText.isEmpty || !volatileText.isEmpty else { return nil }
            return RealtimeRecognitionResult(
                snapshot: RealtimeRecognitionSnapshot(
                    stableText: stableText,
                    volatileText: volatileText,
                    tokenTimings: recognitionSnapshot.tokenTimings,
                    audioOffset: recognitionSnapshot.audioOffset,
                    isTerminal: recognitionSnapshot.isTerminal
                ),
                confidence: result.confidence
            )
        }

        private static func suffix(after prefix: String, in text: String) -> String {
            let prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty else { return text }
            guard text.hasPrefix(prefix) else { return "" }
            return String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private static func normalizedSourceKey(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        private func syncIndependentHistory(
            texts: [String],
            relation: RealtimeHistoryTrackSegmentRelation,
            into segments: inout [RealtimeHistoryTrackSegment]
        ) {
            let existingCount = min(texts.count, segments.count)
            let previousOffset = segments.prefix(existingCount).last?.offset ?? snapshot.startedOffset
            let newCount = max(0, texts.count - existingCount)
            let offsetStep = newCount > 0
                ? max(0.001, (currentEventOffset - previousOffset) / Double(newCount))
                : 0
            segments = texts.enumerated().map { index, text in
                if segments.indices.contains(index) {
                    var segment = segments[index]
                    if relation == .sourceOnly {
                        segment.sourceText = text
                    } else {
                        segment.translatedText = text
                    }
                    return segment
                }
                return RealtimeHistoryTrackSegment(
                    offset: previousOffset + offsetStep * Double(index - existingCount + 1),
                    sourceText: relation == .sourceOnly ? text : "",
                    translatedText: relation == .translationOnly ? text : "",
                    relation: relation
                )
            }
        }

        private func cancelTranslationWork() {
            translationScheduler.cancelAll()
            latencyContextsByTranslationKey.removeAll()
        }

        private func publish() {
            onChange?()
        }
    }
#endif
