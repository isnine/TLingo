#if os(macOS) && arch(arm64) && canImport(FluidAudio)
    import AVFoundation
    import FluidAudio
    import Testing

    @testable import ShareCore

    private func words(_ range: ClosedRange<Int>) -> [String] {
        range.map { "word\($0)" }
    }

    @Suite("Realtime pipeline performance")
    struct RealtimePipelinePerformanceTests {
        @Test("Replaces streaming partial text without appending")
        func replacesStreamingPartialText() {
            var state = RealtimeStreamingTranscriptState()

            let firstUpdate = state.updatePartial("First draft", audioOffset: 1)
            #expect(firstUpdate)
            let pendingID = state.pendingSegment?.id
            let secondUpdate = state.updatePartial("Revised words", audioOffset: 1.2)
            #expect(secondUpdate)
            #expect(state.pendingText == "Revised words")
            #expect(state.pendingSegment?.id == pendingID)
            #expect(state.stableSegments.isEmpty)
        }

        @Test("Commits complete sentences and keeps the unfinished suffix pending")
        func commitsAtSentenceTerminators() {
            var state = RealtimeStreamingTranscriptState()
            state.updatePartial("First sentence", audioOffset: 1)
            let pendingID = state.pendingSegment?.id

            let update = state.updatePartial("First sentence. Second sentence", audioOffset: 2)
            #expect(update)
            #expect(state.stableSegments.count == 1)
            #expect(state.stableSegments.first?.id == pendingID)
            #expect(state.stableSegments.first?.text == "First sentence.")
            #expect(state.pendingText == "Second sentence")
        }

        @Test("Does not duplicate punctuation segments from cumulative partials")
        func doesNotDuplicateCompletedSentences() {
            var state = RealtimeStreamingTranscriptState()

            let firstUpdate = state.updatePartial("First sentence.", audioOffset: 1)
            let secondUpdate = state.updatePartial("First sentence. Second sentence.", audioOffset: 2)
            #expect(firstUpdate)
            #expect(secondUpdate)
            #expect(state.stableSegments.map(\.text) == ["First sentence.", "Second sentence."])
        }

        @Test("Uses a likely sentence start after twenty words")
        func commitsAtLikelySentenceStart() {
            var state = RealtimeStreamingTranscriptState()
            let firstSentence = words(1 ... 22)
            let update = state.updatePartial(
                (firstSentence + ["We", "started", "another", "thought"]).joined(separator: " "),
                audioOffset: 3
            )

            #expect(update)
            #expect(state.stableSegments.first?.text == firstSentence.joined(separator: " "))
            #expect(state.stableSegments.first?.boundaryReason == .lengthFallback)
            #expect(state.pendingText == "We started another thought")
        }

        @Test("Does not treat a mid-sentence I as a sentence start")
        func doesNotSplitBeforeMidSentenceI() {
            var state = RealtimeStreamingTranscriptState()
            let text = (words(1 ... 22) + ["but", "I", "honestly", "might", "just"]).joined(separator: " ")
            state.updatePartial(text, audioOffset: 3)
            #expect(state.stableSegments.isEmpty)
        }

        @Test("Does not split a pronoun after a connector")
        func doesNotSplitConnectedPronoun() {
            var state = RealtimeStreamingTranscriptState()
            let text = (words(1 ... 20) + ["and", "I", "continued"]).joined(separator: " ")
            state.updatePartial(text, audioOffset: 3)
            #expect(state.stableSegments.isEmpty)
            #expect(state.pendingText == text)
        }

        @Test("Prefers a clause mark over a guessed sentence start")
        func commitsAtClauseMark() {
            var state = RealtimeStreamingTranscriptState()
            let clause = words(1 ... 21) + ["word22,"]
            state.updatePartial((clause + ["word23", "we", "continued"]).joined(separator: " "), audioOffset: 3)
            #expect(state.stableSegments.first?.text == clause.joined(separator: " "))
            #expect(state.pendingText == "word23 we continued")
        }

        @Test("Uses a fifty-six word hard fallback")
        func commitsAtHardWordLimit() {
            var state = RealtimeStreamingTranscriptState()
            let allWords = words(1 ... 60)
            state.updatePartial(allWords.joined(separator: " "), audioOffset: 4)
            #expect(state.stableSegments.first?.text == allWords.prefix(56).joined(separator: " "))
            #expect(state.pendingText == allWords.suffix(4).joined(separator: " "))
        }

        @Test("Reports a pause once after silence outlasts decode latency")
        func reportsPauseOnceAfterDecodeLatency() {
            var detector = RealtimeSpeechPauseDetector()
            var offset: TimeInterval = 0
            func feed(_ rms: Float) -> Bool {
                defer { offset += 0.1 }
                return detector.process(rms: rms, startOffset: offset, endOffset: offset + 0.1, decodeLatency: 0.76)
            }

            #expect(!(0 ..< 10).map { _ in feed(0.1) }.contains(true))
            let pauses = (0 ..< 12).map { _ in feed(0.005) }
            #expect(pauses.firstIndex(of: true) == 7)
            #expect(pauses.filter { $0 }.count == 1)
            #expect(!feed(0.1))
        }

        @Test("Maps TLingo Chinese locale identifiers to Nemotron prompts")
        func mapsNemotronLanguageCodes() {
            for (code, expected) in [("zh-Hans", "zh-CN"), ("zh-Hant", "zh-TW"), ("ja", "ja")] {
                #expect(RealtimeFluidAudioLanguageMapper.nemotronLanguageCode(code) == expected, "\(code)")
            }
        }

        @Test("EOU commit cannot be submitted twice")
        func eouCommitCannotBeSubmittedTwice() {
            var state = RealtimeStreamingTranscriptState()
            state.updatePartial("One utterance", audioOffset: 2)

            let firstCommit = state.commit(boundaryReason: .modelEOU, audioOffset: 2.2)
            let secondCommit = state.commit(boundaryReason: .stableWindow, audioOffset: 3)
            #expect(firstCommit)
            #expect(!secondCommit)
            #expect(state.stableSegments.count == 1)
        }

        @Test("Tracks unspaced CJK cumulative partials and direct commit without text loss")
        func tracksUnspacedCJKPartialsAndDirectCommit() {
            var state = RealtimeStreamingTranscriptState()

            let first = state.updatePartial("今天天气很好。我们去散步吧", audioOffset: 1)
            #expect(first)
            #expect(state.stableSegments.map(\.text) == ["今天天气很好。"])
            #expect(state.pendingText == "我们去散步吧")

            let second = state.updatePartial("今天天气很好。我们去散步吧。顺便买杯咖啡", audioOffset: 2)
            #expect(second)
            #expect(state.stableSegments.map(\.text) == ["今天天气很好。", "我们去散步吧。"])
            #expect(state.pendingText == "顺便买杯咖啡")

            let pausedCommit = state.commit(boundaryReason: .pause, audioOffset: 2.5)
            #expect(pausedCommit)
            #expect(state.stableSegments.map(\.text) == ["今天天气很好。", "我们去散步吧。", "顺便买杯咖啡"])
            state.beginEngineGeneration()

            let directCommitted = state.commit("尾声结束。", boundaryReason: .modelEOU, audioOffset: 3)
            #expect(directCommitted)
            #expect(state.stableSegments.map(\.text) == ["今天天气很好。", "我们去散步吧。", "顺便买杯咖啡", "尾声结束。"])
            #expect(state.pendingText.isEmpty)
        }

        @Test(
            "Flushes native streaming models on the realtime fixture",
            .enabled(if: ProcessInfo.processInfo.environment["RUN_REALTIME_STREAMING_BENCHMARK"] == "1")
        )
        func flushesNativeStreamingModels() async throws {
            let fixturePath = try #require(
                ProcessInfo.processInfo.environment["REALTIME_AUDIO_FIXTURE_PATH"]
            )
            let fixtureURL = URL(fileURLWithPath: fixturePath)
            let models: [RecognitionModelDescriptor] = [
                .parakeetEOU320,
                .parakeetEOU1280,
                .nemotronStreaming560,
                .nemotronStreaming1120,
                .nemotronStreaming2240,
                .nemotronMultilingual2240,
            ]
            let outputDirectory = Self.buildDirectory.appendingPathComponent(
                "realtime-benchmarks/20260710-2234",
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

            for model in models {
                if !(await RecognitionModelStore.shared.isModelCached(model)) {
                    _ = try await RecognitionModelStore.shared.downloadModel(model)
                }
                let collector = RealtimeFluidAudioBenchmarkCollector()
                let recognizer = RealtimeFluidAudioRecognizer(delegate: collector)
                try await recognizer.start(
                    model: model,
                    locale: Locale(identifier: "en-US"),
                    sessionID: UUID()
                )
                let audioFile = try AVAudioFile(forReading: fixtureURL)
                while audioFile.framePosition < audioFile.length {
                    try recognizer.append(Self.readChunk(from: audioFile))
                }
                await recognizer.stop()
                let text = try #require(collector.terminalText, "\(model.title) did not publish terminal text.")
                try text.write(
                    to: outputDirectory.appendingPathComponent("\(model.id)-tlingo.txt"),
                    atomically: true,
                    encoding: .utf8
                )
                #expect(!Self.normalized(text).isEmpty)
                #expect(!Self.containsRepeatedPrefix(text))
            }
        }

        @MainActor
        @Test(
            "Runs three lanes for ten minutes",
            .enabled(if: ProcessInfo.processInfo.environment["RUN_REALTIME_10_MIN_BENCHMARK"] == "1")
        )
        func runsThreeLanesForTenMinutes() async throws {
            for model: RecognitionModelDescriptor in [.parakeetEOU320, .nemotronStreaming1120] {
                try #require(await RecognitionModelStore.shared.isModelCached(model), "\(model.title) is not cached.")
            }
            let lanes: [(RecognitionModelDescriptor, RealtimeTranslationProvider)] = [
                (.parakeetEOU320, .appleTranslator),
                (.parakeetEOU320, .appleTranslationRealtime),
                (.nemotronStreaming1120, .appleTranslator),
            ]
            let configurations = lanes.map { model, provider in
                RealtimeLaneConfiguration(recognitionModelID: model.id, translationProvider: provider)
            }
            let coordinator = RealtimePipelineCoordinator()
            try await coordinator.start(
                configurations: configurations,
                primaryLaneID: configurations[0].id,
                sourceLanguage: .englishUnitedStates,
                targetLanguage: .englishUnitedStates,
                captionDisplayMode: .bilingual
            )

            let fixtureURL = Self.buildDirectory
                .appendingPathComponent("realtime-fixtures/english_realtime_sample_3min_16k.wav")
            let benchmarkSeconds = Int(
                ProcessInfo.processInfo.environment["REALTIME_BENCHMARK_SECONDS"] ?? ""
            ) ?? 600
            let memorySamples = try await Self.feedFixture(
                fixtureURL,
                for: benchmarkSeconds,
                into: coordinator
            )

            let feedEndedOffset = coordinator.audioFanout.currentAudioOffset
            await coordinator.stop()

            let peakBytes = memorySamples.map(\.bytes).max() ?? 0
            let warmupMaxBytes = memorySamples
                .filter { 120 ... 240 ~= $0.audioSecond }
                .map(\.bytes)
                .max() ?? peakBytes
            let tailMaxBytes = memorySamples
                .filter { $0.audioSecond >= 420 }
                .map(\.bytes)
                .max() ?? peakBytes
            let allowedGrowthBytes: UInt64 = 1500 * 1_048_576
            let latestTrackOffset = coordinator.tracks
                .flatMap(\.segments)
                .map(\.offset)
                .max() ?? 0
            let completedTracks = coordinator.tracks
            let completionLag = max(0, latestTrackOffset - feedEndedOffset)

            print(
                """
                Realtime benchmark complete peakMiB=\(peakBytes / 1_048_576) \
                warmupMiB=\(warmupMaxBytes / 1_048_576) \
                tailMiB=\(tailMaxBytes / 1_048_576) \
                latestTrackOffset=\(latestTrackOffset) \
                feedEndedOffset=\(feedEndedOffset) \
                completionLag=\(completionLag)
                """
            )

            #expect(!coordinator.didEncounterCriticalMemoryPressure)
            #expect(peakBytes < ProcessInfo.processInfo.physicalMemory * 8 / 10)
            #expect(tailMaxBytes <= warmupMaxBytes + allowedGrowthBytes)
            #expect(completedTracks.count == configurations.count)
            #expect(completedTracks.allSatisfy { !$0.segments.isEmpty })
            #expect(!coordinator.didEncounterSustainedRecognitionLag)
        }

        private static func feedFixture(
            _ fixtureURL: URL,
            for duration: Int,
            into coordinator: RealtimePipelineCoordinator
        ) async throws -> [(audioSecond: Int, bytes: UInt64)] {
            try await Task.detached(priority: .userInitiated) {
                let audioFile = try AVAudioFile(forReading: fixtureURL)
                var samples: [(audioSecond: Int, bytes: UInt64)] = []

                for chunkIndex in 0 ..< duration * 10 {
                    if audioFile.framePosition >= audioFile.length {
                        audioFile.framePosition = 0
                    }
                    try coordinator.append(Self.readChunk(from: audioFile))

                    if chunkIndex % 100 == 0,
                       let residentBytes = SystemInfo.currentResidentMemoryBytes()
                    {
                        samples.append((chunkIndex / 10, residentBytes))
                        print(
                            "Realtime benchmark second=\(chunkIndex / 10) " +
                                "residentMiB=\(residentBytes / 1_048_576)"
                        )
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                return samples
            }.value
        }

        /// Reads up to 1600 frames from the current file position.
        private static func readChunk(from audioFile: AVAudioFile) throws -> AVAudioPCMBuffer {
            let remainingFrames = AVAudioFrameCount(audioFile.length - audioFile.framePosition)
            let frameCount = min(AVAudioFrameCount(1600), remainingFrames)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: audioFile.processingFormat,
                frameCapacity: frameCount
            ) else {
                throw RealtimePipelinePerformanceError.audioBufferAllocationFailed
            }
            try audioFile.read(into: buffer, frameCount: frameCount)
            return buffer
        }

        private static func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        /// The repository's `build/` directory.
        private static var buildDirectory: URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("build", isDirectory: true)
        }

        private static func containsRepeatedPrefix(_ text: String) -> Bool {
            let words = normalized(text).split(separator: " ")
            guard words.count >= 40 else { return false }
            let prefix = Array(words.prefix(20))
            return (20 ... words.count - prefix.count).contains { Array(words[$0 ..< $0 + prefix.count]) == prefix }
        }
    }

    private final class RealtimeFluidAudioBenchmarkCollector: RealtimeFluidAudioRecognizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var storedTerminalText: String?

        var terminalText: String? {
            lock.withLock { storedTerminalText }
        }

        func realtimeFluidAudioRecognizer(
            _: RealtimeFluidAudioRecognizer,
            sessionID _: UUID,
            didRecognize result: RealtimeRecognitionResult
        ) {
            guard result.snapshot?.isTerminal == true else { return }
            lock.withLock { storedTerminalText = result.snapshot?.stableText }
        }

        func realtimeFluidAudioRecognizer(
            _: RealtimeFluidAudioRecognizer,
            sessionID _: UUID,
            didFail error: Error
        ) {
            Issue.record(error)
        }
    }

    private enum RealtimePipelinePerformanceError: Error {
        case audioBufferAllocationFailed
    }
#endif
