import AVFoundation
import Foundation
import NaturalLanguage

#if arch(arm64) && canImport(FluidAudio)
    import CoreML
    import FluidAudio
    #if os(iOS)
        import UIKit
    #endif
#endif

public struct CohereTranscriptionOutput: Equatable, Sendable {
    public let text: String
    public let wordTimings: [RealtimeRecognitionTokenTiming]

    public init(text: String, wordTimings: [RealtimeRecognitionTokenTiming] = []) {
        self.text = text
        self.wordTimings = wordTimings
    }
}

public enum CohereTranscribeHelpers {
    private static let supportedLanguageCodes: Set<String> = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko",
    ]

    private static let traditionalChineseIdentifiers: Set<String> = [
        "zh-hant", "zh-tw", "zh-hk", "zh-mo",
    ]

    public static func cohereLanguageCode(for sourceLanguage: SourceLanguageOption) -> String? {
        guard sourceLanguage != .auto else { return nil }
        return cohereLanguageCode(forLocaleIdentifier: sourceLanguage.rawValue)
    }

    public static func cohereLanguageCode(forLocaleIdentifier identifier: String) -> String? {
        let normalized = identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        guard !normalized.isEmpty, normalized != "und" else { return nil }
        let base = normalized.split(separator: "-").first.map(String.init) ?? normalized
        return supportedLanguageCodes.contains(base) ? base : nil
    }

    public static func isTraditionalChineseLocaleIdentifier(_ identifier: String) -> Bool {
        let normalized = identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        return traditionalChineseIdentifiers.contains(normalized) || normalized.hasPrefix("zh-hant-")
    }

    public static func normalizeChineseScript(_ text: String, sourceLanguage: SourceLanguageOption) -> String {
        normalizeChineseScript(text, convertsToTraditionalChinese: sourceLanguage == .traditionalChinese)
    }

    public static func normalizeChineseScript(_ text: String, convertsToTraditionalChinese: Bool) -> String {
        guard convertsToTraditionalChinese,
              !text.isEmpty,
              let converter = ChineseScriptConverter(
                  source: Locale.Language(identifier: "zh-Hans"),
                  target: Locale.Language(identifier: "zh-Hant")
              )
        else {
            return text
        }
        return (try? converter.convert(text)) ?? text
    }

    public static func segments(
        from output: CohereTranscriptionOutput,
        fallbackDuration: TimeInterval
    ) -> [RealtimeRecognitionSegment] {
        let trimmed = output.text.whitespaceTrimmed
        guard !trimmed.isEmpty else { return [] }

        let sentences = splitSentences(trimmed)
        guard sentences.count > 1 else {
            let start = max(0, output.wordTimings.first?.startTime ?? 0)
            let end = max(start + 0.5, output.wordTimings.last?.endTime ?? fallbackDuration)
            return [
                RealtimeRecognitionSegment(
                    text: sentences.first ?? trimmed,
                    startOffset: start,
                    endOffset: end,
                    boundaryReason: .terminal
                ),
            ]
        }

        if !output.wordTimings.isEmpty {
            return segmentsAlignedWithWordTimings(
                sentences: sentences,
                wordTimings: output.wordTimings,
                fallbackDuration: fallbackDuration
            )
        }
        return segmentsDistributedByLength(sentences: sentences, fallbackDuration: fallbackDuration)
    }

    private static func splitSentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex ..< text.endIndex) { range, _ in
            let sentence = String(text[range]).whitespaceTrimmed
            if !sentence.isEmpty {
                sentences.append(sentence)
            }
            return true
        }
        return sentences.isEmpty ? [text] : sentences
    }

    private static func segmentsAlignedWithWordTimings(
        sentences: [String],
        wordTimings: [RealtimeRecognitionTokenTiming],
        fallbackDuration: TimeInterval
    ) -> [RealtimeRecognitionSegment] {
        let totalDuration = max(fallbackDuration, wordTimings.last?.endTime ?? 0, 0.5)
        var segments: [RealtimeRecognitionSegment] = []
        var cursor = 0
        var previousEnd: TimeInterval = 0

        for (index, sentence) in sentences.enumerated() {
            let isLast = index == sentences.count - 1
            let startCursor = cursor
            if isLast {
                cursor = wordTimings.count
            } else {
                let targetLength = max(1, normalizedCharacterCount(in: sentence))
                let maxCursor = max(startCursor, wordTimings.count - (sentences.count - 1 - index))
                var consumed = 0
                while cursor < maxCursor {
                    let tokenLength = max(1, normalizedCharacterCount(in: wordTimings[cursor].token))
                    if consumed > 0, consumed + tokenLength > targetLength {
                        let deficit = targetLength - consumed
                        let overshoot = (consumed + tokenLength) - targetLength
                        if overshoot > deficit {
                            break
                        }
                    }
                    consumed += tokenLength
                    cursor += 1
                    if consumed >= targetLength {
                        break
                    }
                }
                if cursor == startCursor, startCursor < maxCursor {
                    cursor += 1
                }
            }

            let slice = wordTimings[startCursor ..< cursor]
            let start = max(previousEnd, slice.first?.startTime ?? previousEnd)
            let rawEnd = slice.last?.endTime ?? (isLast ? totalDuration : start + 0.5)
            let end = max(start + 0.5, rawEnd)
            previousEnd = end
            segments.append(RealtimeRecognitionSegment(
                text: sentence,
                startOffset: start,
                endOffset: end,
                boundaryReason: isLast ? .terminal : .punctuation
            ))
        }
        return segments
    }

    private static func segmentsDistributedByLength(
        sentences: [String],
        fallbackDuration: TimeInterval
    ) -> [RealtimeRecognitionSegment] {
        let totalDuration = max(fallbackDuration, Double(sentences.count) * 0.5)
        let weights = sentences.map { max(1, Double($0.count)) }
        let totalWeight = weights.reduce(0, +)
        var cursor: TimeInterval = 0
        var segments: [RealtimeRecognitionSegment] = []

        for (index, sentence) in sentences.enumerated() {
            let isLast = index == sentences.count - 1
            let span = totalDuration * (weights[index] / totalWeight)
            let start = cursor
            let end = isLast ? max(start + 0.5, totalDuration) : max(start + 0.5, start + span)
            cursor = end
            segments.append(RealtimeRecognitionSegment(
                text: sentence,
                startOffset: start,
                endOffset: end,
                boundaryReason: isLast ? .terminal : .punctuation
            ))
        }
        return segments
    }

    private static func normalizedCharacterCount(in text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            CharacterSet.alphanumerics.contains(scalar) ? count + 1 : count
        }
    }
}

