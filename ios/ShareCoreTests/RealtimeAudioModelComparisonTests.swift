#if os(macOS) && arch(arm64) && canImport(FluidAudio) && canImport(MLXAudioCore) && canImport(MLXAudioSTT)
    import FluidAudio
    import Foundation
    @testable import ShareCore
    import Speech
    import Testing

    @Suite("Realtime audio model comparison")
    struct RealtimeAudioModelComparisonTests {
        @Test("Writes original transcripts for cached recognition models")
        func writesOriginalTranscripts() async throws {
            guard Self.environmentValue("RUN_REALTIME_AUDIO_MODEL_COMPARISON") == "1" else { return }
            let inputPath = try #require(Self.environmentValue("REALTIME_AUDIO_FIXTURE_PATH"))
            let outputPath = try #require(Self.environmentValue("REALTIME_AUDIO_BENCHMARK_OUTPUT_DIR"))
            let sourceLanguage = SourceLanguageOption(
                rawValue: Self.environmentValue("REALTIME_AUDIO_SOURCE_LANGUAGE")
                    ?? SourceLanguageOption.englishUnitedStates.rawValue
            ) ?? .englishUnitedStates
            let inputURL = URL(fileURLWithPath: inputPath)
            let outputURL = URL(fileURLWithPath: outputPath, isDirectory: true)
            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

            var summary = [
                "input=\(inputURL.path)",
                "source_language=\(sourceLanguage.rawValue)",
                "",
            ]

            for model in comparisonModels {
                let startedAt = Date()
                do {
                    let text: String
                    if model.runtime == .mossOffline {
                        let segments = try await RealtimeHistoryMOSSReconstructor.shared
                            .recognizeImportedAudio(at: inputURL) { _ in }
                        text = segments.map(\.text).joined(separator: "\n")
                    } else {
                        if model.runtime != .appleSpeech,
                           !(await RecognitionModelStore.shared.isModelCached(model))
                        {
                            _ = try await RecognitionModelStore.shared.downloadModel(model)
                        }
                        text = try await Self.transcript(of: inputURL, model: model, language: sourceLanguage)
                    }
                    try text
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .appending("\n")
                        .write(
                            to: outputURL.appendingPathComponent("\(model.id).txt"),
                            atomically: true,
                            encoding: .utf8
                        )
                    summary.append("\(model.id)\tok\t\(Int(Date().timeIntervalSince(startedAt)))s")
                } catch {
                    summary.append("\(model.id)\tfailed\t\(error.localizedDescription)")
                }
            }

            try summary.joined(separator: "\n")
                .appending("\n")
                .write(
                    to: outputURL.appendingPathComponent("summary.tsv"),
                    atomically: true,
                    encoding: .utf8
                )
        }

        private static func transcript(
            of url: URL,
            model: RecognitionModelDescriptor,
            language: SourceLanguageOption
        ) async throws -> String {
            guard model.runtime == .appleSpeech else {
                return try await CohereTranscribeService.shared.transcribeAudioFile(
                    at: url,
                    language: language,
                    transcriptMode: .clean,
                    includeWordTimestamps: false
                ).text
            }
            let recognizer = try #require(SFSpeechRecognizer(locale: Locale(identifier: language.rawValue)))
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.shouldReportPartialResults = false
            return try await withCheckedThrowingContinuation { continuation in
                var isFinished = false
                recognizer.recognitionTask(with: request) { result, error in
                    guard !isFinished else { return }
                    if let result, result.isFinal {
                        isFinished = true
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    } else if let error {
                        isFinished = true
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        private var comparisonModels: [RecognitionModelDescriptor] {
            let models: [RecognitionModelDescriptor] = [
                .appleSpeech,
                .cohereTranscribe2Nano,
                .mossTranscribeDiarize,
            ]
            guard let rawModelIDs = Self.environmentValue("REALTIME_AUDIO_MODEL_IDS") else {
                return models
            }
            let modelIDs = Set(rawModelIDs.split(separator: ",").map(String.init))
            return models.filter { modelIDs.contains($0.id) }
        }

        private static func environmentValue(_ key: String) -> String? {
            let environment = ProcessInfo.processInfo.environment
            return environment[key] ?? environment["TEST_RUNNER_\(key)"]
        }
    }
#endif
