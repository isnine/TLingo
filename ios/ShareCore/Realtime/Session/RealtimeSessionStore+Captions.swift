import Foundation

public extension RealtimeSessionStore {
    var captionTranslationAvailable: Bool {
        #if os(macOS)
            primaryLaneConfiguration?.translationProvider.performsTranslation
                ?? preferences.realtimeTranslationProvider.performsTranslation
        #else
            preferences.realtimeTranslationProvider.performsTranslation
        #endif
    }

    /// The mode `captionLines` were built for; transcription-only sessions always show source captions.
    var resolvedCaptionDisplayMode: RealtimeCaptionDisplayMode {
        if !captionTranslationAvailable {
            return .sourceOnly
        }
        return captionDisplayMode
    }

    /// Source and translation each get their own pane instead of interleaving sentence by sentence.
    var splitsSourceAndTranslationCaptions: Bool {
        !preferences.realtimeSentenceBySentenceEnabled && resolvedCaptionDisplayMode == .bilingual
    }
}

extension RealtimeSessionStore {
    func logRealtime(_ message: String, stage: String = "session") {
        RealtimeLog.log(stage, message)
    }

    func assignIfChanged<Value: Equatable>(_ value: inout Value, _ newValue: Value) {
        if value != newValue {
            value = newValue
        }
    }

    func refreshCaptionLines(event: String) {
        let allLines = resolvedCaptionLines()
        let visibleLines = RealtimeCaptionDisplay.linesVisibleAfterClear(allLines, anchor: captionClearAnchor)
        #if os(macOS)
            let displayLines = RealtimeCaptionDisplay.displayWindow(visibleLines, limit: Self.captionLineDisplayLimit)
        #else
            let displayLines = visibleLines
        #endif
        guard captionLines != displayLines else { return }
        captionRevision += 1
        #if DEBUG
            // Each of these walks the whole transcript; too costly for every release partial.
            logCaptionDiagnostics(event: event, allLines: allLines, displayLines: displayLines)
            logCaptionLayoutChange(event: event, from: captionLines, to: displayLines)
            logCaptionRevision(event: event, from: captionLines, to: displayLines)
        #endif
        captionLines = displayLines
    }

    /// Starts one traced input (ASR result or translation reply); every caption revision it
    /// produces logs `cause=<kind>#<n>`, so a jump can be followed from input to layout.
    func beginCaptionTrace(_ kind: String, _ detail: @autoclosure () -> String) {
        #if DEBUG
            captionTraceSequence += 1
            captionUpdateCause = "\(kind)#\(captionTraceSequence)"
            RealtimeLog.trace("trace", "\(captionUpdateCause) \(detail()) rev=\(captionRevision)")
        #endif
    }

