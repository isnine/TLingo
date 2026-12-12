import Foundation
import NaturalLanguage

extension SourceLanguageDetector {
    enum ScriptFamily: Hashable {
        case latin
        case cjk
        case hangul
        case cyrillic
        case arabic
        case thai
        case hebrew
        case greek
        case devanagari
        case otherNonLatin

        var weight: Double {
            switch self {
            case .latin: 1.0
            case .cjk: 3.0
            case .hangul: 2.5
            case .cyrillic: 1.2
            case .arabic: 1.3
            case .thai: 1.8
            case .hebrew: 1.3
            case .greek: 1.2
            case .devanagari: 1.5
            case .otherNonLatin: 1.5
            }
        }

        var detailedScripts: Set<DetailedScript> {
            switch self {
            case .latin: [.latin]
            case .cjk: [.han, .kana]
            case .hangul: [.hangul]
            case .cyrillic: [.cyrillic]
            case .arabic: [.arabic]
            case .thai: [.thai]
            case .hebrew: [.hebrew]
            case .greek: [.greek]
            case .devanagari: [.devanagari]
            case .otherNonLatin: [.otherNonLatin]
            }
        }
    }

    enum DetailedScript: Hashable {
        case han
        case kana
        case hangul
        case latin
        case cyrillic
        case arabic
        case thai
        case hebrew
        case greek
        case devanagari
        case otherNonLatin

        var family: ScriptFamily {
            switch self {
            case .han, .kana: .cjk
            case .hangul: .hangul
            case .latin: .latin
            case .cyrillic: .cyrillic
            case .arabic: .arabic
            case .thai: .thai
            case .hebrew: .hebrew
            case .greek: .greek
            case .devanagari: .devanagari
            case .otherNonLatin: .otherNonLatin
            }
        }
    }

    struct RankedScriptFamily {
        let family: ScriptFamily
        let count: Int
        let weight: Double
    }

    private struct ScriptRangeRule {
        let range: ClosedRange<UInt32>
        let script: DetailedScript
        let requiresAlphabetic: Bool

        init(_ range: ClosedRange<UInt32>, _ script: DetailedScript, alphabetic: Bool = false) {
            self.range = range
            self.script = script
            requiresAlphabetic = alphabetic
        }
    }

    struct ScriptProfile {
        let counts: [DetailedScript: Int]
        let familyCounts: [ScriptFamily: Int]

        init(text: String) {
            var counts: [DetailedScript: Int] = [:]
            var familyCounts: [ScriptFamily: Int] = [:]
            for scalar in text.unicodeScalars {
                guard let script = SourceLanguageDetector.detailedScript(of: scalar) else { continue }
                counts[script, default: 0] += 1
                familyCounts[script.family, default: 0] += 1
            }
            self.counts = counts
            self.familyCounts = familyCounts
        }

        var hanCount: Int {
            counts[.han, default: 0]
        }

        var kanaCount: Int {
            counts[.kana, default: 0]
        }

        var hangulCount: Int {
            counts[.hangul, default: 0]
        }

        var latinCount: Int {
            counts[.latin, default: 0]
        }

        var distinctActiveFamilies: Int {
            familyCounts.values.count { $0 >= SourceLanguageDetector.scriptFallbackMinimumHanScalars }
        }

        func count(for family: ScriptFamily) -> Int {
            familyCounts[family, default: 0]
        }

        func weight(for family: ScriptFamily) -> Double {
            Double(count(for: family)) * family.weight
        }

        var rankedFamilies: [RankedScriptFamily] {
            familyCounts
                .map { RankedScriptFamily(family: $0.key, count: $0.value, weight: Double($0.value) * $0.key.weight) }
                .sorted { lhs, rhs in
                    lhs.weight == rhs.weight ? lhs.count > rhs.count : lhs.weight > rhs.weight
                }
        }

        var dominantFamily: RankedScriptFamily? {
            rankedFamilies.first
        }
    }

    // ICU `\b` treats Han/Kana/Hangul as word chars, so lookbehind avoids breaking URLs glued to CJK text.
    private static let fencedCodePattern = #"```[\s\S]*?```"#
    private static let inlineCodePattern = #"`[^`\n]*`"#
    private static let urlPattern =
        #"(?i)(?<![A-Za-z0-9])(?:https?://|www\.)[^\s\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}，。！？、；：（）【】《》]+"#

