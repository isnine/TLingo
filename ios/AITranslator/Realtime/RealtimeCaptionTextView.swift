#if os(iOS)
    import ShareCore
    import SwiftUI
    import UIKit

    /// Live caption list backed by a single TextKit 1 `UITextView`.
    ///
    /// SwiftUI's lazy stacks estimate off-screen heights and `scrollTo` fights `defaultScrollAnchor`,
    /// which made captions jump hundreds of points per update. Here layout is computed eagerly,
    /// updates only rewrite the changed tail of the text storage, and the bottom pin is applied
    /// synchronously after each layout pass, so the visible text never leaves the viewport.
    struct RealtimeCaptionTextView: UIViewRepresentable {
        /// Shared by the in-app list and the Picture in Picture frame, so both surfaces stay in sync.
        struct Style: Equatable {
            var sourceColor: UIColor
            var translationColor: UIColor
            /// Older captions recede so the latest sentence stands out, like the Podcasts transcript.
            var dimmedSourceColor: UIColor
            var dimmedTranslationColor: UIColor
            var sourceFont: UIFont
            var translationFont: UIFont
            /// Bilingual rows: the latest translation grows and the source shrinks under it, like LocaSub.
            var emphasizedTranslationFont: UIFont
            var pairedSourceFont: UIFont
            var sourceLineSpacing: CGFloat
            var translationLineSpacing: CGFloat
            /// Space between a source line and its translation.
            var pairGap: CGFloat
            /// Space between paragraphs, or between translation pairs in bilingual mode.
            var paragraphGap: CGFloat
            /// Single-language captions flow into paragraphs instead of one line per segment.
            var flowsIntoParagraphs: Bool
            /// Starts sentences on new lines, for text that arrives as one unbroken stream.
            var breaksSentences = false

            /// Side by side, both columns share one size so a paragraph wraps to similar heights.
            mutating func flowIntoColumns() {
                flowsIntoParagraphs = true
                translationFont = sourceFont
                translationLineSpacing = sourceLineSpacing
            }

            /// The default appearance follows Apple Podcasts transcripts: New York serif, about 1.2x line height.
            /// CJK text falls back to the system cascade (PingFang).
            init(palette: AppColorPalette, appearance: RealtimeCaptionAppearance, mode: RealtimeCaptionDisplayMode) {
                let secondary = UIColor(palette.textSecondary)
                translationColor = UIColor(appearance.translationTextColor(fallback: palette.textPrimary))
                dimmedTranslationColor = appearance.translationColor == nil
                    ? secondary
                    : translationColor.withAlphaComponent(0.6)
                flowsIntoParagraphs = mode != .bilingual

                let design: UIFontDescriptor.SystemDesign = switch appearance.fontDesign {
                case .platformDefault, .serif: .serif
                case .system: .default
                case .rounded: .rounded
                }
                let translationSize = CGFloat(appearance.textSize)
                translationFont = RealtimeCaptionTextView.font(design: design, size: translationSize, weight: .regular)
                emphasizedTranslationFont = RealtimeCaptionTextView.font(
                    design: design,
                    size: (translationSize * 28 / 22).rounded(),
                    weight: .semibold
                )
                pairedSourceFont = RealtimeCaptionTextView.font(
                    design: design,
                    size: (translationSize * 15 / 22).rounded(),
                    weight: .regular
                )

                let spacingScale: CGFloat = switch appearance.spacing {
                case .compact: 0.5
                case .standard: 1
                case .relaxed: 1.6
                }
                translationLineSpacing = 2 * spacingScale
                pairGap = 6 * spacingScale
                paragraphGap = 18 * spacingScale

                if flowsIntoParagraphs {
                    // Source is the only text on screen, so it reads as the main transcript.
                    sourceColor = UIColor(appearance.sourceTextColor(fallback: palette.textPrimary))
                    dimmedSourceColor = appearance.sourceColor == nil
                        ? secondary
                        : sourceColor.withAlphaComponent(0.6)
                    sourceFont = translationFont
                    sourceLineSpacing = translationLineSpacing
                } else {
                    sourceColor = UIColor(appearance.sourceTextColor(fallback: palette.textSecondary))
                    dimmedSourceColor = sourceColor.withAlphaComponent(0.6)
                    // Keeps the default 17pt source under 22pt translation ratio at every size.
                    let sourceSize = (translationSize * 17 / 22).rounded()
                    sourceFont = RealtimeCaptionTextView.font(design: design, size: sourceSize, weight: .regular)
                    sourceLineSpacing = 2 * spacingScale
                }
            }
        }

        /// How one caption line is drawn: the text before it and its attributes.
        struct LineLayout {
            var separator: String
            var attributes: [NSAttributedString.Key: Any]
            var paragraphLength: Int = 0
        }

        static let horizontalPadding: CGFloat = 28
        static let topPadding: CGFloat = 12
        static let bottomPadding: CGFloat = 16
        /// A flowing paragraph breaks before the next segment once it reaches this many characters.
        private static let paragraphCharacterLimit = 200
        private static let pendingSourceAlpha: CGFloat = 0.5
        private static let pendingTranslationAlpha: CGFloat = 0.85
        private static let cjkTranslationScale: CGFloat = 0.82

        /// Caption text exactly as the in-app list lays it out; the Picture in Picture frame draws the same string.
        /// Layout is computed over all `lines` so paragraphs and emphasis match the in-app list, then only
        /// the last `visibleCount` lines are drawn.
        static func attributedText(
            for lines: [RealtimeCaptionLine],
            style: Style,
            visibleCount: Int = .max
        ) -> NSAttributedString {
            let layouts = layouts(for: lines, style: style)
            let first = max(0, lines.count - visibleCount)
            let text = NSMutableAttributedString()
            for index in first ..< lines.count {
                let layout = layouts[index]
                if index > first {
                    text.append(NSAttributedString(string: layout.separator, attributes: layout.attributes))
                }
                text.append(NSAttributedString(
                    string: displayText(for: lines[index], style: style),
                    attributes: layout.attributes
                ))
            }
            return text
        }

        /// Text between two segments of one paragraph.
        static func joiner(after character: Character, style: Style) -> String {
            style.breaksSentences ? RealtimeCaptionLineBreaker.separator : (isCJK(character) ? "" : " ")
        }

        static func displayText(for line: RealtimeCaptionLine, style: Style) -> String {
            style.breaksSentences ? RealtimeCaptionLineBreaker.broken(line.text) : line.text
        }

        /// The first line drawn at full strength: the latest finished segment, so its translation and the
        /// segment still being recognized stay bright together.
        static func emphasisStart(in lines: [RealtimeCaptionLine]) -> Int {
            let anchorKind: RealtimeCaptionLine.Kind = lines.contains { $0.kind == .source } ? .source : .translation
            return lines.lastIndex { $0.kind == anchorKind && !$0.isPending }
                ?? lines.lastIndex { $0.kind == anchorKind }
                ?? 0
        }

        static func layouts(for lines: [RealtimeCaptionLine], style: Style) -> [LineLayout] {
            let emphasisStart = emphasisStart(in: lines)
            var paragraphLength = 0
            return lines.indices.map { index in
                layout(
                    at: index,
                    in: lines,
                    style: style,
                    emphasisStart: emphasisStart,
                    paragraphLength: &paragraphLength
                )
            }
        }

        static func layout(
            at index: Int,
            in lines: [RealtimeCaptionLine],
            style: Style,
            emphasisStart: Int,
            paragraphLength: inout Int
        ) -> LineLayout {
            let line = lines[index]
            var separator = "\n"
            if index > 0 {
                let previous = lines[index - 1]
                if style.flowsIntoParagraphs, previous.kind == line.kind, paragraphLength < paragraphCharacterLimit {
                    separator = previous.text.last.map { joiner(after: $0, style: style) } ?? " "
                }
            }
            paragraphLength = separator == "\n" ? line.text.count : paragraphLength + line.text.count
            return LineLayout(
                separator: separator,
                attributes: attributes(for: line, isEmphasized: index >= emphasisStart, style: style),
                paragraphLength: paragraphLength
            )
        }

        private static func attributes(
            for line: RealtimeCaptionLine,
            isEmphasized: Bool,
            style: Style
        ) -> [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            let isSource = line.kind == .source
            paragraph.lineSpacing = isSource ? style.sourceLineSpacing : style.translationLineSpacing
            paragraph.paragraphSpacing = isSource && !style.flowsIntoParagraphs ? style.pairGap : style.paragraphGap
            var color: UIColor = switch (isSource, isEmphasized) {
            case (true, true): style.sourceColor
            case (true, false): style.dimmedSourceColor
            case (false, true): style.translationColor
            case (false, false): style.dimmedTranslationColor
            }
            if line.isPending {
                color = color.withAlphaComponent(isSource ? pendingSourceAlpha : pendingTranslationAlpha)
            }
            var font: UIFont = switch (isSource, style.flowsIntoParagraphs) {
            case (true, true): style.sourceFont
            case (true, false): style.pairedSourceFont
            case (false, true): style.translationFont
            case (false, false): isEmphasized ? style.emphasizedTranslationFont : style.translationFont
            }
            // CJK glyphs fill the em box while Latin text sits on a smaller x-height, so the same point size
            // reads much larger next to the Latin source line.
            if !isSource, !style.flowsIntoParagraphs, line.text.contains(where: isCJK) {
                font = font.withSize((font.pointSize * cjkTranslationScale).rounded())
            }
            return [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
        }

        /// CJK text joins without a space.
        nonisolated static func isCJK(_ character: Character) -> Bool {
            character.unicodeScalars.contains { scalar in
                switch scalar.value {
                case 0x3000 ... 0x303F, 0x3040 ... 0x30FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF,
                     0xAC00 ... 0xD7AF, 0xFF00 ... 0xFFEF:
                    true
                default:
                    false
                }
            }
        }

        private static func font(design: UIFontDescriptor.SystemDesign, size: CGFloat, weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
            return UIFont(descriptor: descriptor, size: size)
        }

        let lines: [RealtimeCaptionLine]
        let style: Style
        /// Height of the bottom accessory (control dock) that SwiftUI does not report as UIKit safe area.
        let bottomAccessoryHeight: CGFloat
        /// `RealtimeSessionStore.captionRevision` of `lines`; ties `[RT][view]` logs to `[RT][ui]`.
        let revision: Int

        func makeUIView(context _: Context) -> CaptionTextView {
            CaptionTextView()
        }

        func updateUIView(_ view: CaptionTextView, context _: Context) {
            view.update(lines: lines, style: style, bottomAccessoryHeight: bottomAccessoryHeight, revision: revision)
        }

        @MainActor
        final class CaptionTextView: UITextView, UITextViewDelegate {
            /// Distance from the bottom that still counts as "following" after the user scrolls.
            private static let followThreshold: CGFloat = 32
            /// Largest blank space kept under the last line when captions shrink, about one translation line plus a source line.
            private static let maxBottomSlack: CGFloat = 120

            private var renderedLines: [RealtimeCaptionLine] = []
            private var renderedLayouts: [LineLayout] = []
            private var lineRanges: [NSRange] = []
            private var style: Style?
            private var bottomAccessoryHeight: CGFloat = 0
            private var isFollowingBottom = true
            private var revision = 0
            /// Blank space under the last line that absorbs a shrink (a long preview translation replaced by
            /// a shorter final one) so text above does not drop down; later growth consumes it first.
            private var bottomSlack: CGFloat = 0
            /// Layout state before the current `update` rewrote text storage. Replacing the tail lets
            /// UITextView clamp `contentOffset` against a stale content size before `applyLayout` runs.
            private var layoutBaseline: LayoutSnapshot?

            private struct LayoutSnapshot {
                var height: CGFloat
                var slack: CGFloat
                var offset: CGFloat
            }

            /// Lines rewritten by the last `update`; `-` when layout ran without a content change.
            private var lastReplaced = "-"

            init() {
                let storage = NSTextStorage()
                let layoutManager = NSLayoutManager()
                // Full contiguous layout keeps contentSize exact; estimated heights caused the jumps.
                layoutManager.allowsNonContiguousLayout = false
                storage.addLayoutManager(layoutManager)
                let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
                container.widthTracksTextView = true
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                super.init(frame: .zero, textContainer: container)

                isEditable = false
                isSelectable = true
                isScrollEnabled = true
                alwaysBounceVertical = true
                backgroundColor = .clear
                contentInsetAdjustmentBehavior = .never
                keyboardDismissMode = .interactive
                textContainerInset = UIEdgeInsets(
                    top: RealtimeCaptionTextView.topPadding,
                    left: RealtimeCaptionTextView.horizontalPadding,
                    bottom: RealtimeCaptionTextView.bottomPadding,
                    right: RealtimeCaptionTextView.horizontalPadding
                )
                topEdgeEffect.style = .soft
                bottomEdgeEffect.style = .soft
                delegate = self
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            func update(lines: [RealtimeCaptionLine], style: Style, bottomAccessoryHeight: CGFloat, revision: Int) {
                self.revision = revision
                let styleChanged = self.style != style
                let readingAnchor = styleChanged && !isFollowingBottom && !isTracking && !isDecelerating
                    ? captureReadingAnchor()
                    : nil
                self.style = style
                let insetsChanged = self.bottomAccessoryHeight != bottomAccessoryHeight
                self.bottomAccessoryHeight = bottomAccessoryHeight

                let previousCount = renderedLines.count
                lastReplaced = "-"
                layoutBaseline = LayoutSnapshot(height: laidOutContentHeight, slack: bottomSlack, offset: contentOffset.y)
                defer { layoutBaseline = nil }
                if styleChanged {
                    replaceLines(from: 0, with: lines)
                    lastReplaced = "0..<\(lines.count)/\(previousCount)"
                } else if let start = firstRewrittenIndex(in: lines) {
                    replaceLines(from: start, with: lines)
                    lastReplaced = "\(start)..<\(lines.count)/\(previousCount)"
                } else if !insetsChanged {
                    return
                }
                if styleChanged || lines.isEmpty {
                    bottomSlack = 0
                }
                applyLayout(reason: styleChanged ? "style" : (insetsChanged ? "insets" : "content"))
                if let readingAnchor {
                    restoreReadingAnchor(readingAnchor)
                }
            }

            /// The view extends under the control dock; without this its text selection interaction
            /// claims taps meant for the dock's buttons.
            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                let dockTop = bounds.maxY - safeAreaInsets.bottom - bottomAccessoryHeight
                guard point.y < dockTop else { return false }
                return super.point(inside: point, with: event)
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                if bounds.size != lastLayoutSize {
                    lastLayoutSize = bounds.size
                    applyLayout(reason: "bounds")
                } else if isFollowingBottom, !isTracking, !isDecelerating, bounds.height > 0, contentOffset.y != maxOffsetY {
                    // UITextView's own pass can clamp the offset against its lagging contentSize.
                    RealtimeLog.trace(
                        "view",
                        """
                        rev=\(revision) repin offset=\(Int(contentOffset.y))->\(Int(maxOffsetY)) \
                        contentSize=\(Int(contentSize.height))
                        """
                    )
                    contentOffset = CGPoint(x: 0, y: maxOffsetY)
                }
            }

            private var lastLayoutSize: CGSize = .zero

            override func safeAreaInsetsDidChange() {
                super.safeAreaInsetsDidChange()
                applyLayout(reason: "safeArea")
            }

            /// Navigation bar and home indicator arrive as safe area; the dock is added on top of it.
            private var effectiveObscuredInsets: UIEdgeInsets {
                UIEdgeInsets(
                    top: safeAreaInsets.top,
                    left: 0,
                    bottom: safeAreaInsets.bottom + bottomAccessoryHeight,
                    right: 0
                )
            }

            // MARK: Text storage

            /// Earliest line whose text or color changes. Emphasis follows the latest segment, so lines that
            /// were bright in the last render are rewritten when they dim.
            private func firstRewrittenIndex(in lines: [RealtimeCaptionLine]) -> Int? {
                let emphasisStart = min(
                    RealtimeCaptionTextView.emphasisStart(in: lines),
                    RealtimeCaptionTextView.emphasisStart(in: renderedLines)
                )
                guard let firstChange = firstChangedIndex(in: lines) else { return nil }
                return min(firstChange, emphasisStart)
            }

            private func firstChangedIndex(in lines: [RealtimeCaptionLine]) -> Int? {
                let common = min(lines.count, renderedLines.count)
                for index in 0 ..< common where lines[index] != renderedLines[index] {
                    return index
                }
                return lines.count == renderedLines.count ? nil : common
            }

            /// Rewrites `lines[start...]`; lines before `start` keep their storage and layout.
            private func replaceLines(from start: Int, with lines: [RealtimeCaptionLine]) {
                guard let style else { return }
                let replaceLocation = start == 0 ? 0 : NSMaxRange(lineRanges[start - 1])
                let replaceRange = NSRange(location: replaceLocation, length: textStorage.length - replaceLocation)

                let emphasisStart = RealtimeCaptionTextView.emphasisStart(in: lines)
                var nextLayouts = Array(renderedLayouts.prefix(start))
                var paragraphLength = start > 0 && start - 1 < nextLayouts.count
                    ? nextLayouts[start - 1].paragraphLength
                    : 0
                nextLayouts.reserveCapacity(lines.count)
                let tail = NSMutableAttributedString()
                var ranges = Array(lineRanges.prefix(start))
                var cursor = replaceLocation
                for index in start ..< lines.count {
                    let lineLayout = RealtimeCaptionTextView.layout(
                        at: index,
                        in: lines,
                        style: style,
                        emphasisStart: emphasisStart,
                        paragraphLength: &paragraphLength
                    )
                    nextLayouts.append(lineLayout)
                    if index > 0 {
                        let separator = NSAttributedString(string: lineLayout.separator, attributes: lineLayout.attributes)
                        tail.append(separator)
                        cursor += separator.length
                    }
                    let text = NSAttributedString(
                        string: RealtimeCaptionTextView.displayText(for: lines[index], style: style),
                        attributes: lineLayout.attributes
                    )
                    tail.append(text)
                    ranges.append(NSRange(location: cursor, length: text.length))
                    cursor += text.length
                }

                let selection = selectedRange
                textStorage.beginEditing()
                textStorage.replaceCharacters(in: replaceRange, with: tail)
                textStorage.endEditing()
                // Keep a selection that lies entirely in the untouched prefix.
                if selection.length > 0, NSMaxRange(selection) <= replaceLocation {
                    selectedRange = selection
                }

                renderedLines = lines
                renderedLayouts = nextLayouts
                lineRanges = ranges
            }

            // MARK: Scroll position

            private func captureReadingAnchor() -> (lineID: String, characterOffset: Int, offsetY: CGFloat)? {
                guard bounds.height > 0, !renderedLines.isEmpty else { return nil }
                layoutManager.ensureLayout(for: textContainer)
                guard layoutManager.numberOfGlyphs > 0 else { return nil }

                let visibleTop = contentOffset.y + effectiveObscuredInsets.top
                let point = CGPoint(x: 0, y: max(0, visibleTop - textContainerInset.top))
                let glyphIndex = layoutManager.glyphIndex(for: point, in: textContainer)
                guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
                let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
                guard let lineIndex = lineRanges.firstIndex(where: { NSMaxRange($0) > characterIndex }) else { return nil }
                let rect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: glyphIndex, length: 1),
                    in: textContainer
                )
                return (
                    renderedLines[lineIndex].id,
                    max(0, characterIndex - lineRanges[lineIndex].location),
                    visibleTop - rect.minY - textContainerInset.top
                )
            }

            private func restoreReadingAnchor(_ anchor: (lineID: String, characterOffset: Int, offsetY: CGFloat)) {
                guard !isFollowingBottom, !isTracking, !isDecelerating,
                      let lineIndex = renderedLines.firstIndex(where: { $0.id == anchor.lineID }) else { return }
                let range = lineRanges[lineIndex]
                guard range.length > 0 else { return }
                layoutIfNeeded()
                let characterIndex = range.location + min(anchor.characterOffset, range.length - 1)
                let glyphIndex = layoutManager.glyphIndexForCharacter(at: characterIndex)
                guard glyphIndex < layoutManager.numberOfGlyphs else { return }
                let rect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: glyphIndex, length: 1),
                    in: textContainer
                )
                let offsetY = rect.minY + textContainerInset.top + anchor.offsetY - effectiveObscuredInsets.top
                contentOffset = CGPoint(x: contentOffset.x, y: min(max(-contentInset.top, offsetY), maxOffsetY))
            }

            private var contentHeight: CGFloat {
                layoutManager.ensureLayout(for: textContainer)
                let used = layoutManager.usedRect(for: textContainer).height
                return ceil(used + textContainerInset.top + textContainerInset.bottom)
            }

            /// Bottom-aligns short content through the top inset, then pins to the bottom if following.
            private func applyLayout(reason: String) {
                guard bounds.height > 0 else { return }
                let before = layoutBaseline ?? LayoutSnapshot(
                    height: laidOutContentHeight,
                    slack: bottomSlack,
                    offset: contentOffset.y
                )
                let height = contentHeight
                laidOutContentHeight = height
                if reason == "content", isFollowingBottom, !isTracking, !isDecelerating {
                    bottomSlack = min(Self.maxBottomSlack, max(0, before.height + before.slack - height))
                }
                let obscured = effectiveObscuredInsets
                let viewport = bounds.height - obscured.top - obscured.bottom
                let alignmentGap = max(0, viewport - height - bottomSlack)
                let insets = UIEdgeInsets(
                    top: obscured.top + alignmentGap,
                    left: 0,
                    bottom: obscured.bottom + bottomSlack,
                    right: 0
                )
                if contentInset != insets {
                    contentInset = insets
                }
                verticalScrollIndicatorInsets = obscured

                if isFollowingBottom, !isTracking, !isDecelerating {
                    let target = CGPoint(x: 0, y: maxOffsetY)
                    if contentOffset != target {
                        contentOffset = target
                    }
                }
                logLayout(reason: reason, before: before)
            }

            /// Measured eagerly in `applyLayout`; `contentSize` lags until UITextView's next layout pass.
            private var laidOutContentHeight: CGFloat = 0

            private var maxOffsetY: CGFloat {
                max(-contentInset.top, laidOutContentHeight + contentInset.bottom - bounds.height)
            }

            private var distanceFromBottom: CGFloat {
                maxOffsetY - contentOffset.y
            }

            func scrollViewDidScroll(_ scrollView: UIScrollView) {
                guard scrollView.isTracking || scrollView.isDecelerating else { return }
                updateFollowing(trigger: "scroll")
            }

            func scrollViewDidEndDecelerating(_: UIScrollView) {
                updateFollowing(trigger: "decelerate")
            }

            func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
                if !decelerate {
                    updateFollowing(trigger: "drag")
                }
            }

            func scrollViewDidScrollToTop(_: UIScrollView) {
                updateFollowing(trigger: "scrollToTop")
            }

            private func updateFollowing(trigger: String) {
                let following = distanceFromBottom <= Self.followThreshold
                guard following != isFollowingBottom else { return }
                isFollowingBottom = following
                RealtimeLog.trace(
                    "scroll",
                    "following=\(following) trigger=\(trigger) fromBottom=\(Int(distanceFromBottom))"
                )
            }

            /// One line per layout pass. `shift` is how far text above the edited line moved on screen
            /// (negative = up, positive = the downward jump a shrink causes); `slack` is blank space
            /// kept under the last line to absorb shrinks.
            private func logLayout(reason: String, before: LayoutSnapshot) {
                #if DEBUG
                    let heightDelta = laidOutContentHeight - before.height
                    let offsetDelta = contentOffset.y - before.offset
                    // Text above the edit keeps its content y, so its screen y moves by -(offset change).
                    let shift = -offsetDelta
                    let tailHeight = lineRanges.last.map {
                        layoutManager.boundingRect(
                            forGlyphRange: layoutManager.glyphRange(forCharacterRange: $0, actualCharacterRange: nil),
                            in: textContainer
                        ).height
                    } ?? 0
                    RealtimeLog.trace(
                        "view",
                        """
                        rev=\(revision) reason=\(reason) \
                        replaced=\(lastReplaced) \
                        height=\(Int(before.height))->\(Int(laidOutContentHeight))(\(Int(heightDelta))) \
                        offset=\(Int(before.offset))->\(Int(contentOffset.y))(\(Int(offsetDelta))) \
                        insetTop=\(Int(contentInset.top)) \
                        slack=\(Int(before.slack))->\(Int(bottomSlack)) \
                        shift=\(Int(shift)) tailH=\(Int(tailHeight)) \
                        viewport=\(Int(bounds.height)) dock=\(Int(bottomAccessoryHeight)) \
                        safeArea=\(Int(safeAreaInsets.top))/\(Int(safeAreaInsets.bottom)) \
                        following=\(isFollowingBottom) tracking=\(isTracking || isDecelerating) \
                        lines=\(renderedLines.count)
                        """
                    )
                #endif
                lastReplaced = "-"
            }
        }
    }
#endif
