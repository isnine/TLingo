@testable import ShareCore
import Testing

@Suite("SegmentedTranslation")
struct SegmentedTranslationTests {
    @Test("Segments keep all of the text and stay within the limit", arguments: [
        String(repeating: "One sentence here. Another one follows!\n\n", count: 60),
        String(repeating: "这是一个没有换行的长段落。", count: 100),
        String(repeating: "word ", count: 500),
        String(repeating: "👩‍👩‍👧‍👦", count: 80),
    ])
    func keepsAllText(source: String) {
        let segments = SegmentedTranslation.segments(of: source, maximumBytes: 300)
        #expect(segments.count > 1)
        #expect(segments.map { $0.text + $0.separator }.joined() == source)
        #expect(segments.allSatisfy { !$0.text.isEmpty && $0.text.utf8.count <= 300 })
    }

    @Test("Short text stays in one segment")
    func shortText() {
        #expect(SegmentedTranslation.segments(of: "Hello.\nWorld.").map(\.text) == ["Hello.\nWorld."])
    }

    @Test("Joins translations in source order when later segments finish first")
    func joinsInOrder() async throws {
        let segments = ["a", "b", "c", "d"].map { SegmentedTranslation.Segment(text: $0, separator: "\n") }
        let result = try await SegmentedTranslation.translate(segments) { index, text, _ in
            try await Task.sleep(for: .milliseconds(40 - index * 10))
            return text.uppercased()
        }
        #expect(result == "A\nB\nC\nD\n")
    }
}
