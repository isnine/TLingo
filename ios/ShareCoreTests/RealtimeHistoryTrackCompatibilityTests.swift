import Foundation
import Testing

@testable import ShareCore

@Suite("Realtime history track compatibility")
struct RealtimeHistoryTrackCompatibilityTests {
    @Test("Decodes legacy track fields with compatible defaults")
    func decodesLegacyTrackFields() throws {
        let data = Data("""
        {
          "id": "00000000-0000-0000-0000-000000000021",
          "startedOffset": 0,
          "recognitionModelID": "apple-speech",
          "recognitionModelDisplayName": "Apple Speech",
          "translationProviderID": "apple-translate",
          "translationProviderDisplayName": "Apple Translate",
          "segments": [
            {
              "id": "00000000-0000-0000-0000-000000000022",
              "offset": 3,
              "sourceText": "Hello",
              "translatedText": "Hola",
              "relation": "paired"
            }
          ]
        }
        """.utf8)

        let track = try JSONDecoder().decode(RealtimeHistoryTrack.self, from: data)

        #expect(track.audioSource == nil)
        #expect(track.segments.first?.duration == 0.5)
        #expect(track.segments.first?.speakerID == nil)
    }

    @Test("Round trips imported audio source")
    func roundTripsImportedAudioSource() throws {
        let track = RealtimeHistoryTrack(
            audioSource: .importedAudio,
            recognitionModelID: RecognitionModelDescriptor.mossTranscribeDiarize.id,
            recognitionModelDisplayName: RecognitionModelDescriptor.mossTranscribeDiarize.title,
            translationProviderID: RealtimeTranslationProvider.transcriptionOnly.rawValue,
            translationProviderDisplayName: RealtimeTranslationProvider.transcriptionOnly.title
        )

        let decoded = try JSONDecoder().decode(
            RealtimeHistoryTrack.self,
            from: JSONEncoder().encode(track)
        )

        #expect(decoded.audioSource == .importedAudio)
    }

    @Test("Uses conversation layout only when two speakers cover more than half")
    func dominantConversationSpeakers() {
        let conversation = track(speakers: [("S01", 5), ("S02", 3), ("S03", 2)])
        #expect(conversation.dominantConversationSpeakerIDs == ["S01", "S02"])

        // Two speakers covering half or less keep the leading layout.
        let leading = track(speakers: [("S01", 3), ("S02", 3), ("S03", 3), ("S04", 3)])
        #expect(leading.dominantConversationSpeakerIDs == nil)
    }

    @Test("Merges chunk-scoped MOSS speaker IDs for conversation layout")
    func groupsChunkScopedMOSSConversationSpeakers() {
        let moss = track(
            modelID: RecognitionModelDescriptor.mossTranscribeDiarize.id,
            speakers: [("P1-S01", 3), ("P2-S01", 2), ("P1-S02", 2), ("P2-S02", 2), ("P1-S03", 3)]
        )

        #expect(moss.dominantConversationSpeakerIDs == ["S01", "S02"])
        #expect(moss.conversationSpeakerID(for: "P2-S01") == "S01")
    }

    @Test("Finds the closest subtitle segment for fuzzy seeking")
    func closestSegmentForFuzzySeeking() throws {
        let segments = [10.0, 20.0].map { RealtimeHistoryTrackSegment(offset: $0, duration: 5, relation: .sourceOnly) }
        let seekable = track(segments: segments)

        #expect(seekable.closestSegmentID(to: 12) == segments[0].id)
        #expect(seekable.closestSegmentID(to: 18) == segments[1].id)
    }

    private func track(
        modelID: String = "moss",
        speakers: [(String, TimeInterval)] = [],
        segments: [RealtimeHistoryTrackSegment] = []
    ) -> RealtimeHistoryTrack {
        RealtimeHistoryTrack(
            recognitionModelID: modelID,
            recognitionModelDisplayName: "MOSS",
            translationProviderID: "apple",
            translationProviderDisplayName: "Apple",
            segments: segments + speakers.map { speaker, duration in
                RealtimeHistoryTrackSegment(offset: 0, duration: duration, speakerID: speaker, relation: .sourceOnly)
            }
        )
    }
}
