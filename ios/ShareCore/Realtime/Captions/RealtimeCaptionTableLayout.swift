#if os(macOS)
    import AppKit
    import SwiftUI

    /// Source captions on the left, translations on the right, each sentence pair top-aligned in one row.
    public struct RealtimeSplitCaptionScrollView: View {
        let lines: [RealtimeCaptionLine]
        let style: RealtimeCaptionScrollView.Style
        let showsDivider: Bool

        public init(lines: [RealtimeCaptionLine], style: RealtimeCaptionScrollView.Style, showsDivider: Bool = true) {
            self.lines = lines
            self.style = style
            self.showsDivider = showsDivider
        }

        public var body: some View {
            RealtimeCaptionScrollView(lines: lines, style: sideBySideStyle)
                .overlay {
                    if showsDivider {
                        Rectangle()
                            .fill(Color(nsColor: style.sourceColor.withAlphaComponent(0.25)))
                            .frame(width: 1)
                            .allowsHitTesting(false)
                    }
                }
        }

        private var sideBySideStyle: RealtimeCaptionScrollView.Style {
            var sideBySideStyle = style
            sideBySideStyle.showsSideBySide = true
            return sideBySideStyle
        }
    }

    /// Places caption lines in a two-column TextKit table: sources on the left, translations on the right.
    struct RealtimeCaptionTableLayout {
        typealias Attributes = [NSAttributedString.Key: Any]
        typealias BaseAttributes = (RealtimeCaptionLine, RealtimeCaptionScrollView.Style) -> Attributes

        let table: NSTextTable
        let lines: [RealtimeCaptionLine]
        let style: RealtimeCaptionScrollView.Style
        private let rows: [Int]

        init(table: NSTextTable, lines: [RealtimeCaptionLine], style: RealtimeCaptionScrollView.Style) {
            self.table = table
            self.lines = lines
            self.style = style
            rows = Self.rows(for: lines)
        }

        static func makeTable() -> NSTextTable {
            let table = NSTextTable()
            table.numberOfColumns = 2
            table.layoutAlgorithm = .fixedLayoutAlgorithm
            return table
        }

        /// A translation shares the row of the source line right before it; any other line starts a new row.
        static func rows(for lines: [RealtimeCaptionLine]) -> [Int] {
            var rows: [Int] = []
            var row = -1
            for (index, line) in lines.enumerated() {
                let pairsWithPrevious = line.kind == .translation && index > 0 && lines[index - 1].kind == .source
                if !pairsWithPrevious {
                    row += 1
                }
                rows.append(row)
            }
            return rows
        }

        func cellAttributes(_ attributes: Attributes, lineIndex: Int) -> Attributes {
            cellAttributes(attributes, row: rows[lineIndex], kind: lines[lineIndex].kind)
        }

        /// Empty source cell before a translation that has no source in its row.
        func leadingEmptyCell(lineIndex: Int, attributes: BaseAttributes) -> NSAttributedString? {
            guard lines[lineIndex].kind == .translation,
                  lineIndex == 0 || rows[lineIndex - 1] != rows[lineIndex] else { return nil }
            return emptyCell(row: rows[lineIndex], kind: .source, attributes: attributes)
        }

        /// Empty translation cell after a source that has no translation yet.
        func trailingEmptyCell(lineIndex: Int, attributes: BaseAttributes) -> NSAttributedString? {
            guard lines[lineIndex].kind == .source,
                  lineIndex + 1 == lines.count || rows[lineIndex + 1] != rows[lineIndex] else { return nil }
            return emptyCell(row: rows[lineIndex], kind: .translation, attributes: attributes)
        }

        /// Keeps both columns present in every row so column widths stay stable.
        private func emptyCell(
            row: Int,
            kind: RealtimeCaptionLine.Kind,
            attributes: BaseAttributes
        ) -> NSAttributedString {
            let line = RealtimeCaptionLine(id: "", kind: kind, text: "")
            return NSAttributedString(
                string: "\u{200B}",
                attributes: cellAttributes(attributes(line, style), row: row, kind: kind)
            )
        }

        private func cellAttributes(
            _ attributes: [NSAttributedString.Key: Any],
            row: Int,
            kind: RealtimeCaptionLine.Kind
        ) -> [NSAttributedString.Key: Any] {
            guard let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle else { return attributes }
            paragraph.paragraphSpacing = 0
            paragraph.textBlocks = [cell(row: row, kind: kind)]
            var attributes = attributes
            attributes[.paragraphStyle] = paragraph
            return attributes
        }

        private func cell(row: Int, kind: RealtimeCaptionLine.Kind) -> NSTextTableBlock {
            let isSource = kind == .source
            let cell = NSTextTableBlock(
                table: table,
                startingRow: row,
                rowSpan: 1,
                startingColumn: isSource ? 0 : 1,
                columnSpan: 1
            )
            cell.setValue(50, type: .percentageValueType, for: .width)
            cell.verticalAlignment = .topAlignment
            let innerEdge: NSRectEdge = isSource ? .maxX : .minX
            cell.setWidth(style.horizontalPadding, type: .absoluteValueType, for: .padding, edge: innerEdge)
            cell.setWidth(style.lineGap, type: .absoluteValueType, for: .padding, edge: .maxY)
            return cell
        }
    }
#endif
