//
//  SourceLanguageDetectorTests.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

@Suite("SourceLanguageDetector.resolveAutoSourceCode")
struct SourceLanguageDetectorTests {
    @Test("Mixed Chinese and English prose offers both languages")
    func mixedProseSuggestions() {
        let suggestions = SourceLanguageDetector.suggestedSourceLanguages(
            of: "这个请求失败了，The request timed out after the server disconnected."
        )
        #expect(suggestions.contains(.simplifiedChinese))
        #expect(suggestions.contains(.english))
    }

    @Test("A URL and code alone do not introduce English as a mixed-language suggestion")
    func urlAndCodeDoNotIntroduceEnglish() {
        let suggestions = SourceLanguageDetector.suggestedSourceLanguages(
            of: "请检查这个地址 https://example.com/hello/world 和 `some method call` 是否正确"
        )
        #expect(!suggestions.contains(.english))
    }

    static let englishWithChineseSegments = "i noticed that there have a issue about the sentence/text 可能突然闪烁一下, "
        + "especifily when the one sentence is 即将结束的时候。"

    @Test("resolveAutoSourceCode picks the source for mixed, short, Chinese, unambiguous, empty and long text", arguments: [
        // Predominantly Chinese text with target=en → zh-Hans.
        ("今天天气很好，我们一起去散步吧，阳光明媚。", "en", ["en", "zh-Hans"], "zh-Hans"),
        // Chinese+English text with target=zh-Hans → en.
        ("你好, hello", "zh-Hans", ["en", "zh-Hans"], "en"),
        // English sentence with Chinese segments and target=en → zh-Hans.
        (SourceLanguageDetectorTests.englishWithChineseSegments, "en", ["en", "zh-Hans"], "zh-Hans"),
        // 'hey' with target=en returns en (source==target fallback), and with target=zh-Hans.
        ("hey", "en", ["en"], "en"),
        ("hey", "zh-Hans", ["en"], "en"),
        // Short ASCII text with target=zh-Hans → en.
        ("good morning", "zh-Hans", ["en", "zh-Hans"], "en"),
        // Pure Chinese follows the traditional or simplified preference.
        ("你好世界", "en", ["zh-Hant"], "zh-Hant"),
        ("你好世界", "en", ["zh-Hans"], "zh-Hans"),
        ("こんにちは世界", "en", ["en", "ja"], "ja"),
        ("안녕하세요 세계", "en", ["en", "ko"], "ko"),
        // Empty and whitespace-only text return nil.
        ("", "en", ["en"], nil),
        ("   \n  ", "en", ["en"], nil),
        // A nil targetCode still detects the language.
        ("Bonjour le monde", nil, ["en", "fr"], "fr"),
        (
            "The quick brown fox jumps over the lazy dog. This is a longer sentence to ensure reliable detection.",
            "zh-Hans",
            ["en", "zh-Hans"],
            "en"
        ),
        (
            "今天天气很好，我们一起去公园散步吧。阳光明媚，微风轻拂，非常适合户外活动。",
            "en",
            ["zh-Hans", "en"],
            "zh-Hans"
        ),
    ] as [(String, String?, [String], String?)])
    func resolvesAutoSourceCode(text: String, targetCode: String?, preferredLanguages: [String], expected: String?) {
        let result = SourceLanguageDetector.resolveAutoSourceCode(
            text: text,
            targetCode: targetCode,
            preferredLanguages: preferredLanguages
        )
        #expect(result == expected)
    }

    @Test("Locale detection excludes English and uses Chinese segments")
    func localeDetectionWithChineseSegments_targetEnglish() {
        let result = SourceLanguageDetector.detectLocaleLanguage(
            of: Self.englishWithChineseSegments,
            excludingTargetCode: "en"
        )
        #expect(result == Locale.Language(identifier: "zh-Hans"))
    }

    @Test("Explicit Chinese script is preserved despite the opposite system preference", arguments: [
        ("為什麼我是好的\n為什麼在大陸都是好的..", "zh-Hans", "zh-Hant"),
        ("为什么我是好的\n为什么在大陆都是好的..", "zh-Hant", "zh-Hans"),
    ])
    func explicitChineseScriptIgnoresPreference(text: String, preference: String, expected: String) {
        let result = SourceLanguageDetector.resolveAutoSourceCode(
            text: text,
            targetCode: "en",
            preferredLanguages: [preference]
        )
        #expect(result == expected)
    }

    @Test("Detection treats explicit Chinese scripts as equivalent; translation preserves them")
    func chineseScriptEquivalence() {
        #expect(SourceLanguageDetector.detectionLanguagesAreEquivalent("zh-Hans", "zh-Hant"))
        #expect(SourceLanguageDetector.detectionLanguagesAreEquivalent("zh-Hant", "zh-Hans"))
        #expect(!SourceLanguageDetector.languagesAreSame("zh-Hans", "zh-Hant"))
        #expect(!SourceLanguageDetector.languagesAreSame("zh-Hant", "zh-Hans"))
    }

    @Test("Translation ignores region and redundant default scripts")
    func translationIgnoresRegionAndDefaultScript() {
        #expect(SourceLanguageDetector.languagesAreSame("en-US", "en"))
        #expect(SourceLanguageDetector.languagesAreSame("en-Latn", "en"))
    }

    @Test("Match can select the other Chinese script")
    func matchCanSelectOtherChineseScript() {
        let simplifiedTarget = SourceLanguageDetector.resolveMatchTarget(
            sourceCode: "zh-Hant",
            candidates: [.traditionalChinese, .simplifiedChinese, .english]
        )
        let traditionalTarget = SourceLanguageDetector.resolveMatchTarget(
            sourceCode: "zh-Hans",
            candidates: [.simplifiedChinese, .traditionalChinese, .english]
        )

        #expect(simplifiedTarget == .simplifiedChinese)
        #expect(traditionalTarget == .traditionalChinese)
    }
}
