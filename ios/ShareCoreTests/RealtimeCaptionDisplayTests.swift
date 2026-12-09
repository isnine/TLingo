//
//  RealtimeCaptionDisplayTests.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

private let firstSource = "I think people should talk about what has worked for them."
private let firstTranslation = "我认为人们应该谈论什么对他们有用。"
private let firstPair = SentencePair(original: firstSource, translation: firstTranslation)
private let pendingSource = "However, I don't think people should"
private let helloPair = SentencePair(original: "Hello world.", translation: "你好。")
private let longUnpunctuatedText =
    "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen"

private func line(
    _ id: String,
    _ kind: RealtimeCaptionLine.Kind,
    _ text: String,
    pending: Bool = false
) -> RealtimeCaptionLine {
    RealtimeCaptionLine(id: id, kind: kind, text: text, isPending: pending)
}

@Suite("RealtimeCaptionDisplay")
struct RealtimeCaptionDisplayTests {
    @Test("Compact captions retain the latest bilingual pair")
    func compactCaptionsRetainPair() {
        let lines = [
            line("old-source", .source, "Old source"),
            line("old-translation", .translation, "Old translation"),
            line("source", .source, "Source"),
            line("translation", .translation, "Translation"),
        ]
        let group = { (lines: [RealtimeCaptionLine]) in RealtimeCaptionDisplay.latestCaptionGroup(lines).map(\.id) }
        #expect(group(lines) == ["source", "translation"])
        #expect(group(Array(lines.prefix(3))) == ["old-source", "old-translation"])
        #expect(group(lines.filter { $0.kind == .source }) == ["source"])
        #expect(group(lines.filter { $0.kind == .translation }) == ["translation"])
        #expect(group([]).isEmpty)
    }

    @Test("Cycles through modes, picks distinct icons and language button titles")
    func captionModePresentation() {
        let cases: [(RealtimeCaptionDisplayMode, RealtimeCaptionDisplayMode, String, String?)] = [
            (.sourceOnly, .translationOnly, "quote.bubble", "English"),
            (.translationOnly, .bilingual, "quote.bubble", "日本語"),
            (.bilingual, .sourceOnly, "translate", nil),
        ]
        for (mode, next, icon, title) in cases {
            #expect(mode.next == next, "\(mode)")
            #expect(mode.systemImageName == icon, "\(mode)")
            #expect(mode.buttonTitle(sourceLanguageName: "English", targetLanguageName: "日本語") == title, "\(mode)")
        }
    }

    @Test("Limits caption display window to the latest lines")
    func limitsCaptionDisplayWindowToLatestLines() {
        let lines = (0 ..< 6).map { line("\($0)", .source, "Line \($0)") }
        #expect(RealtimeCaptionDisplay.displayWindow(lines, limit: 3).map(\.text) == ["Line 3", "Line 4", "Line 5"])
    }

    @Test("Builds alternating source and translation lines from sentence pairs")
    func buildsAlternatingLines() {
        let secondPair = SentencePair(
            original: "However, I don't think people should propose something as the absolute best technique.",
            translation: "然而，我认为人们不应该把某种方法说成绝对最好的技巧。"
        )
        let lines = RealtimeCaptionDisplay.lines(from: [firstPair, secondPair])
        #expect(lines.map(\.kind) == [.source, .translation, .source, .translation])
        #expect(lines.map(\.text) == [firstSource, firstTranslation, secondPair.original, secondPair.translation])
    }

    @Test("Filters caption lines by display mode")
    func filtersLinesByDisplayMode() {
        let sourceOnlyLines = RealtimeCaptionDisplay.lines(from: [firstPair], mode: .sourceOnly)
        let translationOnlyLines = RealtimeCaptionDisplay.lines(from: [firstPair], mode: .translationOnly)
        let bilingualLines = RealtimeCaptionDisplay.lines(from: [firstPair], mode: .bilingual)
        #expect(sourceOnlyLines.map(\.kind) == [.source])
        #expect(sourceOnlyLines.map(\.text) == [firstSource])
        #expect(translationOnlyLines.map(\.kind) == [.translation])
        #expect(translationOnlyLines.map(\.text) == [firstTranslation])
        #expect(bilingualLines.map(\.kind) == [.source, .translation])
    }

