//
//  SatisfactionPromptView.swift
//  TLingo
//
//  Created by Zander Wang on 2026/04/13.
//

import SwiftUI

struct SatisfactionPromptView: View {
    enum Style {
        case toast
        case resultCard
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let colors: AppColorPalette
    var style: Style = .toast
    let onSatisfied: () -> Void
    let onFeedback: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        switch style {
        case .toast:
            GlassEffectContainer(spacing: 10) {
                toastContent
            }
        case .resultCard:
            resultCardContent
        }
    }

    private var toastContent: some View {
        VStack(spacing: 12) {
            Text("Was TLingo helpful today?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(colors.textPrimary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Button(action: onSatisfied) {
                    pill(Label("Love it", systemImage: "heart.fill"), color: .white)
                        .tlingoGlassCapsule(
                            tint: colors.accent.opacity(0.34),
                            interactive: true
                        )
                }

                Button(action: onFeedback) {
                    pill(Label("Feedback", systemImage: "envelope"), color: colors.textPrimary)
                        .tlingoGlassCapsule(.chrome, interactive: true)
                }

                Button(action: onDismiss) {
                    pill(Text("Later"), color: colors.textSecondary, horizontalPadding: 12)
                        .tlingoGlassCapsule(.control, interactive: true)
                }
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .padding(16)
        .frame(maxWidth: 360)
        .background {
            Color.clear
                .tlingoGlassSurface(.panel, cornerRadius: TLingoRadius.large)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.12), radius: 14, x: 0, y: 8)
        }
    }

    private var resultCardContent: some View {
        let cardShape = RoundedRectangle(cornerRadius: TLingoRadius.medium, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "heart.text.square.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(colors.accent)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Was TLingo helpful today?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.textPrimary)

                    Text("Share quick feedback so the translation experience keeps improving.")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(colors.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(colors.inputBackground.opacity(colorScheme == .dark ? 0.70 : 0.85))
                        )
                }
                .accessibilityLabel("Dismiss")
            }

            HStack(spacing: 10) {
                Button(action: onSatisfied) {
                    pill(Label("Love it", systemImage: "heart.fill"), color: colors.onAccent)
                        .background(
                            Capsule(style: .continuous)
                                .fill(colors.accentFill)
                        )
                }

                Button(action: onFeedback) {
                    pill(Label("Feedback", systemImage: "envelope"), color: colors.textPrimary)
                        .background(
                            Capsule(style: .continuous)
                                .fill(colors.inputBackground.opacity(colorScheme == .dark ? 0.70 : 0.86))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(colors.divider, lineWidth: 1)
                        )
                }

                Button(action: onDismiss) {
                    pill(Text("Later"), color: colors.textSecondary, horizontalPadding: 10)
                }

                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.88)
        }
        .buttonStyle(.plain)
        .padding(TLingoSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardShape.fill(colors.cardBackground))
        .overlay(cardShape.stroke(colors.divider, lineWidth: 1))
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
    }

    private func pill(_ label: some View, color: Color, horizontalPadding: CGFloat = 14) -> some View {
        label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 8)
    }
}
