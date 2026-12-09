import Foundation

/// Pairs Gemini Live's two transcript streams. The model interprets continuously without turns and
/// freely merges or splits sentences, so counting sentences misaligns pairs; text is paired only at
/// pauses, when the translation has caught up, or once the open source grows too long.
struct RealtimeGeminiLiveTranscript: Equatable {
    static let maximumOpenSourceLength = 300
    /// Past this, open text is paired even while the translation is mid-sentence.
    static let hardMaximumOpenSourceLength = 600
    private static let sentenceTerminators = "。！？.!?…"
    private static let closingMarks = "\"'”’」』)）"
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
        guard let last = pendingTranslation.last(where: { !Self.closingMarks.contains($0) }) else { return true }
        return Self.sentenceTerminators.contains(last)
    }

    var sourceText: String {
        Self.join(committedSource, pendingSource)
    }

    mutating func reset() {
        self = Self()
    }

    mutating func appendSource(_ text: String) {
        openSource += text
        settleLongSourceIfNeeded()
    }

    mutating func appendTranslation(_ text: String) {
        openTranslation += text
        settleLongSourceIfNeeded()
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

    /// The translation lags the source, so long speech is paired once the translation ends a sentence,
    /// and the source after its last sentence end stays open for the next pair.
    private mutating func settleLongSourceIfNeeded() {
        if openSource.count >= Self.hardMaximumOpenSourceLength {
            settle()
            return
        }
        guard openSource.count >= Self.maximumOpenSourceLength,
              !pendingTranslation.isEmpty,
              pendingTranslationEndsSentence
        else { return }
        let end = Self.lastSentenceEnd(in: openSource)
        let tail = String(openSource[end...])
        openSource = String(openSource[..<end])
        settle()
        openSource = tail
    }

    private static func lastSentenceEnd(in text: String) -> String.Index {
        var end = text.endIndex
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            guard sentenceTerminators.contains(character) else { continue }
            var boundary = index
            while boundary < text.endIndex, closingMarks.contains(text[boundary]) {
                boundary = text.index(after: boundary)
            }
            if boundary == text.endIndex || text[boundary].isWhitespace || "。！？".contains(character) {
                end = boundary
            }
        }
        return end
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
