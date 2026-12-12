//
//  SourceLanguageDetector.swift
//  ShareCore
//
//  Created by Zander on 2025/2/9.
//

import Foundation
import NaturalLanguage
import os

private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "SourceLanguageDetector")

/// Result of language detection with confidence scoring.
public struct LanguageDetectionResult: Sendable {
    public let language: NLLanguage?
    public let confidence: Double
    public let isReliable: Bool
}

/// Detects the source text language and resolves the target language
/// to avoid translating into the same language as the source.
public enum SourceLanguageDetector {
    /// Every language `NLLanguageRecognizer` exposes as a constant; all map to a language option.
    static let supportedNLLanguages: [NLLanguage] = [
        .english, .arabic, NLLanguage(rawValue: "bn"), .simplifiedChinese, .traditionalChinese,
        NLLanguage(rawValue: "cs"), NLLanguage(rawValue: "da"), .dutch, NLLanguage(rawValue: "fi"),
        .french, .german, NLLanguage(rawValue: "el"), NLLanguage(rawValue: "he"), .hindi,
        NLLanguage(rawValue: "hu"), .indonesian, .italian, .japanese, .korean,
        NLLanguage(rawValue: "ms"), NLLanguage(rawValue: "nb"), .polish, .portuguese,
        NLLanguage(rawValue: "ro"), .russian, .spanish, NLLanguage(rawValue: "sv"),
        NLLanguage(rawValue: "ta"), NLLanguage(rawValue: "te"), .thai, .turkish,
        .ukrainian, NLLanguage(rawValue: "ur"), .vietnamese,
        .amharic, .armenian, .bulgarian, .burmese, .catalan, .cherokee, .croatian, .georgian,
        .gujarati, .icelandic, .kannada, .kazakh, .khmer, .lao, .malayalam, .marathi, .mongolian,
        .oriya, .persian, .punjabi, .sinhalese, .slovak, .tibetan,
    ]

    /// Prior probability hints — common languages get a slight boost
    /// while every supported language keeps a non-zero floor so none are zeroed out.
    private static let priorityLanguageHints: [NLLanguage: Double] = [
        .english: 2.0,
        .simplifiedChinese: 1.5,
        .traditionalChinese: 0.8,
        .japanese: 0.6,
        .korean: 0.5,
        .french: 0.4, .spanish: 0.4, .italian: 0.4,
        .portuguese: 0.3, .german: 0.3, .russian: 0.3,
        .arabic: 0.2, .thai: 0.2, .vietnamese: 0.2,
        .dutch: 0.2, .polish: 0.2, .turkish: 0.2,
        .indonesian: 0.2, .hindi: 0.2, .ukrainian: 0.2,
    ]

    private static let defaultHintFloor: Double = 0.1

    static let languageHints: [NLLanguage: Double] = {
        var hints = Dictionary(uniqueKeysWithValues: supportedNLLanguages.map { ($0, defaultHintFloor) })
        for (language, weight) in priorityLanguageHints {
            hints[language] = weight
        }
        return hints
    }()

    static let defaultThreshold: Double = 0.3
    static let shortTextThreshold: Double = 0.5
    static let shortTextMaxLength = 10
    static let shortTextMaxWords = 3
    static let scriptFallbackMinimumHanScalars = 2
    private static let maxHypotheses = 5

