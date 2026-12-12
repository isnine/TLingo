//
//  LanguageDetectionMatrixTests.swift
//  ShareCoreTests
//

import Foundation
import NaturalLanguage
@testable import ShareCore
import Testing

@Suite("Language detection matrix")
struct LanguageDetectionMatrixTests {
    struct ShortPhraseCase: Sendable {
        let text: String
        let target: String
        let expected: String
    }

    struct BilingualCase: Sendable {
        let text: String
        let expectedAuto: String
        let firstTarget: String
        let expectedForFirstTarget: String
        let secondTarget: String
        let expectedForSecondTarget: String
    }

    static let zhHansProfile = ["zh-Hans-CN", "en-US"]
    static let enZhProfile = ["en-US", "zh-Hans-US"]
    static let enOnlyProfile = ["en-US"]
    static let zhHantProfile = ["zh-Hant-TW", "en-US"]
    static let zhHantHansEnProfile = ["zh-Hant-TW", "zh-Hans-CN", "en-US"]
    static let jaEnProfile = ["ja-JP", "en-US"]

    static let zhHansCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "zh-Hans",
        preferredLanguages: zhHansProfile
    )
    static let enZhCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "en",
        preferredLanguages: enZhProfile
    )
    static let enOnlyCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "en",
        preferredLanguages: enOnlyProfile
    )
    static let zhHantCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "zh-Hant",
        preferredLanguages: zhHantProfile
    )
    static let zhHantHansEnCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "zh-Hant",
        preferredLanguages: zhHantHansEnProfile
    )
    static let jaEnCandidates = TargetLanguageOption.matchCandidates(
        appLanguageIdentifier: "ja",
        preferredLanguages: jaEnProfile
    )

    private static let shortPhraseCases: [ShortPhraseCase] = [
        ShortPhraseCase(text: "good morning", target: "zh-Hans", expected: "en"),
        ShortPhraseCase(text: "merci beaucoup", target: "en", expected: "fr"),
        ShortPhraseCase(text: "hola amigos", target: "en", expected: "es"),
        ShortPhraseCase(text: "ありがとう", target: "en", expected: "ja"),
        ShortPhraseCase(text: "안녕하세요", target: "en", expected: "ko"),
        ShortPhraseCase(text: "Привет мир", target: "en", expected: "ru"),
        ShortPhraseCase(text: "你好世界", target: "en", expected: "zh-Hans"),
    ]

    private static let bilingualCases: [BilingualCase] = [
        BilingualCase(
            text: "今天开会讨论了 project deadline，下周三前必须完成所有功能开发。",
            expectedAuto: "zh-Hans",
            firstTarget: "en",
            expectedForFirstTarget: "zh-Hans",
            secondTarget: "zh-Hans",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "I noticed there is a bug when the sentence 可能突然闪烁一下 near the end of playback.",
            expectedAuto: "en",
            firstTarget: "en",
            expectedForFirstTarget: "zh-Hans",
            secondTarget: "zh-Hans",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "今日は新しい設計についてチームで話し合いました。The latency looks much better now.",
            expectedAuto: "ja",
            firstTarget: "ja",
            expectedForFirstTarget: "en",
            secondTarget: "en",
            expectedForSecondTarget: "ja"
        ),
        BilingualCase(
            text: "We shipped the release today and everyone said お疲れ様でした after the launch.",
            expectedAuto: "en",
            firstTarget: "en",
            expectedForFirstTarget: "ja",
            secondTarget: "ja",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "오늘 회의에서 새로운 디자인을 검토했습니다. Please send the final slides tonight.",
            expectedAuto: "ko",
            firstTarget: "ko",
            expectedForFirstTarget: "en",
            secondTarget: "en",
            expectedForSecondTarget: "ko"
        ),
        BilingualCase(
            text: "The server restarted unexpectedly and users saw 서버 점검 중입니다 on the screen.",
            expectedAuto: "en",
            firstTarget: "en",
            expectedForFirstTarget: "ko",
            secondTarget: "ko",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "Сегодня мы обновили сервер и проверили все тесты. Deployment succeeded cleanly.",
            expectedAuto: "ru",
            firstTarget: "ru",
            expectedForFirstTarget: "en",
            secondTarget: "en",
            expectedForSecondTarget: "ru"
        ),
        BilingualCase(
            text: "Please check the logs because the worker printed Ошибка подключения к базе данных.",
            expectedAuto: "en",
            firstTarget: "en",
            expectedForFirstTarget: "ru",
            secondTarget: "ru",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "Nous avons terminé la réunion ce matin à Paris. The next release ships on Friday.",
            expectedAuto: "fr",
            firstTarget: "en",
            expectedForFirstTarget: "fr",
            secondTarget: "fr",
            expectedForSecondTarget: "en"
        ),
        BilingualCase(
            text: "We visited London and Edinburgh last summer and spent two wonderful weeks exploring museums. "
                + "C'était vraiment magnifique.",
            expectedAuto: "en",
            firstTarget: "en",
            expectedForFirstTarget: "fr",
            secondTarget: "fr",
            expectedForSecondTarget: "en"
        ),
    ]

    // MARK: - Hint Coverage & Supported Languages

    @Test("Every supported NLLanguage has a non-zero hint weight and valid SourceLanguageOption")
    func allSupportedLanguagesHaveHintsAndOptions() {
        #expect(SourceLanguageDetector.supportedNLLanguages.count == 57)
        for language in SourceLanguageDetector.supportedNLLanguages {
            let weight = SourceLanguageDetector.languageHints[language]
            #expect(weight != nil && (weight ?? 0) > 0, "Missing hint weight for \(language.rawValue)")
            #expect(
                SourceLanguageDetector.sourceLanguageOption(for: language.rawValue) != nil,
                "Missing SourceLanguageOption for \(language.rawValue)"
            )
        }
        #expect(SourceLanguageDetector.sourceLanguageOption(for: "mn-Mong")?.rawValue == "mn")
        #expect(SourceLanguageDetector.sourceLanguageOption(for: "pa-Guru")?.rawValue == "pa")
    }

    @Test("Previously zero-hint and diverse languages detect accurately", arguments: [
        ("Aquest matí hem anat al mercat central de Barcelona per comprar fruita fresca.", "ca"),
        ("Danas ćemo na sastanku pregledati plan projekta i dogovoriti sljedeće korake.", "hr"),
        ("Dnes ráno sme pripravili novú verziu aplikácie a otestovali všetky funkcie.", "sk"),
        ("Днес обсъдихме новия план за разработка и проверихме всички важни детайли.", "bg"),
        ("آج ہم نے نئی ایپلیکیشن کا تجربہ کیا اور تمام خصوصیات درست کام کر رہی ہیں۔", "ur"),
        ("დღეს შეხვედრაზე ახალი ვერსიის გეგმა განვიხილეთ და ყველა ფუნქცია შევამოწმეთ.", "ka"),
        ("Այսօր հանդիպման ընթացքում քննարկեցինք նոր տարբերակի ծրագիրը և ստուգեցինք ամեն ինչ։", "hy"),
        ("Dnes jsme na schůzce zkontrolovali plán vydání a otestovali všechny nové funkce.", "cs"),
        ("Astăzi am verificat noua versiune a aplicației și am finalizat planul de lansare.", "ro"),
        ("Idag gick vi igenom den nya versionen av appen och testade alla viktiga funktioner.", "sv"),
        ("আজ আমরা নতুন সংস্করণের পরিকল্পনা নিয়ে আলোচনা করেছি এবং সবকিছু পরীক্ষা করেছি।", "bn"),
        ("Í dag fórum við yfir nýju uppfærsluna og prófuðum alla eiginleika forritsins.", "is"),
        ("Σήμερα συζητήσαμε το νέο πρόγραμμα και ελέγξαμε όλες τις λεπτομέρειες.", "el"),
        ("היום בדקנו את הגרסה החדשה של האפליקציה ווידאנו שהכל עובד בצורה תקינה.", "he"),
        ("Сьогодні ми перевірили нову версію застосунку та підготували реліз до запуску.", "uk"),
        ("आज हमने नई रिलीज़ की योजना बनाई और सभी प्रमुख सुविधाओं का परीक्षण किया।", "hi"),
        ("ناقشنا اليوم خطة الإصدار الجديد وتحققنا من عمل جميع الميزات بشكل صحيح.", "ar"),
        ("วันนี้เราประชุมเรื่องแผนการอัปเดตใหม่และตรวจสอบความเรียบร้อยของระบบทั้งหมด", "th"),
        ("Hôm nay chúng tôi đã kiểm tra phiên bản mới và hoàn thiện kế hoạch phát hành.", "vi"),
    ] as [(String, String)])
    func detectsDiverseAndLongTailLanguages(text: String, expectedCode: String) {
        let detected = SourceLanguageDetector.resolveAutoSourceCode(
            text: text,
            targetCode: nil,
            preferredLanguages: Self.zhHansProfile
        )
        #expect(detected == expectedCode, "Input: \(text)")
    }

    // MARK: - Short, Ambiguous, Symbol, Code & URL Inputs

    @Test("Empty, numeric, punctuation, and emoji-only inputs return nil")
    func nonLinguisticInputsReturnNil() {
        let inputs = ["", "   \n\t ", "123456", "3.14159", "!!!???", "---", "🔥👍✨", "🙂🎉 2026"]
        for input in inputs {
            let detected = SourceLanguageDetector.resolveAutoSourceCode(
                text: input,
                targetCode: nil,
                preferredLanguages: Self.zhHansProfile
            )
            #expect(detected == nil, "Expected nil for non-linguistic input '\(input)', got \(detected ?? "nil")")
        }
    }

    @Test("Short common greetings and phrases detect reliably", arguments: shortPhraseCases)
    func detectsShortPhrases(sample: ShortPhraseCase) {
        let detected = SourceLanguageDetector.resolveAutoSourceCode(
            text: sample.text,
            targetCode: sample.target,
            preferredLanguages: Self.zhHansProfile
        )
        #expect(detected == sample.expected, "Input: \(sample.text)")
    }

    @Test("Code blocks, inline code, URLs, and single tech terms do not flip Chinese or Japanese detection")
    func codeUrlAndBrandTermsDoNotCorruptDetection() {
        let zhCases = [
            "请查看https://example.com/docs/getting-started和这个页面说明。",
            "请帮我解释这段代码：\n```swift\nlet response = try await fetchData(from: endpoint)\nprint(response)\n```",
            "请把 `UserDefaults.standard.synchronize()` 改成异步存储接口。",
            "我在 GitHub 上看到了这个开源项目，感觉设计非常清晰。",
            "用 Xcode 编译的时候报错了，提示签名配置不匹配。",
            "这个 API 返回的 JSON 格式少了一个字段。",
        ]
        for text in zhCases {
            #expect(resolveAuto(text, target: nil) == "zh-Hans", "auto failed for: \(text)")
            #expect(resolveAuto(text, target: "zh-Hans") == "zh-Hans", "zh-Hans target flipped for: \(text)")
        }

        let jaWithCode = "このリンクhttps://example.com/api/v1 と `async let value = loadData()` を確認してください。"
        #expect(resolveAuto(jaWithCode, target: nil) == "ja")
        #expect(resolveAuto(jaWithCode, target: "ja") == "ja")
    }

    func resolveAuto(
        _ text: String,
        target: String?,
        preferred: [String] = LanguageDetectionMatrixTests.zhHansProfile
    ) -> String? {
        SourceLanguageDetector.resolveAutoSourceCode(
            text: text,
            targetCode: target,
            preferredLanguages: preferred
        )
    }
}

