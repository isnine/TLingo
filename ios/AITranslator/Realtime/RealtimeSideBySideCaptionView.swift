#if os(iOS)
    import ShareCore
    import SwiftUI
    import UIKit

    /// Source captions on the left, translations on the right, each paragraph top-aligned with its translation.
    struct RealtimeSideBySideCaptionView: UIViewRepresentable {
        let lines: [RealtimeCaptionLine]
        let style: RealtimeCaptionTextView.Style
        /// Height of the bottom accessory (control dock) that SwiftUI does not report as UIKit safe area.
        let bottomAccessoryHeight: CGFloat

        func makeUIView(context _: Context) -> RowsView {
            RowsView()
        }

        func updateUIView(_ view: RowsView, context _: Context) {
            view.update(
                rows: RealtimePictureInPictureController.sideBySideRows(lines, style: style),
                rowGap: style.paragraphGap,
                bottomAccessoryHeight: bottomAccessoryHeight
            )
        }

        @MainActor
        final class RowsView: UIScrollView, UIScrollViewDelegate {
            private static let horizontalPadding: CGFloat = 16
            private static let columnGap: CGFloat = 24
            /// Distance from the bottom that still counts as "following" after the user scrolls.
            private static let followThreshold: CGFloat = 32
            /// Largest blank space kept under the last row when captions shrink.
            private static let maxBottomSlack: CGFloat = 120

            private struct Row {
                let cells: [UITextView]
                var height: CGFloat = 0
                var needsMeasure = true
            }

            private var rows: [Row] = []
            private var rowGap: CGFloat = 0
            private var bottomAccessoryHeight: CGFloat = 0
            private var isFollowingBottom = true
            private var measuredWidth: CGFloat = 0
            /// Absorbs a shrink so text above does not drop down; later growth consumes it first.
            private var bottomSlack: CGFloat = 0

            init() {
                super.init(frame: .zero)
                alwaysBounceVertical = true
                contentInsetAdjustmentBehavior = .never
                topEdgeEffect.style = .soft
                bottomEdgeEffect.style = .soft
                delegate = self
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            func update(rows texts: [[NSAttributedString]], rowGap: CGFloat, bottomAccessoryHeight: CGFloat) {
                self.rowGap = rowGap
                self.bottomAccessoryHeight = bottomAccessoryHeight
                while rows.count > texts.count {
                    rows.removeLast().cells.forEach { $0.removeFromSuperview() }
                }
                while rows.count < texts.count {
                    let cells = [Self.makeCell(), Self.makeCell()]
                    cells.forEach(addSubview)
                    rows.append(Row(cells: cells))
                }
                for index in texts.indices {
                    for (cell, text) in zip(rows[index].cells, texts[index]) where !cell.attributedText.isEqual(to: text) {
                        cell.attributedText = text
                        rows[index].needsMeasure = true
                    }
                }
                layoutRows()
            }

            /// The view extends under the control dock; without this text selection claims taps meant for its buttons.
            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                let dockTop = bounds.maxY - safeAreaInsets.bottom - bottomAccessoryHeight
                guard point.y < dockTop else { return false }
                return super.point(inside: point, with: event)
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                if bounds.size != lastLayoutSize {
                    lastLayoutSize = bounds.size
                    layoutRows()
                }
            }

            private var lastLayoutSize: CGSize = .zero

            override func safeAreaInsetsDidChange() {
                super.safeAreaInsetsDidChange()
                layoutRows()
            }

            private static func makeCell() -> UITextView {
                let cell = UITextView(usingTextLayoutManager: false)
                cell.isEditable = false
                cell.isScrollEnabled = false
                cell.backgroundColor = .clear
                cell.textContainerInset = .zero
                cell.textContainer.lineFragmentPadding = 0
                return cell
            }

            private func layoutRows() {
                guard bounds.width > 0, bounds.height > 0 else { return }
                let columnWidth = floor((bounds.width - 2 * Self.horizontalPadding - Self.columnGap) / 2)
                let widthChanged = columnWidth != measuredWidth
                measuredWidth = columnWidth
                var y = RealtimeCaptionTextView.topPadding
                for index in rows.indices {
                    if widthChanged || rows[index].needsMeasure {
                        let fitting = CGSize(width: columnWidth, height: .greatestFiniteMagnitude)
                        rows[index].height = rows[index].cells.map { ceil($0.sizeThatFits(fitting).height) }.max() ?? 0
                        rows[index].needsMeasure = false
                    }
                    for (column, cell) in rows[index].cells.enumerated() {
                        cell.frame = CGRect(
                            x: Self.horizontalPadding + CGFloat(column) * (columnWidth + Self.columnGap),
                            y: y,
                            width: columnWidth,
                            height: rows[index].height
                        )
                    }
                    y += rows[index].height + (index == rows.count - 1 ? 0 : rowGap)
                }
                let height = y + RealtimeCaptionTextView.bottomPadding

                if isFollowingBottom, !widthChanged, !rows.isEmpty {
                    bottomSlack = min(Self.maxBottomSlack, max(0, contentSize.height + bottomSlack - height))
                } else {
                    bottomSlack = 0
                }
                contentSize = CGSize(width: bounds.width, height: height)
                let obscured = UIEdgeInsets(
                    top: safeAreaInsets.top,
                    left: 0,
                    bottom: safeAreaInsets.bottom + bottomAccessoryHeight,
                    right: 0
                )
                contentInset = UIEdgeInsets(top: obscured.top, left: 0, bottom: obscured.bottom + bottomSlack, right: 0)
                verticalScrollIndicatorInsets = obscured
                if isFollowingBottom, !isTracking, !isDecelerating {
                    contentOffset = CGPoint(x: 0, y: maxOffsetY)
                }
            }

            private var maxOffsetY: CGFloat {
                max(-contentInset.top, contentSize.height + contentInset.bottom - bounds.height)
            }

            func scrollViewDidScroll(_: UIScrollView) {
                if isTracking || isDecelerating {
                    updateFollowing()
                }
            }

            func scrollViewDidEndDecelerating(_: UIScrollView) {
                updateFollowing()
            }

            func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
                if !decelerate {
                    updateFollowing()
                }
            }

            func scrollViewDidScrollToTop(_: UIScrollView) {
                updateFollowing()
            }

            private func updateFollowing() {
                isFollowingBottom = maxOffsetY - contentOffset.y <= Self.followThreshold
            }
        }
    }
#endif
