import Foundation
@testable import ShareCore
import Testing

struct RealtimeHistorySpeakerSeparatorTests {
    private let turns = [
        RealtimeHistorySpeakerTurn(speakerID: "L1", start: 0, end: 4),
        RealtimeHistorySpeakerTurn(speakerID: "L2", start: 4.2, end: 9),
        RealtimeHistorySpeakerTurn(speakerID: "L1", start: 20, end: 25),
    ]

    private func track(_ segments: [RealtimeHistoryTrackSegment]) -> RealtimeHistoryTrack {
        RealtimeHistoryTrack(
            recognitionModelID: "cohere-transcribe-2.0-nano",
            recognitionModelDisplayName: "Cohere",
            translationProviderID: "apple_translator",
            translationProviderDisplayName: "Apple",
            segments: segments
        )
    }

    private func segment(_ offset: TimeInterval, _ duration: TimeInterval = 0.5) -> RealtimeHistoryTrackSegment {
        RealtimeHistoryTrackSegment(offset: offset, duration: duration, sourceText: "a", relation: .sourceOnly)
    }

    private func session(tracks: [RealtimeHistoryTrack]) -> RealtimeHistorySession {
        RealtimeHistorySession(
            requestID: UUID(),
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 130),
            duration: 30,
            inputSource: "Microphone",
            sourceLanguage: "English",
            targetLanguage: "Spanish",
            modelID: "apple_translator",
            modelDisplayName: "Apple",
            segments: [],
            tracks: tracks
        )
    }

    @Test func liveSegmentsTakeWhoeverSpeaksUntilTheNextOne() {
        // The second one starts in the first speaker's last words; the fourth falls in silence.
        let labeled = track([segment(0), segment(3.5), segment(9.2), segment(16)]).labelingSpeakers(with: turns)
        #expect(labeled.segments.map(\.speakerID) == ["L1", "L2", "L2", "L1"])
    }

    @Test func timedSegmentsIgnoreWhatFollowsThem() {
        let labeled = track([segment(1, 2), segment(30, 2)]).labelingSpeakers(with: turns)
        #expect(labeled.segments.map(\.speakerID) == ["L1", "L1"])
    }

    @Test func labeledTracksStayUnchanged() {
        var existing = track([segment(0), segment(5)])
        existing.segments[0].speakerID = "G1"
        #expect(existing.labelingSpeakers(with: turns) == existing)
        #expect(track([segment(0)]).labelingSpeakers(with: []).segments[0].speakerID == nil)
    }

    @MainActor @Test func timelinesSurviveStorageAndLaterSaves() throws {
        let incoming = session(tracks: [track([segment(0)])])
        var current = incoming
        current.speakerTimelines = [RealtimeHistorySpeakerTimeline(source: .microphone, turns: turns)]
        let decoded = try JSONDecoder().decode(RealtimeHistorySession.self, from: JSONEncoder().encode(current))
        #expect(decoded.speakerTimelines == current.speakerTimelines)
        let merged = TranslationHistoryService.mergingRealtimeAutosave(incoming, into: current)
        #expect(merged.speakerTimelines == current.speakerTimelines)
    }

    @Test func historySavedBeforeThisFeatureStillOpens() throws {
        let data = try JSONEncoder().encode(session(tracks: [track([segment(0)])]))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["speakerTimelines"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(RealtimeHistorySession.self, from: old).speakerTimelines.isEmpty)
    }
}
