import Foundation
import NaturalLanguage

extension SourceLanguageDetector {
    /// Preserves unambiguous Chinese character forms before consulting
    /// `preferredLanguages` for text whose script cannot be distinguished.
    static func explicitChineseScript(in text: String) -> NLLanguage? {
        let simplified = text.applyingTransform(ChineseScriptConverter.simplifiedTransform, reverse: false)
        let traditional = text.applyingTransform(ChineseScriptConverter.traditionalTransform, reverse: false)
        if simplified == text, let traditional, traditional != text {
            return .simplifiedChinese
        }
        if traditional == text, let simplified, simplified != text {
            return .traditionalChinese
        }
        guard simplified != text, traditional != text else { return nil }
        var simplifiedOnly = 0
        var traditionalOnly = 0
        for scalar in text.unicodeScalars where detailedScript(of: scalar) == .han {
            let token = String(scalar)
            let toSimplified = token.applyingTransform(ChineseScriptConverter.simplifiedTransform, reverse: false)
            let toTraditional = token.applyingTransform(ChineseScriptConverter.traditionalTransform, reverse: false)
            let isSimplifiedOnly = toTraditional != nil && toTraditional != token && toSimplified == token
            let isTraditionalOnly = toSimplified != nil && toSimplified != token && toTraditional == token
            if isSimplifiedOnly {
                simplifiedOnly += 1
            } else if isTraditionalOnly {
                traditionalOnly += 1
            }
        }
        if simplifiedOnly > traditionalOnly {
            return .simplifiedChinese
        }
        if traditionalOnly > simplifiedOnly {
            return .traditionalChinese
        }
        return nil
    }