    static func cleanedTextForDetection(_ text: String) -> String {
        let trimmedOriginal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else { return "" }
        var cleaned = trimmedOriginal
            .replacingOccurrences(of: fencedCodePattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: inlineCodePattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: urlPattern, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.rangeOfCharacter(from: .letters) == nil {
            cleaned = trimmedOriginal
        }
        return cleaned
    }

    static func alphabeticWordCount(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(
            in: text.startIndex ..< text.endIndex,
            options: [.byWords, .localized]
        ) { substring, _, _, _ in
            guard let substring,
                  substring.unicodeScalars.contains(where: \.properties.isAlphabetic)
            else { return }
            count += 1
        }
        return count
    }

    static func hasMultiWordLatinPhrase(in text: String) -> Bool {
        text.range(
            of: #"(?<![A-Za-z])[A-Za-z]{2,}(?:[ \t]+[A-Za-z]{2,}){1,}(?![A-Za-z])"#,
            options: .regularExpression
        ) != nil
    }

    private static let scriptRangeTable: [ScriptRangeRule] = [
        ScriptRangeRule(0x3400 ... 0x4DBF, .han), ScriptRangeRule(0x4E00 ... 0x9FFF, .han),
        ScriptRangeRule(0xF900 ... 0xFAFF, .han), ScriptRangeRule(0x20000 ... 0x2A6DF, .han),
        ScriptRangeRule(0x2A700 ... 0x2B73F, .han), ScriptRangeRule(0x2B740 ... 0x2B81F, .han),
        ScriptRangeRule(0x2B820 ... 0x2CEAF, .han), ScriptRangeRule(0x2CEB0 ... 0x2EBEF, .han),
        ScriptRangeRule(0x30000 ... 0x3134F, .han),
        ScriptRangeRule(0x3041 ... 0x3096, .kana), ScriptRangeRule(0x309D ... 0x309F, .kana),
        ScriptRangeRule(0x30A1 ... 0x30FA, .kana), ScriptRangeRule(0x30FC ... 0x30FF, .kana),
        ScriptRangeRule(0x31F0 ... 0x31FF, .kana), ScriptRangeRule(0xFF65 ... 0xFF9F, .kana),
        ScriptRangeRule(0x1100 ... 0x11FF, .hangul), ScriptRangeRule(0x3130 ... 0x318F, .hangul),
        ScriptRangeRule(0xA960 ... 0xA97F, .hangul), ScriptRangeRule(0xAC00 ... 0xD7AF, .hangul),
        ScriptRangeRule(0xD7B0 ... 0xD7FF, .hangul),
        ScriptRangeRule(0x0041 ... 0x005A, .latin), ScriptRangeRule(0x0061 ... 0x007A, .latin),
        ScriptRangeRule(0x00C0 ... 0x00D6, .latin), ScriptRangeRule(0x00D8 ... 0x00F6, .latin),
        ScriptRangeRule(0x00F8 ... 0x024F, .latin), ScriptRangeRule(0x1E00 ... 0x1EFF, .latin),
        ScriptRangeRule(0x0400 ... 0x052F, .cyrillic, alphabetic: true),
        ScriptRangeRule(0x2DE0 ... 0x2DFF, .cyrillic, alphabetic: true),
        ScriptRangeRule(0xA640 ... 0xA69F, .cyrillic, alphabetic: true),
        ScriptRangeRule(0x0610 ... 0x065F, .arabic), ScriptRangeRule(0x066E ... 0x06D5, .arabic),
        ScriptRangeRule(0x0750 ... 0x077F, .arabic), ScriptRangeRule(0x08A0 ... 0x08FF, .arabic),
        ScriptRangeRule(0xFB50 ... 0xFDFF, .arabic), ScriptRangeRule(0xFE70 ... 0xFEFF, .arabic),
        ScriptRangeRule(0x0E01 ... 0x0E3A, .thai), ScriptRangeRule(0x0E40 ... 0x0E4E, .thai),
        ScriptRangeRule(0x0591 ... 0x05F4, .hebrew),
        ScriptRangeRule(0x0370 ... 0x03FF, .greek, alphabetic: true),
        ScriptRangeRule(0x1F00 ... 0x1FFF, .greek, alphabetic: true),
        ScriptRangeRule(0x0900 ... 0x0963, .devanagari),
    ]

    private static let scriptFamilyByLanguageCode: [String: ScriptFamily] = [
        "zh": .cjk, "ja": .cjk, "ko": .hangul,
        "ru": .cyrillic, "uk": .cyrillic, "bg": .cyrillic, "kk": .cyrillic, "mn": .cyrillic,
        "sr": .cyrillic, "be": .cyrillic, "mk": .cyrillic, "ky": .cyrillic, "tg": .cyrillic,
        "ar": .arabic, "fa": .arabic, "ur": .arabic, "ps": .arabic,
        "ckb": .arabic, "sd": .arabic, "ug": .arabic,
        "th": .thai, "he": .hebrew, "el": .greek,
        "hi": .devanagari, "mr": .devanagari, "ne": .devanagari, "sa": .devanagari,
        "am": .otherNonLatin, "hy": .otherNonLatin, "bn": .otherNonLatin, "my": .otherNonLatin,
        "chr": .otherNonLatin, "ka": .otherNonLatin, "gu": .otherNonLatin, "kn": .otherNonLatin,
        "km": .otherNonLatin, "lo": .otherNonLatin, "ml": .otherNonLatin, "or": .otherNonLatin,
        "pa": .otherNonLatin, "si": .otherNonLatin, "ta": .otherNonLatin, "te": .otherNonLatin,
        "bo": .otherNonLatin,
    ]

    static func detailedScript(of scalar: Unicode.Scalar) -> DetailedScript? {
        let value = scalar.value
        for rule in scriptRangeTable where rule.range.contains(value) {
            return (!rule.requiresAlphabetic || scalar.properties.isAlphabetic) ? rule.script : nil
        }
        return scalar.properties.isAlphabetic ? .otherNonLatin : nil
    }

    static func scriptFamily(forLanguageCode code: String) -> ScriptFamily? {
        let components = Locale.Language.Components(identifier: code)
        if components.script?.identifier == "Mong" {
            return .otherNonLatin
        }
        let languageCode = components.languageCode?.identifier ?? code
        return scriptFamilyByLanguageCode[languageCode] ?? .latin
    }

    static func targetScripts(for targetCode: String) -> Set<DetailedScript> {
        let languageCode = Locale.Language.Components(identifier: targetCode).languageCode?.identifier ?? targetCode
        switch languageCode {
        case "ja":
            return [.han, .kana]
        case "zh":
            return [.han]
        default:
            return scriptFamily(forLanguageCode: languageCode)?.detailedScripts ?? []
        }
    }

    private static func isLatinJoiner(
        at index: Int,
        in scalars: [Unicode.Scalar],
        needsSeparator: Bool
    ) -> Bool {
        let scalar = scalars[index]
        return (scalar == "'" || scalar == "’" || scalar == "-")
            && !needsSeparator
            && index > scalars.startIndex
            && index + 1 < scalars.endIndex
            && detailedScript(of: scalars[index - 1]) == .latin
            && detailedScript(of: scalars[index + 1]) == .latin
    }

    static func extractText(from text: String, matching scripts: Set<DetailedScript>) -> String {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var needsSeparator = false
        let includeLatinJoiners = scripts.contains(.latin)

        for index in scalars.indices {
            let scalar = scalars[index]
            if let script = detailedScript(of: scalar), scripts.contains(script) {
                if needsSeparator, !output.isEmpty {
                    output.append(" ")
                }
                output.append(scalar)
                needsSeparator = false
            } else if includeLatinJoiners && isLatinJoiner(at: index, in: scalars, needsSeparator: needsSeparator) {
                output.append(scalar)
            } else if !output.isEmpty {
                needsSeparator = true
            }
        }
        return String(output).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func unambiguousScriptLanguage(
        for family: ScriptFamily,
        profile: ScriptProfile,
        text: String,
        preferredLanguages: [String]
    ) -> NLLanguage? {
        switch family {
        case .hangul:
            return .korean
        case .cjk:
            if profile.kanaCount > 0 {
                return .japanese
            }
            guard profile.hanCount >= scriptFallbackMinimumHanScalars else { return nil }
            return correctChineseScript(.simplifiedChinese, text: text, preferredLanguages: preferredLanguages)
        case .thai:
            return .thai
        case .hebrew:
            return NLLanguage(rawValue: "he")
        case .greek:
            return NLLanguage(rawValue: "el")
        case .latin, .cyrillic, .arabic, .devanagari, .otherNonLatin:
            return nil
        }
    }

    static func detectDominantNonLatinOverride(
        in cleaned: String,
        rawBest: (language: NLLanguage, confidence: Double)?,
        rawIsReliable: Bool,
        preferredLanguages: [String]
    ) -> LanguageDetectionResult? {
        let profile = ScriptProfile(text: cleaned)
        let ranked = profile.rankedFamilies
        guard let dominant = ranked.first,
              dominant.family != .latin,
              dominant.count >= scriptFallbackMinimumHanScalars
        else {
            return nil
        }

        if rawIsReliable, let rawBest {
            guard let rawFamily = scriptFamily(forLanguageCode: rawBest.language.rawValue),
                  rawFamily != dominant.family,
                  dominant.weight > profile.weight(for: rawFamily) * 1.15
            else {
                return nil
            }
        } else {
            let secondWeight = ranked.dropFirst().first?.weight ?? 0
            guard profile.distinctActiveFamilies >= 2,
                  dominant.weight > secondWeight * 1.15
            else {
                return nil
            }
        }

        return detectLanguageInFamily(
            dominant.family,
            from: cleaned,
            profile: profile,
            preferredLanguages: preferredLanguages
        )
    }

    static func detectLanguageInFamily(
        _ family: ScriptFamily,
        from cleaned: String,
        profile: ScriptProfile,
        preferredLanguages: [String]
    ) -> LanguageDetectionResult? {
        let segment = extractText(from: cleaned, matching: family.detailedScripts)
        guard !segment.isEmpty else { return nil }
        if let segBest = hypotheses(for: segment).max(by: { $0.value < $1.value }) {
            let matchesFamily = segBest.value >= defaultThreshold
                && scriptFamily(forLanguageCode: segBest.key.rawValue) == family
            if matchesFamily {
                let corrected = correctChineseScript(segBest.key, text: segment, preferredLanguages: preferredLanguages)
                return LanguageDetectionResult(language: corrected, confidence: segBest.value, isReliable: true)
            }
        }
        if let fallback = unambiguousScriptLanguage(
            for: family,
            profile: profile,
            text: segment,
            preferredLanguages: preferredLanguages
        ) {
            return LanguageDetectionResult(language: fallback, confidence: 0.75, isReliable: true)
        }
        return nil
    }
}
