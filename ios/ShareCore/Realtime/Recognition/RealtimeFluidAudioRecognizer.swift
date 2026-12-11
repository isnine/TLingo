#if arch(arm64) && canImport(FluidAudio)
    import AVFoundation
    import CoreMedia
    import FluidAudio
    import Foundation

    protocol RealtimeFluidAudioRecognizerDelegate: AnyObject {
        func realtimeFluidAudioRecognizer(
            _ recognizer: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didRecognize result: RealtimeRecognitionResult
        )
        func realtimeFluidAudioRecognizer(
            _ recognizer: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didFail error: Error
        )
    }

    struct RealtimeFluidAudioDiagnostics: Equatable, Sendable {
        let inputAudioOffset: TimeInterval
        let processedAudioOffset: TimeInterval
        let pendingChunkCount: Int
    }

    struct RealtimeStreamingTranscriptState {
        // Pauses are the primary boundary; these word-count fallbacks only cover continuous speech.
        private static let minimumBoundaryWordCount = 20
        private static let weakBoundaryWordCount = 40
        private static let maximumBoundaryWordCount = 56
        private static let clauseTerminators: Set<Character> = [",", ";", ":", "，", "；", "：", "、"]
        // "I", "but", and "so" appear mid-sentence too often ("but I honestly") to be strong starts.
        private static let likelySentenceStarters: Set<String> = [
            "we", "he", "she", "they", "it", "there", "this",
            "what", "why", "how", "when", "meanwhile", "anyway",
        ]
        private static let weakSentenceStarters: Set<String> = [
            "and", "because", "but", "so", "however", "therefore",
        ]
        private static let precedingConnectors: Set<String> = [
            "and", "or", "but", "so", "that", "because", "when", "if", "while", "as", "although", "though",
            "which", "who", "where", "what", "how", "like", "than", "then", "um", "uh",
            "the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "about", "from", "into", "by",
            "is", "was", "are", "were", "be", "do", "did", "does", "know", "think", "guess", "mean", "said", "see",
        ]

        private(set) var stableSegments: [RealtimeRecognitionSegment] = []
        private(set) var stableText = ""
        private(set) var flatStableText = ""
        private(set) var pendingSegment: RealtimeRecognitionSegment?
        private var currentSegmentStartOffset: TimeInterval = 0
        private var committedRawPrefix = ""
        private var committedNormalizedPrefix = ""
        private var committedInGeneration: [String] = []
        private var lastRawPartialText = ""
        private var lastNormalizedTail = ""

        var pendingText: String {
            pendingSegment?.text ?? ""
        }

        @discardableResult
        mutating func updatePartial(_ text: String, audioOffset: TimeInterval) -> Bool {
            guard text != lastRawPartialText else { return false }

            let uncommittedText: String
            let usedFastPrefixPath: Bool
            if let rawTail = Self.uncommittedRawTail(from: text, committedRawPrefix: committedRawPrefix) {
                let normalizedTail = Self.normalized(rawTail)
                guard !committedRawPrefix.isEmpty || !normalizedTail.isEmpty else { return false }
                if normalizedTail == lastNormalizedTail {
                    lastRawPartialText = text
                    return false
                }
                uncommittedText = normalizedTail
                usedFastPrefixPath = true
            } else {
                let normalized = Self.normalized(text)
                guard !normalized.isEmpty else { return false }
                let tail = Self.uncommittedNormalizedTail(
                    from: normalized,
                    committedNormalizedPrefix: committedNormalizedPrefix,
                    committedInGeneration: committedInGeneration
                )
                if tail == lastNormalizedTail {
                    lastRawPartialText = text
                    return false
                }
                uncommittedText = tail
                usedFastPrefixPath = false
            }

            lastRawPartialText = text
            let split = RealtimeTranscriptSegmenter.completedSegmentsAndPending(from: uncommittedText)
            let previousPendingID = pendingSegment?.id
            let previousPendingText = pendingSegment?.text ?? ""
            var completedSegments = split.segments.map {
                ($0, RealtimeRecognitionBoundaryReason.punctuation)
            }
            var pendingWords = split.pending.split(whereSeparator: \.isWhitespace)
            while let boundaryIndex = Self.fallbackBoundaryIndex(in: pendingWords) {
                completedSegments.append((
                    pendingWords.prefix(boundaryIndex).joined(separator: " "),
                    .lengthFallback
                ))
                pendingWords.removeFirst(boundaryIndex)
            }
            let pendingText = pendingWords.joined(separator: " ")
            lastNormalizedTail = pendingText
            let segmentDuration = completedSegments.isEmpty
                ? 0
                : max(0, audioOffset - currentSegmentStartOffset) / Double(completedSegments.count)

            for (index, completedSegment) in completedSegments.enumerated() {
                let startOffset = currentSegmentStartOffset + segmentDuration * Double(index)
                let endOffset = currentSegmentStartOffset + segmentDuration * Double(index + 1)
                let segment = RealtimeRecognitionSegment(
                    id: index == 0 ? previousPendingID ?? UUID() : UUID(),
                    text: completedSegment.0,
                    startOffset: startOffset,
                    endOffset: endOffset,
                    boundaryReason: completedSegment.1
                )
                appendStableSegment(segment)
                committedInGeneration.append(segment.text)
                if committedNormalizedPrefix.isEmpty {
                    committedNormalizedPrefix = segment.text
                } else {
                    committedNormalizedPrefix += " " + segment.text
                }
            }
            if !completedSegments.isEmpty {
                currentSegmentStartOffset = audioOffset
                committedRawPrefix = Self.committedRawPrefix(
                    in: text,
                    excludingTrailingNonWhitespaceFrom: pendingText
                )
                RealtimeLog.log(
                    "fluid",
                    """
                    segment commit +\(completedSegments.count) at=\(String(format: "%.1fs", audioOffset)) \
                    reasons=\(completedSegments.map(\.1.rawValue)) committedSegs=\(committedInGeneration.count) \
                    fast=\(usedFastPrefixPath) new=\(RealtimeLog.segments(completedSegments.map(\.0), tail: 4)) \
                    pending=\(RealtimeLog.text(pendingText))
                    """
                )
            }

            pendingSegment = pendingText.isEmpty ? nil : RealtimeRecognitionSegment(
                id: completedSegments.isEmpty ? previousPendingID ?? UUID() : UUID(),
                text: pendingText,
                startOffset: currentSegmentStartOffset,
                endOffset: audioOffset,
                boundaryReason: .stableWindow
            )
            return !completedSegments.isEmpty || previousPendingText != pendingText
        }

        /// Replaces only the unfinished pending caption during pseudo-streaming drafts, without
        /// committing incomplete sentences that a later re-transcription may revise.
        @discardableResult
        mutating func updatePendingDraft(_ text: String, audioOffset: TimeInterval) -> Bool {
            let normalized = Self.normalized(text)
            guard !normalized.isEmpty, normalized != pendingText else { return false }
            pendingSegment = RealtimeRecognitionSegment(
                id: pendingSegment?.id ?? UUID(),
                alreadyNormalizedText: normalized,
                startOffset: pendingSegment?.startOffset ?? currentSegmentStartOffset,
                endOffset: max(currentSegmentStartOffset, audioOffset),
                speakerID: pendingSegment?.speakerID,
                boundaryReason: .stableWindow
            )
            return true
        }

        func makeSnapshot(
            audioOffset: TimeInterval? = nil,
            tokenTimings: [RealtimeRecognitionTokenTiming] = [],
            isTerminal: Bool = false
        ) -> RealtimeRecognitionSnapshot {
            RealtimeRecognitionSnapshot(
                precomputedStableText: stableText,
                precomputedFlatStableText: flatStableText,
                stableSegments: stableSegments,
                pendingSegment: pendingSegment,
                tokenTimings: tokenTimings,
                audioOffset: audioOffset,
                isTerminal: isTerminal
            )
        }

        @discardableResult
        mutating func commit(
            _ text: String? = nil,
            boundaryReason: RealtimeRecognitionBoundaryReason,
            audioOffset: TimeInterval
        ) -> Bool {
            let updated = text.map { updatePartial($0, audioOffset: audioOffset) } ?? false
            let committed = commitPending(boundaryReason: boundaryReason, endOffset: audioOffset)
            return updated || committed
        }

        mutating func reset() {
            stableSegments.removeAll()
            stableText = ""
            flatStableText = ""
            pendingSegment = nil
            currentSegmentStartOffset = 0
            beginEngineGeneration()
        }

        mutating func beginEngineGeneration() {
            committedRawPrefix = ""
            committedNormalizedPrefix = ""
            committedInGeneration.removeAll()
            lastRawPartialText = ""
            lastNormalizedTail = ""
        }

        private mutating func appendStableSegment(_ segment: RealtimeRecognitionSegment) {
            guard !segment.text.isEmpty else { return }
            stableSegments.append(segment)
            if stableText.isEmpty {
                stableText = segment.text
                flatStableText = segment.text
            } else {
                stableText += "\n\n" + segment.text
                flatStableText += " " + segment.text
            }
        }

        private mutating func commitPending(
            boundaryReason: RealtimeRecognitionBoundaryReason,
            endOffset: TimeInterval
        ) -> Bool {
            guard let pendingSegment else { return false }
            RealtimeLog.log(
                "fluid",
                """
                pending commit reason=\(boundaryReason.rawValue) at=\(String(format: "%.1fs", endOffset)) \
                text=\(RealtimeLog.text(pendingSegment.text))
                """
            )
            appendStableSegment(RealtimeRecognitionSegment(
                id: pendingSegment.id,
                alreadyNormalizedText: pendingSegment.text,
                startOffset: pendingSegment.startOffset,
                endOffset: endOffset,
                speakerID: pendingSegment.speakerID,
                boundaryReason: boundaryReason
            ))
            self.pendingSegment = nil
            currentSegmentStartOffset = endOffset
            return true
        }

        private static func normalized<S: StringProtocol>(_ text: S) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        private static func uncommittedRawTail(from text: String, committedRawPrefix: String) -> Substring? {
            guard !committedRawPrefix.isEmpty else { return text[...] }
            let prefixUTF8Count = committedRawPrefix.utf8.count
            guard text.utf8.count >= prefixUTF8Count else { return nil }
            let splitUTF8 = text.utf8.index(text.utf8.startIndex, offsetBy: prefixUTF8Count)
            guard text.utf8[..<splitUTF8].elementsEqual(committedRawPrefix.utf8),
                  let splitIndex = splitUTF8.samePosition(in: text)
            else {
                return nil
            }
            return text[splitIndex...]
        }

        private static func uncommittedNormalizedTail(
            from normalized: String,
            committedNormalizedPrefix: String,
            committedInGeneration: [String]
        ) -> String {
            guard !committedNormalizedPrefix.isEmpty else { return normalized }
            if normalized.hasPrefix(committedNormalizedPrefix) {
                return String(normalized.dropFirst(committedNormalizedPrefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
            for segmentText in committedInGeneration.reversed() {
                if let range = normalized.range(of: segmentText, options: .backwards) {
                    return String(normalized[range.upperBound...])
                        .trimmingCharacters(in: .whitespaces)
                }
            }
            if let anchorTail = punctuationInsensitiveTail(
                from: normalized,
                committedNormalizedPrefix: committedNormalizedPrefix,
                committedInGeneration: committedInGeneration
            ) {
                return anchorTail
            }
            let committedWords = committedNormalizedPrefix.split(whereSeparator: \.isWhitespace)
            let words = normalized.split(whereSeparator: \.isWhitespace)
            if words.count > 1, committedWords.count > 1 {
                return words.dropFirst(min(committedWords.count, words.count)).joined(separator: " ")
            }
            if normalized.count > committedNormalizedPrefix.count {
                return String(normalized.dropFirst(committedNormalizedPrefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
            return ""
        }

        private static func committedRawPrefix(
            in text: String,
            excludingTrailingNonWhitespaceFrom pendingText: String
        ) -> String {
            var pendingNonWhitespace = 0
            for character in pendingText where !character.isWhitespace {
                pendingNonWhitespace += 1
            }
            var splitIndex = text.endIndex
            if pendingNonWhitespace > 0 {
                var remaining = pendingNonWhitespace
                while splitIndex > text.startIndex, remaining > 0 {
                    splitIndex = text.index(before: splitIndex)
                    if !text[splitIndex].isWhitespace {
                        remaining -= 1
                    }
                }
            }
            while splitIndex > text.startIndex {
                let prev = text.index(before: splitIndex)
                guard text[prev].isWhitespace else { break }
                splitIndex = prev
            }
            return String(text[..<splitIndex])
        }

        private static func fallbackBoundaryIndex(in words: [Substring]) -> Int? {
            guard words.count > minimumBoundaryWordCount else { return nil }

            // Split after a clause mark; the word following it must already exist.
            let clauseRange = minimumBoundaryWordCount ..< min(words.count, maximumBoundaryWordCount + 1)
            if let index = clauseRange.first(where: {
                words[$0 - 1].last.map(clauseTerminators.contains) == true
            }) {
                return index
            }

            let strongRange = minimumBoundaryWordCount ..< min(words.count, weakBoundaryWordCount)
            if let index = strongRange.first(where: { isLikelySentenceStart(words, at: $0) }) {
                return index
            }

            if words.count > weakBoundaryWordCount {
                let weakRange = minimumBoundaryWordCount ..< min(words.count, maximumBoundaryWordCount)
                if let index = weakRange.first(where: {
                    weakSentenceStarters.contains(words[$0].lowercased())
                }) {
                    return index
                }
            }

            return words.count >= maximumBoundaryWordCount ? maximumBoundaryWordCount : nil
        }

        private static func isLikelySentenceStart(_ words: [Substring], at index: Int) -> Bool {
            let word = words[index].lowercased()
            guard likelySentenceStarters.contains(word) else { return false }
            let previousWord = words[index - 1].lowercased()
            return !precedingConnectors.contains(previousWord)
        }
    }

    private extension RealtimeStreamingTranscriptState {
        /// Matches committed text ignoring punctuation and casing drift introduced when pseudo-streaming
        /// re-transcribes a growing window (e.g. `"Hello everyone."` -> `"Hello, everyone. Today..."`).
        static func punctuationInsensitiveTail(
            from normalized: String,
            committedNormalizedPrefix: String,
            committedInGeneration: [String]
        ) -> String? {
            let haystack = alphanumericElements(in: normalized)
            guard !haystack.isEmpty else { return nil }

            let fullTarget = alphanumericCharacters(in: committedNormalizedPrefix)
            if !fullTarget.isEmpty,
               haystack.count >= fullTarget.count,
               zip(haystack, fullTarget).allSatisfy({ $0.char == $1 })
            {
                return tailSubstring(in: normalized, afterMatchEnd: haystack[fullTarget.count - 1].endIndex)
            }

            for segmentText in committedInGeneration.reversed() {
                let target = alphanumericCharacters(in: segmentText)
                guard target.count >= 4, haystack.count >= target.count else { continue }
                for start in stride(from: haystack.count - target.count, through: 0, by: -1) {
                    var matched = true
                    for offset in 0 ..< target.count where haystack[start + offset].char != target[offset] {
                        matched = false
                        break
                    }
                    if matched {
                        return tailSubstring(
                            in: normalized,
                            afterMatchEnd: haystack[start + target.count - 1].endIndex
                        )
                    }
                }
            }
            return nil
        }

        static func alphanumericCharacters(in text: String) -> [Character] {
            text.lowercased().filter { character in
                character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            }
        }

        static func alphanumericElements(
            in text: String
        ) -> [(endIndex: String.Index, char: Character)] {
            var elements: [(endIndex: String.Index, char: Character)] = []
            var index = text.startIndex
            while index < text.endIndex {
                let nextIndex = text.index(after: index)
                let character = text[index]
                if character.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                    for lowerChar in character.lowercased() {
                        elements.append((endIndex: nextIndex, char: lowerChar))
                    }
                }
                index = nextIndex
            }
            return elements
        }

        static func tailSubstring(in text: String, afterMatchEnd endIndex: String.Index) -> String {
            let trailingPunctuation: Set<Character> = [
                ".", ",", "!", "?", ";", ":", "。", "，", "！", "？", "、", "…", "\"", "'", "”", "’", ")", "]",
            ]
            var cursor = endIndex
            while cursor < text.endIndex {
                let character = text[cursor]
                if character.isWhitespace || trailingPunctuation.contains(character) {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }
            return String(text[cursor...])
        }
    }

    final class RealtimeFluidAudioRecognizer: @unchecked Sendable, RealtimeRecognizer {
        private struct StopResources {
            let processingTask: Task<Void, Never>?
            let loadedModels: CoherePipeline.LoadedModels?
            let cohereLanguage: CohereAsrConfig.Language?
            let convertsToTraditionalChinese: Bool
            let sessionID: UUID
        }

        private enum PendingWork {
            case commit(
                action: CoherePseudoStreamingBuffer.Action,
                models: CoherePipeline.LoadedModels,
                cohereLanguage: CohereAsrConfig.Language?,
                convertsToTraditionalChinese: Bool
            )
            case draft(
                samples: [Float],
                endOffset: TimeInterval,
                models: CoherePipeline.LoadedModels,
                cohereLanguage: CohereAsrConfig.Language?,
                convertsToTraditionalChinese: Bool
            )
            case idle
        }

        /// Startup replay can deliver up to 15 s at once, so the bound leaves room for
        /// the live audio that keeps arriving while recognition catches up.
        private static let maximumPendingAudioDuration: TimeInterval = 30
        private static let lagReportInterval: TimeInterval = 3
        private static let maximumEncoderWindowSamples = 35 * CoherePseudoStreamingBuffer.sampleRate

        nonisolated static func acceptsPendingAudio(
            pendingSampleCount: Int,
            incomingSampleCount: Int,
            sampleRate: Int
        ) -> Bool {
            pendingSampleCount + incomingSampleCount <=
                Int(maximumPendingAudioDuration * Double(sampleRate))
        }

        weak var delegate: RealtimeFluidAudioRecognizerDelegate?

        var sampleRate: Int {
            CoherePseudoStreamingBuffer.sampleRate
        }

        private let stateLock = NSLock()
        private let conversionLock = NSLock()
        private let converter = RealtimePCMBufferConverter(commonFormat: .pcmFormatFloat32)!

        private var model: RecognitionFluidAudioModel?
        private var loadedModels: CoherePipeline.LoadedModels?
        private var cohereLanguage: CohereAsrConfig.Language?
        private var convertsToTraditionalChinese = false
        private var pendingSampleChunks: [[Float]] = []
        private var pendingHeadOffset = 0
        private var processingTask: Task<Void, Never>?
        private var pseudoStreamingBuffer = CoherePseudoStreamingBuffer()
        private var transcriptState = RealtimeStreamingTranscriptState()
        private var totalSampleCount = 0
        private var processedSampleCount = 0
        private var maximumInputRMS: Float = 0
        private var maximumInputAmplitude: Float = 0
        private var partialCallbackCount = 0
        private var lastReportedLagBucket = 0
        private var isPaused = false
        private var isStopping = false
        private var hasReportedRuntimeFailure = false
        private var activeSessionID = UUID()

        init(delegate: RealtimeFluidAudioRecognizerDelegate?) {
            self.delegate = delegate
        }

        var diagnostics: RealtimeFluidAudioDiagnostics {
            stateLock.withLock {
                RealtimeFluidAudioDiagnostics(
                    inputAudioOffset: Double(totalSampleCount) / Double(sampleRate),
                    processedAudioOffset: Double(processedSampleCount) / Double(sampleRate),
                    pendingChunkCount: pendingSampleChunks.count
                )
            }
        }

        func start(model: RecognitionModelDescriptor, locale: Locale, sessionID: UUID) async throws {
            await stop()
            prepareForStart(sessionID: sessionID)

            guard case let .fluidAudio(fluidAudioModel) = model.download,
                  model.runtime == .fluidAudio,
                  fluidAudioModel == .cohereTranscribe2Nano
            else {
                throw RealtimeRecognizerError.unsupportedModel(model.id)
            }

            let waitStartedAt = Date()
            let loaded = try await CohereTranscribeService.shared.loadedModels(includeWordTimestamps: false)
            let language = CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: locale.identifier)
                .flatMap(CohereAsrConfig.Language.init(rawValue:))
            let traditionalChinese = CohereTranscribeHelpers.isTraditionalChineseLocaleIdentifier(locale.identifier)

            let isCurrentSession = stateLock.withLock {
                guard activeSessionID == sessionID, !isStopping else { return false }
                self.model = fluidAudioModel
                loadedModels = loaded
                cohereLanguage = language
                convertsToTraditionalChinese = traditionalChinese
                return true
            }
            guard isCurrentSession else {
                throw CancellationError()
            }
            RealtimeLog.log(
                "cohere",
                """
                pseudo-stream ready model=\(fluidAudioModel.rawValue) locale=\(locale.identifier) \
                waitMs=\(Int(Date().timeIntervalSince(waitStartedAt) * 1000))
                """
            )
        }

        func append(_ sampleBuffer: CMSampleBuffer) {
            conversionLock.lock()
            let pcmBuffer = converter.pcmBuffer(from: sampleBuffer)
            conversionLock.unlock()
            guard let pcmBuffer, let samples = rawFloatSamples(from: pcmBuffer) else { return }
            append(samples)
        }

        func append(_ pcmBuffer: AVAudioPCMBuffer) {
            guard let samples = floatSamples(from: pcmBuffer) else { return }
            append(samples)
        }

        func append(_ audioSamples: [Float]) {
            guard !audioSamples.isEmpty else { return }
            var squareSum = 0.0
            var peak: Float = 0
            for sample in audioSamples {
                squareSum += Double(sample) * Double(sample)
                peak = max(peak, abs(sample))
            }
            let rms = Float(sqrt(squareSum / Double(audioSamples.count)))
            stateLock.lock()
            guard !isPaused, !isStopping, loadedModels != nil else {
                stateLock.unlock()
                return
            }
            let pendingSampleCount = totalSampleCount - processedSampleCount
            guard Self.acceptsPendingAudio(
                pendingSampleCount: pendingSampleCount,
                incomingSampleCount: audioSamples.count,
                sampleRate: sampleRate
            )
            else {
                isPaused = true
                let sessionID = activeSessionID
                stateLock.unlock()
                RealtimeLog.warn(
                    "cohere",
                    "audio backlog exceeded pendingSeconds=\(Double(pendingSampleCount) / Double(sampleRate)) recognizer paused"
                )
                reportRuntimeFailure(RealtimeRecognizerError.audioBacklogExceeded, sessionID: sessionID)
                return
            }
            pendingSampleChunks.append(audioSamples)
            totalSampleCount += audioSamples.count
            let lagSeconds = Double(totalSampleCount - processedSampleCount) / Double(sampleRate)
            let lagBucket = Int(lagSeconds / Self.lagReportInterval)
            if lagBucket > lastReportedLagBucket || (lagBucket == 0 && lastReportedLagBucket > 0) {
                lastReportedLagBucket = lagBucket
                RealtimeLog.warn(
                    "cohere",
                    "processing lag \(String(format: "%.1f", lagSeconds))s chunks=\(pendingSampleChunks.count)"
                )
            }
            maximumInputRMS = max(maximumInputRMS, rms)
            maximumInputAmplitude = max(maximumInputAmplitude, peak)
            if processingTask == nil {
                let sessionID = activeSessionID
                processingTask = Task { [weak self] in
                    await self?.processPendingAudio(sessionID: sessionID)
                }
            }
            stateLock.unlock()
        }

        func setPaused(_ isPaused: Bool) {
            stateLock.withLock {
                self.isPaused = isPaused
            }
        }

        func stop() async {
            let resources = stateLock.withLock {
                isStopping = true
                isPaused = true
                return StopResources(
                    processingTask: processingTask,
                    loadedModels: loadedModels,
                    cohereLanguage: cohereLanguage,
                    convertsToTraditionalChinese: convertsToTraditionalChinese,
                    sessionID: activeSessionID
                )
            }

            await resources.processingTask?.value

            var finalTextLength = 0
            do {
                if let models = resources.loadedModels {
                    while let action = stateLock.withLock({ nextPendingCommitLocked() }) {
                        if case let .commit(samples, endOffset, reason) = action {
                            let text = try await transcribeWindow(
                                samples: samples,
                                models: models,
                                language: resources.cohereLanguage,
                                convertsToTraditionalChinese: resources.convertsToTraditionalChinese
                            )
                            stateLock.withLock {
                                _ = transcriptState.commit(text, boundaryReason: reason, audioOffset: endOffset)
                                transcriptState.beginEngineGeneration()
                            }
                            publishCurrentSnapshot(sessionID: resources.sessionID)
                        }
                    }

                    let finalAction = stateLock.withLock { pseudoStreamingBuffer.finish() }
                    if case let .commit(samples, endOffset, reason) = finalAction {
                        let finalText = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: resources.cohereLanguage,
                            convertsToTraditionalChinese: resources.convertsToTraditionalChinese
                        )
                        finalTextLength = finalText.count
                        _ = stateLock.withLock {
                            transcriptState.commit(
                                finalText,
                                boundaryReason: reason,
                                audioOffset: endOffset
                            )
                        }
                    } else {
                        let endOffset = stateLock.withLock {
                            Double(processedSampleCount) / Double(sampleRate)
                        }
                        _ = stateLock.withLock {
                            transcriptState.commit(nil, boundaryReason: .terminal, audioOffset: endOffset)
                        }
                    }
                    publishCurrentSnapshot(isTerminal: true, sessionID: resources.sessionID)
                }
            } catch {
                reportRuntimeFailure(error, sessionID: resources.sessionID)
            }

            let finalDiagnostics = diagnostics
            let signal = stateLock.withLock {
                (model?.rawValue ?? "none", maximumInputRMS, maximumInputAmplitude, partialCallbackCount)
            }
            if finalDiagnostics.inputAudioOffset > 0 {
                RealtimeLog.log(
                    "cohere",
                    """
                    stopped model=\(signal.0) inputSeconds=\(finalDiagnostics.inputAudioOffset) \
                    processedSeconds=\(finalDiagnostics.processedAudioOffset) \
                    maxRMS=\(signal.1) peak=\(signal.2) partialCallbacks=\(signal.3) \
                    finalChars=\(finalTextLength) pendingChunks=\(finalDiagnostics.pendingChunkCount)
                    """
                )
            }
            stateLock.withLock {
                isStopping = true
                model = nil
                loadedModels = nil
                resetSessionStateLocked(sessionID: UUID())
            }
        }
    }

    private extension RealtimeFluidAudioRecognizer {
        func prepareForStart(sessionID: UUID) {
            stateLock.withLock {
                isStopping = false
                hasReportedRuntimeFailure = false
                resetSessionStateLocked(sessionID: sessionID)
            }
        }

        /// Clears per-session audio and transcript state; call with `stateLock` held.
        func resetSessionStateLocked(sessionID: UUID) {
            isPaused = false
            pendingSampleChunks.removeAll()
            pendingHeadOffset = 0
            processingTask = nil
            pseudoStreamingBuffer = CoherePseudoStreamingBuffer()
            transcriptState.reset()
            totalSampleCount = 0
            processedSampleCount = 0
            maximumInputRMS = 0
            maximumInputAmplitude = 0
            partialCallbackCount = 0
            lastReportedLagBucket = 0
            activeSessionID = sessionID
        }

        func processPendingAudio(sessionID: UUID) async {
            var releasedProcessingTask = false
            defer {
                stateLock.withLock {
                    if !releasedProcessingTask, sessionID == activeSessionID {
                        processingTask = nil
                    }
                }
            }
            while !Task.isCancelled {
                let work = stateLock.withLock { () -> PendingWork in
                    guard sessionID == activeSessionID, let models = loadedModels else {
                        if sessionID == activeSessionID {
                            processingTask = nil
                            releasedProcessingTask = true
                        }
                        return .idle
                    }
                    if let action = nextPendingCommitLocked() {
                        return .commit(
                            action: action,
                            models: models,
                            cohereLanguage: cohereLanguage,
                            convertsToTraditionalChinese: convertsToTraditionalChinese
                        )
                    }
                    if let draft = pseudoStreamingBuffer.takeDraftIfDue() {
                        return .draft(
                            samples: draft.samples,
                            endOffset: draft.endOffset,
                            models: models,
                            cohereLanguage: cohereLanguage,
                            convertsToTraditionalChinese: convertsToTraditionalChinese
                        )
                    }
                    // Release in the same critical section that saw the empty queue, so a
                    // concurrent append starts a new task instead of leaving its chunk queued.
                    processingTask = nil
                    releasedProcessingTask = true
                    return .idle
                }

                switch work {
                case .idle:
                    return
                case let .commit(action, models, language, traditionalChinese):
                    guard case let .commit(samples, endOffset, reason) = action else { continue }
                    do {
                        let text = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: language,
                            convertsToTraditionalChinese: traditionalChinese
                        )
                        let changed = stateLock.withLock {
                            guard sessionID == activeSessionID else { return false }
                            let committed = transcriptState.commit(
                                text,
                                boundaryReason: reason,
                                audioOffset: endOffset
                            )
                            transcriptState.beginEngineGeneration()
                            return committed
                        }
                        if changed {
                            RealtimeLog.log(
                                "cohere",
                                """
                                window commit reason=\(reason.rawValue) \
                                at=\(String(format: "%.1fs", endOffset)) text=\(RealtimeLog.text(text))
                                """
                            )
                            publishCurrentSnapshot(sessionID: sessionID)
                        }
                    } catch {
                        reportRuntimeFailure(error, sessionID: sessionID)
                        return
                    }
                case let .draft(samples, endOffset, models, language, traditionalChinese):
                    do {
                        let text = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: language,
                            convertsToTraditionalChinese: traditionalChinese
                        )
                        let changed = stateLock.withLock {
                            guard sessionID == activeSessionID else { return false }
                            partialCallbackCount += 1
                            return transcriptState.updatePendingDraft(text, audioOffset: endOffset)
                        }
                        if changed {
                            publishCurrentSnapshot(sessionID: sessionID)
                        }
                    } catch {
                        reportRuntimeFailure(error, sessionID: sessionID)
                        return
                    }
                }
            }
        }

        /// Feeds queued audio in 100 ms frames into `pseudoStreamingBuffer` until a commit boundary
        /// fires or the queue empties. Must be called with `stateLock` held.
        func nextPendingCommitLocked() -> CoherePseudoStreamingBuffer.Action? {
            while !pendingSampleChunks.isEmpty {
                let chunk = pendingSampleChunks[0]
                let available = chunk.count - pendingHeadOffset
                if available <= 0 {
                    pendingSampleChunks.removeFirst()
                    pendingHeadOffset = 0
                    continue
                }
                let takeCount = min(available, CoherePseudoStreamingBuffer.frameSampleCount)
                let slice = Array(chunk[pendingHeadOffset ..< (pendingHeadOffset + takeCount)])
                pendingHeadOffset += takeCount
                processedSampleCount += takeCount
                if pendingHeadOffset >= chunk.count {
                    pendingSampleChunks.removeFirst()
                    pendingHeadOffset = 0
                }
                let actions = pseudoStreamingBuffer.appendSamples(slice)
                if let commit = actions.first {
                    return commit
                }
            }
            return nil
        }

        func transcribeWindow(
            samples: [Float],
            models: CoherePipeline.LoadedModels,
            language: CohereAsrConfig.Language?,
            convertsToTraditionalChinese: Bool
        ) async throws -> String {
            guard samples.count >= 400 else { return "" }
            let pipeline = CoherePipeline()
            let rawText: String
            if samples.count <= Self.maximumEncoderWindowSamples {
                rawText = try await pipeline.transcribe(
                    audio: samples,
                    models: models,
                    language: language,
                    transcriptMode: .clean
                ).text
            } else {
                rawText = try await pipeline.transcribeLong(
                    audio: samples,
                    models: models,
                    language: language,
                    transcriptMode: .clean,
                    chunking: language == nil ? .pauseAligned() : .automatic,
                    skipSilentWindows: true
                ).text
            }
            return CohereTranscribeHelpers.normalizeChineseScript(
                rawText.whitespaceTrimmed,
                convertsToTraditionalChinese: convertsToTraditionalChinese
            )
        }

        func publishCurrentSnapshot(
            isTerminal: Bool = false,
            sessionID: UUID
        ) {
            let snapshot: RealtimeRecognitionSnapshot? = stateLock.withLock {
                guard (!isStopping || isTerminal) && sessionID == activeSessionID,
                      !transcriptState.stableSegments.isEmpty || transcriptState.pendingSegment != nil
                else {
                    return nil
                }
                return transcriptState.makeSnapshot(
                    audioOffset: Double(processedSampleCount) / Double(sampleRate),
                    isTerminal: isTerminal
                )
            }
            guard let snapshot else { return }
            delegate?.realtimeFluidAudioRecognizer(
                self,
                sessionID: sessionID,
                didRecognize: RealtimeRecognitionResult(snapshot: snapshot)
            )
        }

        func reportRuntimeFailure(_ error: Error, sessionID: UUID) {
            guard !RealtimeSessionStore.isCancellationError(error) else { return }
            let shouldReport = stateLock.withLock { () -> Bool in
                let shouldReport = !isStopping &&
                    sessionID == activeSessionID &&
                    !hasReportedRuntimeFailure
                if shouldReport {
                    hasReportedRuntimeFailure = true
                }
                return shouldReport
            }
            guard shouldReport else { return }
            RealtimeLog.warn("cohere", "runtime failure error=\(String(describing: error))")
            delegate?.realtimeFluidAudioRecognizer(self, sessionID: sessionID, didFail: error)
        }

        func floatSamples(from pcmBuffer: AVAudioPCMBuffer) -> [Float]? {
            let format = pcmBuffer.format
            if format.sampleRate == 16000,
               format.channelCount == 1,
               format.commonFormat == .pcmFormatInt16,
               !format.isInterleaved,
               let channel = pcmBuffer.int16ChannelData?.pointee
            {
                return (0 ..< Int(pcmBuffer.frameLength)).map { Float(channel[$0]) / 32768 }
            }
            conversionLock.lock()
            let convertedBuffer = converter.pcmBuffer(from: pcmBuffer)
            conversionLock.unlock()
            guard let convertedBuffer else { return nil }
            return rawFloatSamples(from: convertedBuffer)
        }

        func rawFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
            guard let channelData = buffer.floatChannelData else { return nil }
            return Array(UnsafeBufferPointer(start: channelData[0], count: Int(buffer.frameLength)))
        }
    }
#endif
