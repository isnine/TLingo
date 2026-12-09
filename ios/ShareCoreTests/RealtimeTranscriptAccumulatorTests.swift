//
//  RealtimeTranscriptAccumulatorTests.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

private extension RealtimeTranscriptAccumulator {
    /// Appends a recognizer result with the given state.
    @discardableResult
    mutating func recognize(
        _ text: String,
        _ state: RealtimeRecognitionState,
        confidence: Double = 0.5,
        afterLongSilence: Bool = false
    ) -> String {
        append(
            RealtimeRecognitionResult(text: text, confidence: confidence, state: state),
            afterLongSilence: afterLongSilence
        )
    }
}

@Suite("RealtimeTranscriptAccumulator")
struct RealtimeTranscriptAccumulatorTests {
    @Test("Canonical snapshots replace the full transcript without replay")
    func canonicalSnapshotsReplaceWithoutReplay() {
        var accumulator = RealtimeTranscriptAccumulator()
        let earlier = "Graduation ceremony. Well I remember this. That was five years ago."

        accumulator.append(
            RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: earlier,
                volatileText: "I graduated from my high school"
            )),
            afterLongSilence: false
        )
        let result = accumulator.append(
            RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                stableText: "\(earlier) I graduated from my high school.",
                volatileText: "And I remember my teacher"
            )),
            afterLongSilence: false
        )

        #expect(result == "\(earlier) I graduated from my high school. And I remember my teacher")
        #expect(result.components(separatedBy: "Graduation ceremony.").count == 2)
        #expect(!result.contains("\n"))
    }

    @Test("Extends partial recognition without duplicating earlier words")
    func extendsPartialRecognition() {
        var accumulator = RealtimeTranscriptAccumulator()

        let first = accumulator.append("hello", afterLongSilence: false)
        let second = accumulator.append("hello world", afterLongSilence: false)

        #expect(first == "hello")
        #expect(second == "hello world")
        #expect(accumulator.visibleText == "hello world")
    }

    @Test("Long silence splits cumulative partials without duplicating repeats")
    func longSilenceSplitsCumulativePartials() {
        let cases: [(first: String, second: String, result: String, committed: String, partial: String)] = [
            ("hello", "hello world", "hello\n\nworld", "hello", "world"),
            ("hello", "hello", "hello", "hello", ""),
            ("绿色地冰先生", "绿色地冰先生也许我的一", "绿色地冰先生\n\n也许我的一", "绿色地冰先生", "也许我的一"),
        ]
        for item in cases {
            var accumulator = RealtimeTranscriptAccumulator()
            accumulator.recognize(item.first, .partial)
            let result = accumulator.recognize(item.second, .partial, afterLongSilence: true)
            #expect(result == item.result, "\(item.second)")
            #expect(accumulator.committedText == item.committed, "\(item.second)")
            #expect(accumulator.partialText == item.partial, "\(item.second)")
        }
    }

    @Test("Drops committed tail overlap after long silence")
    func dropsCommittedTailOverlapAfterLongSilence() {
        let committed = """
        Uploaded.

        I decided to leave my software engineering job at Google.

        I wanted to talk about that today.
        """
        var accumulator = RealtimeTranscriptAccumulator(committedText: committed, partialText: "")
        let result = accumulator.append(
            """
            I decided to leave my software engineering job at Google. I wanted to talk about that today. So the first reason
            """,
            afterLongSilence: true
        )
        #expect(result == "\(committed)\n\nSo the first reason")
        #expect(accumulator.committedText == committed)
        #expect(accumulator.partialText == "So the first reason")
    }

    @Test("Replaces revised cumulative partial after long silence")
    func replacesRevisedCumulativePartialAfterLongSilence() {
        let committed = "And that's really kind of\n\nwhat it came down to."
        let revised = "Uh, I didn't really feel a lot of passion for the things that I was doing, and that is true at Google."
        var accumulator = RealtimeTranscriptAccumulator(
            committedText: committed,
            partialText: "Uh I didn't really feel a lot of passion for the things that I was doing and that is true"
        )

        let result = accumulator.append(revised, afterLongSilence: true)

        #expect(result == "\(committed)\n\n\(revised)")
        #expect(accumulator.committedText == committed)
        #expect(accumulator.partialText == revised)
    }

    @Test("Final recognition after long silence does not duplicate the partial")
    func finalRecognitionAfterLongSilenceDoesNotDuplicatePartial() {
        var accumulator = RealtimeTranscriptAccumulator()

        accumulator.recognize("hello", .partial)
        let result = accumulator.recognize("hello world", .final, confidence: 0.9, afterLongSilence: true)

        #expect(result == "hello world")
        #expect(accumulator.committedText == "hello world")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Final cumulative snapshots replace the previous committed segment")
    func finalCumulativeSnapshotsReplacePreviousCommittedSegment() {
        var accumulator = RealtimeTranscriptAccumulator()

        accumulator.recognize("who", .final)
        let second = accumulator.recognize("who was", .final)
        let third = accumulator.recognize("who was walking", .final)

        #expect(second == "who was")
        #expect(third == "who was walking")
        #expect(accumulator.committedText == "who was walking")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Final cumulative snapshot replaces committed segment after matching partial")
    func finalCumulativeSnapshotReplacesCommittedSegmentAfterMatchingPartial() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("I I may", .final)
        accumulator.recognize("I I may Twitter", .partial)
        let result = accumulator.recognize("I I may Twitter", .final)

        #expect(result == "I I may Twitter")
        #expect(accumulator.committedText == "I I may Twitter")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Partial cumulative snapshot replaces previous committed segment")
    func partialCumulativeSnapshotReplacesPreviousCommittedSegment() {
        var accumulator = RealtimeTranscriptAccumulator()

        accumulator.recognize("巴西", .final)
        let partial = accumulator.recognize("巴西原", .partial)
        let final = accumulator.recognize("巴西原", .final)

        #expect(partial == "巴西原")
        #expect(final == "巴西原")
        #expect(accumulator.committedText == "巴西原")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Final cumulative snapshot keeps unfinished partial suffix")
    func finalCumulativeSnapshotKeepsUnfinishedPartialSuffix() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("I I may Twitter Where", .final)
        accumulator.recognize("I I may Twitter Where here technical", .partial)
        let result = accumulator.recognize("I I may Twitter Where here", .final)

        #expect(result == "I I may Twitter Where here\n\ntechnical")
        #expect(accumulator.committedText == "I I may Twitter Where here")
        #expect(accumulator.partialText == "technical")
    }

    @Test("Azure cumulative snapshots keep committed prefix and pending suffix")
    func azureCumulativeSnapshotsKeepCommittedPrefixAndPendingSuffix() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("已经 everyone", .partial)
        accumulator.recognize("已经", .final)
        let partial = accumulator.recognize("已经 everyone is", .partial)
        accumulator.recognize("已经 everyone", .final)
        let final = accumulator.recognize("已经 everyone is by", .final)
        #expect(partial == "已经\n\neveryone is")
        #expect(final == "已经 everyone is by")
        #expect(accumulator.committedText == "已经 everyone is by")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Commits previous partial after long silence or when recognition starts a new phrase")
    func commitsPreviousPartialOnNewPhrase() {
        for afterLongSilence in [true, false] {
            var accumulator = RealtimeTranscriptAccumulator()
            accumulator.append("hello world", afterLongSilence: false)
            let result = accumulator.append("good morning", afterLongSilence: afterLongSilence)
            #expect(result == "hello world\n\ngood morning", "afterLongSilence: \(afterLongSilence)")
            #expect(accumulator.visibleText == "hello world\n\ngood morning", "afterLongSilence: \(afterLongSilence)")
        }
    }

    @Test("Replaces case-only and same-sentence recognition corrections without duplicating the sentence")
    func replacesSameSentenceRecognitionCorrections() {
        for (first, revised) in [
            ("where is it?", "Where is it?"),
            ("This is the Sec sauce.", "This is the secret sauce."),
        ] {
            var accumulator = RealtimeTranscriptAccumulator()
            accumulator.append(first, afterLongSilence: false)
            let result = accumulator.append(revised, afterLongSilence: false)
            #expect(result == revised)
            #expect(accumulator.visibleText == revised)
        }
    }

    @Test("Keeps short Chinese recognition revisions in the same partial sentence")
    func keepsShortChineseRecognitionRevisionsInSamePartialSentence() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.append("绿色地冰线", afterLongSilence: false)
        let result = accumulator.append("绿色地冰先生", afterLongSilence: false)

        #expect(result == "绿色地冰先生")
        #expect(accumulator.committedText.isEmpty)
        #expect(accumulator.partialText == "绿色地冰先生")
    }

    @Test("Keeps Chinese realtime revisions in one sentence until final recognition")
    func keepsChineseRealtimeRevisionsInOneSentenceUntilFinalRecognition() {
        var accumulator = RealtimeTranscriptAccumulator()
        for partial in [
            "绿色地冰线",
            "绿色地冰先生",
            "绿色地平先生我",
            "绿色地平先生我专",
            "绿色地平先生我穿着",
            "绿色地平先生我穿着这次",
            "绿色地平先生我穿着这次堕落",
        ] {
            accumulator.recognize(partial, .partial)
        }
        let result = accumulator.recognize("绿色地冰先生我穿着这次堕落", .final, confidence: 0.9)

        #expect(result == "绿色地冰先生我穿着这次堕落")
        #expect(accumulator.committedText == "绿色地冰先生我穿着这次堕落")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Final Chinese cumulative snapshots replace the previous committed segment")
    func finalChineseCumulativeSnapshotsReplacePreviousCommittedSegment() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("绿色地平先生我穿着这次堕落", .final, confidence: 0.9)
        let result = accumulator.recognize("绿色地冰先生我穿着这次堕落", .final, confidence: 0.9)

        #expect(result == "绿色地冰先生我穿着这次堕落")
        #expect(accumulator.committedText == "绿色地冰先生我穿着这次堕落")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Commits unrelated Chinese partial recognition as a new phrase")
    func commitsUnrelatedChinesePartialRecognitionAsNewPhrase() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.append("绿色地冰先生", afterLongSilence: false)
        let result = accumulator.append("也许我的一", afterLongSilence: false)

        #expect(result == "绿色地冰先生\n\n也许我的一")
        #expect(accumulator.committedText == "绿色地冰先生")
        #expect(accumulator.partialText == "也许我的一")
    }

    @Test("Keeps partial recognition out of translation source")
    func keepsPartialRecognitionOutOfTranslationSource() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.append("I think this works. However I am not done", afterLongSilence: false)
        #expect(accumulator.translationSourceText.isEmpty)
        #expect(accumulator.pendingSentenceText == "I think this works. However I am not done")
    }

    @Test("Treats committed text as translation source after silence")
    func treatsCommittedTextAsTranslationSourceAfterSilence() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.append("hello world", afterLongSilence: false)
        accumulator.append("good morning", afterLongSilence: true)
        #expect(accumulator.translationSourceText == "hello world")
        #expect(accumulator.pendingSentenceText == "good morning")
    }

    @Test("Commits current partial when silence closes sentence")
    func commitsCurrentPartialWhenSilenceClosesSentence() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.append("hello world", afterLongSilence: false)
        let result = accumulator.commitPartial()

        #expect(result == "hello world")
        #expect(accumulator.translationSourceText == "hello world")
        #expect(accumulator.pendingSentenceText.isEmpty)
    }

    @Test("Final recognition commits text while partial recognition remains pending")
    func finalRecognitionCommitsTextWhilePartialRecognitionRemainsPending() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("hello wor", .partial)
        #expect(accumulator.visibleText == "hello wor")
        #expect(accumulator.committedText.isEmpty)
        #expect(accumulator.partialText == "hello wor")
        accumulator.recognize("hello world", .final, confidence: 0.9)
        #expect(accumulator.visibleText == "hello world")
        #expect(accumulator.committedText == "hello world")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Final that adds fillers around the volatile words replaces them")
    func finalWithFillerReplacesVolatileWords() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("Earlier sentence.", .final)
        accumulator.recognize("specifically", .partial)
        accumulator.recognize("Uh, specifically.", .final)
        #expect(accumulator.committedText == "Earlier sentence.\n\nUh, specifically.")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("A short new sentence sharing words with the previous one does not replace it")
    func shortSentenceSharingWordsDoesNotReplacePrevious() {
        var accumulator = RealtimeTranscriptAccumulator()
        let first = "Language, uh, specifically, I want to answer the question, is English a beautiful language?"
        accumulator.recognize("Language specifically, I want to answer the question, is English a beautiful", .partial)
        accumulator.recognize("Is it a beautiful language", .partial)
        accumulator.recognize(first, .final)
        accumulator.recognize("Is it a beautiful language?", .final)
        #expect(accumulator.committedText == "\(first)\n\nIs it a beautiful language?")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Chinese partials that gain punctuation mid-phrase revise instead of duplicating")
    func chinesePartialPunctuationRevises() {
        var accumulator = RealtimeTranscriptAccumulator()
        accumulator.recognize("测测这个线呢有两种刀法一种叫冲冲刀空刀就是你", .partial)
        accumulator.recognize("测测这个线呢 ，有两种刀法一种叫冲刀空刀就是你看从右往左靠这", .partial)
        accumulator.recognize("测测这个线呢 ，有两种刀法 ，一种叫冲刀空刀就是你看从右往左靠这个刀有点平大概 60度 ，然后", .final)
        #expect(accumulator.committedText == "测测这个线呢 ，有两种刀法 ，一种叫冲刀空刀就是你看从右往左靠这个刀有点平大概 60度 ，然后")
        #expect(accumulator.partialText.isEmpty)
    }

    @Test("Snapshot stable text keeps recognizer paragraph breaks")
    func snapshotKeepsParagraphBreaks() {
        let snapshot = RealtimeRecognitionSnapshot(stableText: "So,\n\nAnd that's  a different type.")

        #expect(snapshot.stableText == "So,\n\nAnd that's a different type.")
    }
}
