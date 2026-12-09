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

    @Test("Long continuous speech is paired once the translation ends a sentence")
    func boundsOpenSource() {
        var transcript = RealtimeGeminiLiveTranscript()
        transcript.appendTranslation("Words")
        transcript.appendSource(String(repeating: "字", count: RealtimeGeminiLiveTranscript.maximumOpenSourceLength))
        #expect(transcript.pairs.isEmpty)
        transcript.appendTranslation(".")
        #expect(transcript.pairs.count == 1)
        #expect(transcript.pendingSource.isEmpty)
    }

    @Test("Long speech keeps the source after its last sentence end open")
    func splitsLongSourceAtSentenceEnd() {
        var transcript = RealtimeGeminiLiveTranscript()
        let filler = String(repeating: "word ", count: 60)
        transcript.appendSource(filler + "Now, it is an entry point for the whole app. This")
        transcript.appendTranslation("现在，它是整个")
        #expect(transcript.pairs.isEmpty)
        transcript.appendSource(" brings a problem. Not every")
        transcript.appendTranslation("应用程序的入口点。这带来了一个问题。")
        #expect(transcript.pairs == [
            SentencePair(
                original: filler + "Now, it is an entry point for the whole app. This brings a problem.",
                translation: "现在，它是整个应用程序的入口点。这带来了一个问题。"
            ),
        ])
        #expect(transcript.pendingSource == "Not every")
    }

    @Test("Very long speech is paired even mid-sentence")
    func hardBoundsOpenSource() {
        var transcript = RealtimeGeminiLiveTranscript()
        transcript.appendTranslation("Words")
        transcript.appendSource(String(repeating: "字", count: RealtimeGeminiLiveTranscript.hardMaximumOpenSourceLength))
        #expect(transcript.pairs.count == 1)
        #expect(transcript.pendingSource.isEmpty)
    }
}
