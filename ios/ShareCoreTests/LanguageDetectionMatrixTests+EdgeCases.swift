//
//  LanguageDetectionMatrixTests+EdgeCases.swift
//  ShareCoreTests
//

import Foundation
@testable import ShareCore
import Testing

extension LanguageDetectionMatrixTests {
    // MARK: - Alternative Target, Swap, Prompt Cleanup & Fallback

    @Test("resolveAlternativeTarget toggles cleanly for bilingual Auto+Auto input")
    func alternativeTargetAutoMixedAndToggle() {
        let mixedZhEn = "这个接口失败了，The server timed out while loading your workspace."
        let suggestions = SourceLanguageDetector.suggestedSourceLanguages(
            of: mixedZhEn,
            preferredLanguages: Self.zhHansProfile
        )
        let autoResolution = HomeViewModel.resolveLanguages(
            text: mixedZhEn,
            sourcePreference: .auto,
            preferredTarget: .appLanguage,
            override: nil,
            matchCandidates: Self.zhHansCandidates,
            preferredLanguages: Self.zhHansProfile
        )
        let defaultContext = HomeViewModel.AlternativeTargetContext(
            sourcePreference: .auto,
            preferredTarget: .appLanguage,
            targetLanguageOverride: nil,
            matchCandidates: Self.zhHansCandidates,
            preferredLanguages: Self.zhHansProfile
        )
        let alt = HomeViewModel.resolveAlternativeTarget(
            text: mixedZhEn,
            suggestions: suggestions,
            resolution: autoResolution,
            context: defaultContext
        )
        #expect(alt != nil)
        #expect(!SourceLanguageDetector.languagesAreSame(alt?.rawValue ?? "", autoResolution.target.rawValue))

        if let alt {
            let toggledResolution = HomeViewModel.resolveLanguages(
                text: mixedZhEn,
                sourcePreference: .auto,
                preferredTarget: .appLanguage,
                override: alt,
                matchCandidates: Self.zhHansCandidates,
                preferredLanguages: Self.zhHansProfile
            )
            let toggleBack = HomeViewModel.resolveAlternativeTarget(
                text: mixedZhEn,
                suggestions: suggestions,
                resolution: toggledResolution,
                context: defaultContext
            )
            #expect(toggleBack != nil)
            #expect(SourceLanguageDetector.languagesAreSame(toggleBack?.rawValue ?? "", autoResolution.target.rawValue))
        }
    }

    @Test("resolveAlternativeTarget respects fixed target, override, unrelated pairs, and trilingual priority")
    func alternativeTargetGuardsAndTrilingual() {
        let mixedZhEn = "这个接口失败了，The server timed out while loading your workspace."
        #expect(resolveAlternative(for: mixedZhEn, preferredTarget: .english) == nil)
        #expect(resolveAlternative(for: mixedZhEn, override: .japanese) == nil)

        let frDeMixed = "Bonjour tout le monde à Paris. Heute testen wir die neue Version der Anwendung."
        #expect(resolveAlternative(for: frDeMixed) == nil)

        let trilingual = "今天我们开了跨国会议讨论发布，The design is approved，来週リリース予定です。"
        #expect(resolveAlternative(for: trilingual) == .simplifiedChinese)
    }

    private func resolveAlternative(
        for text: String,
        preferredTarget: TargetLanguageOption = .appLanguage,
        override: TargetLanguageOption? = nil
    ) -> TargetLanguageOption? {
        let suggestions = SourceLanguageDetector.suggestedSourceLanguages(
            of: text, preferredLanguages: Self.zhHansProfile
        )
        let resolution = HomeViewModel.resolveLanguages(
            text: text, sourcePreference: .auto, preferredTarget: .appLanguage, override: nil,
            matchCandidates: Self.zhHansCandidates, preferredLanguages: Self.zhHansProfile
        )
        return HomeViewModel.resolveAlternativeTarget(
            text: text,
            suggestions: suggestions,
            resolution: resolution,
            context: .init(
                sourcePreference: .auto,
                preferredTarget: preferredTarget,
                targetLanguageOverride: override,
                matchCandidates: Self.zhHansCandidates,
                preferredLanguages: Self.zhHansProfile
            )
        )
    }

