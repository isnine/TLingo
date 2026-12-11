@testable import ShareCore
import Testing

struct RealtimeHistorySpeakerIdentifierTests {
    private func word(_ text: String, _ speaker: Int, _ start: Double, _ end: Double) -> RealtimeHistorySpeakerWord {
        RealtimeHistorySpeakerWord(text: text, speaker: speaker, start: start, end: end)
    }

    @Test func windowsKeepOneNumberPerVoice() {
        let first = [word("a", 0, 0, 5), word("b", 1, 12, 14), word("c", 0, 15, 18)]
        // The second window starts at 10 s, hears the other voice first and meets a new one.
        let second = [word("b", 0, 12, 14), word("c", 1, 15, 18), word("d", 2, 21, 22), word("e", 0, 23, 24)]
        let merged = RealtimeHistorySpeakerIdentifier.merging(second, into: first, overlap: 10 ..< 20)
        #expect(merged == [
            word("a", 0, 0, 5), word("b", 1, 12, 14), word("c", 0, 15, 18), word("d", 2, 21, 22), word("e", 1, 23, 24),
        ])
    }

    @Test func segmentsFollowSpeakerTurns() {
        let words = [word("Hi ", 0, 0, 1), word("there. ", 0, 1, 2), word("你好。", 1, 2, 3), word("Later", 1, 8, 9)]
        let segments = RealtimeHistorySpeakerIdentifier.segments(from: words, source: .microphone)
        #expect(segments.map(\.speaker) == [0, 1, 1])
        #expect(segments.map(\.transcript.text) == ["Hi there.", "你好。", "Later"])
    }
}