    /// Logs every published caption change with the lines that changed, unfiltered.
    func logCaptionRevision(
        event: String,
        from oldLines: [RealtimeCaptionLine],
        to newLines: [RealtimeCaptionLine]
    ) {
        let now = ContinuousClock.now
        let gap = lastCaptionRevisionTime.map { "\(Int(($0.duration(to: now) / .milliseconds(1)).rounded()))ms" } ?? "-"
        lastCaptionRevisionTime = now

        let common = min(oldLines.count, newLines.count)
        let firstChanged = (0 ..< common).first { oldLines[$0] != newLines[$0] } ?? common
        let oldByID = Dictionary(oldLines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changes = newLines.dropFirst(firstChanged).prefix(6).map { line -> String in
            let flag = line.isPending ? "*" : ""
            guard let old = oldByID[line.id] else {
                return "+\(line.id)\(flag)=\(RealtimeLog.text(line.text, limit: 40))"
            }
            if old == line {
                return "=\(line.id)"
            }
            let pending = old.isPending == line.isPending ? "" : " pending:\(old.isPending)->\(line.isPending)"
            let change = "\(RealtimeLog.text(old.text, limit: 40))->\(RealtimeLog.text(line.text, limit: 40))"
            return "~\(line.id)\(flag)\(pending) \(change)"
        }
        let newIDs = Set(newLines.map(\.id))
        let removed = oldLines.dropFirst(firstChanged).filter { !newIDs.contains($0.id) }.map { "-\($0.id)" }
        RealtimeLog.trace(
            "ui",
            """
            rev=\(captionRevision) cause=\(captionUpdateCause) event=\(event) gap=\(gap) \
            lines=\(oldLines.count)->\(newLines.count) from=\(firstChanged) \
            \((changes + removed).joined(separator: " | "))
            """
        )
    }

    /// Logs caption changes likely to shift layout height: line identity churn or a large
    /// per-line text delta. Small in-place growth of a line is skipped to keep the log readable.
    func logCaptionLayoutChange(
        event: String,
        from oldLines: [RealtimeCaptionLine],
        to newLines: [RealtimeCaptionLine]
    ) {
        let oldByID = Dictionary(oldLines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newIDs = Set(newLines.map(\.id))
        let added = newLines.filter { oldByID[$0.id] == nil }.map(\.id)
        let removed = oldLines.filter { !newIDs.contains($0.id) }.map(\.id)
        let resized = newLines.compactMap { line -> String? in
            guard let old = oldByID[line.id] else { return nil }
            let delta = line.text.count - old.text.count
            return abs(delta) >= 12 ? "\(line.id):\(old.text.count)->\(line.text.count)" : nil
        }
        guard !added.isEmpty || !removed.isEmpty || !resized.isEmpty else { return }

        let oldChars = oldLines.reduce(0) { $0 + $1.text.count }
        let newChars = newLines.reduce(0) { $0 + $1.text.count }
        let layout = newLines.map { "\($0.id)\($0.isPending ? "*" : ""):\($0.text.count)" }
        RealtimeLog.trace(
            "layout",
            """
            event=\(event) lines=\(oldLines.count)->\(newLines.count) chars=\(oldChars)->\(newChars) \
            added=\(added) removed=\(removed) resized=\(resized) \
            tail=\(layout.suffix(6)) pendingSrc=\(RealtimeLog.text(pendingSourceText, limit: 24)) \
            pendingTr=\(RealtimeLog.text(pendingTranslatedText, limit: 24))
            """
        )
    }

    /// Flags caption states that look like misalignment or missing text. Deduplicated by
    /// signature so an unchanged problem is logged once, not on every recognition tick.
    func logCaptionDiagnostics(
        event: String,
        allLines: [RealtimeCaptionLine],
        displayLines: [RealtimeCaptionLine]
    ) {
        let segments = presentationSourceSegments
        let segmentKeys = Set(segments.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") })
        // Translations appended at the bottom because their source line could not be matched.
        let orphanTranslations = displayLines.filter { $0.id.hasPrefix("previous-translation") }
        // Pairs whose original no longer equals any current segment (whitespace-normalized).
        let unmatchedPairs = sentencePairs.filter {
            !segmentKeys.contains($0.original.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
        let inFlight = displayLines.filter { $0.id.hasSuffix("-source-in-flight") }
        let hasTranslationWork = translationScheduler.finalTask != nil || !translationScheduler.queuedFinal.isEmpty
        let stuckUntranslated = hasTranslationWork ? [] : inFlight
        let hiddenByClear = allLines.count - displayLines.count
        let duplicateIDs = Dictionary(grouping: displayLines, by: \.id).filter { $0.value.count > 1 }.keys
        let lostAllLines = displayLines.isEmpty && !captionLines.isEmpty && !sourceText.isEmpty

        var problems: [String] = []
        if !orphanTranslations.isEmpty {
            problems.append("orphanTranslations=\(RealtimeLog.segments(orphanTranslations.map(\.text)))")
        }
        if !unmatchedPairs.isEmpty {
            problems.append("unmatchedPairs=\(RealtimeLog.segments(unmatchedPairs.map(\.original)))")
        }
        if !stuckUntranslated.isEmpty {
            problems.append("untranslatedIdle=\(RealtimeLog.segments(stuckUntranslated.map(\.text)))")
        }
        if !duplicateIDs.isEmpty {
            problems.append("duplicateIDs=\(duplicateIDs.sorted())")
        }
        if lostAllLines {
            problems.append("allLinesDisappeared sourceLen=\(sourceText.count)")
        }
        if displayLines.count < captionLines.count, !sourceText.isEmpty {
            let currentIDs = Set(displayLines.map(\.id))
            let removed = captionLines.filter { !currentIDs.contains($0.id) }.prefix(4)
                .map { "\($0.id):\(RealtimeLog.text($0.text, limit: 24))" }
            problems.append("lines=\(captionLines.count)->\(displayLines.count) removed=\(removed)")
        }

        guard !problems.isEmpty else {
            lastCaptionDiagnosticsSignature = nil
            return
        }
        let signature = problems.joined(separator: " ")
        guard signature != lastCaptionDiagnosticsSignature else { return }
        lastCaptionDiagnosticsSignature = signature
        RealtimeLog.warn(
            "caption",
            """
            event=\(event) mode=\(resolvedCaptionDisplayMode.rawValue) segs=\(segments.count) \
            pairs=\(sentencePairs.count) hiddenByClear=\(hiddenByClear) \(signature) \
            tail=\(RealtimeLog.segments(segments, tail: 2))
            """
        )
    }

    static func logSourceSegmentChange(
        from previous: [String],
        to current: [String],
        pending: String,
        result: RealtimeRecognitionResult
    ) {
        guard previous != current else { return }
        let offset = result.audioOffset.map { String(format: "%.1fs", $0) } ?? "-"
        if current.starts(with: previous) {
            RealtimeLog.log(
                "src",
                """
                commit +\(current.count - previous.count) segs=\(current.count) at=\(offset) \
                new=\(RealtimeLog.segments(Array(current.dropFirst(previous.count)), tail: 4)) \
                pending=\(RealtimeLog.text(pending))
                """
            )
            return
        }
        let firstChanged = zip(previous, current).prefix { $0 == $1 }.count
        let old = previous.dropFirst(firstChanged).prefix(3).map { RealtimeLog.text($0, limit: 32) }
        let new = current.dropFirst(firstChanged).prefix(3).map { RealtimeLog.text($0, limit: 32) }
        // Revisions of already-committed text are the main source of source/translation drift.
        RealtimeLog.warn(
            "src",
            """
            revised segs=\(previous.count)->\(current.count) from=[\(firstChanged)] at=\(offset) \
            final=\(result.state == .final) old=\(old.joined(separator: " ")) new=\(new.joined(separator: " "))
            """
        )
    }

    func resolvedCaptionLines() -> [RealtimeCaptionLine] {
        RealtimeCaptionDisplay.resolvedLines(
            pairs: sentencePairs,
            translatedSourceSegments: presentationSourceSegments,
            translatedSource: translationSourceText,
            translatedText: translatedText,
            pendingSource: pendingSourceText,
            pendingTranslation: pendingTranslatedText,
            sourceText: sourceText,
            mode: resolvedCaptionDisplayMode,
            showsUntranslatedSource: true
        )
    }
}
