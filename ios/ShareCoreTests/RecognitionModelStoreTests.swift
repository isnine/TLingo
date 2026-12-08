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
        let fluidAudioModels = [
            RecognitionModelDescriptor.parakeetEOU320,
            .parakeetEOU1280,
            .nemotronStreaming560,
            .nemotronStreaming1120,
            .nemotronStreaming2240,
            .nemotronMultilingual2240,
            .confuciusR2T2,
        ]
        #if os(macOS)
            #expect(RecognitionModelStore.availableModels == [.appleSpeech] + fluidAudioModels)
        #else
            #expect(RecognitionModelStore.availableModels == [
                .appleSpeech,
                .parakeetEOU320,
                .nemotronStreaming1120,
                .nemotronMultilingual2240,
            ])
        #endif
        #expect(RecognitionModelStore.selectableModels == [.appleSpeech] + fluidAudioModels)
        #expect(RecognitionModelStore.knownModels == [
            .appleSpeech,
            .mossTranscribeDiarize,
            .parakeetEOU320,
            .parakeetEOU1280,
            .nemotronStreaming560,
            .nemotronStreaming1120,
            .nemotronStreaming2240,
            .nemotronMultilingual2240,
            .confuciusR2T2,
        ])
        #expect(RecognitionModelStore.localModels == [.appleSpeech])
        #expect(RecognitionModelStore.descriptor(for: .appleSpeech) == .appleSpeech)
        #expect(RecognitionModelStore.experimentalModels == fluidAudioModels)
        let downloadable: [RecognitionModelDescriptor] = [
            .parakeetEOU320,
            .parakeetEOU1280,
            .nemotronStreaming560,
            .nemotronStreaming1120,
            .nemotronStreaming2240,
            .nemotronMultilingual2240,
        ]
        for model in downloadable {
            #expect(model.download != nil, "\(model.id)")
        }
        #expect(
            RecognitionModelStore.isSelectable(.nemotronStreaming1120) ==
                RecognitionModelStore.isFluidAudioRuntimeAvailable
        )
    }

    @Test("Matches source languages by exact code and base language")
    func matchesSourceLanguagesByExactCodeAndBaseLanguage() {
        #expect(RecognitionModelDescriptor.parakeetEOU320.supports(sourceLanguage: .englishUnitedStates))
        #expect(makeDirectModel(supportedLanguageIDs: ["pt"]).supports(sourceLanguage: .portugueseBrazil))
    }

    @Test("Rejects unsupported source languages but does not narrow system model languages")
    func rejectsUnsupportedSourceLanguages() {
        #expect(!RecognitionModelDescriptor.parakeetEOU320.supports(sourceLanguage: .simplifiedChinese))
        #expect(!RecognitionModelDescriptor.nemotronStreaming560.supports(sourceLanguage: .simplifiedChinese))
        #expect(RecognitionModelDescriptor.nemotronMultilingual2240.supports(sourceLanguage: .simplifiedChinese))
        #expect(RecognitionModelDescriptor.appleSpeech.supports(sourceLanguage: .japanese))
    }

    @Test("Describes single language models by language")
    func describesSingleLanguageModelsByLanguage() {
        let languageName = Locale.current.localizedString(forIdentifier: "en") ?? "en"
        #expect(RecognitionModelDescriptor.parakeetEOU320.languageSummary == String(localized: "\(languageName) only"))
    }

    @Test("Treats built-in models as cached")
    func treatsBuiltInModelsAsCached() async throws {
        try await withStore { store in
            #expect(await store.isModelCached(.appleSpeech))
            #expect(await store.cachedModels(from: [.appleSpeech, .nemotronStreaming1120]) == [.appleSpeech])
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
            let model = RecognitionModelDescriptor.nemotronStreaming1120
            let modelDirectory = await store.cachedModelURL(for: model)
            try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
            try Data("nemo".utf8).write(to: modelDirectory.appendingPathComponent("artifact"))

            #expect(!(await store.isModelCached(model)))
        }
    }

    @Test("Rejects incomplete compiled FluidAudio models")
    func rejectsIncompleteCompiledFluidAudioModels() async throws {
        try await withStore { store in
            let modelDirectory = await store.cachedModelURL(for: .nemotronStreaming1120)
                .appendingPathComponent("nemotron-streaming/1120ms", isDirectory: true)
            try writeCompiledModels(
                [
                    "preprocessor.mlmodelc",
                    "encoder/encoder_int8.mlmodelc",
                    "decoder.mlmodelc",
                    "joint.mlmodelc",
                    "decoder_joint.mlmodelc",
                ],
                in: modelDirectory
            )

            #expect(await store.isModelCached(.nemotronStreaming1120))
            let weightURL = modelDirectory.appendingPathComponent("decoder_joint.mlmodelc/weights/weight.bin")
            let partialURL = weightURL.appendingPathExtension("partial")
            try FileManager.default.moveItem(at: weightURL, to: partialURL)
            #expect(!(await store.isModelCached(.nemotronStreaming1120)))
            try FileManager.default.removeItem(at: partialURL)
            #expect(!(await store.isModelCached(.nemotronStreaming1120)))
        }
    }

    @Test("Detects cached multilingual Nemotron variant")
    func detectsCachedMultilingualNemotronVariant() async throws {
        try await withStore { store in
            let model = RecognitionModelDescriptor.nemotronMultilingual2240
            let modelDirectory = await store.cachedModelURL(for: model)
                .appendingPathComponent("nemotron-multilingual/multilingual/2240ms", isDirectory: true)
            try writeCompiledModels(
                ["preprocessor", "encoder", "decoder", "joint"].map { "\($0).mlmodelc" },
                in: modelDirectory
            )

            #expect(await store.isModelCached(model))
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
