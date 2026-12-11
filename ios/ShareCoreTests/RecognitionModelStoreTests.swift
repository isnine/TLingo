//
//  RecognitionModelStoreTests.swift
//  ShareCoreTests
//

import Foundation
@testable import ShareCore
import Testing

@Suite("RecognitionModelStore")
struct RecognitionModelStoreTests {
    @Test("Defines local and experimental recognition models")
    func definesLocalAndExperimentalRecognitionModels() {
        #expect(RecognitionModelStore.availableModels == [
            .appleSpeech,
            .cohereTranscribe2Nano,
        ])
        #expect(RecognitionModelStore.selectableModels == [
            .appleSpeech,
            .cohereTranscribe2Nano,
        ])
        #expect(RecognitionModelStore.knownModels == [
            .appleSpeech,
            .cohereTranscribe2Nano,
            .mossTranscribeDiarize,
            .geminiTranscribeLive,
        ])
        #expect(RecognitionModelStore.localModels == [.appleSpeech])
        #expect(RecognitionModelStore.descriptor(for: .appleSpeech) == .appleSpeech)
        #expect(RecognitionModelStore.experimentalModels == [.cohereTranscribe2Nano])
        #expect(RecognitionModelDescriptor.cohereTranscribe2Nano.download != nil)
        #expect(
            RecognitionModelStore.isSelectable(.cohereTranscribe2Nano) ==
                RecognitionModelStore.isFluidAudioRuntimeAvailable
        )
    }

    @Test("Matches source languages by exact code and base language")
    func matchesSourceLanguagesByExactCodeAndBaseLanguage() {
        #expect(RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: .englishUnitedStates))
        #expect(makeDirectModel(supportedLanguageIDs: ["pt"]).supports(sourceLanguage: .portugueseBrazil))
    }

    @Test("Rejects unsupported source languages but does not narrow system model languages")
    func rejectsUnsupportedSourceLanguages() {
        #expect(!RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: .russian))
        #expect(RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: .simplifiedChinese))
        #expect(RecognitionModelDescriptor.appleSpeech.supports(sourceLanguage: .japanese))
    }

    @Test("Describes single language models by language")
    func describesSingleLanguageModelsByLanguage() {
        let single = makeDirectModel(supportedLanguageIDs: ["en"])
        let languageName = Locale.current.localizedString(forIdentifier: "en") ?? "en"
        #expect(single.languageSummary == String(localized: "\(languageName) only"))
    }

    @Test("Treats built-in models as cached")
    func treatsBuiltInModelsAsCached() async throws {
        try await withStore { store in
            #expect(await store.isModelCached(.appleSpeech))
            #expect(await store.cachedModels(from: [.appleSpeech, .cohereTranscribe2Nano]) == [.appleSpeech])
            await #expect(throws: RecognitionModelStoreError.missingDownload("apple-speech")) {
                _ = try await store.downloadModel(.appleSpeech)
            }
        }
    }

    @Test("Deletes cached downloadable artifacts")
    func deletesCachedDownloadableArtifacts() async throws {
        try await withStore { store in
            let model = makeDirectModel()
            let modelDirectory = await store.cachedModelURL(for: model)
            try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
            try Data("model".utf8).write(to: modelDirectory.appendingPathComponent("artifact"))

            #expect(await store.isModelCached(model))
            #expect(await store.cachedModels(from: [model]) == [model])
            try await store.deleteModel(model)
            #expect(!(await store.isModelCached(model)))
            #expect(await store.cachedModels(from: [model]).isEmpty)
        }
    }

    @Test("Ignores direct artifacts for FluidAudio models")
    func ignoresDirectArtifactsForFluidAudioModels() async throws {
        try await withStore { store in
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            let modelDirectory = await store.cachedModelURL(for: model)
            try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
            try Data("cohere".utf8).write(to: modelDirectory.appendingPathComponent("artifact"))

            #expect(!(await store.isModelCached(model)))
        }
    }

    @Test("Rejects direct downloads with checksum mismatch")
    func rejectsDirectDownloadsWithChecksumMismatch() async throws {
        try await withStore { store in
            let sourceURL = try writeSource()
            defer { try? FileManager.default.removeItem(at: sourceURL) }
            let model = makeDirectModel(sourceURL: sourceURL, sha256: String(repeating: "0", count: 64))

            do {
                _ = try await store.downloadModel(model)
                Issue.record("Expected checksum mismatch")
            } catch let error as RecognitionModelStoreError {
                if case .checksumMismatch = error {
                    #expect(true)
                } else {
                    Issue.record("Unexpected store error: \(error)")
                }
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            let status = await store.downloadStatus(for: model)
            #expect(status?.phase == .failed)
            #expect(status?.errorMessage?.isEmpty == false)
            #expect(await store.downloadProgress(for: model) == nil)
        }
    }

    @Test("Shares concurrent downloads for one model")
    func sharesConcurrentDownloadsForOneModel() async throws {
        try await withStore { store in
            let sourceURL = try writeSource()
            defer { try? FileManager.default.removeItem(at: sourceURL) }
            let model = makeDirectModel(
                sourceURL: sourceURL,
                sha256: "9372c470eeadd5ecd9c3c74c2b3cb633f8e2f2fad799250a0f70d652b6b825e4"
            )

            async let first = store.downloadModel(model)
            async let second = store.downloadModel(model)
            let urls = try await [first, second]

            #expect(urls[0] == urls[1])
            #expect(await store.isModelCached(model))
            #expect(await store.downloadStatus(for: model)?.phase == .completed)
            #expect(await store.downloadProgress(for: model) == nil)
        }
    }

    @Test("Registers Cohere Transcribe 2 Nano as a selectable realtime and offline model")
    func registersCohereTranscribe2NanoAsSelectable() {
        let model = RecognitionModelDescriptor.cohereTranscribe2Nano
        #expect(RecognitionModelStore.knownModels.contains(model))
        #expect(RecognitionModelStore.selectableModels.contains(model))
        #expect(!model.isOfflineOnly)
        #expect(RecognitionModelStore.isSelectable(model) == RecognitionModelStore.isFluidAudioRuntimeAvailable)
        #expect(RecognitionModelStore.isRuntimeSupported(model) == RecognitionModelStore.isFluidAudioRuntimeAvailable)
    }

    @Test("Maps retired Parakeet, Nemotron, and Confucius IDs back to Apple Speech")
    func mapsRetiredModelsToDefault() {
        for retiredID in [
            "parakeet-eou-320ms",
            "parakeet-eou-1280ms",
            "parakeet-unified-en-1120ms",
            "nemotron-streaming-560ms",
            "nemotron-streaming-1120ms",
            "nemotron-streaming-2240ms",
            "nemotron-multilingual-2240ms",
            "confucius4-r2t2-8bit",
        ] {
            #expect(
                RecognitionModelStore.selectableDescriptor(forModelID: retiredID) == .appleSpeech,
                "\(retiredID)"
            )
        }
    }

    @Test("Supports all 14 Cohere Transcribe 2 Nano languages and rejects unsupported ones")
    func supportsCohere14Languages() {
        let model = RecognitionModelDescriptor.cohereTranscribe2Nano
        let supportedOptions: [SourceLanguageOption] = [
            .auto,
            .english,
            .englishUnitedStates,
            .englishUnitedKingdom,
            .french,
            .german,
            .spanish,
            .italian,
            .portugueseBrazil,
            .dutch,
            .polish,
            .arabic,
            .japanese,
            .simplifiedChinese,
            .traditionalChinese,
            .vietnamese,
            .korean,
        ]
        for option in supportedOptions {
            #expect(model.supports(sourceLanguage: option), "Expected support for \(option.rawValue)")
        }
        #expect(model.supports(languageID: "el"))
        #expect(!model.supports(sourceLanguage: .russian))
        #expect(!model.supports(languageID: "ru"))
    }

    @Test("Detects cached Cohere Transcribe 2 Nano artifacts and rejects incomplete ones")
    func detectsCachedCohereTranscribe2NanoArtifacts() async throws {
        try await withStore { store in
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            let modelDirectory = await store.cachedModelURL(for: model)
                .appendingPathComponent("cohere-transcribe-2.0-nano/q8", isDirectory: true)
            let compiledArtifacts = [
                "cohere_encoder_v3.mlmodelc",
                "cohere_decoder_cache_external_v4.mlmodelc",
                "cohere_alignment_head.mlmodelc",
            ]
            for artifact in compiledArtifacts {
                try writeCompiledModel(at: modelDirectory.appendingPathComponent(artifact, isDirectory: true))
            }
            let vocabURL = modelDirectory.appendingPathComponent("vocab.json")
            let alignmentTokenizerURL = modelDirectory.appendingPathComponent("alignment_tokenizer.json")
            try Data("{}".utf8).write(to: vocabURL)
            try Data("{}".utf8).write(to: alignmentTokenizerURL)

            #expect(await store.isModelCached(model))
            #expect(await store.cohereModelDirectory() == modelDirectory)
            #expect(await store.downloadSource(for: model) == .huggingFace)

            let partialURL = alignmentTokenizerURL.appendingPathExtension("partial")
            try FileManager.default.moveItem(at: alignmentTokenizerURL, to: partialURL)
            #expect(!(await store.isModelCached(model)))

            try FileManager.default.removeItem(at: partialURL)
            #expect(!(await store.isModelCached(model)))
        }
    }

    /// Runs `body` with a store over a throwaway cache directory.
    private func withStore(_ body: (RecognitionModelStore) async throws -> Void) async throws {
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cacheURL) }
        try await body(RecognitionModelStore(cacheDirectory: cacheURL))
    }

    /// Writes a temporary source file holding `model`, the bytes the direct download fixtures hash.
    private func writeSource() throws -> URL {
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("model".utf8).write(to: sourceURL)
        return sourceURL
    }

    /// Writes compiled model bundles plus tokenizer and metadata files into `modelDirectory`.
    private func writeCompiledModels(_ artifacts: [String], in modelDirectory: URL) throws {
        for artifact in artifacts {
            try writeCompiledModel(at: modelDirectory.appendingPathComponent(artifact, isDirectory: true))
        }
        try Data("{}".utf8).write(to: modelDirectory.appendingPathComponent("tokenizer.json"))
        try Data("{}".utf8).write(to: modelDirectory.appendingPathComponent("metadata.json"))
    }

    private func writeCompiledModel(at directory: URL) throws {
        let weightsDirectory = directory.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weightsDirectory, withIntermediateDirectories: true)
        try Data("mil".utf8).write(to: directory.appendingPathComponent("model.mil"))
        try Data("ml".utf8).write(to: directory.appendingPathComponent("coremldata.bin"))
        try Data("w".utf8).write(to: weightsDirectory.appendingPathComponent("weight.bin"))
    }

    private func makeDirectModel(
        sourceURL: URL = URL(fileURLWithPath: "/tmp/model"),
        sha256: String = String(repeating: "0", count: 64),
        supportedLanguageIDs: [String] = ["en"]
    ) -> RecognitionModelDescriptor {
        RecognitionModelDescriptor(
            id: "direct-test-model",
            title: "Direct Test Model",
            subtitle: "Direct artifact fixture",
            runtime: .coreML,
            supportedPlatforms: [.iOS, .macOS],
            supportedLanguageIDs: supportedLanguageIDs,
            sampleRate: 16000,
            sizeDisplayName: "1 B",
            download: .directFile(
                RecognitionModelDirectDownload(url: sourceURL, sha256: sha256)
            ),
            license: nil
        )
    }
}
