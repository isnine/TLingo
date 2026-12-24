import Foundation
import os

/// Splits a long translation into several requests, so each one uploads and answers before its timeout on a slow connection.
enum SegmentedTranslation {
    struct Segment: Equatable {
        let text: String
        /// Whitespace that followed `text` in the source; put back after its translation.
        let separator: String
    }

    static let maximumBytes = 4000
    private static let concurrentRequests = 2

    /// Cuts after a line, else a sentence, else a word, and never inside a character.
    static func segments(of source: String, maximumBytes: Int = maximumBytes) -> [Segment] {
        var segments: [Segment] = []
        var rest = source.drop(while: \.isWhitespace)
        while !rest.isEmpty {
            let end = segmentEnd(in: rest, maximumBytes: maximumBytes)
            let next = rest[end...].firstIndex { !$0.isWhitespace } ?? rest.endIndex
            let textEnd = rest[..<end].lastIndex { !$0.isWhitespace }.map(rest.index(after:)) ?? end
            segments.append(Segment(text: String(rest[..<textEnd]), separator: String(rest[textEnd ..< next])))
            rest = rest[next...]
        }
        return segments
    }

    private static func segmentEnd(in text: Substring, maximumBytes: Int) -> Substring.Index {
        var bytes = 0
        var lineEnd, sentenceEnd, wordEnd: Substring.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            bytes += character.utf8.count
            if bytes > maximumBytes, index > text.startIndex {
                return lineEnd ?? sentenceEnd ?? wordEnd ?? index
            }
            // Earlier breaks would leave needlessly short segments.
            if bytes > maximumBytes / 2 {
                let precedesSpace = next < text.endIndex && text[next].isWhitespace
                if character.isNewline {
                    lineEnd = next
                } else if "。！？".contains(character) || (precedesSpace && ".!?…".contains(character)) {
                    sentenceEnd = next
                } else if character.isWhitespace {
                    wordEnd = next
                }
            }
            index = next
        }
        return text.endIndex
    }

    /// Translates the segments a few at a time. `onPartial` gets the text readable so far, always in source order.
    static func translate(
        _ segments: [Segment],
        onPartial: (@Sendable (String) -> Void)? = nil,
        request: @escaping @Sendable (
            _ index: Int, _ text: String, _ onPartial: @escaping @Sendable (String) -> Void
        ) async throws -> String
    ) async throws -> String {
        let progress = OSAllocatedUnfairLock(initialState: Progress(segments: segments))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, segment) in segments.enumerated() {
                if index >= concurrentRequests {
                    try await group.next()
                }
                group.addTask {
                    let translation = try await request(index, segment.text) { partial in
                        progress.withLock { $0.update(index, partial, isFinished: false, onPartial: onPartial) }
                    }
                    progress.withLock {
                        $0.update(index, translation.whitespaceTrimmed, isFinished: true, onPartial: onPartial)
                    }
                }
            }
            try await group.waitForAll()
        }
        return progress.withLock(\.readableText)
    }

    private struct Progress {
        let segments: [Segment]
        var translations: [String]
        var finishedCount = 0
        private var isFinished: [Bool]

        init(segments: [Segment]) {
            self.segments = segments
            translations = Array(repeating: "", count: segments.count)
            isFinished = Array(repeating: false, count: segments.count)
        }

        mutating func update(_ index: Int, _ text: String, isFinished finished: Bool, onPartial: (@Sendable (String) -> Void)?) {
            translations[index] = text
            isFinished[index] = finished
            while finishedCount < segments.count, isFinished[finishedCount] {
                finishedCount += 1
            }
            if index <= finishedCount {
                onPartial?(readableText)
            }
        }

        var readableText: String {
            let finished = zip(translations, segments).prefix(finishedCount).map { $0 + $1.separator }.joined()
            return finishedCount < segments.count ? finished + translations[finishedCount] : finished
        }
    }
}
