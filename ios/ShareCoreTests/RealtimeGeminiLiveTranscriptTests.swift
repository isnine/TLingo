import Foundation
import Testing

@testable import ShareCore

@Suite("RealtimeGeminiLiveTranscript")
struct RealtimeGeminiLiveTranscriptTests {
    @Test("Pairs at a pause even when the interpreter splits sentences")
    func pairsAtPause() {
        var transcript = RealtimeGeminiLiveTranscript()
        for text in ["大家好，今天", "我们来讨论一下实时翻译的效果，这个模型能", "不能同时翻译？", "我们等一下看看结果。"] {
            transcript.appendSource(text)
        }
        for text in ["Hello everyone,", " today we discuss translation.", " Can this model translate?", " Let's see."] {
            transcript.appendTranslation(text)
        }
        #expect(transcript.pairs.isEmpty)
        #expect(transcript.pendingTranslation == "Hello everyone, today we discuss translation. Can this model translate? Let's see.")

        transcript.settle()
        #expect(transcript.pairs == [
            SentencePair(
                original: "大家好，今天我们来讨论一下实时翻译的效果，这个模型能不能同时翻译？我们等一下看看结果。",
                translation: "Hello everyone, today we discuss translation. Can this model translate? Let's see."
            ),
        ])
        #expect(transcript.pendingSource.isEmpty)
    }

    @Test("A late translation joins the previous pair")
    func lateTranslationJoinsPreviousPair() {
        var transcript = RealtimeGeminiLiveTranscript()
        transcript.appendSource("Good morning everyone. Today we test")
        transcript.appendTranslation("大家早上好，今天我们测试")
        transcript.settle()
        transcript.appendTranslation("实时翻译。")
        transcript.settle()
        #expect(transcript.pairs == [
            SentencePair(original: "Good morning everyone. Today we test", translation: "大家早上好，今天我们测试实时翻译。"),
        ])
    }

    @Test("Long continuous speech is paired without waiting for a pause")
    func boundsOpenSource() {
        var transcript = RealtimeGeminiLiveTranscript()
        transcript.appendTranslation("Words")
        transcript.appendSource(String(repeating: "字", count: RealtimeGeminiLiveTranscript.maximumOpenSourceLength))
        #expect(transcript.pairs.count == 1)
        #expect(transcript.pendingSource.isEmpty)
    }
}
