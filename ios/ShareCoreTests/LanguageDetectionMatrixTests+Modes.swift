//
//  LanguageDetectionMatrixTests+Modes.swift
//  ShareCoreTests
//

import Foundation
@testable import ShareCore
import Testing

extension LanguageDetectionMatrixTests {
    private struct ProfileSpec {
        let name: String
        let preferred: [String]
        let candidates: [TargetLanguageOption]
        let primarySample: String
        let secondarySample: String
        let expectedPrimarySource: String
        let expectedSecondarySource: String
    }

    private struct FixedSourceCase {
        let text: String
        let sourceCode: String
        let candidates: [TargetLanguageOption]
        let preferred: [String]
        let expectedTarget: TargetLanguageOption
        let expectsFallback: Bool
    }

    private static let profileSpecs: [ProfileSpec] = [
        ProfileSpec(
            name: "zh-Hans/en",
            preferred: zhHansProfile,
            candidates: zhHansCandidates,
            primarySample: "今天下午三点开产品评审会，请大家提前准备好演示文档。",
            secondarySample: "The product review meeting starts at three this afternoon.",
            expectedPrimarySource: "zh-Hans",
            expectedSecondarySource: "en"
        ),
        ProfileSpec(
            name: "en/zh-Hans",
            preferred: enZhProfile,
            candidates: enZhCandidates,
            primarySample: "The product review meeting starts at three this afternoon.",
            secondarySample: "今天下午三点开产品评审会，请大家提前准备好演示文档。",
            expectedPrimarySource: "en",
            expectedSecondarySource: "zh-Hans"
        ),
        ProfileSpec(
            name: "en-only",
            preferred: enOnlyProfile,
            candidates: enOnlyCandidates,
            primarySample: "The product review meeting starts at three this afternoon.",
            secondarySample: "今天下午三点开产品评审会，请大家提前准备好演示文档。",
            expectedPrimarySource: "en",
            expectedSecondarySource: "zh-Hans"
        ),
        ProfileSpec(
            name: "zh-Hant/en",
            preferred: zhHantProfile,
            candidates: zhHantCandidates,
            primarySample: "今天下午三點召開產品評審會，請大家提前準備好簡報文件。",
            secondarySample: "The product review meeting starts at three this afternoon.",
            expectedPrimarySource: "zh-Hant",
            expectedSecondarySource: "en"
        ),
        ProfileSpec(
            name: "zh-Hant/zh-Hans/en",
            preferred: zhHantHansEnProfile,
            candidates: zhHantHansEnCandidates,
            primarySample: "今天下午三點召開產品評審會，請大家提前準備好簡報文件。",
            secondarySample: "The product review meeting starts at three this afternoon.",
            expectedPrimarySource: "zh-Hant",
            expectedSecondarySource: "en"
        ),
        ProfileSpec(
            name: "ja/en",
            preferred: jaEnProfile,
            candidates: jaEnCandidates,
            primarySample: "今日の午後三時から製品レビュー会議を行いますので資料を準備してください。",
            secondarySample: "The product review meeting starts at three this afternoon.",
            expectedPrimarySource: "ja",
            expectedSecondarySource: "en"
        ),
    ]

    // MARK: - 3-Mode Matrix Across All 6 Locale Profiles

    @Test("matchCandidates deduplicates regional/script variants and always offers at least two languages")
    func matchCandidatesProfiles() {
        #expect(Self.zhHansCandidates == [.simplifiedChinese, .englishUnitedStates])
        #expect(Self.enZhCandidates == [.english, .simplifiedChinese])
        #expect(Self.enOnlyCandidates == [.english, .simplifiedChinese])
        #expect(Self.zhHantCandidates == [.traditionalChinese, .englishUnitedStates])
        #expect(Self.zhHantHansEnCandidates == [.traditionalChinese, .englishUnitedStates])
        #expect(Self.jaEnCandidates == [.japanese, .englishUnitedStates])
    }

    @Test("Region-only Chinese identifiers resolve to expected TargetLanguageOption")
    func regionOnlyChineseOptionForCode() {
        let cases: [(String, TargetLanguageOption)] = [
            ("zh-TW", .traditionalChinese),
            ("zh-HK", .traditionalChinese),
            ("zh-MO", .traditionalChinese),
            ("zh-CN", .simplifiedChinese),
            ("zh-SG", .simplifiedChinese),
            ("zh", .simplifiedChinese),
        ]
        for (identifier, expected) in cases {
            let resolved = TargetLanguageOption.matchCandidates(
                appLanguageIdentifier: identifier,
                preferredLanguages: [identifier, "en-US"]
            )
            #expect(resolved.first == expected, "Identifier: \(identifier)")
        }
    }