    @Test("Appends pending source sentence after completed pairs")
    func appendsPendingSourceSentence() {
        let lines = RealtimeCaptionDisplay.lines(from: [firstPair], pendingSource: pendingSource)
        #expect(lines.map(\.kind) == [.source, .translation, .source])
        #expect(lines.map(\.text) == [firstSource, firstTranslation, pendingSource])
        #expect(lines.map(\.isPending) == [false, false, true])
    }

    @Test("Shows in-flight source before translation arrives, hiding it during the grace delay")
    func inFlightSourceFollowsGraceDelay() {
        let lines = { (shows: Bool) in
            RealtimeCaptionDisplay.lines(
                from: [],
                translatedSource: firstSource,
                pendingSource: pendingSource,
                showsUntranslatedSource: shows
            )
        }
        #expect(lines(true).map(\.kind) == [.source, .source])
        #expect(lines(true).map(\.text) == [firstSource, pendingSource])
        #expect(lines(false).isEmpty)
    }

    @Test("Shows paired translation during source grace delay")
    func showsPairedTranslationDuringSourceGraceDelay() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [firstPair],
            translatedSource: firstSource,
            showsUntranslatedSource: false
        )

        #expect(lines.map(\.kind) == [.source, .translation])
        #expect(lines.map(\.text) == [firstSource, firstTranslation])
    }

    @Test("Hides newer untranslated source while keeping translated pairs")
    func hidesNewerUntranslatedSourceWhileKeepingTranslatedPairs() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [helloPair],
            translatedSource: "Hello world.\n\nThis is still awaiting translation.",
            translatedText: "你好。",
            showsUntranslatedSource: false
        )

        #expect(lines.map(\.kind) == [.source, .translation])
        #expect(lines.map(\.text) == ["Hello world.", "你好。"])
    }

    @Test("Recent untranslated signature ignores older untranslated segments")
    func recentUntranslatedSignatureIgnoresOlderUntranslatedSegments() {
        let signature = RealtimeCaptionDisplay.recentUntranslatedSourceSignature(
            pairs: [
                SentencePair(original: "Translated latest.", translation: "最新译文。"),
            ],
            translatedSourceSegments: [
                "Old untranslated.",
                "Translated latest.",
            ],
            translatedText: "最新译文。",
            pendingSource: "",
            pendingTranslation: "",
            sourceText: "Old untranslated.\n\nTranslated latest.",
            segmentLimit: 1
        )

        #expect(signature == nil)
    }

    @Test("Shows an ellipsis instead of pending source in translation-only mode until translation arrives")
    func showsEllipsisForPendingSourceInTranslationOnlyMode() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [],
            pendingSource: "But",
            mode: .translationOnly
        )

        #expect(lines == [line("pending-translation", .translation, "…", pending: true)])
    }

    @Test("Aligns translated current sentence after untranslated earlier source")
    func alignsTranslatedCurrentSentenceAfterUntranslatedEarlierSource() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [SentencePair(original: pendingSource, translation: "然而，我认为人们不应该")],
            translatedSource: "\(firstSource)\n\n\(pendingSource)"
        )

        #expect(lines.map(\.kind) == [.source, .source, .translation])
        #expect(lines.map(\.text) == [firstSource, pendingSource, "然而，我认为人们不应该"])
    }

    @Test("Keeps previous translation visible while current source is awaiting translation")
    func keepsPreviousTranslationVisibleWhileCurrentSourceAwaitsTranslation() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [helloPair],
            translatedSource: "This is a newer recognition result",
            translatedText: "你好。"
        )

        #expect(lines.map(\.kind) == [.source, .translation])
        #expect(lines.map(\.text) == ["This is a newer recognition result", "你好。"])
    }

    @Test("Shows partial translation preview after finalized sentence pairs")
    func showsPartialTranslationPreviewAfterFinalizedSentencePairs() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [helloPair],
            translatedSource: "Hello world.",
            translatedText: "你好。",
            pendingSource: "This is still changing",
            pendingTranslation: "这还在变化"
        )

        #expect(lines.map(\.kind) == [.source, .translation, .source, .translation])
        #expect(lines.map(\.text) == ["Hello world.", "你好。", "This is still changing", "这还在变化"])
    }

    @Test("Keeps latest previous translation when older pairs are still aligned")
    func keepsLatestPreviousTranslationWhenOlderPairsAreStillAligned() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [SentencePair(original: "The first sentence.", translation: "第一句。")],
            translatedSource: "The first sentence.\n\nThe current sentence is still changing",
            translatedText: "第一句。\n当前句。"
        )

        #expect(lines.map(\.kind) == [.source, .translation, .source, .translation])
        #expect(lines.map(\.text) == [
            "The first sentence.",
            "第一句。",
            "The current sentence is still changing",
            "当前句。",
        ])
    }

    @Test("Does not append previous translation lines already present in a multiline pair")
    func doesNotAppendPreviousTranslationLinesAlreadyPresentInMultilinePair() {
        let source = "And was hesitating as he, uh, was approaching me."
        let translation = "当他，呃，向我走来时，犹豫不决。\n当他看到我，终于看到我是谁时，他松了一口气，哦，好吧。"
        let lines = RealtimeCaptionDisplay.lines(
            from: [SentencePair(original: source, translation: translation)],
            translatedSource: source,
            translatedText: translation
        )

        #expect(lines.map(\.kind) == [.source, .translation])
        #expect(lines.map(\.text) == [source, translation])
    }

    @Test("Shows plain translated text when provider returns no sentence pairs")
    func showsPlainTranslatedTextWithoutSentencePairs() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [],
            translatedSource: firstSource,
            translatedText: "我认为人们应该谈论对他们有用的东西。"
        )

        #expect(lines.map(\.kind) == [.source, .translation])
        #expect(lines.map(\.text) == [firstSource, "我认为人们应该谈论对他们有用的东西。"])
    }

    @Test("Leaves Apple Translator captions intact for view-width wrapping")
    func leavesAppleValidationCaptionsIntact() {
        let fixture = SnapshotFixtureData.realtimeAppleValidation()
        let lines = RealtimeCaptionDisplay.resolvedLines(
            pairs: fixture.sentencePairs,
            translatedSource: fixture.sourceText,
            translatedText: fixture.translatedText,
            pendingSource: fixture.pendingSource,
            pendingTranslation: fixture.pendingTranslation,
            sourceText: fixture.sourceText,
            mode: fixture.captionDisplayMode
        )

        #expect(lines.map(\.kind) == [.source, .translation, .source, .translation])
        #expect(lines.map(\.text) == [
            fixture.sourceText,
            fixture.translatedText,
            fixture.pendingSource,
            fixture.pendingTranslation,
        ])
    }

    @Test("Keeps translation captions unchanged after Chinese sentence punctuation")
    func keepsTranslationCaptionsUnchangedAfterChineseSentencePunctuation() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [],
            translatedText: "第一句。第二句？第三句。"
        )

        #expect(lines.map(\.text) == ["第一句。第二句？第三句。"])
    }

    @Test("Keeps explicit single source segment unchanged")
    func keepsExplicitSingleSourceSegmentUnchanged() {
        let text = "First. Second? 第三句。"

        let lines = RealtimeCaptionDisplay.lines(
            from: [],
            translatedSourceSegments: [text],
            translatedSource: text
        )

        #expect(lines == [line("plain-source", .source, text)])
    }

    @Test("Keeps plain translation text unchanged across punctuation, newlines and long unpunctuated runs")
    func keepsPlainTranslationTextUnchanged() {
        for text in ["第一句。\n第二句？\nThird.", longUnpunctuatedText] {
            let lines = RealtimeCaptionDisplay.lines(from: [], translatedText: text)
            #expect(lines == [line("plain-translation", .translation, text)], "\(text)")
        }
    }

    @Test("Splits visible source captions by source sentence punctuation")
    func splitsVisibleSourceCaptionsBySourceSentencePunctuation() {
        let lines = RealtimeCaptionDisplay.lines(
            from: [],
            translatedSource: "First. Second? 第三句。"
        )

        #expect(lines.map(\.kind) == [.source, .source, .source])
        #expect(lines.map(\.text) == ["First.", "Second?", "第三句。"])
    }

    @Test("Keeps pending source captions as one pending line")
    func keepsPendingSourceCaptionsAsOnePendingLine() {
        let lines = RealtimeCaptionDisplay.lines(from: [], pendingSource: longUnpunctuatedText)
        #expect(lines == [line("pending-source", .source, longUnpunctuatedText, pending: true)])
    }

    @Test("Clear anchor hides already visible captions while preserving source lines")
    func clearAnchorHidesAlreadyVisibleCaptionsWhilePreservingSourceLines() {
        let existingLines = [
            line("0-source", .source, "First source"),
            line("0-translation", .translation, "第一句。"),
        ]
        let currentLines = existingLines + [
            line("1-source", .source, "Second source"),
            line("1-translation", .translation, "第二句。"),
        ]
        let visibleLines = RealtimeCaptionDisplay.linesVisibleAfterClear(
            currentLines,
            anchor: RealtimeCaptionDisplayClearAnchor(lines: existingLines)
        )

        #expect(visibleLines == Array(currentLines.dropFirst(2)))
        #expect(currentLines.map(\.text) == ["First source", "第一句。", "Second source", "第二句。"])
    }

    @Test("Display clear leaves the backing transcript unchanged")
    func displayClearLeavesBackingTranscriptUnchanged() {
        let transcriptLines = [
            line("0-source", .source, "Persisted source"),
            line("0-translation", .translation, "持久化译文"),
        ]
        let anchor = RealtimeCaptionDisplayClearAnchor(lines: transcriptLines)
        #expect(RealtimeCaptionDisplay.linesVisibleAfterClear(transcriptLines, anchor: anchor).isEmpty)
        #expect(transcriptLines.map(\.text) == ["Persisted source", "持久化译文"])
    }

    @Test("Clear anchor covers resolved history beyond the display window")
    func clearAnchorCoversFullResolvedHistory() {
        let existingLines = (0 ..< 200).map { line("\($0)-source", .source, "Line \($0)") }
        let anchor = RealtimeCaptionDisplayClearAnchor(lines: existingLines)
        let newLine = line("200-source", .source, "Line 200")
        #expect(RealtimeCaptionDisplay.linesVisibleAfterClear(existingLines, anchor: anchor).isEmpty)
        #expect(RealtimeCaptionDisplay.linesVisibleAfterClear(existingLines + [newLine], anchor: anchor) == [newLine])
    }

    @Test("Clear anchor shows only newly appended text for a continuing caption line")
    func clearAnchorShowsOnlyNewlyAppendedTextForContinuingCaptionLine() {
        let anchor = RealtimeCaptionDisplayClearAnchor(lines: [line("plain-translation", .translation, "第一句。")])
        let visibleLines = RealtimeCaptionDisplay.linesVisibleAfterClear(
            [line("plain-translation", .translation, "第一句。\n第二句。")],
            anchor: anchor
        )

        #expect(visibleLines == [line("plain-translation", .translation, "第二句。")])
    }

    @Test("Shows listening placeholder while captions are empty and session is running")
    func showsListeningPlaceholderWhileRunning() {
        #expect(RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: true) == "Listening...")
        #expect(RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: false) == "Live captions will appear here.")
    }
}