    @Test("LanguageDirectionSwap prevents same-language swaps in Auto and Match edge cases")
    func swapPreventsSameLanguageResults() {
        let autoSameAsFixed = LanguageDirectionSwap.swapped(
            source: .auto, target: .japanese, resolvedSource: .japanese, resolvedTarget: nil
        )
        #expect(autoSameAsFixed.source == .japanese)
        #expect(autoSameAsFixed.target == .appLanguage)
        #expect(!LanguageDirectionSwap.isSameLanguage(source: autoSameAsFixed.source, target: autoSameAsFixed.target))

        let fixedSameAsMatch = LanguageDirectionSwap.swapped(
            source: .english, target: .appLanguage, resolvedSource: nil, resolvedTarget: .english
        )
        #expect(fixedSameAsMatch.source == .auto)
        #expect(fixedSameAsMatch.target == .english)
        #expect(!LanguageDirectionSwap.isSameLanguage(source: fixedSameAsMatch.source, target: fixedSameAsMatch.target))

        let chineseScriptSwap = LanguageDirectionSwap.swapped(
            source: .auto, target: .simplifiedChinese, resolvedSource: .traditionalChinese, resolvedTarget: nil
        )
        #expect(chineseScriptSwap.source == .simplifiedChinese)
        #expect(chineseScriptSwap.target == .traditionalChinese)
    }

    @Test("PromptSubstitution removes empty sourceLanguage artifacts across built-in prompts")
    func emptySourcePromptCleanup() {
        let translatePrompt = AppConfigurationStore.builtInActions.first {
            $0.id == BuiltInActionCatalog.translateActionID
        }?.prompt ?? ""
        let renderedTranslate = PromptSubstitution.substitute(
            prompt: translatePrompt, text: "Hello", targetLanguage: "Simplified Chinese", sourceLanguage: ""
        )
        #expect(renderedTranslate.contains("Translate the text inside the <source> tags to Simplified Chinese."))
        #expect(!renderedTranslate.contains("from  to"))
        #expect(!renderedTranslate.contains("  "))

        let renderedSentence = PromptSubstitution.substitute(
            prompt: BuiltInActionCatalog.sentenceTranslateAction.prompt,
            text: "Hello", targetLanguage: "Japanese", sourceLanguage: ""
        )
        #expect(renderedSentence.contains("sentence by sentence to Japanese."))
        #expect(!renderedSentence.contains("from  to"))

        let renderedLookup = PromptSubstitution.substitute(
            prompt: BuiltInActionCatalog.wordLookupPrompt,
            text: "serendipity", targetLanguage: "Simplified Chinese", sourceLanguage: ""
        )
        #expect(renderedLookup.contains("Look up the word or phrase inside the <source> tags"))
        #expect(!renderedLookup.contains("  "))

        let leadingFrom = PromptSubstitution.substitute(
            prompt: "From {sourceLanguage} to {targetLanguage}: {text}",
            text: "Keep from {sourceLanguage} to literally", targetLanguage: "English", sourceLanguage: ""
        )
        #expect(leadingFrom == "To English: Keep from {sourceLanguage} to literally")
    }

    @Test("fallbackSourceLanguage skips matching target and normalizes Chinese region tags")
    func fallbackSourceLanguageAvoidsTargetCollision() {
        let excludingEn = SourceLanguageDetector.fallbackSourceLanguage(
            userPreference: .auto, excludingTarget: Locale.Language(identifier: "en"), preferredLanguages: ["en-US"]
        )
        #expect(excludingEn == Locale.Language(identifier: "zh-Hans"))

        let excludingZhHans = SourceLanguageDetector.fallbackSourceLanguage(
            userPreference: .auto, excludingTarget: Locale.Language(identifier: "zh-Hans"), preferredLanguages: ["zh-CN", "en-US"]
        )
        #expect(excludingZhHans == Locale.Language(identifier: "en"))

        let twRegionNormalized = SourceLanguageDetector.fallbackSourceLanguage(
            userPreference: .auto, excludingTarget: Locale.Language(identifier: "en"), preferredLanguages: ["zh-TW", "en-US"]
        )
        #expect(twRegionNormalized == Locale.Language(identifier: "zh-Hant"))
    }
}
