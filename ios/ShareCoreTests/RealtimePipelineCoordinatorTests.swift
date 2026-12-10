import AVFoundation
import Foundation
import Testing

@testable import ShareCore

#if os(macOS)
    private let gib: UInt64 = 1024 * 1024 * 1024

    private func lane(
        _ model: RecognitionModelDescriptor,
        _ provider: RealtimeTranslationProvider
    ) -> RealtimeLaneConfiguration {
        RealtimeLaneConfiguration(recognitionModelID: model.id, translationProvider: provider)
    }

    @MainActor
    private func makeRuntime(
        _ configuration: RealtimeLaneConfiguration,
        target: TargetLanguageOption = .simplifiedChinese,
        audioSource: RealtimeHistoryAudioSource? = nil,
        displayMode: @escaping () -> RealtimeCaptionDisplayMode = { .bilingual },
        now: @escaping () -> Date = Date.init,
        elapsed: TimeInterval,
        translationExecutor: ((RealtimeTextTranslationRequest) async throws -> ModelExecutionResult)? = nil
    ) -> RealtimeLaneRuntime {
        RealtimeLaneRuntime(
            configuration: configuration,
            sourceLanguage: .english,
            targetLanguage: target,
            audioSource: audioSource,
            startedOffset: 0,
            displayMode: displayMode,
            elapsed: { elapsed },
            now: now,
            translationExecutor: translationExecutor
        )
    }

    private func translation(
        _ request: RealtimeTextTranslationRequest,
        _ text: String,
        duration: TimeInterval
    ) -> ModelExecutionResult {
        ModelExecutionResult(
            modelID: request.provider.modelID,
            duration: duration,
            response: .success(text),
            sentencePairs: [SentencePair(original: request.translationText, translation: text)]
        )
    }

    private func finalResult(_ text: String, at offset: TimeInterval) -> RealtimeRecognitionResult {
        RealtimeRecognitionResult(text: text, confidence: 0.9, state: .final, audioOffset: offset)
    }

    private func monoBuffer(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        return buffer
    }

    private func withLaneDefaults(
        _ body: (UserDefaults, () -> (configurations: [RealtimeLaneConfiguration], primaryLaneID: UUID)) throws -> Void
    ) throws {
        let suiteName = "RealtimePipelineCoordinatorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults) {
            RealtimeLaneConfigurationPersistence.load(
                defaults: defaults,
                fallbackRecognitionModelID: RecognitionModelDescriptor.appleSpeech.id,
                fallbackTranslationProvider: .appleTranslator
            )
        }
    }

    private func save(_ lanes: [RealtimeLaneConfiguration], primary: UUID, to defaults: UserDefaults) {
        RealtimeLaneConfigurationPersistence.save(
            configurations: lanes,
            primaryLaneID: primary,
            defaults: defaults
        )
    }

    private func blocker(
        _ lanes: [RealtimeLaneConfiguration],
        imported: Bool = false,
        pressure: RealtimeMemoryPressureLevel = .normal,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> RealtimeStartBlocker? {
        RealtimeSessionStore.startConfigurationBlocker(
            configurations: lanes,
            hasImportedAudio: imported,
            memoryPressureLevel: pressure,
            physicalMemory: memory
        )
    }

    private let tooManyLanes = RealtimeTranslationProvider.allCases.map { lane(.appleSpeech, $0) }
        + [lane(.parakeetEOU320, .appleTranslator)]
    private let mossAndParakeet = [
        lane(.mossTranscribeDiarize, .transcriptionOnly),
        lane(.parakeetEOU320, .appleTranslator),
    ]
    private let nemotronAndParakeet = [
        lane(.nemotronStreaming1120, .appleTranslator),
        lane(.parakeetEOU320, .appleTranslator),
    ]
    private var missingPackError: NSError {
        NSError(
            domain: "TranslationErrorDomain",
            code: 16,
            userInfo: [NSLocalizedDescriptionKey: "TranslationError.notInstalled"]
        )
    }

    @Suite("Realtime pipeline coordinator")
    struct RealtimePipelineCoordinatorTests {
        @MainActor
        @Test("Switching live caption modes preserves text and avoids translation work")
        func switchesLiveCaptionModesWithoutRetranslation() async {
            var mode = RealtimeCaptionDisplayMode.bilingual
            var requestCount = 0
            let runtime = makeRuntime(
                lane(.appleSpeech, .appleTranslator),
                displayMode: { mode },
                elapsed: 2
            ) { request in
                requestCount += 1
                return translation(request, "你好。", duration: 0.1)
            }
            runtime.receiveRecognition(finalResult("Hello.", at: 1))
            for _ in 0 ..< 50 {
                guard runtime.snapshot.translatedText.isEmpty else { break }
                await Task.yield()
            }
            #expect(runtime.snapshot.captionLines.map(\.kind) == [.source, .translation])
            let originalText = runtime.snapshot.sourceText
            let translatedText = runtime.snapshot.translatedText
            let requestsBeforeSwitch = requestCount
            let switches: [(RealtimeCaptionDisplayMode, [RealtimeCaptionLine.Kind])] = [
                (.translationOnly, [.translation]),
                (.sourceOnly, [.source]),
                (.bilingual, [.source, .translation]),
            ]
            for (next, kinds) in switches {
                mode = next
                runtime.refreshPresentation()
                #expect(runtime.snapshot.captionLines.map(\.kind) == kinds, "\(next)")
            }
            #expect(runtime.snapshot.sourceText == originalText)
            #expect(runtime.snapshot.translatedText == translatedText)
            #expect(requestCount == requestsBeforeSwitch)
            await runtime.stop()
        }

        @MainActor
        @Test("Changing caption mode updates every lane without restarting translation")
        func changesPresentationAcrossLanes() async throws {
            let coordinator = RealtimePipelineCoordinator()
            try await coordinator.addLane(lane(.appleSpeech, .appleTranslator))
            try await coordinator.addLane(lane(.parakeetEOU320, .appleTranslator))
            let primary = coordinator.primaryLaneID
            let configurations = coordinator.configurations
            coordinator.updateCaptionDisplayMode(.translationOnly)
            #expect(coordinator.captionDisplayMode == .translationOnly)
            #expect(coordinator.snapshots.count == 2)
            #expect(coordinator.primaryLaneID == primary)
            #expect(coordinator.configurations == configurations)
            #expect(!coordinator.isRunning)
            coordinator.updateCaptionDisplayMode(.bilingual)
            #expect(coordinator.captionDisplayMode == .bilingual)
            #expect(coordinator.configurations == configurations)
            await coordinator.stop()
        }

        @Test("Bounds startup audio buffering")
        func boundsStartupAudioBuffering() throws {
            let fanout = RealtimePipelineAudioFanout()
            let buffer = try monoBuffer(frames: 16000)
            fanout.beginStartupBuffering()
            for _ in 0 ..< 20 {
                fanout.append(buffer)
            }
            #expect(fanout.startupBufferedDuration == 15)
            #expect(fanout.startupReplayBaseOffset == 5)
            fanout.resetTimeline()
            #expect(fanout.startupBufferedDuration == 0)
            #expect(fanout.startupReplayBaseOffset == 0)
        }

        @Test("Shares recognition nodes for lanes using the same model")
        func sharesRecognitionNodes() {
            let lanes = [
                lane(.appleSpeech, .appleTranslator),
                lane(.appleSpeech, .appleTranslationRealtime),
                lane(.parakeetEOU320, .appleTranslator),
            ]
            #expect(RealtimePipelineCoordinator.distinctRecognitionModelIDs(in: lanes) == [
                RecognitionModelDescriptor.appleSpeech.id,
                RecognitionModelStore.selectableDescriptor(
                    forModelID: RecognitionModelDescriptor.parakeetEOU320.id
                ).id,
            ])
        }

        @Test("Rejects duplicate lane combinations")
        func rejectsDuplicateLaneCombinations() {
            let appleLane = lane(.appleSpeech, .appleTranslator)
            #expect(throws: RealtimePipelineError.duplicateLane) {
                try RealtimePipelineCoordinator.validated([appleLane, appleLane])
            }
        }

        @MainActor
        @Test("Disables a lane only when its first translation reports a missing language pack")
        func disablesLaneOnlyForInitialMissingLanguagePack() {
            #expect(RealtimeLaneRuntime.shouldDisableTranslation(
                after: missingPackError,
                hasSuccessfulTranslation: false
            ))
            #expect(!RealtimeLaneRuntime.shouldDisableTranslation(
                after: missingPackError,
                hasSuccessfulTranslation: true
            ))
        }

        @Test("Rounds and clamps realtime lane latency")
        func roundsAndClampsRealtimeLaneLatency() {
            let latency = RealtimeLaneLatency(
                recognitionLatency: 0.4196,
                translationLatency: -0.1
            )
            #expect(latency.recognitionMilliseconds == 420)
            #expect(latency.translationMilliseconds == 0)
            #expect(latency.totalMilliseconds == 420)
        }

        @MainActor
        @Test("Publishes latency after a final text translation succeeds")
        func publishesLatencyAfterFinalTranslation() async {
            var currentDate = Date(timeIntervalSinceReferenceDate: 100)
            let runtime = makeRuntime(
                lane(.appleSpeech, .appleTranslator),
                now: { currentDate },
                elapsed: 2
            ) { request in
                currentDate.addTimeInterval(0.25)
                return translation(request, "你好。", duration: 0.25)
            }
            runtime.receiveRecognition(finalResult("Hello.", at: 1))
            for _ in 0 ..< 20 {
                guard runtime.snapshot.latency == nil else { break }
                await Task.yield()
            }
            #expect(runtime.snapshot.latency?.recognitionMilliseconds == 1000)
            #expect(runtime.snapshot.latency?.translationMilliseconds == 250)
            #expect(runtime.snapshot.latency?.totalMilliseconds == 1250)
        }

        @MainActor
        @Test("Publishes latency only for the latest segment in one recognition callback")
        func publishesLatencyOnlyForLatestRecognitionSegment() async {
            var currentDate = Date(timeIntervalSinceReferenceDate: 100)
            var translatedSources: [String] = []
            var continuations: [CheckedContinuation<Void, Never>] = []
            let runtime = makeRuntime(
                lane(.appleSpeech, .appleTranslator),
                now: { currentDate },
                elapsed: 12.2
            ) { request in
                translatedSources.append(request.translationText)
                await withCheckedContinuation { continuations.append($0) }
                currentDate.addTimeInterval(0.1)
                return translation(request, "译文", duration: 0.1)
            }
            let segments = ["First.", "Second.", "Third."].enumerated().map { index, text in
                RealtimeRecognitionSegment(
                    text: text,
                    startOffset: TimeInterval(index * 4),
                    endOffset: TimeInterval(index * 4 + 4),
                    boundaryReason: .punctuation
                )
            }
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: segments,
                audioOffset: 12
            )))
            for expectedCount in 1 ... 3 {
                while translatedSources.count < expectedCount {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                #expect(runtime.snapshot.latency == nil)
                continuations.removeFirst().resume()
            }
            while runtime.snapshot.latency == nil {
                await Task.yield()
            }
            #expect(translatedSources == ["First.", "Second.", "Third."])
            #expect(runtime.snapshot.latency?.recognitionMilliseconds == 200)
            #expect(runtime.snapshot.latency?.translationMilliseconds == 300)
            #expect(runtime.snapshot.latency?.totalMilliseconds == 500)
        }

        @MainActor
        @Test("Clears latency when a later translation fails")
        func clearsLatencyAfterTranslationFailure() async {
            var requestCount = 0
            let runtime = makeRuntime(
                lane(.appleSpeech, .appleTranslator),
                elapsed: 2
            ) { request in
                requestCount += 1
                if requestCount == 2 {
                    throw NSError(domain: "Translation", code: 1)
                }
                return translation(request, "译文", duration: 0)
            }
            runtime.receiveRecognition(finalResult("First.", at: 1))
            for _ in 0 ..< 20 {
                guard runtime.snapshot.latency == nil else { break }
                await Task.yield()
            }
            #expect(runtime.snapshot.latency != nil)
            runtime.receiveRecognition(finalResult("First.\n\nSecond.", at: 2))
            for _ in 0 ..< 20 {
                guard requestCount < 2 else { break }
                await Task.yield()
            }
            #expect(requestCount == 2)
            #expect(runtime.snapshot.latency == nil)
        }

        @MainActor
        @Test("Transcription only lane publishes source text without translation")
        func transcriptionOnlyLanePublishesSourceText() {
            let runtime = makeRuntime(lane(.appleSpeech, .transcriptionOnly), elapsed: 1)
            runtime.receiveRecognition(finalResult("Source text only.", at: 1))
            #expect(runtime.snapshot.sourceText == "Source text only.")
            #expect(runtime.snapshot.translatedText.isEmpty)
            #expect(runtime.snapshot.sentencePairs.isEmpty)
            #expect(runtime.snapshot.captionLines.map(\.kind) == [.source])
            #expect(runtime.snapshot.latency == nil)
            #expect(runtime.trackSnapshot().segments.allSatisfy { $0.relation == .sourceOnly })
        }

        @MainActor
        @Test("Canonical revisions preserve source history identity and offset")
        func canonicalRevisionsPreserveSourceHistoryIdentity() throws {
            let runtime = makeRuntime(
                lane(.appleSpeech, .transcriptionOnly),
                displayMode: { .sourceOnly },
                elapsed: 20
            )
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: "First sentence.",
                audioOffset: 10
            )))
            let initial = try #require(runtime.trackSnapshot().segments.first)
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: "First corrected sentence. Second sentence.",
                audioOffset: 20
            )))
            let revised = runtime.trackSnapshot().segments
            #expect(revised.count == 2)
            #expect(revised[0].id == initial.id)
            #expect(revised[0].offset == initial.offset)
            #expect(revised[1].offset > revised[0].offset)
        }

        @MainActor
        @Test("Bounds unpunctuated source History without changing captions")
        func boundsUnpunctuatedSourceHistory() {
            let runtime = makeRuntime(
                lane(.appleSpeech, .transcriptionOnly),
                displayMode: { .sourceOnly },
                elapsed: 30
            )
            let text = (1 ... 50).map { "word\($0)" }.joined(separator: " ")
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: text,
                audioOffset: 30
            )))
            #expect(runtime.snapshot.sourceText == text)
            #expect(runtime.snapshot.captionLines.map(\.text) == [text])
            #expect(runtime.trackSnapshot().segments.map {
                $0.sourceText.split(separator: " ").count
            } == [24, 24, 2])
        }

        @MainActor
        @Test("Preserves model EOU boundaries in captions and History")
        func preservesModelEOUBoundaries() {
            let runtime = makeRuntime(
                lane(.parakeetEOU320, .transcriptionOnly),
                displayMode: { .sourceOnly },
                elapsed: 12
            )
            let first = RealtimeRecognitionSegment(
                text: "First utterance without punctuation",
                startOffset: 0,
                endOffset: 5,
                boundaryReason: .modelEOU
            )
            let second = RealtimeRecognitionSegment(
                text: "Second utterance also has no punctuation",
                startOffset: 5,
                endOffset: 12,
                boundaryReason: .modelEOU
            )
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: [first, second],
                audioOffset: 12
            )))
            #expect(runtime.snapshot.captionLines.map(\.text) == [first.text, second.text])
            #expect(runtime.trackSnapshot().segments.map(\.id) == [first.id, second.id])
            #expect(runtime.trackSnapshot().segments.map(\.offset) == [0, 5])
        }

        @Test("Rejects more than three lanes")
        func rejectsMoreThanThreeLanes() {
            #expect(throws: RealtimePipelineError.maximumLaneCount) {
                try RealtimePipelineCoordinator.validated(tooManyLanes)
            }
        }

        @Test("Maps start configuration blockers")
        func mapsStartConfigurationBlockers() {
            let appleLane = lane(.appleSpeech, .appleTranslator)
            let unsupportedLane = RealtimeLaneConfiguration(
                recognitionModelID: "unsupported-model",
                translationProvider: .appleTranslator
            )
            #expect(blocker([]) == .missingLane)
            #expect(blocker([lane(.parakeetEOU320, .appleTranslator)], pressure: .warning) == nil)
            #expect(blocker([lane(.parakeetEOU320, .appleTranslator)], pressure: .critical) == .memoryPressure)
            #expect(blocker([appleLane], pressure: .critical) == nil)
            #expect(blocker([lane(.geminiTranscribeLive, .appleTranslator)], pressure: .critical) == nil)
            #expect(
                blocker([lane(.confuciusR2T2, .geminiLiveTranslate)], pressure: .critical) == nil
            )
            #expect(blocker([appleLane, appleLane]) == .duplicateLane)
            #expect(blocker([unsupportedLane]) == .unsupportedRecognitionModel("unsupported-model"))
            #expect(blocker(tooManyLanes) == .maximumLaneCount)
            #expect(blocker([appleLane]) == nil)
        }

        @Test("Calculates available memory from non-overlapping reclaimable pages")
        func calculatesAvailableMemoryFromReclaimablePages() {
            let pageSize: UInt64 = 16384
            let totalBytes: UInt64 = 64 * gib
            var stats = vm_statistics64()
            stats.free_count = 1000
            stats.speculative_count = 200
            stats.inactive_count = 500_000
            stats.external_page_count = 3000
            stats.purgeable_count = 400

            let available = RealtimeMemoryStatus.availableBytes(
                from: stats,
                pageSize: pageSize,
                totalBytes: totalBytes
            )
            #expect(available == (1000 - 200 + 3000 + 400) * pageSize)
        }

        @Test("Resolves single and coalesced memory pressure events")
        func resolvesMemoryPressureEvents() {
            #expect(RealtimePipelineCoordinator.resolvedMemoryPressureLevel(for: .normal) == .normal)
            #expect(RealtimePipelineCoordinator.resolvedMemoryPressureLevel(for: .warning) == .warning)
            #expect(RealtimePipelineCoordinator.resolvedMemoryPressureLevel(for: .critical) == .critical)
            #expect(
                RealtimePipelineCoordinator.resolvedMemoryPressureLevel(
                    for: [.normal, .warning],
                    systemLevel: { .warning }
                ) == .warning
            )
            #expect(
                RealtimePipelineCoordinator.resolvedMemoryPressureLevel(
                    for: [.normal, .warning],
                    systemLevel: { nil }
                ) == .warning
            )
        }

        @Test("Requires imported audio for MOSS")
        func requiresImportedAudioForMOSS() {
            let lanes = [lane(.mossTranscribeDiarize, .transcriptionOnly)]
            #expect(blocker(lanes) == .importedAudioRequired(RecognitionModelDescriptor.mossTranscribeDiarize.title))
            #expect(blocker(lanes, imported: true) == nil)
        }

        @Test("Maps local model limits to start blockers")
        func mapsLocalModelLimitsToStartBlockers() {
            #expect(blocker(nemotronAndParakeet, memory: 16 * gib) == .tooManyLocalRecognitionModels)
            #expect(blocker(nemotronAndParakeet, memory: 24 * gib) == nil)
            #expect(blocker(nemotronAndParakeet, memory: 32 * gib) == nil)
        }

        @Test("Limits distinct FluidAudio models on sixteen gigabyte Macs")
        func limitsDistinctFluidAudioModels() {
            #expect(throws: RealtimePipelineError.tooManyLocalRecognitionModels) {
                try RealtimePipelineCoordinator.validated(
                    nemotronAndParakeet,
                    physicalMemory: 16 * gib
                )
            }
        }

        @Test("Allows MOSS beside one FluidAudio model on sixteen gigabyte Macs")
        func allowsMOSSBesideOneFluidAudioModel() throws {
            #expect(try RealtimePipelineCoordinator.validated(
                mossAndParakeet,
                physicalMemory: 16 * gib
            ) == mossAndParakeet)
        }

        @Test("Serializes MOSS after FluidAudio on low-memory Macs")
        func serializesMOSSAfterFluidAudioOnLowMemory() {
            #expect(RealtimeSessionStore.shouldSerializeMOSS(
                configurations: mossAndParakeet,
                physicalMemory: 16 * gib
            ))
            #expect(!RealtimeSessionStore.shouldSerializeMOSS(
                configurations: mossAndParakeet,
                physicalMemory: 24 * gib
            ))
        }

        @Test("Scales FluidAudio limits with physical memory")
        func scalesFluidAudioLimitsWithPhysicalMemory() throws {
            let lanes = nemotronAndParakeet + [lane(.nemotronStreaming560, .appleTranslator)]
            #expect(throws: RealtimePipelineError.tooManyLocalRecognitionModels) {
                try RealtimePipelineCoordinator.validated(
                    lanes,
                    physicalMemory: 24 * gib
                )
            }
            #expect(try RealtimePipelineCoordinator.validated(
                lanes,
                physicalMemory: 32 * gib
            ) == lanes)
        }

        @Test("Persists lane order and primary lane")
        func persistsLaneOrderAndPrimaryLane() throws {
            try withLaneDefaults { defaults, load in
                let first = lane(.appleSpeech, .appleTranslator)
                let second = lane(.appleSpeech, .appleTranslationRealtime)
                save([first, second], primary: second.id, to: defaults)
                let loaded = load()
                #expect(loaded.configurations == [first, second])
                #expect(loaded.primaryLaneID == second.id)
            }
        }

        @Test("Migrates retired Azure provider without dropping other lanes")
        func migratesRetiredAzureProvider() throws {
            try withLaneDefaults { defaults, load in
                let retiredLaneID = UUID()
                let retainedLaneID = UUID()
                let storedLanes: [[String: String]] = [
                    [
                        "id": retiredLaneID.uuidString,
                        "recognitionModelID": RecognitionModelDescriptor.appleSpeech.id,
                        "translationProvider": "azure_gpt_realtime_translator",
                    ],
                    [
                        "id": retainedLaneID.uuidString,
                        "recognitionModelID": RecognitionModelDescriptor.nemotronStreaming1120.id,
                        "translationProvider": RealtimeTranslationProvider.appleTranslationRealtime.rawValue,
                    ],
                ]
                let storedData = try JSONSerialization.data(withJSONObject: storedLanes)
                defaults.set(storedData, forKey: "realtime_lane_configurations")
                defaults.set(retainedLaneID.uuidString, forKey: "realtime_primary_lane_id")
                let loaded = load()
                #expect(loaded.configurations.map(\.id) == [retiredLaneID, retainedLaneID])
                #expect(loaded.configurations.map(\.translationProvider) == [
                    .appleTranslator,
                    .appleTranslationRealtime,
                ])
                #expect(loaded.primaryLaneID == retainedLaneID)
            }
        }

        @Test("Does not restore MOSS as a live recognition model")
        func doesNotRestoreMOSSForLiveAudio() throws {
            try withLaneDefaults { defaults, load in
                let moss = lane(.mossTranscribeDiarize, .transcriptionOnly)
                save([moss], primary: moss.id, to: defaults)
                #expect(load().configurations.first?.recognitionModelID == RecognitionModelDescriptor.appleSpeech.id)
            }
        }

        @MainActor
        @Test("Preserves imported MOSS speaker metadata in source-only history")
        func preservesMOSSSpeakerMetadata() throws {
            let runtime = makeRuntime(
                lane(.mossTranscribeDiarize, .transcriptionOnly),
                audioSource: .importedAudio,
                displayMode: { .sourceOnly },
                elapsed: 5
            )
            let segment = RealtimeRecognitionSegment(
                text: "Speaker text.",
                startOffset: 1.25,
                endOffset: 3.75,
                speakerID: "S01",
                boundaryReason: .terminal
            )
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: [segment],
                audioOffset: segment.endOffset,
                isTerminal: true
            )))
            let track = runtime.trackSnapshot()
            #expect(track.audioSource == .importedAudio)
            #expect(track.segments.first?.speakerID == "S01")
            #expect(track.segments.first?.offset == 1.25)
            #expect(track.segments.first?.duration == 2.5)
        }

        @MainActor
        @Test("Preserves MOSS speaker metadata when one segment becomes multiple translation sentences")
        func preservesMOSSSpeakerMetadataAcrossTranslationSentences() {
            let runtime = makeRuntime(
                lane(.mossTranscribeDiarize, .appleTranslator),
                target: .english,
                audioSource: .importedAudio,
                elapsed: 5
            )
            let segment = RealtimeRecognitionSegment(
                text: "First sentence. Second sentence.",
                startOffset: 1,
                endOffset: 5,
                speakerID: "S01",
                boundaryReason: .terminal
            )
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: [segment],
                audioOffset: segment.endOffset,
                isTerminal: true
            )))
            let segments = runtime.trackSnapshot().segments
            #expect(segments.count == 2)
            #expect(segments.allSatisfy { $0.speakerID == "S01" })
            #expect(segments.first?.offset == 1)
            #expect(abs(segments.reduce(0) { $0 + $1.duration } - 4) < 0.001)
            #expect(runtime.trackSnapshot().segments.map(\.id) == segments.map(\.id))
            runtime.refreshPresentation()
            #expect(runtime.trackSnapshot().segments.map(\.id) == segments.map(\.id))
        }

        @MainActor
        @Test(
            "Apple Speech timings use the shared timeline for late nodes and lanes",
            arguments: [RealtimeTranslationProvider.appleTranslator, .transcriptionOnly], [false, true]
        )
        func appleSpeechHistoryUsesTokenTimings(
            provider: RealtimeTranslationProvider, lateStart: Bool
        ) async throws {
            let node = RealtimeRecognitionNode(model: .appleSpeech)
            node.onResult = { _, _ in }
            node.setTimelineBaseOffset(lateStart ? 6 : 0)
            let runtime = RealtimeLaneRuntime(
                configuration: lane(.appleSpeech, provider),
                sourceLanguage: .english,
                targetLanguage: .english,
                startedOffset: lateStart ? 9 : 0,
                recognitionBaseline: lateStart ? RealtimeRecognitionSnapshot(stableText: "New sentence.") : nil,
                displayMode: { .bilingual },
                elapsed: { 20 }
            )
            let timing = { (start: TimeInterval, end: TimeInterval) in
                RealtimeRecognitionTokenTiming(token: "New sentence.", startTime: start, endTime: end, confidence: 1)
            }
            node.realtimeLiveSpeechTranscriber(
                RealtimeLiveSpeechTranscriber(),
                sessionID: UUID(),
                didRecognize: RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                    stableText: lateStart ? "New sentence. New sentence." : "New sentence.",
                    tokenTimings: (lateStart ? [timing(1, 2)] : []) + [timing(4, 7)],
                    audioOffset: 8,
                    isTerminal: true
                ))
            )
            let adjusted = try #require(node.currentRecognitionSnapshot)
            #expect(adjusted.tokenTimings.last?.startTime == (lateStart ? 10 : 4))
            #expect(adjusted.tokenTimings.last?.endTime == (lateStart ? 13 : 7))
            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: adjusted))
            await runtime.stop()
            let segment = try #require(runtime.trackSnapshot().segments.first)
            #expect(segment.sourceText == "New sentence.")
            #expect(segment.offset == (lateStart ? 10 : 4))
        }

        @Test("Migrates persisted legacy recognition models")
        func migratesPersistedLegacyRecognitionModels() throws {
            try withLaneDefaults { defaults, load in
                let legacy = RealtimeLaneConfiguration(
                    recognitionModelID: "parakeet-flash",
                    translationProvider: .appleTranslator
                )
                save([legacy], primary: legacy.id, to: defaults)
                let loaded = load()
                #expect(
                    loaded.configurations[0].recognitionModelID ==
                        RecognitionModelStore.selectableDescriptor(
                            forModelID: "parakeet-flash"
                        ).id
                )
                #expect(loaded.primaryLaneID == legacy.id)
            }
        }

        @Test("Tracks one shared audio timeline")
        func tracksSharedAudioTimeline() throws {
            let fanout = RealtimePipelineAudioFanout()
            try fanout.append(monoBuffer(frames: 1600))
            #expect(abs(fanout.currentAudioOffset - 0.1) < 0.0001)
            fanout.resetTimeline()
            #expect(fanout.currentAudioOffset == 0)
        }
    }
