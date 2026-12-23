import Foundation
@testable import ShareCore
import Testing

@Suite("CohereTranscribeHelpers")
struct CohereTranscribeHelpersTests {
    @Test("Maps SourceLanguageOption to Cohere language codes")
    func mapsSourceLanguageToCohereCode() {
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .auto) == nil)
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .englishUnitedStates) == "en")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .simplifiedChinese) == "zh")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .traditionalChinese) == "zh")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .portugueseBrazil) == "pt")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .japanese) == "ja")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .korean) == "ko")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(for: .russian) == nil)
    }

    @Test("Normalizes Chinese script only for Traditional Chinese")
    func normalizesChineseScriptForTraditionalChinese() {
        let simplified = "欢迎使用语音识别功能"
        let converted = CohereTranscribeHelpers.normalizeChineseScript(
            simplified,
            sourceLanguage: .traditionalChinese
        )
        #expect(converted != simplified)
        #expect(converted.contains("歡迎") || converted.contains("語音"))

        #expect(
            CohereTranscribeHelpers.normalizeChineseScript(simplified, sourceLanguage: .simplifiedChinese) == simplified
        )
        #expect(
            CohereTranscribeHelpers.normalizeChineseScript("Hello", sourceLanguage: .englishUnitedStates) == "Hello"
        )
    }

    @Test("Segments transcript using word timings monotonically")
    func segmentsWithWordTimings() {
        let output = CohereTranscriptionOutput(
            text: "Hello world. How are you today?",
            wordTimings: [
                RealtimeRecognitionTokenTiming(token: "Hello", startTime: 0.2, endTime: 0.5, confidence: 0.9),
                RealtimeRecognitionTokenTiming(token: "world", startTime: 0.55, endTime: 0.9, confidence: 0.9),
                RealtimeRecognitionTokenTiming(token: "How", startTime: 1.5, endTime: 1.7, confidence: 0.9),
                RealtimeRecognitionTokenTiming(token: "are", startTime: 1.75, endTime: 1.9, confidence: 0.9),
                RealtimeRecognitionTokenTiming(token: "you", startTime: 1.95, endTime: 2.1, confidence: 0.9),
                RealtimeRecognitionTokenTiming(token: "today", startTime: 2.15, endTime: 2.6, confidence: 0.9),
            ]
        )

        let segments = CohereTranscribeHelpers.segments(from: output, fallbackDuration: 3.0)
        #expect(segments.count == 2)
        #expect(segments[0].text == "Hello world.")
        #expect(abs(segments[0].startOffset - 0.2) < 0.001)
        #expect(abs(segments[0].endOffset - 0.9) < 0.001)
        #expect(segments[1].text == "How are you today?")
        #expect(abs(segments[1].startOffset - 1.5) < 0.001)
        #expect(abs(segments[1].endOffset - 2.6) < 0.001)
        #expect(segments[1].startOffset >= segments[0].endOffset)
    }

    @Test("Distributes segments proportionally when word timings are absent")
    func segmentsWithoutWordTimings() {
        let output = CohereTranscriptionOutput(text: "First sentence. Second longer sentence.")
        let segments = CohereTranscribeHelpers.segments(from: output, fallbackDuration: 6.0)

        #expect(segments.count == 2)
        #expect(segments[0].startOffset == 0)
        #expect(segments[0].endOffset > 0.5)
        #expect(segments[1].startOffset == segments[0].endOffset)
        #expect(abs(segments[1].endOffset - 6.0) < 0.001)
    }

    @Test("Maps locale identifiers to Cohere language codes and Traditional Chinese conversion")
    func mapsLocaleIdentifiersAndTraditionalChinese() {
        #expect(CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: "und") == nil)
        #expect(CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: "") == nil)
        #expect(CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: "en-US") == "en")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: "zh-Hant") == "zh")
        #expect(CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: "ru-RU") == nil)

        #expect(CohereTranscribeHelpers.isTraditionalChineseLocaleIdentifier("zh-Hant"))
        #expect(CohereTranscribeHelpers.isTraditionalChineseLocaleIdentifier("zh_TW"))
        #expect(!CohereTranscribeHelpers.isTraditionalChineseLocaleIdentifier("zh-Hans"))
    }
}