    @Test("Auto + Auto (appLanguage) resolves distinct source and target across all 6 locale profiles")
    func autoSourceAutoTargetAcrossProfiles() {
        let thirdSample = "Bonjour tout le monde, nous préparons la nouvelle version cette semaine."
        for profile in Self.profileSpecs {
            let primary = HomeViewModel.resolveLanguages(
                text: profile.primarySample,
                sourcePreference: .auto,
                preferredTarget: .appLanguage,
                override: nil,
                matchCandidates: profile.candidates,
                preferredLanguages: profile.preferred
            )
            #expect(primary.sourceCode == profile.expectedPrimarySource, "\(profile.name) primary source")
            #expect(primary.target == profile.candidates[1], "\(profile.name) primary target")
            #expect(primary.isMatchFallback, "\(profile.name) primary should flag fallback")
            #expect(
                !SourceLanguageDetector.languagesAreSame(primary.sourceCode ?? "", primary.target.rawValue),
                "\(profile.name) primary source==target"
            )

            let secondary = HomeViewModel.resolveLanguages(
                text: profile.secondarySample,
                sourcePreference: .auto,
                preferredTarget: .appLanguage,
                override: nil,
                matchCandidates: profile.candidates,
                preferredLanguages: profile.preferred
            )
            #expect(secondary.sourceCode == profile.expectedSecondarySource, "\(profile.name) secondary source")
            #expect(secondary.target == profile.candidates[0], "\(profile.name) secondary target")
            #expect(!secondary.isMatchFallback, "\(profile.name) secondary should not flag fallback")

            let third = HomeViewModel.resolveLanguages(
                text: thirdSample,
                sourcePreference: .auto,
                preferredTarget: .appLanguage,
                override: nil,
                matchCandidates: profile.candidates,
                preferredLanguages: profile.preferred
            )
            #expect(third.sourceCode == "fr", "\(profile.name) third source")
            #expect(third.target == profile.candidates[0], "\(profile.name) third target")
            #expect(!third.isMatchFallback, "\(profile.name) third should not flag fallback")
        }