#endif

@Suite("Realtime multi-track history")
struct RealtimeMultiTrackHistoryTests {
    @Test("Round trips tracks and primary track")
    func roundTripsTracks() throws {
        let first = makeTrack(
            recognitionModelID: "apple-speech",
            provider: .appleTranslator,
            translation: "Hola"
        )
        let second = makeTrack(
            recognitionModelID: "qwen3-asr-int8",
            provider: .appleTranslationRealtime,
            translation: "Buenos dias"
        )
        let session = makeSession(tracks: [first, second], primaryTrackID: second.id)
        let decoded = try JSONDecoder().decode(RealtimeHistorySession.self, from: JSONEncoder().encode(session))
        #expect(decoded.tracks == [first, second])
        #expect(decoded.primaryTrackID == second.id)
        #expect(decoded.primaryTrack == second)
    }

    @Test("Synthesizes one track when decoding legacy history")
    func synthesizesLegacyTrack() throws {
        let legacy = """
        {
          "requestID": "\(UUID().uuidString)",
          "startedAt": 100,
          "endedAt": 120,
          "duration": 20,
          "inputSource": "Mac Audio",
          "sourceLanguage": "English",
          "targetLanguage": "Spanish",
          "modelID": "apple-translate",
          "modelDisplayName": "Apple Translate",
          "segments": [
            {
              "id": "\(UUID().uuidString)",
              "offset": 2,
              "sourceText": "Hello",
              "translatedText": "Hola"
            }
          ],
          "audioRecordings": [],
          "delayedTranscriptSegments": [],
          "delayedConversationItems": [],
          "transcriptionModels": []
        }
        """
        let session = try JSONDecoder().decode(
            RealtimeHistorySession.self,
            from: Data(legacy.utf8)
        )
        #expect(session.tracks.count == 1)
        #expect(session.primaryTrack?.legacySegments == session.segments)
    }