#if arch(arm64) && canImport(FluidAudio)
    @Suite("CoherePseudoStreamingBuffer")
    struct CoherePseudoStreamingBufferTests {
        private func makeFrame(amplitude: Float) -> [Float] {
            [Float](repeating: amplitude, count: CoherePseudoStreamingBuffer.frameSampleCount)
        }

        @Test("Ignores pure silence without triggering drafts or commits")
        func ignoresSilenceOnly() {
            var buffer = CoherePseudoStreamingBuffer()
            for _ in 0 ..< 30 {
                #expect(buffer.appendFrame(makeFrame(amplitude: 0.0005)) == nil)
                #expect(buffer.takeDraftIfDue() == nil)
            }
            #expect(buffer.finish() == nil)
        }

        @Test("Publishes first draft at 1s and commits on 0.6s pause")
        func draftsAndCommitsOnPause() throws {
            var buffer = CoherePseudoStreamingBuffer()
            for _ in 0 ..< 5 {
                #expect(buffer.appendFrame(makeFrame(amplitude: 0.0005)) == nil)
            }
            for _ in 0 ..< 9 {
                #expect(buffer.appendFrame(makeFrame(amplitude: 0.1)) == nil)
            }
            // Pre-roll is 0.2s (2 frames before onset) + 9 speech frames = 1.1s >= 1.0s draft threshold.
            let maybeDraft = buffer.takeDraftIfDue()
            let firstDraft = try #require(maybeDraft)
            #expect(firstDraft.samples.count >= CoherePseudoStreamingBuffer.minimumDraftSamples)
            #expect(buffer.takeDraftIfDue() == nil)

            // 1.5s more audio makes next draft due.
            for _ in 0 ..< 15 {
                #expect(buffer.appendFrame(makeFrame(amplitude: 0.1)) == nil)
            }
            let secondDraft = buffer.takeDraftIfDue()
            #expect(secondDraft != nil)

            // 0.6s silence (6 frames) triggers pause commit.
            var commitAction: CoherePseudoStreamingBuffer.Action?
            for _ in 0 ..< 6 {
                if let action = buffer.appendFrame(makeFrame(amplitude: 0.0005)) {
                    commitAction = action
                }
            }
            guard case let .commit(samples, endOffset, reason) = commitAction else {
                Issue.record("Expected pause commit")
                return
            }
            #expect(reason == .pause)
            #expect(abs(endOffset - 3.5) < 0.001)
            #expect(samples.count >= 30 * CoherePseudoStreamingBuffer.frameSampleCount)
            #expect(buffer.finish() == nil)
        }

        @Test("Splits continuous speech at lowest-energy dip when reaching 28s hard cap")
        func splitsContinuousSpeechAtHardCap() {
            var buffer = CoherePseudoStreamingBuffer()
            // Feed 26.0s of 0.1 amplitude speech, then a brief 0.05 dip at 26.0s, then 1.9s of 0.1 amplitude speech.
            for index in 0 ..< 280 {
                let amplitude: Float = index == 260 ? 0.05 : 0.1
                let action = buffer.appendFrame(makeFrame(amplitude: amplitude))
                if index < 279 {
                    #expect(action == nil)
                } else {
                    guard case let .commit(samples, endOffset, reason) = action else {
                        Issue.record("Expected hard-cap lengthFallback commit")
                        return
                    }
                    #expect(reason == .lengthFallback)
                    #expect(abs(endOffset - 26.0) < 0.001)
                    #expect(samples.count == 260 * CoherePseudoStreamingBuffer.frameSampleCount)
                }
            }
            // The remaining 2.0s tail stays buffered and flushes on finish().
            guard case let .commit(tailSamples, finalEnd, finalReason) = buffer.finish() else {
                Issue.record("Expected trailing suffix on finish")
                return
            }
            #expect(finalReason == .terminal)
            #expect(abs(finalEnd - 28.0) < 0.001)
            #expect(tailSamples.count == 20 * CoherePseudoStreamingBuffer.frameSampleCount)
        }

        @Test("Long continuous speech stays in bounded, contiguous windows until flushed")
        func longSpeechStaysBoundedAndContiguous() {
            var buffer = CoherePseudoStreamingBuffer()
            let speech = [Float](repeating: 0.1, count: CoherePseudoStreamingBuffer.frameSampleCount)
            let frameCount = 6000
            var committedSamples = 0

            func expectContiguous(_ action: CoherePseudoStreamingBuffer.Action) {
                guard case let .commit(samples, endOffset, _) = action else { return }
                committedSamples += samples.count
                #expect(samples.count <= CoherePseudoStreamingBuffer.hardWindowCutSamples)
                #expect(abs(endOffset - Double(committedSamples) / Double(CoherePseudoStreamingBuffer.sampleRate)) < 0.001)
            }

            for _ in 0 ..< frameCount {
                buffer.appendSamples(speech).forEach(expectContiguous)
                if let draft = buffer.takeDraftIfDue() {
                    #expect(draft.samples.count <= CoherePseudoStreamingBuffer.hardWindowCutSamples)
                }
            }
            if let flushed = buffer.finish() {
                expectContiguous(flushed)
            }

            #expect(committedSamples == frameCount * CoherePseudoStreamingBuffer.frameSampleCount)
            #expect(buffer.finish() == nil)
        }

        @Test("LocalAgreement commits agreed prefix early only when trailing speech follows")
        func localAgreementCommitsEarlyWithTrailingSpeech() throws {
            var state = RealtimeStreamingTranscriptState()

            // Single draft with synthetic period must stay pending.
            let draft1 = state.updateLocalAgreementDraft("Hello everyone here. How are you doing today?", audioOffset: 1.5)
            #expect(draft1)
            #expect(state.stableSegments.isEmpty)
            let pendingID = try #require(state.pendingSegment?.id)

            // Revised first sentence resets agreement without early commit.
            let draft2 = state.updateLocalAgreementDraft("Hello, everyone else. Next sentence is starting now", audioOffset: 2.5)
            #expect(draft2)
            #expect(state.stableSegments.isEmpty)

            // Second consecutive draft agreeing on sentence 1 with >=3 trailing words commits sentence 1 early!
            let draft3 = state.updateLocalAgreementDraft(
                "Hello, everyone else. Next sentence is starting now today",
                audioOffset: 3.5
            )
            #expect(draft3)
            #expect(state.stableSegments.map(\.text) == ["Hello, everyone else."])
            #expect(state.stableSegments.first?.id == pendingID)
            #expect(state.pendingText == "Next sentence is starting now today")

            // Final pause commit strips already-committed prefix (even with punctuation drift) without duplicating.
            let finalCommit = state.commit(
                "Hello everyone else. Next sentence is starting now today.",
                boundaryReason: .pause,
                audioOffset: 4.0
            )
            #expect(finalCommit)
            state.beginEngineGeneration()
            #expect(state.stableSegments.map(\.text) == ["Hello, everyone else.", "Next sentence is starting now today."])
            #expect(state.pendingText.isEmpty)
        }

        @Test("Re-transcribed wording never repeats committed sentences", arguments: [
            "But here is the problem. When you build with Xcode 27.1, your app must support liquid glass.",
            "But here is the problem. When you build with Xcode 27, your app must support Liquid Glass.",
        ])
        func rewordedWindowDoesNotRepeatCommittedSentences(final: String) {
            let sentences = [
                "But here is the problem.",
                "When you build with Xcode 27.1, your app must support Liquid Glass.",
            ]
            let draft = sentences.joined(separator: " ") + " So every screen needs work"
            var state = RealtimeStreamingTranscriptState()
            state.updateLocalAgreementDraft(draft, audioOffset: 5)
            state.updateLocalAgreementDraft(draft + " today", audioOffset: 6.5)
            #expect(state.stableSegments.map(\.text) == sentences)

            var withTail = state
            withTail.commit(final + " So every screen needs work.", boundaryReason: .pause, audioOffset: 8)
            #expect(withTail.stableSegments.map(\.text) == sentences + ["So every screen needs work."])

            state.commit(final, boundaryReason: .pause, audioOffset: 8)
            #expect(state.stableSegments.map(\.text) == sentences)
        }

        @Test("Handles re-transcribed punctuation drift without duplicating committed sentences")
        func handlesPunctuationDriftInTranscriptState() {
            var state = RealtimeStreamingTranscriptState()
            _ = state.updatePartial("Hello everyone here. Today we start", audioOffset: 2.0)
            #expect(state.stableSegments.map(\.text) == ["Hello everyone here."])
            #expect(state.pendingText == "Today we start")

            let updated = state.updatePartial("Hello, everyone here. Today we start soon", audioOffset: 3.0)
            #expect(updated)
            #expect(state.stableSegments.map(\.text) == ["Hello everyone here."])
            #expect(state.pendingText == "Today we start soon")
        }
    }
#endif
