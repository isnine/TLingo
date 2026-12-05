import Foundation

/// Pairs Gemini Live's two transcript streams. The model interprets continuously without turns and
/// freely merges or splits sentences, so counting sentences misaligns pairs; text is paired only at
/// pauses, when the translation has caught up, or once the open source grows too long.
struct RealtimeGeminiLiveTranscript: Equatable {
    static let maximumOpenSourceLength = 300
    /// Pause after which open source and translation text is paired.
    static let settleDelay: Duration = .seconds(2)
    /// Extra wait for a translation that stopped mid-sentence, since its tail can lag the source.
    static let unfinishedSettleDelay: Duration = .seconds(3)

    /// The input transcript does not follow the chosen Chinese script.
    static func sourceScriptConverter(for sourceLanguage: SourceLanguageOption) -> ChineseScriptConverter? {
        guard let source = sourceLanguage.localeLanguage,
              source.languageCode?.identifier == "zh",
              let script = source.script?.identifier
        else { return nil }
        let opposite = script == "Hans" ? "zh-Hant" : "zh-Hans"
        return ChineseScriptConverter(source: Locale.Language(identifier: opposite), target: source)
    }

    private(set) var pairs: [SentencePair] = []
    private(set) var openSource = ""
    private(set) var openTranslation = ""

    var committedSource: String {
        pairs.map(\.original).reduce("", Self.join)
    }

    var pendingSource: String {
        openSource.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var pendingTranslation: String {
        openTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var pendingTranslationEndsSentence: Bool {
        guard let last = pendingTranslation.last(where: { !"\"'”’」』)）".contains($0) }) else { return true }
        return "。！？.!?…".contains(last)
    }

    var sourceText: String {
        Self.join(committedSource, pendingSource)
    }

    mutating func reset() {
        self = Self()
    }

    mutating func appendSource(_ text: String) {
        openSource += text
        if openSource.count >= Self.maximumOpenSourceLength {
            settle()
        }
    }

    mutating func appendTranslation(_ text: String) {
        openTranslation += text
    }

    mutating func settle() {
        let source = pendingSource
        let translation = pendingTranslation
        openSource = ""
        openTranslation = ""
        if source.isEmpty {
            guard !translation.isEmpty, let last = pairs.popLast() else { return }
            pairs.append(SentencePair(original: last.original, translation: Self.join(last.translation, translation)))
        } else {
            pairs.append(SentencePair(original: source, translation: translation))
        }
    }

    static func join(_ lhs: String, _ rhs: String) -> String {
        guard let last = lhs.last else { return rhs }
        guard let first = rhs.first else { return lhs }
        return usesNoSpacing(last) || usesNoSpacing(first) ? lhs + rhs : lhs + " " + rhs
    }

    private static func usesNoSpacing(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            scalar.properties.isIdeographic ||
                (0x3000 ... 0x30FF).contains(scalar.value) ||
                (0xFF00 ... 0xFFEF).contains(scalar.value)
        }
    }
}
