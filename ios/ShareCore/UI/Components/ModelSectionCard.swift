//
//  ModelSectionCard.swift
//  ShareCore
//

import SwiftUI

public struct ModelSectionCard<Row: View, HeaderAccessory: View>: View {
    private static var dividerLeadingPadding: CGFloat {
        52
    }

    private static var cornerRadius: CGFloat {
        16
    }

    let title: LocalizedStringKey
    let icon: String
    let models: [ModelConfig]
    var collapsedModels: [ModelConfig] = []
    var isExpanded: Binding<Bool>?
    @ViewBuilder let row: (ModelConfig) -> Row
    @ViewBuilder let headerAccessory: () -> HeaderAccessory

    @ThemeColors private var colors: AppColorPalette

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            rows
                .background(cardBackground)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colors.textSecondary)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.textSecondary)
                .textCase(.uppercase)
            headerAccessory()
        }
        .padding(.leading, 4)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                row(model)
                if index < models.count - 1 || !collapsedModels.isEmpty {
                    divider
                }
            }

            if !collapsedModels.isEmpty, let isExpanded {
                collapsedModelsToggle(count: collapsedModels.count, isExpanded: isExpanded)

                if isExpanded.wrappedValue {
                    ForEach(collapsedModels, id: \.id) { model in
                        divider
                        row(model)
                    }
                }
            }
        }
    }

    private var divider: some View {
        Divider()
            .padding(.leading, Self.dividerLeadingPadding)
    }

    private func collapsedModelsToggle(count: Int, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colors.textSecondary.opacity(0.55))
                Text("\(count) more models")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return shape
            .fill(colors.cardBackground)
            .overlay(shape.stroke(colors.divider, lineWidth: 1))
    }
}

extension ModelSectionCard where HeaderAccessory == EmptyView {
    init(
        title: LocalizedStringKey,
        icon: String,
        models: [ModelConfig],
        @ViewBuilder row: @escaping (ModelConfig) -> Row
    ) {
        self.init(
            title: title,
            icon: icon,
            models: models,
            row: row,
            headerAccessory: { EmptyView() }
        )
    }
}