        let simplifiedUnderTraditional = HomeViewModel.resolveLanguages(
            text: "今天下午三点开产品评审会，请大家提前准备好演示文档。",
            sourcePreference: .auto,
            preferredTarget: .appLanguage,
            override: nil,
            matchCandidates: Self.zhHantHansEnCandidates,
            preferredLanguages: Self.zhHantHansEnProfile
        )
        #expect(simplifiedUnderTraditional.sourceCode == "zh-Hans")
        #expect(simplifiedUnderTraditional.target == .traditionalChinese)
    }

    @Test("Auto source + Fixed target never redirects target and resolves mixed inputs away from target")
    func autoSourceFixedTargetMatrix() {
        let fixedTargets: [TargetLanguageOption] = [.simplifiedChinese, .traditionalChinese, .english, .japanese, .french]
        let zhEnMixed = "这个接口今天更新了，The response payload now includes pagination metadata."

        for target in fixedTargets {
            let result = HomeViewModel.resolveLanguages(
                text: zhEnMixed,
                sourcePreference: .auto,
                preferredTarget: target,
                override: nil,
                matchCandidates: Self.zhHansCandidates,
                preferredLanguages: Self.zhHansProfile
            )
            #expect(result.target == target)
            #expect(result.displayTarget == nil)
            #expect(!result.isMatchFallback)
            if target == .simplifiedChinese {
                #expect(result.sourceCode == "en")
            } else if target == .english {
                #expect(result.sourceCode == "zh-Hans")
            }
        }
    }

    @Test("Fixed source + Auto target honors manual source and avoids source==target")
    func fixedSourceAutoTargetMatrix() throws {
        let jaText = "明日の会議は午前十時に始まります。"
        let cases: [FixedSourceCase] = [
            FixedSourceCase(
                text: jaText, sourceCode: "zh-Hans", candidates: Self.zhHansCandidates,
                preferred: Self.zhHansProfile, expectedTarget: .englishUnitedStates, expectsFallback: true
            ),
            FixedSourceCase(
                text: jaText, sourceCode: "en", candidates: Self.zhHansCandidates,
                preferred: Self.zhHansProfile, expectedTarget: .simplifiedChinese, expectsFallback: false
            ),
            FixedSourceCase(
                text: jaText, sourceCode: "fr", candidates: Self.enOnlyCandidates,
                preferred: Self.enOnlyProfile, expectedTarget: .english, expectsFallback: false
            ),
            FixedSourceCase(
                text: "Hello world", sourceCode: "en", candidates: Self.enOnlyCandidates,
                preferred: Self.enOnlyProfile, expectedTarget: .simplifiedChinese, expectsFallback: true
            ),
            FixedSourceCase(
                text: "任意文字", sourceCode: "zh-Hans", candidates: Self.zhHantCandidates,
                preferred: Self.zhHantProfile, expectedTarget: .traditionalChinese, expectsFallback: false
            ),
            FixedSourceCase(
                text: "任意文字", sourceCode: "zh-Hant", candidates: Self.zhHantCandidates,
                preferred: Self.zhHantProfile, expectedTarget: .englishUnitedStates, expectsFallback: true
            ),
        ]
        for sample in cases {
            let option = try #require(SourceLanguageOption(rawValue: sample.sourceCode))
            let resolved = HomeViewModel.resolveLanguages(
                text: sample.text,
                sourcePreference: option,
                preferredTarget: .appLanguage,
                override: nil,
                matchCandidates: sample.candidates,
                preferredLanguages: sample.preferred
            )
            #expect(resolved.sourceCode == sample.sourceCode)
            #expect(resolved.displaySource == option)
            #expect(resolved.target == sample.expectedTarget)
            #expect(resolved.isMatchFallback == sample.expectsFallback)
        }
    }

    // MARK: - Preview Normalization Parity & Script Conversion Compatibility

    @Test("Translation normalization aligns preview and request while non-translation preserves raw text")
    func normalizationParityAcrossActions() {
        let appleBooksExcerpt = """
        “This is a quoted paragraph from a book.”

        Excerpt From
        Sample Book
        Author Name
        This material may be protected by copyright.
        """
        let normalizedForTranslate = HomeViewModel.normalizedTextForLanguageResolution(
            appleBooksExcerpt,
            actionCategory: .translation
        )
        let normalizedForAnalysis = HomeViewModel.normalizedTextForLanguageResolution(
            appleBooksExcerpt,
            actionCategory: .general
        )
        #expect(!normalizedForTranslate.contains("Excerpt From"))
        #expect(normalizedForTranslate.contains("quoted paragraph"))
        #expect(normalizedForAnalysis.contains("Excerpt From"))

        let commentedChinese = "// 今天测试一下代码注释的语言检测\n// 确认预览和请求完全一致"
        let normalizedComment = HomeViewModel.normalizedTextForLanguageResolution(
            commentedChinese,
            actionCategory: .translation
        )
        #expect(!normalizedComment.hasPrefix("//"))
        #expect(resolveAuto(normalizedComment, target: nil) == "zh-Hans")
    }

    @Test("resolveLanguages preserves zh-Hans and zh-Hant script tags for ChineseScriptConverter")
    func chineseScriptConverterCompatibility() throws {
        let tradToSimp = HomeViewModel.resolveLanguages(
            text: "繁體中文轉換測試，確認編碼不會丟失腳本標記。",
            sourcePreference: .auto,
            preferredTarget: .simplifiedChinese,
            override: nil,
            matchCandidates: Self.zhHansCandidates,
            preferredLanguages: Self.zhHansProfile
        )
        #expect(tradToSimp.sourceCode == "zh-Hant")
        let toSimpConverter = ChineseScriptConverter(
            source: tradToSimp.sourceCode.map(Locale.Language.init(identifier:)),
            target: Locale.Language(identifier: tradToSimp.target.rawValue)
        )
        #expect(toSimpConverter != nil)
        #expect(try toSimpConverter?.convert("繁體中文") == "繁体中文")

        let simpToTrad = HomeViewModel.resolveLanguages(
            text: "简体中文转换测试，确认编码不会丢失脚本标记。",
            sourcePreference: .auto,
            preferredTarget: .traditionalChinese,
            override: nil,
            matchCandidates: Self.zhHantCandidates,
            preferredLanguages: Self.zhHantProfile
        )
        #expect(simpToTrad.sourceCode == "zh-Hans")
        let toTradConverter = ChineseScriptConverter(
            source: simpToTrad.sourceCode.map(Locale.Language.init(identifier:)),
            target: Locale.Language(identifier: simpToTrad.target.rawValue)
        )
        #expect(toTradConverter != nil)
        #expect(try toTradConverter?.convert("简体中文") == "簡體中文")
    }
}
