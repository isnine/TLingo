import Foundation

/// Gemini Live streams unbroken text and ignores formatting instructions, so captions break it for display only.
public enum RealtimeCaptionLineBreaker {
    /// Keeps the lines inside one paragraph, unlike `\n`.
    public static let separator = "\u{2028}"
    /// Widths count a CJK character as two, so both limits suit Chinese and Latin text.
    private static let minimumWidth = 12
    private static let clauseWidth = 40
    private static let sentenceEnds: Set<Character> = ["。", "！", "？", "…", ".", "!", "?"]
    private static let clauseEnds: Set<Character> = ["，", "、", "；", "：", ",", ";", ":"]
    private static let closingMarks: Set<Character> = ["\"", "'", "”", "’", "」", "』", ")", "）"]

    /// Breaks after each sentence, and after a clause once the line is long. Each break depends only on
    /// the text before it and the next character, so streamed text never reflows.
    public static func broken(_ text: String) -> String {
        var result = ""
        var width = 0
        var canBreak = false
        var pendingSpace = ""
        for character in text {
            if character.isWhitespace {
                pendingSpace.append(character)
                continue
            }
            if canBreak, !pendingSpace.isEmpty || isWide(character), !sentenceEnds.contains(character),
               !clauseEnds.contains(character), !pendingSpace.isEmpty || !closingMarks.contains(character)
            {
                result += separator
                width = 0
                canBreak = false
            } else {
                result += pendingSpace
                width += pendingSpace.count
            }
            pendingSpace = ""
            result.append(character)
            width += isWide(character) ? 2 : 1
            if sentenceEnds.contains(character) {
                canBreak = width >= minimumWidth
            } else if clauseEnds.contains(character) {
                canBreak = width >= clauseWidth
            } else if !closingMarks.contains(character) {
                canBreak = false
            }
        }
        return result + pendingSpace
    }

    private static func isWide(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x2E80 ... 0xD7AF).contains($0.value) || (0xFF00 ... 0xFFEF).contains($0.value) }
    }
}