    static func correctChineseScript(
        _ detected: NLLanguage,
        text: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> NLLanguage {
        guard detected == .simplifiedChinese || detected == .traditionalChinese else {
            return detected
        }
        if let explicit = explicitChineseScript(in: text) {
            return explicit
        }
        if let preferredScript = preferredLanguages.compactMap({ identifier -> String? in
            let components = Locale.Language.Components(identifier: identifier)
            guard components.languageCode?.identifier == "zh" else { return nil }
            return effectiveTranslationScript(components: components, languageCode: "zh")
        }).first {
            return preferredScript == "Hant" ? .traditionalChinese : .simplifiedChinese
        }
        return detected
    }

    /// Treats text as "short" when either the character count or the
    /// word count is small. Word count uses Unicode word boundaries so
    /// that languages without spaces (CJK) are not mis-classified.
    static func isShortText(_ text: String) -> Bool {
        if text.count <= shortTextMaxLength {
            return true
        }
        var wordCount = 0
        text.enumerateSubstrings(
            in: text.startIndex ..< text.endIndex,
            options: [.byWords, .localized]
        ) { _, _, _, stop in
            wordCount += 1
            stop = wordCount > shortTextMaxWords
        }
        return wordCount <= shortTextMaxWords
    }

    static func detectionLanguagesAreEquivalent(_ firstCode: String, _ secondCode: String) -> Bool {
        if translationLanguagesAreSame(firstCode, secondCode) {
            return true
        }
        let firstComponents = Locale.Language.Components(identifier: firstCode)
        let secondComponents = Locale.Language.Components(identifier: secondCode)
        return firstComponents.languageCode != nil
            && firstComponents.languageCode == secondComponents.languageCode
    }

    static func translationLanguagesAreSame(_ firstCode: String, _ secondCode: String) -> Bool {
        if firstCode == secondCode || baseLanguage(firstCode) == baseLanguage(secondCode) {
            return true
        }

        let firstComponents = Locale.Language.Components(identifier: firstCode)
        let secondComponents = Locale.Language.Components(identifier: secondCode)
        guard let firstLanguage = firstComponents.languageCode?.identifier,
              let secondLanguage = secondComponents.languageCode?.identifier,
              firstLanguage == secondLanguage
        else {
            return false
        }
        let firstScript = effectiveTranslationScript(
            components: firstComponents,
            languageCode: firstLanguage
        )
        let secondScript = effectiveTranslationScript(
            components: secondComponents,
            languageCode: secondLanguage
        )
        if firstLanguage != "zh", firstScript == nil || secondScript == nil {
            return true
        }
        return firstScript == nil && secondScript == nil || firstScript == secondScript
    }

    static func effectiveTranslationScript(
        components: Locale.Language.Components,
        languageCode: String
    ) -> String? {
        if let script = components.script?.identifier {
            return script
        }
        if languageCode == "zh" {
            return ["TW", "HK", "MO"].contains(components.region?.identifier) ? "Hant" : "Hans"
        }
        return defaultScript(forLanguageCode: languageCode)
    }

    static func defaultScript(forLanguageCode code: String) -> String? {
        switch code {
        case "en", "fr", "de", "es", "it", "pt", "nl", "pl", "tr", "id", "vi":
            "Latn"
        case "ru", "uk":
            "Cyrl"
        case "ar":
            "Arab"
        case "ja":
            "Jpan"
        case "ko":
            "Kore"
        case "th":
            "Thai"
        case "hi":
            "Deva"
        default:
            nil
        }
    }

    static func normalizedCandidateCode(
        components: Locale.Language.Components,
        languageCode: String
    ) -> String {
        if languageCode == "zh" {
            let script = effectiveTranslationScript(components: components, languageCode: "zh") ?? "Hans"
            return "zh-\(script)"
        }
        return components.script.map { "\(languageCode)-\($0.identifier)" } ?? languageCode
    }

    static func baseLanguage(_ identifier: String) -> String {
        let components = Locale.Language.Components(identifier: identifier)
        guard let langCode = components.languageCode else { return identifier }
        return components.script.map { "\(langCode.identifier)-\($0.identifier)" } ?? langCode.identifier
    }

    static func textSegments(in text: String) -> [String] {
        var segments: [String] = []
        text.enumerateSubstrings(
            in: text.startIndex ..< text.endIndex,
            options: .bySentences
        ) { substring, _, _, _ in
            guard let substring else { return }
            for line in substring.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    segments.append(trimmed)
                }
            }
        }
        return segments
    }

    static func sentenceBasedNonTargetSourceCode(
        in cleaned: String,
        excludingTargetCode targetCode: String,
        preferredLanguages: [String]
    ) -> String? {
        let segments = textSegments(in: cleaned)
        guard segments.count >= 2 else { return nil }

        let targetFamily = scriptFamily(forLanguageCode: targetCode)
        var scores: [String: Int] = [:]
        for segment in segments {
            let words = alphabeticWordCount(in: segment)
            let profile = ScriptProfile(text: segment)
            let nonLatinCount = profile.rankedFamilies
                .filter { $0.family != .latin }
                .reduce(0) { $0 + $1.count }
            guard words >= 2 || nonLatinCount >= 3 else { continue }

            let detection = detectWithConfidence(of: segment, preferredLanguages: preferredLanguages)
            guard detection.isReliable,
                  let language = detection.language,
                  !detectionLanguagesAreEquivalent(language.rawValue, targetCode)
            else {
                continue
            }
            let sameScript = scriptFamily(forLanguageCode: language.rawValue) == targetFamily
            if sameScript {
                guard detection.confidence >= 0.75,
                      words >= 3 || nonLatinCount >= 4
                else {
                    continue
                }
            }
            scores[language.rawValue, default: 0] += segment.count
        }
        return scores.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.key
    }

    static func detectedSegmentLanguages(
        in cleaned: String,
        preferredLanguages: [String]
    ) -> [NLLanguage] {
        let segments = textSegments(in: cleaned)
        guard segments.count >= 2 else { return [] }

        var scores: [NLLanguage: Int] = [:]
        for segment in segments {
            let words = alphabeticWordCount(in: segment)
            let profile = ScriptProfile(text: segment)
            let nonLatinCount = profile.rankedFamilies
                .filter { $0.family != .latin }
                .reduce(0) { $0 + $1.count }
            guard words >= 3 || nonLatinCount >= 4 else { continue }

            let detection = detectWithConfidence(of: segment, preferredLanguages: preferredLanguages)
            guard detection.isReliable,
                  detection.confidence >= 0.75,
                  let language = detection.language
            else {
                continue
            }
            scores[language, default: 0] += segment.count
        }
        return scores
            .sorted { lhs, rhs in
                lhs.value == rhs.value ? lhs.key.rawValue < rhs.key.rawValue : lhs.value > rhs.value
            }
            .map(\.key)
    }

    struct NonTargetScriptCandidate {
        let family: ScriptFamily
        let count: Int
        let weight: Double
        let scripts: Set<DetailedScript>
    }

    static func scriptBasedNonTargetSourceCode(
        in cleaned: String,
        excludingTargetCode targetCode: String,
        preferredLanguages: [String]
    ) -> String? {
        let profile = ScriptProfile(text: cleaned)
        let candidates = nonTargetScriptCandidates(for: profile, excludingTargetCode: targetCode)
        for candidate in candidates {
            if candidate.family == .latin {
                if let latinCode = detectNonTargetLatinCode(
                    in: cleaned,
                    excludingTargetCode: targetCode,
                    profile: profile
                ) {
                    return latinCode
                }
                continue
            }
            if let detected = detectNonTargetNonLatinCode(
                for: candidate,
                in: cleaned,
                excludingTargetCode: targetCode,
                preferredLanguages: preferredLanguages
            ) {
                return detected
            }
        }
        return nil
    }

    private static func nonTargetScriptCandidates(
        for profile: ScriptProfile,
        excludingTargetCode targetCode: String
    ) -> [NonTargetScriptCandidate] {
        let excluded = targetScripts(for: targetCode)
        return profile.rankedFamilies.compactMap { entry -> NonTargetScriptCandidate? in
            let remainingScripts = entry.family.detailedScripts.subtracting(excluded)
            guard !remainingScripts.isEmpty else { return nil }
            let remainingCount = remainingScripts.reduce(0) { $0 + profile.counts[$1, default: 0] }
            guard remainingCount > 0 else { return nil }
            return NonTargetScriptCandidate(
                family: entry.family,
                count: remainingCount,
                weight: Double(remainingCount) * entry.family.weight,
                scripts: remainingScripts
            )
        }.sorted { lhs, rhs in
            lhs.weight == rhs.weight ? lhs.count > rhs.count : lhs.weight > rhs.weight
        }
    }

    private static func detectNonTargetNonLatinCode(
        for candidate: NonTargetScriptCandidate,
        in cleaned: String,
        excludingTargetCode targetCode: String,
        preferredLanguages: [String]
    ) -> String? {
        guard candidate.count >= scriptFallbackMinimumHanScalars else { return nil }
        let segment = extractText(from: cleaned, matching: candidate.scripts)
        guard !segment.isEmpty else { return nil }
        if let segBest = hypotheses(for: segment).max(by: { $0.value < $1.value }) {
            let isValidMatch = segBest.value >= defaultThreshold
                && scriptFamily(forLanguageCode: segBest.key.rawValue) == candidate.family
                && !detectionLanguagesAreEquivalent(segBest.key.rawValue, targetCode)
            if isValidMatch {
                return correctChineseScript(segBest.key, text: segment, preferredLanguages: preferredLanguages).rawValue
            }
        }
        let segmentProfile = ScriptProfile(text: segment)
        if let fallback = unambiguousScriptLanguage(
            for: candidate.family,
            profile: segmentProfile,
            text: segment,
            preferredLanguages: preferredLanguages
        ), !detectionLanguagesAreEquivalent(fallback.rawValue, targetCode) {
            return fallback.rawValue
        }
        return nil
    }

    static func detectNonTargetLatinCode(
        in cleaned: String,
        excludingTargetCode targetCode: String,
        profile: ScriptProfile
    ) -> String? {
        let latinText = extractText(from: cleaned, matching: [.latin])
        guard !latinText.isEmpty else { return nil }
        let words = latinText.split(whereSeparator: \.isWhitespace).map(String.init)
        let substantiveWords = words.filter { word in
            !(word.count <= 5 && word.allSatisfy(\.isUppercase))
        }
        if substantiveWords.count == 1 {
            let totalWeight = profile.rankedFamilies.reduce(0.0) { $0 + $1.weight }
            let latinWeight = profile.weight(for: .latin)
            guard substantiveWords[0].count >= 4, totalWeight > 0, latinWeight >= totalWeight * 0.3 else {
                return nil
            }
        } else if substantiveWords.count < 2 {
            return nil
        }
        let detectionInput = substantiveWords.joined(separator: " ")
        guard let best = hypotheses(for: detectionInput).max(by: { $0.value < $1.value }) else { return nil }
        let threshold = isShortText(detectionInput) ? shortTextThreshold : defaultThreshold
        guard best.value >= threshold,
              scriptFamily(forLanguageCode: best.key.rawValue) == .latin,
              !detectionLanguagesAreEquivalent(best.key.rawValue, targetCode)
        else {
            return nil
        }
        return best.key.rawValue
    }
}
