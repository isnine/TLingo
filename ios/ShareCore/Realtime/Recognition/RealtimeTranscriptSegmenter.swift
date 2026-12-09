import Foundation

enum RealtimeTranscriptSegmenter {
    private static let sentenceTerminators: Set<Character> = [".", "!", "?", "。", "！", "？"]
    private static let closingTerminators: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}", "）", "】"]

    static func segments(from text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .flatMap { paragraph in
                let split = sentenceSegmentsAndPending(from: paragraph)
                return split.pending.isEmpty ? split.segments : split.segments + [split.pending]
            }
    }

    static func completedSegmentsAndPending(from text: String) -> (segments: [String], pending: String) {
        var completedSegments: [String] = []
        var pendingSegments: [String] = []

        for paragraph in text.components(separatedBy: "\n\n") {
            let split = sentenceSegmentsAndPending(from: paragraph)
            completedSegments.append(contentsOf: split.segments)
            if !split.pending.isEmpty {
                pendingSegments.append(split.pending)
            }
        }

        return (completedSegments, pendingSegments.joined(separator: "\n\n"))
    }

    private static func sentenceSegmentsAndPending(from text: String) -> (segments: [String], pending: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], "") }

        var segments: [String] = []
        var current = ""
        var shouldStartNewSegment = false

        for character in trimmed {
            if shouldStartNewSegment {
                if character.isNumber, endsWithDecimalPoint(current) {
                    current.append(character)
                    shouldStartNewSegment = false
                    continue
                }
                if isWhitespace(character) {
                    continue
                }
                if closingTerminators.contains(character) || sentenceTerminators.contains(character) {
                    current.append(character)
                    continue
                }

                shouldStartNewSegment = false
                if isShortSentence(current) {
                    current.append(" ")
                } else {
                    appendSegment(current, to: &segments)
                    current = ""
                }
            }

            current.append(character)
            if sentenceTerminators.contains(character) {
                shouldStartNewSegment = true
            }
        }

        // "27." may still become "27.1", and a short sentence like "Why?" is translated with the next
        // one, so keep both open until more text arrives.
        if shouldStartNewSegment, !endsWithDecimalPoint(current), !isShortSentence(current) {
            appendSegment(current, to: &segments)
            return (segments, "")
        }

        return (segments, current.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func appendSegment(_ text: String, to segments: inout [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            segments.append(trimmed)
        }
    }

    /// Too short to translate well alone; unspaced scripts have no word count to judge by.
    private static func isShortSentence(_ text: String) -> Bool {
        guard !text.unicodeScalars.contains(where: { $0.properties.isIdeographic || (0x3040 ... 0x30FF).contains($0.value) })
        else {
            return false
        }
        return text.split(whereSeparator: \.isWhitespace).count < 3
    }

    private static func endsWithDecimalPoint(_ text: String) -> Bool {
        text.last == "." && text.dropLast().last?.isNumber == true
    }

    private static func isWhitespace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}
