import Foundation
import Testing

@testable import ShareCore

private func appleResult(_ text: String, pairs: [SentencePair] = []) -> ModelExecutionResult {
    ModelExecutionResult(
        modelID: ModelConfig.appleTranslateID,
        duration: 0,
        response: .success(text),
        sentencePairs: pairs
    )
}

private func finalTranscript(_ text: String) -> RealtimeRecognitionResult {
    RealtimeRecognitionResult(text: text, confidence: 0.9, state: .final)
}

/// English → Simplified Chinese Apple Translation requests and results.
private extension RealtimeIncrementalTranslationState {
    mutating func finalRequests() -> [RealtimeTextTranslationRequest] {
        makeFinalTranslationRequests(
            provider: .appleTranslator,
            sourceLanguage: .english,
            source: SourceLanguageOption.english.localeLanguage,
            targetLanguage: .simplifiedChinese
        )
    }

    mutating func partialRequest() -> RealtimeTextTranslationRequest? {
        makePartialTranslationRequest(
            provider: .appleTranslator,
            sourceLanguage: .english,
            source: SourceLanguageOption.english.localeLanguage,
            targetLanguage: .simplifiedChinese
        )
    }

    @discardableResult
    mutating func applyFinal(
        _ text: String,
        pairs: [SentencePair] = [],
        for request: RealtimeTextTranslationRequest
    ) -> Bool {
        applyFinalTranslationSuccess(appleResult(text, pairs: pairs), request: request)
    }

    mutating func applyPartial(_ text: String, for request: RealtimeTextTranslationRequest) -> Bool {
        applyPartialTranslationSuccess(appleResult(text), request: request)
    }

    /// Applies `text` as the final translation of each request, prefixed with "翻译 ".
    mutating func translateAll(_ requests: [RealtimeTextTranslationRequest]) -> [Bool] {
        requests.map { applyFinal("翻译 \($0.translationText)", for: $0) }
    }
}

@Suite("RealtimeIncrementalTranslationState")
struct RealtimeIncrementalTranslationStateTests {
    @Test("Schedules Apple translation for the current partial sentence")
    func schedulesAppleTranslationForCurrentPartialSentence() throws {
        var transcript = RealtimeTranscriptAccumulator()
        _ = transcript.append("hello wor", afterLongSilence: false)
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(from: transcript)
        let scheduledRequest = state.partialRequest()
        let request = try #require(scheduledRequest)
        #expect(request.translationText == "hello wor")
        #expect(state.translationSourceText == "")
        #expect(state.pendingSourceText == "hello wor")
        #expect(state.translatedText == "")
    }

    @Test("Keeps committed translation while translating only the latest partial sentence")
    func keepsCommittedTranslationWhileTranslatingOnlyLatestPartialSentence() throws {
        var transcript = RealtimeTranscriptAccumulator()
        _ = transcript.append(finalTranscript("hello world"), afterLongSilence: false)
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(from: transcript)
        let finalRequests = state.finalRequests()
        let finalRequest = try #require(finalRequests.first)
        #expect(finalRequest.translationText == "hello world")
        let pairs = [SentencePair(original: "hello world", translation: "你好世界")]
        let appliedFinalTranslation = state.applyFinal("你好世界", pairs: pairs, for: finalRequest)
        #expect(appliedFinalTranslation)
        #expect(state.translatedText == "你好世界")

        _ = transcript.append("good mor", afterLongSilence: false)
        state.updateSources(from: transcript)
        let scheduledPartialRequest = state.partialRequest()
        let partialRequest = try #require(scheduledPartialRequest)
        #expect(partialRequest.translationText == "good mor")
        #expect(state.translationSourceText == "hello world")
        #expect(state.pendingSourceText == "good mor")
        #expect(state.translatedText == "你好世界")
        let appliedPartialTranslation = state.applyPartial("早上好", for: partialRequest)
        #expect(appliedPartialTranslation)
        #expect(state.translatedText == "你好世界")
        #expect(state.pendingTranslatedText == "早上好")
    }