    @MainActor
    @Test("Keeps newer track content when an older autosave arrives")
    func keepsNewerTrackContent() {
        let trackID = UUID()
        let track = { (label: String, updatedAt: TimeInterval) in
            RealtimeHistoryTrack(
                id: trackID,
                recognitionModelID: "apple-speech",
                recognitionModelDisplayName: "Apple Speech",
                translationProviderID: "apple_translator",
                translationProviderDisplayName: "Apple Translator",
                segments: [
                    RealtimeHistoryTrackSegment(
                        offset: 2,
                        sourceText: "\(label) source",
                        translatedText: "\(label) translation",
                        relation: .paired
                    ),
                ],
                updatedAt: Date(timeIntervalSince1970: updatedAt)
            )
        }
        let currentTrack = track("New", 200)
        let current = makeSession(tracks: [currentTrack], primaryTrackID: trackID)
        let incoming = makeSession(tracks: [track("Old", 100)], primaryTrackID: trackID)
        let merged = TranslationHistoryService.mergingRealtimeAutosave(incoming, into: current)
        #expect(merged.tracks.first == currentTrack)
    }

    private func makeTrack(
        recognitionModelID: String,
        provider: RealtimeTranslationProvider,
        translation: String
    ) -> RealtimeHistoryTrack {
        RealtimeHistoryTrack(
            recognitionModelID: recognitionModelID,
            recognitionModelDisplayName: recognitionModelID,
            translationProviderID: provider.rawValue,
            translationProviderDisplayName: provider.title,
            segments: [
                RealtimeHistoryTrackSegment(
                    offset: 2,
                    sourceText: "Hello",
                    translatedText: translation,
                    relation: .paired
                ),
            ]
        )
    }

    private func makeSession(tracks: [RealtimeHistoryTrack], primaryTrackID: UUID) -> RealtimeHistorySession {
        RealtimeHistorySession(
            requestID: UUID(),
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 120),
            duration: 20,
            inputSource: "Mac Audio",
            sourceLanguage: "English",
            targetLanguage: "Spanish",
            modelID: tracks[0].translationProviderID,
            modelDisplayName: tracks[0].translationProviderDisplayName,
            segments: tracks[0].legacySegments,
            tracks: tracks,
            primaryTrackID: primaryTrackID
        )
    }
}
