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

    enum RealtimeFluidAudioLanguageMapper {
        static func nemotronLanguageCode(_ identifier: String) -> String {
            switch identifier.lowercased() {
            case "zh-hans":
                return "zh-CN"
            case "zh-hant":
                return "zh-TW"
            default:
                return identifier
            }
        }
    }

    enum RealtimeFluidAudioStreamingEngine: Sendable {
        case eou(StreamingEouAsrManager)
        case standard(any StreamingAsrManager)
        case multilingual(StreamingNemotronMultilingualAsrManager)

        func setPartialTranscriptCallback(_ callback: @escaping @Sendable (String) -> Void) async {
            switch self {
            case let .eou(manager):
                await manager.setPartialTranscriptCallback(callback)
            case let .standard(manager):
                await manager.setPartialTranscriptCallback(callback)
            case let .multilingual(manager):
                await manager.setPartialCallback(callback)
            }
        }

        func process(_ buffer: AVAudioPCMBuffer) async throws {
            switch self {
            case let .eou(manager):
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
            case let .standard(manager):
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
            case let .multilingual(manager):
                _ = try await manager.process(audioBuffer: buffer)
            }
        }

        func finish() async throws -> String {
            switch self {
            case let .eou(manager):
                return try await manager.finish()
            case let .standard(manager):
                return try await manager.finish()
            case let .multilingual(manager):
                return try await manager.finish()
            }
        }

        func reset() async throws {
            switch self {
            case let .eou(manager):
                try await manager.reset()
            case let .standard(manager):
                try await manager.reset()
            case let .multilingual(manager):
                await manager.reset()
            }
        }
    }

    /// Detects speaker pauses from processed audio energy. Levels are relative to recent speech so
    /// quiet microphones and loud media both work without a fixed threshold.
    struct RealtimeSpeechPauseDetector {
        static let minimumPauseDuration: TimeInterval = 0.6
        private static let silenceFloorRMS: Float = 0.002
        private static let relativeSilenceRatio: Float = 0.2
        private static let speechLevelHalfLife: TimeInterval = 3

        private var speechLevel: Float = 0
        private var silenceStartOffset: TimeInterval?
        private var hasReportedCurrentPause = false

        /// Returns true once per silence run, after the run outlasts both the minimum pause and the
        /// model's decode latency so words spoken before the pause have been emitted.
        mutating func process(
            rms: Float,
            startOffset: TimeInterval,
            endOffset: TimeInterval,
            decodeLatency: TimeInterval
        ) -> Bool {
            let decay = Float(pow(0.5, max(0, endOffset - startOffset) / Self.speechLevelHalfLife))
            speechLevel = max(rms, speechLevel * decay)
            guard rms < max(Self.silenceFloorRMS, speechLevel * Self.relativeSilenceRatio) else {
                silenceStartOffset = nil
                hasReportedCurrentPause = false
                return false
            }
            let silenceStart = silenceStartOffset ?? startOffset
            silenceStartOffset = silenceStart
            guard !hasReportedCurrentPause,
                  endOffset - silenceStart >= max(Self.minimumPauseDuration, decodeLatency)
            else {
                return false
            }
            hasReportedCurrentPause = true
            return true
        }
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

    final class RealtimeFluidAudioRecognizer: @unchecked Sendable, RealtimeRecognizer {
        private struct StopResources {
            let processingTask: Task<Void, Never>?
            let streamingEngine: RealtimeFluidAudioStreamingEngine?
            let model: RecognitionFluidAudioModel?
            let sessionID: UUID
        }

        private struct PendingAudioWork {
            let samples: [Float]
            let streamingEngine: RealtimeFluidAudioStreamingEngine
            let endOffset: TimeInterval
        }

        /// Startup replay can deliver up to 15 s at once, so the bound leaves room for
        /// the live audio that keeps arriving while recognition catches up.
        private static let maximumPendingAudioDuration: TimeInterval = 30
        private static let lagReportInterval: TimeInterval = 3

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
            16000
        }

        private let stateLock = NSLock()
        private let conversionLock = NSLock()
        private let converter = RealtimePCMBufferConverter(commonFormat: .pcmFormatFloat32)!

        private var model: RecognitionFluidAudioModel?
        private var streamingEngine: RealtimeFluidAudioStreamingEngine?
        private var pendingSampleChunks: [[Float]] = []
        private var processingTask: Task<Void, Never>?
        private var transcriptState = RealtimeStreamingTranscriptState()
        private var pauseDetector = RealtimeSpeechPauseDetector()
        private var totalSampleCount = 0
        private var processedSampleCount = 0
        private var callbackAudioOffset: TimeInterval = 0
        private var maximumInputRMS: Float = 0
        private var maximumInputAmplitude: Float = 0
        private var partialCallbackCount = 0
        private var lastReportedLagBucket = 0
        private var engineNeedsReset = false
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
                  model.runtime == .fluidAudio
            else {
                throw RealtimeRecognizerError.unsupportedModel(model.id)
            }

            let waitStartedAt = Date()
            let engine = try await RealtimeFluidAudioEngineCache.shared.checkOut(model)
            switch engine {
            case let .eou(manager):
                await manager.setEouCallback { [weak self] text in
                    self?.commitEOU(text, sessionID: sessionID)
                }
            case .standard:
                break
            case let .multilingual(manager):
                let languageCode = locale.identifier == "und"
                    ? "auto"
                    : RealtimeFluidAudioLanguageMapper.nemotronLanguageCode(locale.identifier)
                await manager.setLanguage(languageCode)
            }
            await engine.setPartialTranscriptCallback { [weak self] text in
                self?.publishStreamingPartial(text, sessionID: sessionID)
            }
            let isCurrentSession = stateLock.withLock {
                guard activeSessionID == sessionID, !isStopping else { return false }
                self.model = fluidAudioModel
                streamingEngine = engine
                return true
            }
            guard isCurrentSession else {
                // stop() ran while the engine was loading and found nothing to check in.
                await RealtimeFluidAudioEngineCache.shared.checkIn(engine, model: fluidAudioModel)
                throw CancellationError()
            }
            RealtimeLog.log(
                "fluid",
                """
                model ready model=\(fluidAudioModel.rawValue) locale=\(locale.identifier) \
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
            guard !isPaused, !isStopping, streamingEngine != nil else {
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
                    "fluid",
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
                // Recognition falling behind delays captions and can end in a backlog failure.
                RealtimeLog.warn(
                    "fluid",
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
                    streamingEngine: streamingEngine,
                    model: model,
                    sessionID: activeSessionID
                )
            }

            await resources.processingTask?.value

            var finalTextLength = 0
            do {
                if let engine = resources.streamingEngine {
                    let finalText = try await engine.finish()
                    finalTextLength = finalText.count
                    let endOffset = stateLock.withLock {
                        Double(processedSampleCount) / Double(sampleRate)
                    }
                    _ = stateLock.withLock {
                        transcriptState.commit(
                            finalText,
                            boundaryReason: .terminal,
                            audioOffset: endOffset
                        )
                    }
                    publishCurrentSnapshot(isTerminal: true, sessionID: resources.sessionID)
                    try await engine.reset()
                    let hasFailed = stateLock.withLock { hasReportedRuntimeFailure }
                    if let model = resources.model, !hasFailed {
                        await RealtimeFluidAudioEngineCache.shared.checkIn(engine, model: model)
                    }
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
                    "fluid",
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
                streamingEngine = nil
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
            processingTask = nil
            transcriptState.reset()
            pauseDetector = RealtimeSpeechPauseDetector()
            totalSampleCount = 0
            processedSampleCount = 0
            callbackAudioOffset = 0
            maximumInputRMS = 0
            maximumInputAmplitude = 0
            partialCallbackCount = 0
            lastReportedLagBucket = 0
            engineNeedsReset = false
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
                let work = stateLock.withLock { () -> PendingAudioWork? in
                    guard sessionID == activeSessionID,
                          !pendingSampleChunks.isEmpty,
                          let streamingEngine
                    else {
                        // Release in the same critical section that saw the empty queue, so a
                        // concurrent append starts a new task instead of leaving its chunk queued.
                        if sessionID == activeSessionID {
                            processingTask = nil
                            releasedProcessingTask = true
                        }
                        return nil
                    }
                    let samples = pendingSampleChunks.removeFirst()
                    let endOffset = Double(processedSampleCount + samples.count) / Double(sampleRate)
                    callbackAudioOffset = endOffset
                    return PendingAudioWork(
                        samples: samples,
                        streamingEngine: streamingEngine,
                        endOffset: endOffset
                    )
                }
                guard let work else { return }
                guard let buffer = Self.pcmBuffer(from: work.samples) else {
                    reportRuntimeFailure(
                        RealtimeRecognizerError.audioBufferAllocationFailed,
                        sessionID: sessionID
                    )
                    return
                }

                do {
                    try await work.streamingEngine.process(buffer)

                    let rms = Self.rms(of: work.samples)
                    let shouldFlushPause = stateLock.withLock { () -> Bool in
                        let startOffset = Double(processedSampleCount) / Double(sampleRate)
                        processedSampleCount += work.samples.count
                        let isPause = pauseDetector.process(
                            rms: rms,
                            startOffset: startOffset,
                            endOffset: work.endOffset,
                            decodeLatency: model.map(Self.decodeLatency(of:)) ?? 0
                        )
                        return isPause && transcriptState.pendingSegment != nil
                    }
                    // The last partial can still lack the final word's tokens; finishing flushes them
                    // before the reset discards the decoder state.
                    let pauseText = shouldFlushPause ? try await work.streamingEngine.finish() : nil
                    let shouldReset = stateLock.withLock { () -> Bool in
                        // Resetting at a pause also restarts the model's word count, which
                        // count-based trimming cannot track for unspaced CJK hypotheses.
                        if shouldFlushPause,
                           transcriptState.commit(pauseText, boundaryReason: .pause, audioOffset: work.endOffset)
                        {
                            engineNeedsReset = true
                        }
                        return engineNeedsReset
                    }
                    if shouldReset {
                        RealtimeLog.log("fluid", "engine reset at boundary at=\(String(format: "%.1fs", work.endOffset))")
                        publishCurrentSnapshot(sessionID: sessionID)
                        try await work.streamingEngine.reset()
                        stateLock.withLock {
                            engineNeedsReset = false
                            transcriptState.beginEngineGeneration()
                        }
                    }
                } catch {
                    reportRuntimeFailure(error, sessionID: sessionID)
                    return
                }
            }
        }

        func publishStreamingPartial(_ text: String, sessionID: UUID) {
            let changed = stateLock.withLock {
                partialCallbackCount += 1
                return transcriptState.updatePartial(text, audioOffset: callbackAudioOffset)
            }
            if changed {
                publishCurrentSnapshot(sessionID: sessionID)
            }
        }

        func commitEOU(_ text: String, sessionID: UUID) {
            RealtimeLog.log("fluid", "eou text=\(RealtimeLog.text(text))")
            let changed = stateLock.withLock { () -> Bool in
                let committed = transcriptState.commit(
                    text,
                    boundaryReason: .modelEOU,
                    audioOffset: callbackAudioOffset
                )
                engineNeedsReset = true
                return committed
            }
            if changed {
                publishCurrentSnapshot(sessionID: sessionID)
            }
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
            RealtimeLog.warn("fluid", "runtime failure error=\(String(describing: error))")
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

        static func rms(of samples: [Float]) -> Float {
            guard !samples.isEmpty else { return 0 }
            let squareSum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
            return Float(sqrt(squareSum / Double(samples.count)))
        }

        /// Audio the engine can hold before emitting words: one model chunk plus a decode margin.
        static func decodeLatency(of model: RecognitionFluidAudioModel) -> TimeInterval {
            let chunkDuration: TimeInterval = switch model {
            case .parakeetEOU320: 0.32
            case .parakeetEOU1280: 1.28
            case .nemotronStreaming560: 0.56
            case .nemotronStreaming1120, .parakeetUnified1120: 1.12
            case .nemotronStreaming2240, .nemotronMultilingual2240: 2.24
            }
            return chunkDuration + 0.2
        }

        static func pcmBuffer(from samples: [Float]) -> AVAudioPCMBuffer? {
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
            )!
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(samples.count)
            ) else {
                return nil
            }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                guard let baseAddress = source.baseAddress else { return }
                buffer.floatChannelData?[0].update(from: baseAddress, count: samples.count)
            }
            return buffer
        }
    }
#endif
