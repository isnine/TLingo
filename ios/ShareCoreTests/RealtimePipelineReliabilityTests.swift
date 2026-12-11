import AVFoundation
import Foundation
import Testing

@testable import ShareCore

#if os(macOS)
    @Suite("Realtime pipeline reliability")
    struct RealtimePipelineReliabilityTests {
        @Test("Paused fanout does not advance the audio timeline")
        func pausedFanoutDoesNotAdvanceTimeline() throws {
            let fanout = RealtimePipelineAudioFanout()
            let format = try #require(AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
            ))
            let buffer = try #require(AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: 1600
            ))
            buffer.frameLength = 1600

            fanout.append(buffer)
            fanout.setPaused(true)
            fanout.append(buffer)
            #expect(abs(fanout.currentAudioOffset - 0.1) < 0.0001)

            fanout.setPaused(false)
            fanout.append(buffer)
            #expect(abs(fanout.currentAudioOffset - 0.2) < 0.0001)
        }

        #if arch(arm64) && canImport(FluidAudio)
            @Test("Bounds pending FluidAudio input")
            func boundsPendingFluidAudioInput() {
                #expect(RealtimeFluidAudioRecognizer.acceptsPendingAudio(
                    pendingSampleCount: 15 * 16000,
                    incomingSampleCount: 16000,
                    sampleRate: 16000
                ))
                #expect(!RealtimeFluidAudioRecognizer.acceptsPendingAudio(
                    pendingSampleCount: 30 * 16000,
                    incomingSampleCount: 1,
                    sampleRate: 16000
                ))
            }
        #endif

        @MainActor
        @Test("New structured lane ignores recognition before activation")
        func newStructuredLaneIgnoresEarlierRecognition() {
            let runtime = makeRuntime(.cohereTranscribe2Nano)
            let earlier = segment("Earlier.", 0, 5)
            let active = segment("Active.", 10, 15)

            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: [earlier, active],
                audioOffset: 15
            )))

            #expect(runtime.snapshot.sourceText == "Active.")
            #expect(runtime.trackSnapshot().segments.map(\.id) == [active.id])
        }

        @MainActor
        @Test("New Apple Speech lane removes its subscription baseline")
        func newAppleSpeechLaneRemovesBaseline() {
            let runtime = makeRuntime(.appleSpeech, baseline: RealtimeRecognitionSnapshot(stableText: "Earlier."))

            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: "Earlier. Active.",
                audioOffset: 15
            )))

            #expect(runtime.snapshot.sourceText == "Active.")
            #expect(runtime.trackSnapshot().segments.map(\.sourceText) == ["Active."])
        }

        @MainActor
        @Test("Matches translated History metadata by source text")
        func matchesTranslatedHistoryMetadataBySourceText() async {
            let runtime = makeRuntime(
                .cohereTranscribe2Nano,
                .appleTranslator,
                startedOffset: 0,
                displayMode: .bilingual,
                elapsed: 10
            ) { request in
                if request.translationText == "First." {
                    throw NSError(domain: "Translation", code: 1)
                }
                return ModelExecutionResult(
                    modelID: request.provider.modelID,
                    duration: 0,
                    response: .success("第二句。"),
                    sentencePairs: [SentencePair(original: request.translationText, translation: "第二句。")]
                )
            }
            let second = segment("Second.", 5, 10)

            runtime.receiveRecognition(RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableSegments: [segment("First.", 0, 4), second],
                audioOffset: 10
            )))
            for _ in 0 ..< 50 {
                guard runtime.snapshot.sentencePairs.count < 1 else { break }
                await Task.yield()
            }

            let trackSegment = runtime.trackSnapshot().segments.first
            #expect(trackSegment?.sourceText == "Second.")
            #expect(trackSegment?.id == second.id)
            #expect(trackSegment?.offset == 5)
        }

        private func segment(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> RealtimeRecognitionSegment {
            RealtimeRecognitionSegment(text: text, startOffset: start, endOffset: end, boundaryReason: .modelEOU)
        }

        @MainActor
        private func makeRuntime(
            _ model: RecognitionModelDescriptor,
            _ provider: RealtimeTranslationProvider = .transcriptionOnly,
            startedOffset: TimeInterval = 10,
            baseline: RealtimeRecognitionSnapshot? = nil,
            displayMode: RealtimeCaptionDisplayMode = .sourceOnly,
            elapsed: TimeInterval = 15,
            translationExecutor: ((RealtimeTextTranslationRequest) async throws -> ModelExecutionResult)? = nil
        ) -> RealtimeLaneRuntime {
            RealtimeLaneRuntime(
                configuration: RealtimeLaneConfiguration(recognitionModelID: model.id, translationProvider: provider),
                sourceLanguage: .english,
                targetLanguage: .simplifiedChinese,
                startedOffset: startedOffset,
                recognitionBaseline: baseline,
                displayMode: { displayMode },
                elapsed: { elapsed },
                translationExecutor: translationExecutor
            )
        }
    }
#endif