#if arch(arm64) && canImport(FluidAudio)
    public enum CohereTranscribeError: LocalizedError, Equatable {
        case modelNotCached
        case audioUnreadable
        case unsupportedLanguage(String)

        public var errorDescription: String? {
            switch self {
            case .modelNotCached:
                return String(localized: "Cohere Transcribe 2 Nano is not downloaded yet.")
            case .audioUnreadable:
                return String(localized: "The audio file could not be decoded for transcription.")
            case let .unsupportedLanguage(language):
                return String(localized: "Cohere Transcribe 2 Nano does not support \(language).")
            }
        }
    }

    public actor CohereTranscribeService {
        public static let shared = CohereTranscribeService()

        private struct CachedModels {
            let models: CoherePipeline.LoadedModels
            let includesWordTimestamps: Bool
        }

        private static let readFrameCapacity: AVAudioFrameCount = 4096
        private static let loadDurationKey = "cohereTranscribe2NanoLoadDuration"

        private var cached: CachedModels?
        private var loadingTask: Task<CoherePipeline.LoadedModels, Error>?
        /// Tells a load that was purged apart from the one that replaced it.
        private var loadGeneration = 0
        private var loadingStartedAt: Date?
        private var loadingIncludesWordTimestamps = false
        private var isInBackground = false
        private var memoryPressureSource: DispatchSourceMemoryPressure?
        private var observers: [NSObjectProtocol] = []

        public func purge(reason: String) {
            let hadCached = cached != nil || loadingTask != nil
            loadingTask?.cancel()
            loadingTask = nil
            loadingStartedAt = nil
            cached = nil
            if hadCached {
                RealtimeLog.log("cohere", "models released reason=\(reason)")
            }
        }

        public func prewarm() async {
            installObserversIfNeeded()
            guard !isInBackground, cached == nil, loadingTask == nil,
                  await RecognitionModelStore.shared.isModelCached(.cohereTranscribe2Nano) else { return }
            RealtimeLog.log("cohere", "prewarm started")
            _ = try? await loadModels(includeWordTimestamps: false)
        }

        public func loadProgress() -> RealtimeModelLoadProgress? {
            guard cached == nil else { return nil }
            return RealtimeModelLoadProgress(
                startedAt: loadingStartedAt ?? Date(),
                estimatedDuration: Self.recordedLoadDuration()
            )
        }

        func loadedModels(includeWordTimestamps: Bool) async throws -> CoherePipeline.LoadedModels {
            let loaded = try await loadModels(includeWordTimestamps: includeWordTimestamps)
            guard !includeWordTimestamps, loaded.alignment != nil else {
                return loaded
            }
            return Self.modelsWithoutAlignment(from: loaded)
        }

        public func transcribeAudioFile(
            at url: URL,
            language: SourceLanguageOption = .auto,
            transcriptMode: CohereAsrConfig.TranscriptMode = .clean,
            includeWordTimestamps: Bool = false
        ) async throws -> CohereTranscriptionOutput {
            guard RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: language) else {
                throw CohereTranscribeError.unsupportedLanguage(language.primaryLabel)
            }

            let cohereLanguage = CohereTranscribeHelpers.cohereLanguageCode(for: language)
                .flatMap(CohereAsrConfig.Language.init(rawValue:))
            let models = try await loadedModels(includeWordTimestamps: includeWordTimestamps)
            try Task.checkCancellation()

            let samples = try Self.loadAudioSamples(from: url)
            guard !samples.isEmpty else {
                return CohereTranscriptionOutput(text: "")
            }
            try Task.checkCancellation()

            let chunking: CoherePipeline.ChunkingMode = cohereLanguage == nil ? .pauseAligned() : .automatic
            let result = try await CoherePipeline().transcribeLong(
                audio: samples,
                models: models,
                language: cohereLanguage,
                transcriptMode: transcriptMode,
                chunking: chunking,
                skipSilentWindows: true
            )
            try Task.checkCancellation()

            let normalizedText = CohereTranscribeHelpers.normalizeChineseScript(
                result.text.whitespaceTrimmed,
                sourceLanguage: language
            )
            let tokenConfidences = result.tokenTimings
            let timings = (result.wordTimings ?? []).enumerated().map { idx, item in
                let confidence = if let tokenConfidences, tokenConfidences.count == result.wordTimings?.count {
                    Double(tokenConfidences[idx].confidence)
                } else {
                    1.0
                }
                return RealtimeRecognitionTokenTiming(
                    token: item.word,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    confidence: confidence
                )
            }
            return CohereTranscriptionOutput(text: normalizedText, wordTimings: timings)
        }

        private func loadModels(includeWordTimestamps: Bool) async throws -> CoherePipeline.LoadedModels {
            installObserversIfNeeded()
            while true {
                if let cached, cached.includesWordTimestamps || !includeWordTimestamps {
                    return cached.models
                }
                guard let loadingTask else { break }
                if loadingIncludesWordTimestamps || !includeWordTimestamps {
                    return try await loadingTask.value
                }
                // Another caller, such as live captions, still needs this load; let it finish before loading more.
                _ = await loadingTask.result
                try Task.checkCancellation()
            }

            let wantWordTimestamps = includeWordTimestamps || (cached?.includesWordTimestamps ?? false)
            loadingIncludesWordTimestamps = wantWordTimestamps
            let startedAt = Date()
            loadingStartedAt = startedAt
            loadGeneration += 1
            let generation = loadGeneration
            let task = Task<CoherePipeline.LoadedModels, Error> {
                // Waiters resume once this task ends, so the state they look at must be settled in here.
                defer {
                    if generation == loadGeneration {
                        loadingTask = nil
                        loadingStartedAt = nil
                    }
                }
                guard await RecognitionModelStore.shared.isModelCached(.cohereTranscribe2Nano) else {
                    throw CohereTranscribeError.modelNotCached
                }
                try Task.checkCancellation()
                let modelDirectory = await RecognitionModelStore.shared.cohereModelDirectory()
                let loaded = try await CoherePipeline.loadModels(
                    encoderDir: modelDirectory,
                    decoderDir: modelDirectory,
                    vocabDir: modelDirectory,
                    model: .transcribe2Nano,
                    encoderComputeUnits: .cpuAndNeuralEngine,
                    decoderComputeUnits: .cpuAndNeuralEngine,
                    wordTimestamps: wantWordTimestamps,
                    alignmentComputeUnits: .cpuAndNeuralEngine
                )
                let duration = Date().timeIntervalSince(startedAt)
                Self.recordLoadDuration(duration)
                // A purge cancels the load; its result still serves this caller but is not kept.
                if !Task.isCancelled, !isInBackground, generation == loadGeneration {
                    cached = CachedModels(models: loaded, includesWordTimestamps: wantWordTimestamps)
                }
                RealtimeLog.log(
                    "cohere",
                    "models loaded wordTimestamps=\(wantWordTimestamps) loadMs=\(Int(duration * 1000))"
                )
                return loaded
            }
            loadingTask = task
            do {
                return try await task.value
            } catch {
                if !error.isCancellation {
                    RealtimeLog.warn("cohere", "models failed to load error=\(error.logSummary)")
                }
                throw error
            }
        }

        private static func modelsWithoutAlignment(from models: CoherePipeline.LoadedModels) -> CoherePipeline.LoadedModels {
            CoherePipeline.LoadedModels(
                encoder: models.encoder,
                decoder: models.decoder,
                vocabulary: models.vocabulary,
                decoderVariant: models.decoderVariant,
                cacheLength: models.cacheLength,
                cacheDataType: models.cacheDataType,
                encoderComputeUnits: models.encoderComputeUnits,
                decoderComputeUnits: models.decoderComputeUnits,
                model: models.model,
                numDecoderLayers: models.numDecoderLayers,
                numKVHeads: models.numKVHeads,
                headDim: models.headDim,
                alignment: nil
            )
        }

        private static func recordedLoadDuration() -> TimeInterval? {
            let value = UserDefaults.standard.double(forKey: loadDurationKey)
            return value > 0 ? value : nil
        }

        private static func recordLoadDuration(_ duration: TimeInterval) {
            guard duration > 0 else { return }
            UserDefaults.standard.set(duration, forKey: loadDurationKey)
        }

        private func setInBackground(_ isInBackground: Bool) {
            self.isInBackground = isInBackground
            if isInBackground {
                purge(reason: "background")
            }
        }

        private func installObserversIfNeeded() {
            guard memoryPressureSource == nil else { return }
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
            source.setEventHandler { [weak self] in
                Task { await self?.purge(reason: "memoryPressure") }
            }
            source.resume()
            memoryPressureSource = source
            #if os(iOS)
                let center = NotificationCenter.default
                observers = [
                    center.addObserver(
                        forName: UIApplication.didEnterBackgroundNotification,
                        object: nil,
                        queue: nil
                    ) { [weak self] _ in
                        Task { await self?.setInBackground(true) }
                    },
                    center.addObserver(
                        forName: UIApplication.willEnterForegroundNotification,
                        object: nil,
                        queue: nil
                    ) { [weak self] _ in
                        Task { await self?.setInBackground(false) }
                    },
                ]
            #endif
        }

        private static func loadAudioSamples(from url: URL) throws -> [Float] {
            guard let converter = RealtimePCMBufferConverter(
                sampleRate: Double(CohereAsrConfig.sampleRate),
                channels: 1,
                commonFormat: .pcmFormatFloat32
            ) else {
                throw CohereTranscribeError.audioUnreadable
            }
            let audioFile = try AVAudioFile(forReading: url)
            let sampleRateRatio = Double(CohereAsrConfig.sampleRate) / audioFile.processingFormat.sampleRate
            var samples: [Float] = []
            samples.reserveCapacity(max(0, Int((Double(audioFile.length) * sampleRateRatio).rounded(.up))))
            while audioFile.framePosition < audioFile.length {
                try Task.checkCancellation()
                let frameCount = min(readFrameCapacity, AVAudioFrameCount(audioFile.length - audioFile.framePosition))
                guard let inputBuffer = AVAudioPCMBuffer(
                    pcmFormat: audioFile.processingFormat,
                    frameCapacity: frameCount
                ) else {
                    throw CohereTranscribeError.audioUnreadable
                }
                try audioFile.read(into: inputBuffer, frameCount: frameCount)
                guard inputBuffer.frameLength > 0 else { break }
                guard let converted = converter.pcmBuffer(from: inputBuffer),
                      let channelData = converted.floatChannelData
                else {
                    throw CohereTranscribeError.audioUnreadable
                }
                samples.append(contentsOf: UnsafeBufferPointer(start: channelData[0], count: Int(converted.frameLength)))
            }
            return samples
        }
    }
#endif