    @Test("Schedules final translations from source sentence punctuation")
    func schedulesFinalTranslationsFromSourceSentencePunctuation() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "Dogs bark outside. Where is everyone? Rain fell overnight!\n\n第四句。第五句？",
            pendingText: ""
        )
        let requests = state.finalRequests()
        let sentences = ["Dogs bark outside.", "Where is everyone?", "Rain fell overnight!", "第四句。", "第五句？"]
        #expect(requests.map(\.translationText) == sentences)
        #expect(state.sourceSegments == sentences)
    }

    @Test("Translates a very short sentence together with the next one")
    func translatesShortSentenceWithNextOne() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(committedText: "", pendingText: "Why? ")
        #expect(state.finalRequests().isEmpty)
        #expect(state.pendingSourceText == "Why?")

        state.updateSources(committedText: "Why? That makes no sense. 好。走吧。", pendingText: "")
        #expect(state.finalRequests().map(\.translationText) == ["Why? That makes no sense.", "好。", "走吧。"])
    }

    @Test("Promotes completed partial sentences to final translation requests")
    func promotesCompletedPartialSentencesToFinalTranslationRequests() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. Where is everyone? unfinished"
        )
        let requests = state.finalRequests()
        #expect(state.translationSourceText == "Dogs bark outside.\n\nWhere is everyone?")
        #expect(state.pendingSourceText == "unfinished")
        #expect(state.sourceSegments == ["Dogs bark outside.", "Where is everyone?"])
        #expect(requests.map(\.translationText) == ["Dogs bark outside.", "Where is everyone?"])
    }

    @Test("Holds the last unconfirmed sentence until text follows it")
    func holdsLastUnconfirmedSentenceUntilTextFollows() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(committedText: "", pendingText: "You hear a lot of consonants.")
        #expect(state.finalRequests().isEmpty)
        #expect(state.pendingSourceText == "You hear a lot of consonants.")

        state.updateSources(committedText: "", pendingText: "You hear a lot of consonants followed by vowels.")
        #expect(state.sourceSegments.isEmpty)

        state.updateSources(committedText: "You hear a lot of consonants followed by vowels.", pendingText: "")
        #expect(state.finalRequests().map(\.translationText) == ["You hear a lot of consonants followed by vowels."])
    }

    @Test("Keeps sentence pair order after translating completed partial sentences")
    func keepsSentencePairOrderAfterTranslatingCompletedPartialSentences() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. Where is everyone? unfinished"
        )
        let requests = state.finalRequests()
        let applied = state.translateAll(requests)
        #expect(applied == [true, true])
        #expect(state.sentencePairs == [
            SentencePair(original: "Dogs bark outside.", translation: "翻译 Dogs bark outside."),
            SentencePair(original: "Where is everyone?", translation: "翻译 Where is everyone?"),
        ])
    }

    @Test("Does not retranslate completed partial sentences when new sentences arrive")
    func doesNotRetranslateCompletedPartialSentencesWhenNewSentencesArrive() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. Where is everyone? unfinished"
        )
        let initialRequests = state.finalRequests()
        _ = state.translateAll(initialRequests)
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. Where is everyone? Rain fell overnight. unfinished"
        )
        let followUpRequests = state.finalRequests()

        #expect(followUpRequests.map(\.translationText) == ["Rain fell overnight."])
    }

    @Test("Retranslates completed partial sentence after ASR correction")
    func retranslatesCompletedPartialSentenceAfterASRCorrection() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "This is the Sec sauce. Next"
        )
        let oldRequests = state.finalRequests()
        let oldRequest = try #require(oldRequests.first)
        state.applyFinal("旧翻译", for: oldRequest)
        state.updateSources(
            committedText: "",
            pendingText: "This is the secret sauce. Next"
        )
        let correctedRequests = state.finalRequests()
        #expect(state.sentencePairs == [
            SentencePair(original: "This is the secret sauce.", translation: "旧翻译"),
        ])
        #expect(correctedRequests.map(\.translationText) == ["This is the secret sauce."])
    }

    @Test("Keeps translation when ASR only revises punctuation")
    func keepsTranslationForPunctuationRevision() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "Today I'm going to talk about the big things in the US. Next"
        )
        let requests = state.finalRequests()
        let request = try #require(requests.first)
        let applied = state.applyFinal("今天我要聊聊美国的大事物", for: request)
        #expect(applied)
        state.updateSources(
            committedText: "",
            pendingText: "Today, I'm going to talk about the big things in the US. Next"
        )
        let followUpRequests = state.finalRequests()
        #expect(state.sentencePairs.count == 1)
        #expect(state.translatedText == "今天我要聊聊美国的大事物")
        #expect(followUpRequests.isEmpty)
    }

    @Test("Keeps translation preview when stable ASR text rolls back to pending")
    func keepsTranslationWhenStableTextRollsBackToPending() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "People like to joke about how big things are. Next"
        )
        let requests = state.finalRequests()
        let request = try #require(requests.first)
        let applied = state.applyFinal("人们喜欢拿东西很大来开玩笑", for: request)
        #expect(applied)
        state.updateSources(
            committedText: "",
            pendingText: "People like to joke about this, about how big things are"
        )
        #expect(state.translationSourceText.isEmpty)
        #expect(state.pendingSourceText == "People like to joke about this, about how big things are")
        #expect(state.pendingTranslatedText == "人们喜欢拿东西很大来开玩笑")
    }

    @Test("Keeps stable source segments unchanged while partial text changes")
    func keepsStableSourceSegmentsUnchangedWhilePartialTextChanges() throws {
        var state = RealtimeIncrementalTranslationState()
        for (committed, pending, expected) in [
            ("First sentence.", "Sec", ["First sentence."]),
            ("First sentence.", "Second sentence", ["First sentence."]),
            ("First sentence.\n\nSecond sentence.", "", ["First sentence.", "Second sentence."]),
        ] {
            state.updateSources(committedText: committed, pendingText: pending)
            #expect(state.sourceSegments == expected, "\(committed) + \(pending)")
        }
    }

    @Test("Keeps translation text aligned to the source segment")
    func keepsTranslationTextAlignedToSourceSegment() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "Dogs bark outside. Where is everyone?",
            pendingText: ""
        )
        let requests = state.finalRequests()
        #expect(requests.map(\.translationText) == ["Dogs bark outside.", "Where is everyone?"])
        let firstRequest = try #require(requests.first)
        let pairs = [
            SentencePair(original: "Dogs bark outside.", translation: "第一句。"),
            SentencePair(original: "Extra.", translation: "拆开的补充。"),
        ]
        let appliedFirstTranslation = state.applyFinal("第一句。拆开的补充。", pairs: pairs, for: firstRequest)
        #expect(appliedFirstTranslation)
        #expect(state.sentencePairs == [
            SentencePair(original: "Dogs bark outside.", translation: "第一句。 拆开的补充。"),
        ])
        #expect(state.translatedText == "第一句。 拆开的补充。")
    }

    @Test("Keeps translation under its source when ASR only changes punctuation")
    func keepsTranslationUnderSourceWhenASRChangesPunctuation() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(committedText: "So doesn't lend you money to buy a home.", pendingText: "")
        let requests = state.finalRequests()
        let request = try #require(requests.first)
        // The final ASR result adds a comma before the in-flight translation lands.
        state.updateSources(committedText: "So, doesn't lend you money to buy a home.", pendingText: "")
        state.applyFinal("所以不要借钱给你买房子。", for: request)
        let lines = RealtimeCaptionDisplay.lines(
            from: state.sentencePairs,
            translatedSourceSegments: state.sourceSegments,
            translatedText: state.translatedText
        )
        #expect(lines.map(\.text) == ["So, doesn't lend you money to buy a home.", "所以不要借钱给你买房子。"])
        #expect(lines.map(\.id) == ["0-source", "0-translation"])
    }

    @Test("Keeps partial translation preview until final translation replaces it")
    func keepsPartialTranslationPreviewUntilFinalTranslationReplacesIt() throws {
        var transcript = RealtimeTranscriptAccumulator()
        _ = transcript.append(finalTranscript("hello world"), afterLongSilence: false)
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(from: transcript)
        let firstFinalRequests = state.finalRequests()
        let firstFinalRequest = try #require(firstFinalRequests.first)
        let appliedFirstFinalTranslation = state.applyFinal("你好世界", for: firstFinalRequest)
        #expect(appliedFirstFinalTranslation)

        _ = transcript.append("good mor", afterLongSilence: false)
        state.updateSources(from: transcript)
        let scheduledPreviewRequest = state.partialRequest()
        let previewRequest = try #require(scheduledPreviewRequest)
        let appliedPartialTranslation = state.applyPartial("早上好", for: previewRequest)
        #expect(appliedPartialTranslation)

        _ = transcript.append(finalTranscript("good morning"), afterLongSilence: false)
        state.updateSources(from: transcript)
        let previewPairs = [
            SentencePair(original: "hello world", translation: "你好世界"),
            SentencePair(original: "good morning", translation: "早上好"),
        ]
        #expect(state.pendingSourceText.isEmpty)
        #expect(state.translationSourceText == "hello world\n\ngood morning")
        #expect(state.pendingTranslatedText.isEmpty)
        #expect(state.sentencePairs == previewPairs)
        #expect(state.translatedText == "你好世界\n早上好")

        let secondFinalRequests = state.finalRequests()
        let secondFinalRequest = try #require(secondFinalRequests.first)
        #expect(secondFinalRequest.translationText == "good morning")
        let emptyPartialRequest = state.partialRequest()
        #expect(emptyPartialRequest == nil)
        #expect(state.pendingTranslatedText.isEmpty)

        _ = transcript.append("next", afterLongSilence: false)
        state.updateSources(from: transcript)
        #expect(state.pendingSourceText == "next")
        #expect(state.sentencePairs == previewPairs)
        let scheduledNextPartialRequest = state.partialRequest()
        let nextPartialRequest = try #require(scheduledNextPartialRequest)
        let appliedNextPartialTranslation = state.applyPartial("下一句", for: nextPartialRequest)
        #expect(appliedNextPartialTranslation)
        #expect(state.pendingTranslatedText == "下一句")
        #expect(state.sentencePairs == previewPairs)

        let appliedSecondFinalTranslation = state.applyFinal("早安", for: secondFinalRequest)
        #expect(appliedSecondFinalTranslation)
        #expect(state.translatedText == "你好世界\n早安")
        #expect(state.pendingTranslatedText == "下一句")
        #expect(state.sentencePairs == [
            SentencePair(original: "hello world", translation: "你好世界"),
            SentencePair(original: "good morning", translation: "早安"),
        ])
    }

    @Test("Does not promote preview while partial source is still changing")
    func doesNotPromotePreviewWhilePartialSourceIsStillChanging() throws {
        var transcript = RealtimeTranscriptAccumulator()
        _ = transcript.append(finalTranscript("hello world"), afterLongSilence: false)
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(from: transcript)
        let finalRequests = state.finalRequests()
        let finalRequest = try #require(finalRequests.first)
        let appliedFinalTranslation = state.applyFinal("你好世界", for: finalRequest)
        #expect(appliedFinalTranslation)
        _ = transcript.append("good mor", afterLongSilence: false)
        state.updateSources(from: transcript)
        let scheduledPartialRequest = state.partialRequest()
        let partialRequest = try #require(scheduledPartialRequest)
        let appliedPartialTranslation = state.applyPartial("早上", for: partialRequest)
        #expect(appliedPartialTranslation)
        _ = transcript.append("good morn", afterLongSilence: false)
        state.updateSources(from: transcript)
        #expect(state.pendingSourceText == "good morn")
        #expect(state.pendingTranslatedText == "早上")
        #expect(state.sentencePairs == [
            SentencePair(original: "hello world", translation: "你好世界"),
        ])
        #expect(state.translatedText == "你好世界")
    }

    @Test("Does not attach pending translation to a different finalized sentence")
    func doesNotAttachPendingTranslationToDifferentFinalizedSentence() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. unfinished"
        )
        let scheduledPartialRequest = state.partialRequest()
        let partialRequest = try #require(scheduledPartialRequest)
        let appliedPartialTranslation = state.applyPartial("未完成", for: partialRequest)
        #expect(appliedPartialTranslation)
        state.updateSources(
            committedText: "",
            pendingText: "Dogs bark outside. Where is everyone? unfinished"
        )
        #expect(state.pendingSourceText == "unfinished")
        #expect(state.pendingTranslatedText == "未完成")
        #expect(!state.sentencePairs.contains(SentencePair(original: "Where is everyone?", translation: "未完成")))
    }

    @Test("Does not enqueue duplicate final requests for repeated identical sentences")
    func doesNotEnqueueDuplicateFinalRequestsForRepeatedSentences() throws {
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: "That is cool. That is cool. That is cool.",
            pendingText: ""
        )
        let requests = state.finalRequests()

        #expect(requests.map(\.translationText) == ["That is cool."])
    }

    @Test("Keeps every translated sentence displayed once the segment count exceeds the cache limit")
    func keepsEveryTranslatedSentenceDisplayedBeyondCacheLimit() throws {
        let segmentCount = 150
        let sentences = (0 ..< segmentCount).map { "Sentence number \($0)." }
        var state = RealtimeIncrementalTranslationState()
        state.updateSources(
            committedText: sentences.joined(separator: " "),
            pendingText: ""
        )
        let requests = state.finalRequests()
        #expect(requests.count == segmentCount)
        for request in requests {
            let translation = "译文 \(request.translationText)"
            state.applyFinal(
                translation,
                pairs: [SentencePair(original: request.translationText, translation: translation)],
                for: request
            )
        }
        // Every sentence stays displayed even though the cache evicted the earliest entries...
        #expect(state.sentencePairs.count == segmentCount)
        #expect(state.sentencePairs.map(\.original) == sentences)
        #expect(state.sentencePairs.allSatisfy { $0.translation == "译文 \($0.original)" })
        // ...and a fresh scheduling pass does not re-translate already-displayed sentences.
        let followUpRequests = state.finalRequests()
        #expect(followUpRequests.isEmpty)
    }
}
