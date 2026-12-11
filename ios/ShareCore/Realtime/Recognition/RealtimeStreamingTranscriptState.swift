#if arch(arm64) && canImport(FluidAudio)
    import Foundation

    struct RealtimeStreamingTranscriptState {
        // Pauses are the primary boundary; these word-count fallbacks only cover continuous speech.
        private static let minimumBoundaryWordCount = 20
        private static let weakBoundaryWordCount = 40
        private static let maximumBoundaryWordCount = 56
        private static let clauseTerminators: Set<Character> = [",", ";", ":", "，", "；", "：", "、"]
        // "I", "but", and "so" appear mid-sentence too often ("but I honestly") to be strong starts.
        private static let likelySentenceStarters: Set<String> = [
            "we", "he", "she", "they", "it", "there", "this",
            "what", "why", "how", "when", "meanwhile", "anyway",
        ]
        private static let weakSentenceStarters: Set<String> = [
            "and", "because", "but", "so", "however", "therefore",
        ]
        private static let precedingConnectors: Set<String> = [
            "and", "or", "but", "so", "that", "because", "when", "if", "while", "as", "although", "though",
            "which", "who", "where", "what", "how", "like", "than", "then", "um", "uh",
            "the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "about", "from", "into", "by",
            "is", "was", "are", "were", "be", "do", "did", "does", "know", "think", "guess", "mean", "said", "see",
        ]

        private(set) var stableSegments: [RealtimeRecognitionSegment] = []
        private(set) var stableText = ""
        private(set) var flatStableText = ""
        private(set) var pendingSegment: RealtimeRecognitionSegment?
        private var currentSegmentStartOffset: TimeInterval = 0
        private var committedRawPrefix = ""
        private var committedNormalizedPrefix = ""
        private var previousDraftCandidates: [String] = []
        private var lastRawPartialText = ""
        private var lastNormalizedTail = ""

        var pendingText: String {
            pendingSegment?.text ?? ""
        }

        @discardableResult
        mutating func updatePartial(_ text: String, audioOffset: TimeInterval) -> Bool {
            guard text != lastRawPartialText else { return false }

            let uncommittedText: String
            let usedFastPrefixPath: Bool
            if let rawTail = Self.uncommittedRawTail(from: text, committedRawPrefix: committedRawPrefix) {
                let normalizedTail = Self.normalized(rawTail)
                guard !committedRawPrefix.isEmpty || !normalizedTail.isEmpty else { return false }
                if normalizedTail == lastNormalizedTail {
                    lastRawPartialText = text
                    return clearPendingIfEmpty(normalizedTail)
                }
                uncommittedText = normalizedTail
                usedFastPrefixPath = true
            } else {
                let normalized = Self.normalized(text)
                guard !normalized.isEmpty else { return false }
                let tail = Self.uncommittedNormalizedTail(
                    from: normalized,
                    committedNormalizedPrefix: committedNormalizedPrefix
                )
                if tail == lastNormalizedTail {
                    lastRawPartialText = text
                    return clearPendingIfEmpty(tail)
                }
                uncommittedText = tail
                usedFastPrefixPath = false
            }

            lastRawPartialText = text
            let split = RealtimeTranscriptSegmenter.completedSegmentsAndPending(from: uncommittedText)
            let previousPendingID = pendingSegment?.id
            let previousPendingText = pendingSegment?.text ?? ""
            var completedSegments = split.segments.map {
                ($0, RealtimeRecognitionBoundaryReason.punctuation)
            }
            var pendingWords = split.pending.split(whereSeparator: \.isWhitespace)
            while let boundaryIndex = Self.fallbackBoundaryIndex(in: pendingWords) {
                completedSegments.append((
                    pendingWords.prefix(boundaryIndex).joined(separator: " "),
                    .lengthFallback
                ))
                pendingWords.removeFirst(boundaryIndex)
            }
            let pendingText = pendingWords.joined(separator: " ")
            lastNormalizedTail = pendingText
            let segmentDuration = completedSegments.isEmpty
                ? 0
                : max(0, audioOffset - currentSegmentStartOffset) / Double(completedSegments.count)

            for (index, completedSegment) in completedSegments.enumerated() {
                let startOffset = currentSegmentStartOffset + segmentDuration * Double(index)
                let endOffset = currentSegmentStartOffset + segmentDuration * Double(index + 1)
                let segment = RealtimeRecognitionSegment(
                    id: index == 0 ? previousPendingID ?? UUID() : UUID(),
                    text: completedSegment.0,
                    startOffset: startOffset,
                    endOffset: endOffset,
                    boundaryReason: completedSegment.1
                )
                appendStableSegment(segment)
                if committedNormalizedPrefix.isEmpty {
                    committedNormalizedPrefix = segment.text
                } else {
                    committedNormalizedPrefix += " " + segment.text
                }
            }
            if !completedSegments.isEmpty {
                currentSegmentStartOffset = audioOffset
                committedRawPrefix = Self.committedRawPrefix(
                    in: text,
                    excludingTrailingNonWhitespaceFrom: pendingText
                )
                RealtimeLog.log(
                    "fluid",
                    """
                    segment commit +\(completedSegments.count) at=\(String(format: "%.1fs", audioOffset)) \
                    reasons=\(completedSegments.map(\.1.rawValue)) \
                    fast=\(usedFastPrefixPath) new=\(RealtimeLog.segments(completedSegments.map(\.0), tail: 4)) \
                    pending=\(RealtimeLog.text(pendingText))
                    """
                )
            }

            pendingSegment = pendingText.isEmpty ? nil : RealtimeRecognitionSegment(
                id: completedSegments.isEmpty ? previousPendingID ?? UUID() : UUID(),
                text: pendingText,
                startOffset: currentSegmentStartOffset,
                endOffset: audioOffset,
                boundaryReason: .stableWindow
            )
            return !completedSegments.isEmpty || previousPendingText != pendingText
        }

        func makeSnapshot(
            audioOffset: TimeInterval? = nil,
            tokenTimings: [RealtimeRecognitionTokenTiming] = [],
            isTerminal: Bool = false
        ) -> RealtimeRecognitionSnapshot {
            RealtimeRecognitionSnapshot(
                precomputedStableText: stableText,
                precomputedFlatStableText: flatStableText,
                stableSegments: stableSegments,
                pendingSegment: pendingSegment,
                tokenTimings: tokenTimings,
                audioOffset: audioOffset,
                isTerminal: isTerminal
            )
        }

        @discardableResult
        mutating func commit(
            _ text: String? = nil,
            boundaryReason: RealtimeRecognitionBoundaryReason,
            audioOffset: TimeInterval
        ) -> Bool {
            let updated = text.map { updatePartial($0, audioOffset: audioOffset) } ?? false
            let committed = commitPending(boundaryReason: boundaryReason, endOffset: audioOffset)
            return updated || committed
        }

        mutating func reset() {
            stableSegments.removeAll()
            stableText = ""
            flatStableText = ""
            pendingSegment = nil
            currentSegmentStartOffset = 0
            beginEngineGeneration()
        }

        mutating func beginEngineGeneration() {
            committedRawPrefix = ""
            committedNormalizedPrefix = ""
            previousDraftCandidates.removeAll()
            lastRawPartialText = ""
            lastNormalizedTail = ""
        }

        private mutating func appendStableSegment(_ segment: RealtimeRecognitionSegment) {
            guard !segment.text.isEmpty else { return }
            stableSegments.append(segment)
            if stableText.isEmpty {
                stableText = segment.text
                flatStableText = segment.text
            } else {
                stableText += "\n\n" + segment.text
                flatStableText += " " + segment.text
            }
        }

        private mutating func clearPendingIfEmpty(_ tail: String) -> Bool {
            guard tail.isEmpty, pendingSegment != nil else { return false }
            pendingSegment = nil
            return true
        }

        private mutating func commitPending(
            boundaryReason: RealtimeRecognitionBoundaryReason,
            endOffset: TimeInterval
        ) -> Bool {
            guard let pendingSegment else { return false }
            RealtimeLog.log(
                "fluid",
                """
                pending commit reason=\(boundaryReason.rawValue) at=\(String(format: "%.1fs", endOffset)) \
                text=\(RealtimeLog.text(pendingSegment.text))
                """
            )
            appendStableSegment(RealtimeRecognitionSegment(
                id: pendingSegment.id,
                alreadyNormalizedText: pendingSegment.text,
                startOffset: pendingSegment.startOffset,
                endOffset: endOffset,
                speakerID: pendingSegment.speakerID,
                boundaryReason: boundaryReason
            ))
            self.pendingSegment = nil
            currentSegmentStartOffset = endOffset
            return true
        }

        private static func normalized<S: StringProtocol>(_ text: S) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        private static func uncommittedRawTail(from text: String, committedRawPrefix: String) -> Substring? {
            guard !committedRawPrefix.isEmpty else { return text[...] }
            let prefixUTF8Count = committedRawPrefix.utf8.count
            guard text.utf8.count >= prefixUTF8Count else { return nil }
            let splitUTF8 = text.utf8.index(text.utf8.startIndex, offsetBy: prefixUTF8Count)
            guard text.utf8[..<splitUTF8].elementsEqual(committedRawPrefix.utf8),
                  let splitIndex = splitUTF8.samePosition(in: text)
            else {
                return nil
            }
            return text[splitIndex...]
        }

        private static func uncommittedNormalizedTail(
            from normalized: String,
            committedNormalizedPrefix: String
        ) -> String {
            guard !committedNormalizedPrefix.isEmpty else { return normalized }
            if normalized.hasPrefix(committedNormalizedPrefix) {
                return String(normalized.dropFirst(committedNormalizedPrefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
            return alignedTail(from: normalized, committedNormalizedPrefix: committedNormalizedPrefix)
        }

        private static func committedRawPrefix(
            in text: String,
            excludingTrailingNonWhitespaceFrom pendingText: String
        ) -> String {
            var pendingNonWhitespace = 0
            for character in pendingText where !character.isWhitespace {
                pendingNonWhitespace += 1
            }
            var splitIndex = text.endIndex
            if pendingNonWhitespace > 0 {
                var remaining = pendingNonWhitespace
                while splitIndex > text.startIndex, remaining > 0 {
                    splitIndex = text.index(before: splitIndex)
                    if !text[splitIndex].isWhitespace {
                        remaining -= 1
                    }
                }
            }
            while splitIndex > text.startIndex {
                let prev = text.index(before: splitIndex)
                guard text[prev].isWhitespace else { break }
                splitIndex = prev
            }
            return String(text[..<splitIndex])
        }

        private static func fallbackBoundaryIndex(in words: [Substring]) -> Int? {
            guard words.count > minimumBoundaryWordCount else { return nil }

            // Split after a clause mark; the word following it must already exist.
            let clauseRange = minimumBoundaryWordCount ..< min(words.count, maximumBoundaryWordCount + 1)
            if let index = clauseRange.first(where: {
                words[$0 - 1].last.map(clauseTerminators.contains) == true
            }) {
                return index
            }

            let strongRange = minimumBoundaryWordCount ..< min(words.count, weakBoundaryWordCount)
            if let index = strongRange.first(where: { isLikelySentenceStart(words, at: $0) }) {
                return index
            }

            if words.count > weakBoundaryWordCount {
                let weakRange = minimumBoundaryWordCount ..< min(words.count, maximumBoundaryWordCount)
                if let index = weakRange.first(where: {
                    weakSentenceStarters.contains(words[$0].lowercased())
                }) {
                    return index
                }
            }

            return words.count >= maximumBoundaryWordCount ? maximumBoundaryWordCount : nil
        }

        private static func isLikelySentenceStart(_ words: [Substring], at index: Int) -> Bool {
            let word = words[index].lowercased()
            guard likelySentenceStarters.contains(word) else { return false }
            let previousWord = words[index - 1].lowercased()
            return !precedingConnectors.contains(previousWord)
        }
    }

    extension RealtimeStreamingTranscriptState {
        /// Commits stable completed sentences from the leading prefix when two consecutive
        /// pseudo-streaming drafts agree and sufficient trailing speech follows them.
        @discardableResult
        mutating func updateLocalAgreementDraft(_ text: String, audioOffset: TimeInterval) -> Bool {
            let normalized = Self.normalized(text)
            guard !normalized.isEmpty else { return false }

            let uncommittedTail: String = if let rawTail = Self.uncommittedRawTail(
                from: text,
                committedRawPrefix: committedRawPrefix
            ) {
                Self.normalized(rawTail)
            } else {
                Self.uncommittedNormalizedTail(
                    from: normalized,
                    committedNormalizedPrefix: committedNormalizedPrefix
                )
            }
            guard !uncommittedTail.isEmpty else {
                previousDraftCandidates = []
                return clearPendingIfEmpty(uncommittedTail)
            }

            let split = RealtimeTranscriptSegmenter.completedSegmentsAndPending(from: uncommittedTail)
            var candidates = split.segments
            var pending = split.pending
            // Cohere often appends synthetic trailing punctuation to an incomplete utterance.
            if pending.isEmpty, let last = candidates.popLast() {
                pending = last
            }
            if !Self.hasSufficientTrailingSpeech(pending), !candidates.isEmpty {
                let joiner = Self.usesUnspacedCJK(pending) ? "" : " "
                pending = (candidates + (pending.isEmpty ? [] : [pending])).joined(separator: joiner)
                candidates = []
            }

            let agreedCount = Self.localAgreementPrefixCount(
                currentCandidates: candidates,
                previousCandidates: previousDraftCandidates
            )
            let previousPendingID = pendingSegment?.id
            let previousPendingText = pendingSegment?.text ?? ""

            commitAgreedPrefix(
                Array(candidates.prefix(agreedCount)),
                previousPendingID: previousPendingID,
                audioOffset: audioOffset
            )

            let remainingCandidates = Array(candidates.dropFirst(agreedCount))
            previousDraftCandidates = remainingCandidates
            let pendingPieces = remainingCandidates + (pending.isEmpty ? [] : [pending])
            let joiner = Self.usesUnspacedCJK(uncommittedTail) ? "" : " "
            let remainingPendingText = pendingPieces.joined(separator: joiner)

            if agreedCount > 0 {
                committedRawPrefix = Self.committedRawPrefix(
                    in: text,
                    excludingTrailingNonWhitespaceFrom: remainingPendingText
                )
            }

            let start = agreedCount == 0
                ? (pendingSegment?.startOffset ?? currentSegmentStartOffset)
                : currentSegmentStartOffset
            pendingSegment = remainingPendingText.isEmpty ? nil : RealtimeRecognitionSegment(
                id: agreedCount == 0 ? previousPendingID ?? UUID() : UUID(),
                alreadyNormalizedText: remainingPendingText,
                startOffset: start,
                endOffset: max(currentSegmentStartOffset, audioOffset),
                speakerID: agreedCount == 0 ? pendingSegment?.speakerID : nil,
                boundaryReason: .stableWindow
            )
            return agreedCount > 0 || previousPendingText != remainingPendingText
        }

        private mutating func commitAgreedPrefix(
            _ segments: [String],
            previousPendingID: UUID?,
            audioOffset: TimeInterval
        ) {
            guard !segments.isEmpty else { return }
            let segmentDuration = max(0, audioOffset - currentSegmentStartOffset) / Double(segments.count)
            for (index, segmentText) in segments.enumerated() {
                let startOffset = currentSegmentStartOffset + segmentDuration * Double(index)
                let endOffset = currentSegmentStartOffset + segmentDuration * Double(index + 1)
                let segment = RealtimeRecognitionSegment(
                    id: index == 0 ? previousPendingID ?? UUID() : UUID(),
                    text: segmentText,
                    startOffset: startOffset,
                    endOffset: endOffset,
                    boundaryReason: .punctuation
                )
                appendStableSegment(segment)
                if committedNormalizedPrefix.isEmpty {
                    committedNormalizedPrefix = segment.text
                } else {
                    committedNormalizedPrefix += " " + segment.text
                }
            }
            currentSegmentStartOffset = audioOffset
            RealtimeLog.log(
                "cohere",
                """
                local-agreement commit +\(segments.count) at=\(String(format: "%.1fs", audioOffset)) \
                new=\(RealtimeLog.segments(segments, tail: 4))
                """
            )
        }
    }

    private extension RealtimeStreamingTranscriptState {
        /// Re-transcribing a growing window can reword committed sentences, so the committed text is
        /// aligned to the start of the new text by edit distance instead of matched exactly.
        static func alignedTail(from normalized: String, committedNormalizedPrefix: String) -> String {
            let committed = alphanumericCharacters(in: committedNormalizedPrefix)
            let elements = alphanumericElements(in: normalized)
            guard !committed.isEmpty, !elements.isEmpty else { return normalized }

            var distances = Array(0 ... elements.count)
            for (row, character) in committed.enumerated() {
                var diagonal = distances[0]
                distances[0] = row + 1
                for column in 1 ... elements.count {
                    let substitution = diagonal + (elements[column - 1].char == character ? 0 : 1)
                    diagonal = distances[column]
                    distances[column] = min(substitution, distances[column] + 1, distances[column - 1] + 1)
                }
            }

            let boundaries = (1 ... elements.count).filter { isWordEnd(elements[$0 - 1].endIndex, in: normalized) }
            let closest = boundaries.map { distances[$0] }.min() ?? 0
            let isUnrelated = closest * 2 > committed.count
            let best = boundaries.min { lhs, rhs in
                if !isUnrelated, distances[lhs] != distances[rhs] {
                    return distances[lhs] < distances[rhs]
                }
                let lhsEndsSentence = isSentenceEnd(elements[lhs - 1].endIndex, in: normalized)
                let rhsEndsSentence = isSentenceEnd(elements[rhs - 1].endIndex, in: normalized)
                if !isUnrelated, lhsEndsSentence != rhsEndsSentence {
                    return lhsEndsSentence
                }
                return abs(lhs - committed.count) < abs(rhs - committed.count)
            }
            guard let best else { return "" }
            return tailSubstring(in: normalized, afterMatchEnd: elements[best - 1].endIndex)
        }

        static func isWordEnd(_ index: String.Index, in text: String) -> Bool {
            guard index < text.endIndex else { return true }
            let next = text[index]
            guard next.isLetter || next.isNumber else { return true }
            return usesUnspacedCJK(String(next)) || usesUnspacedCJK(String(text[text.index(before: index)]))
        }

        static func isSentenceEnd(_ index: String.Index, in text: String) -> Bool {
            index == text.endIndex || ".!?。！？…".contains(text[index])
        }

        static func alphanumericCharacters(in text: String) -> [Character] {
            text.lowercased().filter { character in
                character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            }
        }

        static func alphanumericElements(
            in text: String
        ) -> [(endIndex: String.Index, char: Character)] {
            var elements: [(endIndex: String.Index, char: Character)] = []
            var index = text.startIndex
            while index < text.endIndex {
                let nextIndex = text.index(after: index)
                let character = text[index]
                if character.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                    for lowerChar in character.lowercased() {
                        elements.append((endIndex: nextIndex, char: lowerChar))
                    }
                }
                index = nextIndex
            }
            return elements
        }

        static func tailSubstring(in text: String, afterMatchEnd endIndex: String.Index) -> String {
            let trailingPunctuation: Set<Character> = [
                ".", ",", "!", "?", ";", ":", "。", "，", "！", "？", "、", "…", "\"", "'", "”", "’", ")", "]",
            ]
            var cursor = endIndex
            while cursor < text.endIndex {
                let character = text[cursor]
                if character.isWhitespace || trailingPunctuation.contains(character) {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }
            return String(text[cursor...])
        }

        static func usesUnspacedCJK(_ text: String) -> Bool {
            !text.contains(" ") && text.unicodeScalars.contains {
                $0.properties.isIdeographic || (0x3040 ... 0x30FF).contains($0.value)
            }
        }

        static func hasSufficientTrailingSpeech(_ pending: String) -> Bool {
            let trimmed = pending.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if usesUnspacedCJK(trimmed) {
                return alphanumericCharacters(in: trimmed).count >= 6
            }
            return trimmed.split(whereSeparator: \.isWhitespace).count >= 3
        }

        static func localAgreementPrefixCount(
            currentCandidates: [String],
            previousCandidates: [String]
        ) -> Int {
            let limit = min(currentCandidates.count, previousCandidates.count)
            var matched = 0
            while matched < limit,
                  alphanumericCharacters(in: currentCandidates[matched]) ==
                  alphanumericCharacters(in: previousCandidates[matched])
            {
                matched += 1
            }
            return matched
        }
    }
#endif