    /// Attempts to detect the dominant language of the given text.
    /// Returns `nil` when confidence is too low.
    public static func detectLanguage(
        of text: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> NLLanguage? {
        detectWithConfidence(of: text, preferredLanguages: preferredLanguages).language
    }

    /// Full detection with confidence scoring.
    public static func detectWithConfidence(
        of text: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> LanguageDetectionResult {
        let cleaned = cleanedTextForDetection(text)
        guard !cleaned.isEmpty else {
            logger.debug("detect characters=\(text.count, privacy: .public) → no hypotheses")
            return LanguageDetectionResult(language: nil, confidence: 0, isReliable: false)
        }
        let best = hypotheses(for: cleaned).max(by: { $0.value < $1.value })
        let isShort = isShortText(cleaned)
        let threshold = isShort ? shortTextThreshold : defaultThreshold
        let rawIsReliable = (best?.value ?? 0) >= threshold

        if let overrideResult = detectDominantNonLatinOverride(
            in: cleaned,
            rawBest: best.map { ($0.key, $0.value) },
            rawIsReliable: rawIsReliable,
            preferredLanguages: preferredLanguages
        ) {
            return overrideResult
        }

        guard let best, rawIsReliable else {
            logger.debug(
                """
                detect chars=\(text.count, privacy: .public) short=\(isShort, privacy: .public) \
                confidence=\(best?.value ?? 0, privacy: .public)
                """
            )
            return LanguageDetectionResult(language: nil, confidence: best?.value ?? 0, isReliable: false)
        }
        let corrected = correctChineseScript(best.key, text: cleaned, preferredLanguages: preferredLanguages)
        logger.debug(
            """
            detect chars=\(text.count, privacy: .public) short=\(isShort, privacy: .public) \
            lang=\(corrected.rawValue, privacy: .public) confidence=\(best.value, privacy: .public)
            """
        )
        return LanguageDetectionResult(language: corrected, confidence: best.value, isReliable: true)
    }

    /// Detects the source language and returns it as a `Locale.Language`.
    /// Useful when callers need a `Locale.Language` without importing NaturalLanguage.
    public static func detectLocaleLanguage(
        of text: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Locale.Language? {
        detectLanguage(of: text, preferredLanguages: preferredLanguages).map { Locale.Language(identifier: $0.rawValue) }
    }

    /// Picks the best target from `candidates` that differs from `sourceCode`.
    /// Priority: iterate candidates in order (app language first, then preferred, then English).
    public static func resolveMatchTarget(
        sourceCode: String?,
        candidates: [TargetLanguageOption]
    ) -> TargetLanguageOption {
        let match = sourceCode.flatMap { code in
            candidates.first { !translationLanguagesAreSame(code, $0.rawValue) }
        }
        return match ?? candidates.first ?? .english
    }

    ///
    /// Returns the BCP 47 source language code (e.g. "en", "zh-Hans") that auto-detection
    /// resolves to, given the user's target language and preferred language list.
    ///
    /// - Parameters:
    ///   - text: Source text.
    ///   - targetCode: The user-selected target language code (used to bias detection
    ///     away from source == target).
    ///   - preferredLanguages: The user's system language list (for Chinese script correction).
    ///     Defaults to `Locale.preferredLanguages`.
    /// - Returns: A BCP 47 code, or `nil` when detection is inconclusive.
    public static func resolveAutoSourceCode(
        text: String,
        targetCode: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        let cleaned = cleanedTextForDetection(text)
        guard !cleaned.isEmpty else { return nil }

        let detected = detectWithConfidence(of: text, preferredLanguages: preferredLanguages)
        guard let targetCode, !targetCode.isEmpty else {
            return detected.language?.rawValue
        }
        if let primary = detected.language {
            if !detectionLanguagesAreEquivalent(primary.rawValue, targetCode) {
                return primary.rawValue
            }
            let hasExplicitDifferentChineseScript = !translationLanguagesAreSame(primary.rawValue, targetCode)
                && explicitChineseScript(in: cleaned) == primary
            if hasExplicitDifferentChineseScript {
                return primary.rawValue
            }
        }

        func corrected(_ language: NLLanguage) -> String {
            correctChineseScript(language, text: cleaned, preferredLanguages: preferredLanguages).rawValue
        }

        let sorted = hypotheses(for: cleaned).sorted { $0.value > $1.value }
        if detected.language != nil, alphabeticWordCount(in: cleaned) >= 2 {
            let runnerUpFloor = isShortText(cleaned) ? 0.3 : 0.25
            let excludedTop = sorted.first {
                detectionLanguagesAreEquivalent($0.key.rawValue, targetCode)
            }?.value ?? detected.confidence
            let relativeFloor = excludedTop * 0.35

            for (lang, confidence) in sorted where !detectionLanguagesAreEquivalent(lang.rawValue, targetCode) {
                if confidence < runnerUpFloor || confidence < relativeFloor {
                    break
                }
                return corrected(lang)
            }
        }
        if let scriptSourceCode = scriptBasedNonTargetSourceCode(
            in: cleaned,
            excludingTargetCode: targetCode,
            preferredLanguages: preferredLanguages
        ) {
            return scriptSourceCode
        }
        if let sentenceSourceCode = sentenceBasedNonTargetSourceCode(
            in: cleaned,
            excludingTargetCode: targetCode,
            preferredLanguages: preferredLanguages
        ) {
            return sentenceSourceCode
        }
        return detected.language?.rawValue
    }

    /// Like `detectLocaleLanguage(of:)`, but skips any hypothesis whose base language
    /// matches `targetCode`. See `resolveAutoSourceCode` for the selection rules.
    public static func detectLocaleLanguage(
        of text: String,
        excludingTargetCode targetCode: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Locale.Language? {
        guard let targetCode, !targetCode.isEmpty else {
            return detectLocaleLanguage(of: text, preferredLanguages: preferredLanguages)
        }
        return resolveAutoSourceCode(
            text: text,
            targetCode: targetCode,
            preferredLanguages: preferredLanguages
        ).map(Locale.Language.init(identifier:))
    }

    /// Fallback chain when source detection is inconclusive:
    /// 1. user-pinned `sourceLanguage` (if not `.auto`)
    /// 2. first supported entry in `preferredLanguages` that differs from `excludingTarget`
    /// 3. English (or Simplified Chinese when `excludingTarget` is English)
    public static func fallbackSourceLanguage(
        userPreference: SourceLanguageOption? = nil,
        excludingTarget target: Locale.Language? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Locale.Language {
        let preference = userPreference ?? AppPreferences.shared.sourceLanguage
        if preference != .auto {
            return Locale.Language(identifier: preference.rawValue)
        }
        let targetCode = target?.minimalIdentifier
        for identifier in preferredLanguages {
            let components = Locale.Language.Components(identifier: identifier)
            guard let langCode = components.languageCode else { continue }
            let candidate = normalizedCandidateCode(components: components, languageCode: langCode.identifier)
            guard SourceLanguageOption(rawValue: candidate) != nil
                || SourceLanguageOption(rawValue: langCode.identifier) != nil
            else {
                continue
            }
            if let targetCode, translationLanguagesAreSame(candidate, targetCode) {
                continue
            }
            return Locale.Language(identifier: candidate)
        }
        if let targetCode, translationLanguagesAreSame("en", targetCode) {
            return Locale.Language(identifier: "zh-Hans")
        }
        return Locale.Language(identifier: "en")
    }

    /// Returns true when two BCP 47 codes refer to the same translation language.
    static func languagesAreSame(_ firstCode: String, _ secondCode: String) -> Bool {
        translationLanguagesAreSame(firstCode, secondCode)
    }

    public static func sourceLanguageOption(for code: String) -> SourceLanguageOption? {
        SourceLanguageOption(rawValue: code) ?? SourceLanguageOption.allCases.first {
            $0 != .auto && translationLanguagesAreSame($0.rawValue, code)
        }
    }

    // MARK: - Private Helpers

    static func hypotheses(for text: String) -> [NLLanguage: Double] {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = supportedNLLanguages
        recognizer.languageHints = languageHints
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: maxHypotheses)
    }
}

extension SourceLanguageDetector {
    public static func suggestedSourceLanguages(
        of text: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [SourceLanguageOption] {
        let cleaned = cleanedTextForDetection(text)
        guard !cleaned.isEmpty else { return [] }

        var suggestions: [SourceLanguageOption] = []
        func appendUnique(_ option: SourceLanguageOption?) {
            guard let option,
                  !suggestions.contains(where: { detectionLanguagesAreEquivalent($0.rawValue, option.rawValue) })
            else { return }
            suggestions.append(option)
        }

        if let primary = detectWithConfidence(of: text, preferredLanguages: preferredLanguages).language {
            appendUnique(sourceLanguageOption(for: primary.rawValue))
        }

        let hypotheses = Self.hypotheses(for: cleaned)
        let topConfidence = hypotheses.values.max() ?? 0
        let wordCount = alphabeticWordCount(in: cleaned)
        let primaryThreshold = isShortText(cleaned) ? shortTextThreshold : defaultThreshold

        for (language, confidence) in hypotheses.sorted(by: { $0.value > $1.value }) {
            if suggestions.isEmpty {
                guard confidence >= primaryThreshold else { break }
            } else {
                guard wordCount >= 2, confidence >= 0.2, confidence >= topConfidence * 0.3 else { break }
            }
            let corrected = correctChineseScript(language, text: cleaned, preferredLanguages: preferredLanguages)
            appendUnique(sourceLanguageOption(for: corrected.rawValue))
        }

        appendScriptSuggestions(
            from: cleaned,
            preferredLanguages: preferredLanguages,
            appendUnique: appendUnique
        )
        for language in detectedSegmentLanguages(in: cleaned, preferredLanguages: preferredLanguages) {
            appendUnique(sourceLanguageOption(for: language.rawValue))
        }
        return Array(suggestions.prefix(3))
    }

    private static func appendScriptSuggestions(
        from cleaned: String,
        preferredLanguages: [String],
        appendUnique: (SourceLanguageOption?) -> Void
    ) {
        let profile = ScriptProfile(text: cleaned)
        let hasNonLatinScript = profile.rankedFamilies.contains {
            $0.family != .latin && $0.count >= scriptFallbackMinimumHanScalars
        }
        for entry in profile.rankedFamilies {
            switch entry.family {
            case .cjk:
                if profile.kanaCount >= 2 || (profile.kanaCount >= 1 && profile.hanCount >= 1) {
                    appendUnique(.japanese)
                } else if profile.kanaCount == 0, profile.hanCount >= scriptFallbackMinimumHanScalars {
                    let detected = detectLanguageInFamily(
                        .cjk,
                        from: cleaned,
                        profile: profile,
                        preferredLanguages: preferredLanguages
                    )?.language
                    appendUnique(detected.flatMap { sourceLanguageOption(for: $0.rawValue) })
                }
            case .hangul where entry.count >= scriptFallbackMinimumHanScalars:
                appendUnique(.korean)
            case .latin where hasNonLatinScript && hasMultiWordLatinPhrase(in: cleaned):
                appendUnique(suggestedLatinSourceOption(in: cleaned))
            case .cyrillic, .arabic, .thai, .hebrew, .greek, .devanagari, .otherNonLatin:
                guard entry.count >= scriptFallbackMinimumHanScalars else { continue }
                let detected = detectLanguageInFamily(
                    entry.family,
                    from: cleaned,
                    profile: profile,
                    preferredLanguages: preferredLanguages
                )?.language
                appendUnique(detected.flatMap { sourceLanguageOption(for: $0.rawValue) })
            default:
                continue
            }
        }
    }

    private static func suggestedLatinSourceOption(in cleaned: String) -> SourceLanguageOption {
        let latinText = extractText(from: cleaned, matching: [.latin])
        guard let latinBest = hypotheses(for: latinText).max(by: { $0.value < $1.value }),
              latinBest.value >= defaultThreshold,
              scriptFamily(forLanguageCode: latinBest.key.rawValue) == .latin,
              let option = sourceLanguageOption(for: latinBest.key.rawValue)
        else {
            return .english
        }
        return option
    }
}