extension LanguageDetectionMatrixTests {
    // MARK: - Bilingual & Trilingual Mixed Inputs

    @Test("Bilingual mixed inputs resolve dominant language in Auto+Auto and non-target in Auto+Fixed")
    func bilingualMixedResolution() {
        for sample in Self.bilingualCases {
            #expect(resolveAuto(sample.text, target: nil) == sample.expectedAuto, "auto: \(sample.text)")
            #expect(
                resolveAuto(sample.text, target: sample.firstTarget) == sample.expectedForFirstTarget,
                "target \(sample.firstTarget): \(sample.text)"
            )
            #expect(
                resolveAuto(sample.text, target: sample.secondTarget) == sample.expectedForSecondTarget,
                "target \(sample.secondTarget): \(sample.text)"
            )
        }

        let frDominantEn = "Nous avons terminé la réunion ce matin à Paris. The next release ships on Friday."
        let frEnSuggestions = SourceLanguageDetector.suggestedSourceLanguages(
            of: frDominantEn,
            preferredLanguages: Self.zhHansProfile
        )
        #expect(frEnSuggestions.contains(.french))
        #expect(frEnSuggestions.contains(.english))

        let ruDominantUk = "Сегодня мы обновили сервер и проверили тесты. Сьогодні ми перевірили нову версію застосунку."
        #expect(resolveAuto(ruDominantUk, target: "ru") == "uk")
        #expect(resolveAuto(ruDominantUk, target: "uk") == "ru")
    }

    @Test("Explicit Chinese script is preserved in mixed text when converting between Traditional and Simplified")
    func explicitChineseScriptPreservedInMixedScriptConversion() {
        let tradWithEn = "為什麼我是好的，為什麼在大陸都是好的？English 123🙂"
        #expect(resolveAuto(tradWithEn, target: "zh-Hans") == "zh-Hant")
        #expect(resolveAuto(tradWithEn, target: nil) == "zh-Hant")

        let simpWithEn = "为什么我是好的，为什么在大陆都是好的？English 123🙂"
        #expect(resolveAuto(simpWithEn, target: "zh-Hant", preferred: Self.zhHantProfile) == "zh-Hans")

        let neutralMixed = "你好, hello"
        #expect(resolveAuto(neutralMixed, target: "zh-Hans", preferred: Self.zhHantProfile) == "en")
    }

    @Test("Trilingual mixed inputs detect a genuine present language and avoid target collision")
    func trilingualMixedResolution() {
        let zhEnJa = "今天我们开了跨国会议讨论新版本的发布计划，The design is approved，来週リリース予定です。"
        #expect(resolveAuto(zhEnJa, target: nil) == "zh-Hans")
        let zhEnJaToZh = resolveAuto(zhEnJa, target: "zh-Hans")
        #expect(zhEnJaToZh == "ja" || zhEnJaToZh == "en", "Expected ja or en, got \(zhEnJaToZh ?? "nil")")
        #expect(resolveAuto(zhEnJa, target: "en") == "zh-Hans")
        #expect(resolveAuto(zhEnJa, target: "ja") == "zh-Hans")

        let trilingualSets: [(String, [String])] = [
            (
                "今日は東京で会議があり、내일은 서울로 이동합니다. Let's sync again on Friday morning.",
                ["ja", "ko", "en"]
            ),
            (
                "这次版本更新包含三个核心改进。Nous avons amélioré la vitesse globale. Также исправлены критические ошибки.",
                ["zh-Hans", "fr", "ru"]
            ),
        ]
        for (text, languages) in trilingualSets {
            let autoSource = resolveAuto(text, target: nil)
            #expect(languages.contains(autoSource ?? ""), "Unexpected auto source: \(autoSource ?? "nil")")
            for target in languages {
                let resolved = resolveAuto(text, target: target)
                #expect(resolved != nil && resolved != target, "Target \(target) collided with \(resolved ?? "nil")")
            }
        }
    }
}
