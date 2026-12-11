#if arch(arm64) && canImport(FluidAudio)
    import AVFoundation
    import FluidAudio
    import Foundation

    public enum RealtimeHistoryCohereProgress: Equatable, Sendable {
        case downloading(fraction: Double)
        case loadingModel
        case preparingAudio
        case transcribing
        case translating(completed: Int, total: Int, segments: [RealtimeHistoryTrackSegment])
    }

    public enum RealtimeHistoryCohereReconstructorError: LocalizedError, Equatable {
        case recordingUnavailable
        case speechNotRecognized
        case unsupportedLanguage

        public var errorDescription: String? {
            switch self {
            case .recordingUnavailable:
                return String(localized: "No recording is available for the selected audio source.")
            case .speechNotRecognized:
                return String(localized: "No speech was recognized in the selected recording.")
            case .unsupportedLanguage:
                return String(localized: "This history language pair cannot be translated.")
            }
        }
    }

    public actor RealtimeHistoryCohereReconstructor {
        public static let shared = RealtimeHistoryCohereReconstructor()
        public static let modelID = RecognitionModelDescriptor.cohereTranscribe2Nano.id
        public static let modelDisplayName = RecognitionModelDescriptor.cohereTranscribe2Nano.title
        public static let modelSizeDisplayName = RecognitionModelDescriptor.cohereTranscribe2Nano.sizeDisplayName

        private var activeRequestID: UUID?
        public private(set) var currentProgress: RealtimeHistoryCohereProgress?

        public func progress(for requestID: UUID) -> RealtimeHistoryCohereProgress? {
            activeRequestID == requestID ? currentProgress : nil
        }

        public func ensureModelAvailable(
            progress: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void = { _ in }
        ) async throws {
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            guard !(await RecognitionModelStore.shared.isModelCached(model)) else { return }

            await reportProgress(.downloading(fraction: 0), callback: progress)
            let progressTask = Task {
                while !Task.isCancelled {
                    if let fraction = await RecognitionModelStore.shared.downloadProgress(for: model) {
                        await self.reportProgress(.downloading(fraction: fraction), callback: progress)
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { progressTask.cancel() }
            _ = try await RecognitionModelStore.shared.downloadModel(model)
        }

        public func recognizeImportedAudio(
            at url: URL,
            sourceLanguage: SourceLanguageOption = .auto,
            progress: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void = { _ in }
        ) async throws -> (segments: [RealtimeRecognitionSegment], tokenTimings: [RealtimeRecognitionTokenTiming]) {
            defer { currentProgress = nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            try await ensureModelAvailable(progress: progress)
            try Task.checkCancellation()

            await reportProgress(.loadingModel, callback: progress)
            let audioFile = try AVAudioFile(forReading: url)
            let duration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
            await reportProgress(.transcribing, callback: progress)

            let output = try await CohereTranscribeService.shared.transcribeAudioFile(
                at: url,
                language: sourceLanguage,
                transcriptMode: .clean,
                includeWordTimestamps: true
            )
            let segments = CohereTranscribeHelpers.segments(from: output, fallbackDuration: duration)
            guard !segments.isEmpty else {
                throw RealtimeHistoryCohereReconstructorError.speechNotRecognized
            }
            return (segments, output.wordTimings)
        }

        public func reconstruct(
            session: RealtimeHistorySession,
            source: RealtimeHistoryAudioSource,
            progress: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void
        ) async throws -> RealtimeHistoryTrack {
            activeRequestID = session.requestID
            defer {
                activeRequestID = nil
                currentProgress = nil
            }
            guard let recording = session.audioRecordings.first(where: {
                $0.source == source && $0.hasPlayableAudio
            }) else {
                throw RealtimeHistoryCohereReconstructorError.recordingUnavailable
            }

            guard let sourceLanguage = SourceLanguageOption.realtimeOption(englishName: session.sourceLanguage),
                  let targetLanguage = TargetLanguageOption.realtimeOption(englishName: session.targetLanguage),
                  RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: sourceLanguage)
            else {
                throw RealtimeHistoryCohereReconstructorError.unsupportedLanguage
            }

            try await ensureModelAvailable(progress: progress)
            try Task.checkCancellation()

            await reportProgress(.preparingAudio, callback: progress)
            let audioURL = try await RealtimeHistoryAudioTimeline.makeTemporaryPCMFile(for: recording)
            defer { try? FileManager.default.removeItem(at: audioURL) }
            try Task.checkCancellation()

            await reportProgress(.loadingModel, callback: progress)
            let duration = RealtimeHistoryAudioTimeline.duration(for: recording)
            await reportProgress(.transcribing, callback: progress)

            let output = try await CohereTranscribeService.shared.transcribeAudioFile(
                at: audioURL,
                language: sourceLanguage,
                transcriptMode: .clean,
                includeWordTimestamps: true
            )
            let recognized = CohereTranscribeHelpers.segments(from: output, fallbackDuration: duration)
            guard !recognized.isEmpty else {
                throw RealtimeHistoryCohereReconstructorError.speechNotRecognized
            }

            return try await translateAndBuildTrack(
                recognized: recognized,
                context: TrackTranslationContext(
                    source: source,
                    duration: duration,
                    sourceLanguage: sourceLanguage,
                    targetLanguage: targetLanguage
                ),
                progress: progress
            )
        }

        private struct TrackTranslationContext {
            let source: RealtimeHistoryAudioSource
            let duration: TimeInterval
            let sourceLanguage: SourceLanguageOption
            let targetLanguage: TargetLanguageOption
        }

        private func translateAndBuildTrack(
            recognized: [RealtimeRecognitionSegment],
            context: TrackTranslationContext,
            progress: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void
        ) async throws -> RealtimeHistoryTrack {
            let previewSegments = recognized.map {
                RealtimeHistoryTrackSegment(
                    id: $0.id,
                    offset: $0.startOffset,
                    duration: max(0.5, $0.endOffset - $0.startOffset),
                    sourceText: $0.text,
                    relation: .sourceOnly
                )
            }
            await reportProgress(
                .translating(completed: 0, total: recognized.count, segments: previewSegments),
                callback: progress
            )

            let transcriptSegments = recognized.map {
                RealtimeHistoryTranscriptSegment(
                    id: $0.id,
                    source: context.source,
                    offset: $0.startOffset,
                    duration: max(0.5, $0.endOffset - $0.startOffset),
                    text: $0.text
                )
            }
            let translated = try await translateSegments(
                transcriptSegments,
                recognized: recognized,
                previewSegments: previewSegments,
                context: context,
                progress: progress
            )
            return Self.makeTrack(from: translated, source: context.source, duration: context.duration)
        }

        private func translateSegments(
            _ transcriptSegments: [RealtimeHistoryTranscriptSegment],
            recognized: [RealtimeRecognitionSegment],
            previewSegments: [RealtimeHistoryTrackSegment],
            context: TrackTranslationContext,
            progress: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void
        ) async throws -> [RealtimeHistoryTranscriptSegment] {
            try await RealtimeHistoryAudioPostProcessor.translateTranscriptSegments(
                transcriptSegments,
                sourceLanguage: context.sourceLanguage,
                targetLanguage: context.targetLanguage,
                translateText: { text in
                    let result = try await AppleTranslationService.shared.translateRealtimeSentencesWithInstalledLanguages(
                        text: text,
                        source: context.sourceLanguage.localeLanguage,
                        target: context.targetLanguage.localeLanguage
                    )
                    return try result.response.get()
                },
                onSegmentTranslated: { segment in
                    let completed = recognized.firstIndex(where: { $0.id == segment.id }).map { $0 + 1 } ?? 0
                    await self.reportProgress(
                        .translating(completed: completed, total: recognized.count, segments: previewSegments),
                        callback: progress
                    )
                }
            )
        }

        private static func makeTrack(
            from translated: [RealtimeHistoryTranscriptSegment],
            source: RealtimeHistoryAudioSource,
            duration: TimeInterval
        ) -> RealtimeHistoryTrack {
            RealtimeHistoryTrack(
                audioSource: source,
                startedOffset: 0,
                endedOffset: duration,
                recognitionModelID: modelID,
                recognitionModelDisplayName: modelDisplayName,
                translationProviderID: ModelConfig.appleTranslateID,
                translationProviderDisplayName: ModelConfig.appleTranslate.displayName,
                segments: translated.map {
                    RealtimeHistoryTrackSegment(
                        id: $0.id,
                        offset: $0.offset,
                        duration: $0.duration,
                        sourceText: $0.text,
                        translatedText: $0.translatedText,
                        relation: $0.translatedText.isEmpty ? .sourceOnly : .paired
                    )
                },
                updatedAt: Date()
            )
        }

        private func reportProgress(
            _ progress: RealtimeHistoryCohereProgress,
            callback: @escaping @MainActor @Sendable (RealtimeHistoryCohereProgress) -> Void
        ) async {
            currentProgress = progress
            await callback(progress)
        }
    }
#endif
