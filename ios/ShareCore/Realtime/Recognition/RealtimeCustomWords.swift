import Foundation

/// Names and terms sent to the Gemini Live models, shared with the broadcast extension.
public enum RealtimeCustomWords {
    /// Gemini accepts up to 1,000 terms; the Worker rejects terms over 100 UTF-16 units.
    public static let maximumCount = 1000
    private static let maximumLength = 100
    private static let storageKey = "realtime_custom_words"

    public static func load() -> [String] {
        AppPreferences.sharedDefaults.stringArray(forKey: storageKey) ?? []
    }

    public static func save(_ words: [String]) {
        AppPreferences.sharedDefaults.set(words, forKey: storageKey)
    }

    public static func isValid(_ word: String) -> Bool {
        !word.isEmpty && word.utf16.count <= maximumLength
    }

    /// Puts the comma- or line-separated words in `text` at the top of `words`.
    public static func adding(_ text: String, to words: [String]) -> [String] {
        adding(
            text.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
            to: words
        )
    }

    public static func adding(_ newWords: [String], to words: [String]) -> [String] {
        var added: [String] = []
        for word in newWords where isValid(word) && !words.contains(word) && !added.contains(word) {
            added.append(word)
        }
        return Array(added.prefix(max(0, maximumCount - words.count))) + words
    }
}
