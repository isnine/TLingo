import Foundation
@testable import ShareCore
import Testing

@Suite("RealtimeCaptionLineBreaker")
struct RealtimeCaptionLineBreakerTests {
    private func lines(_ text: String) -> [String] {
        RealtimeCaptionLineBreaker.broken(text).components(separatedBy: RealtimeCaptionLineBreaker.separator)
    }

    @Test("Breaks after sentences but not inside numbers or short openers")
    func sentences() {
        #expect(lines("Hello, Mr. Smith. Version 3.5 costs 1,000 dollars. \"Is it out yet?\" Yes.") == [
            "Hello, Mr. Smith.", "Version 3.5 costs 1,000 dollars.", "\"Is it out yet?\"", "Yes.",
        ])
        #expect(lines("外面天气很暖和。你觉得呢？好。") == ["外面天气很暖和。", "你觉得呢？好。"])
    }

    @Test("Breaks a long run of clauses at a comma")
    func clauses() {
        #expect(lines("大家好，我叫小林，今天早上我6点就起床了，外面天气很暖和，我先去楼下买了一杯咖啡") == [
            "大家好，我叫小林，今天早上我6点就起床了，", "外面天气很暖和，我先去楼下买了一杯咖啡",
        ])
    }

    @Test("Streamed text never reflows")
    func streaming() {
        let text = "大家好，我叫小林，今天早上我6点就起床了，外面很暖和。\"Really?\" he asked... Then we left, slowly, for the office, by train."
        let full = RealtimeCaptionLineBreaker.broken(text)
        for end in text.indices {
            let partial = RealtimeCaptionLineBreaker.broken(String(text[..<end]))
            #expect(full.hasPrefix(partial.trimmingCharacters(in: .whitespaces)))
        }
    }
}
