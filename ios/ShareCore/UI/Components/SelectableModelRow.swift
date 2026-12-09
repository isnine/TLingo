//
//  SelectableModelRow.swift
//  ShareCore
//

import SwiftUI

public struct SelectableModelRow<TrailingAccessory: View>: View {
    public struct Badge {
        let title: String
        let color: Color

        public init(_ title: String, color: Color) {
            self.title = title
            self.color = color
        }
    }

    private static var verticalPadding: CGFloat {
        14
    }

    let model: ModelConfig
    let isSelected: Bool
    var isLocked = false
    var isDimmed = false
    var subtitle: String?
    var additionalBadges: [Badge] = []
    var showsDefaultBadge = true
    var showsPremiumCrown = true
    var showsModelTags = true
    let action: () -> Void
    @ViewBuilder let trailingAccessory: () -> TrailingAccessory

    @ThemeColors private var colors: AppColorPalette

    public var body: some View {
        if TrailingAccessory.self == EmptyView.self {
            Button(action: action) {
                HStack(spacing: 12) {
                    rowContent
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, Self.verticalPadding)
                .contentShape(Rectangle())
                .opacity(isDimmed ? 0.4 : 1)
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 0) {
                Button(action: action) {
                    rowContent
                        .padding(.leading, 16)
                        .padding(.vertical, Self.verticalPadding)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)

                Spacer(minLength: 8)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: action)

                trailingAccessory()
            }
            .padding(.trailing, 16)
            .opacity(isDimmed ? 0.4 : 1)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            selectionIcon
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                titleLine
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var selectionIcon: some View {
        Image(systemName: isLocked ? "lock.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
            .font(.system(size: isLocked ? 18 : 22))
            .foregroundStyle(iconColor)
    }

    private var titleLine: some View {
        ModelTagFlowLayout(spacing: 8) {
            Text(model.displayName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(titleColor)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(additionalBadges.enumerated()), id: \.offset) { _, badge in
                tag(badge.title, color: badge.color)
            }

            if showsDefaultBadge, model.isDefault {
                tag(String(localized: "Default"), color: colors.accent)
            }

            if showsPremiumCrown, model.isPremium {
                Image(systemName: "crown.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }

            if showsModelTags {
                ForEach(Array(model.tags.enumerated()), id: \.offset) { _, tag in
                    let tagStyle = model.tagStyles[tag]
                    self.tag(
                        tag.uppercased(),
                        color: tagColor(tagStyle?.textColor) ?? .green,
                        background: tagColor(tagStyle?.backgroundColor)
                    )
                }
            }
        }
    }

    private var iconColor: Color {
        if isLocked {
            return colors.textSecondary.opacity(0.45)
        }
        return isSelected ? colors.accent : colors.textSecondary.opacity(0.4)
    }

    private var titleColor: Color {
        isLocked || isDimmed ? colors.textSecondary : colors.textPrimary
    }

    private func tagColor(_ hex: String?) -> Color? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7,
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255,
            opacity: 1
        )
    }

    private func tag(_ title: String, color: Color, background: Color? = nil) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background ?? color.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

public extension SelectableModelRow where TrailingAccessory == EmptyView {
    init(
        model: ModelConfig,
        isSelected: Bool,
        isLocked: Bool = false,
        isDimmed: Bool = false,
        subtitle: String? = nil,
        additionalBadges: [Badge] = [],
        showsDefaultBadge: Bool = true,
        showsPremiumCrown: Bool = true,
        showsModelTags: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(
            model: model,
            isSelected: isSelected,
            isLocked: isLocked,
            isDimmed: isDimmed,
            subtitle: subtitle,
            additionalBadges: additionalBadges,
            showsDefaultBadge: showsDefaultBadge,
            showsPremiumCrown: showsPremiumCrown,
            showsModelTags: showsModelTags,
            action: action,
            trailingAccessory: { EmptyView() }
        )
    }
}

private struct ModelTagFlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let frame = result.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = max(0, width ?? .infinity)
        var frames: [CGRect] = []
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, limit), height: nil))
            if offsetX > 0, offsetX + size.width > limit {
                offsetX = 0
                offsetY += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: offsetX, y: offsetY), size: size))
            usedWidth = max(usedWidth, offsetX + size.width)
            rowHeight = max(rowHeight, size.height)
            offsetX += size.width + spacing
        }
        return (CGSize(width: usedWidth, height: offsetY + rowHeight), frames)
    }
}
