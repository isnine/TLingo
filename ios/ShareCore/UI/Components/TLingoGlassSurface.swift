import SwiftUI

/// Named glass treatments so every floating surface shares one tint recipe.
public enum TLingoGlassStyle: Sendable {
    /// Bars and containers that hold other controls (composer, language bar).
    case chrome
    /// Neutral tappable controls (chips, icon buttons).
    case control
    /// Floating panels and prompts that carry their own content.
    case panel
    /// Primary action filled with the accent (send, start).
    case prominent
    /// Destructive or stop actions.
    case destructive

    func tint(_ colors: AppColorPalette, _ colorScheme: ColorScheme) -> Color {
        let isDark = colorScheme == .dark
        switch self {
        case .chrome:
            return colors.cardBackground.opacity(isDark ? 0.12 : 0.18)
        case .control:
            return colors.cardBackground.opacity(isDark ? 0.10 : 0.14)
        case .panel:
            return colors.cardBackground.opacity(isDark ? 0.16 : 0.22)
        case .prominent:
            return colors.accentFill.opacity(0.82)
        case .destructive:
            return colors.error.opacity(0.82)
        }
    }
}

public extension View {
    func tlingoGlassSurface(
        _ style: TLingoGlassStyle,
        cornerRadius: CGFloat,
        interactive: Bool = false
    ) -> some View {
        modifier(TLingoStyledGlass(style: style, shape: .rect(cornerRadius), interactive: interactive))
    }

    func tlingoGlassCapsule(_ style: TLingoGlassStyle, interactive: Bool = false) -> some View {
        modifier(TLingoStyledGlass(style: style, shape: .capsule, interactive: interactive))
    }

    func tlingoGlassCircle(_ style: TLingoGlassStyle, interactive: Bool = false) -> some View {
        modifier(TLingoStyledGlass(style: style, shape: .circle, interactive: interactive))
    }
}

private struct TLingoStyledGlass: ViewModifier {
    enum GlassShape {
        case rect(CGFloat)
        case capsule
        case circle
    }

    let style: TLingoGlassStyle
    let shape: GlassShape
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let tint = style.tint(AppColors.palette(for: colorScheme), colorScheme)
        switch shape {
        case let .rect(cornerRadius):
            content.tlingoGlassSurface(cornerRadius: cornerRadius, tint: tint, interactive: interactive)
        case .capsule:
            content.tlingoGlassCapsule(tint: tint, interactive: interactive)
        case .circle:
            content.tlingoGlassCircle(tint: tint, interactive: interactive)
        }
    }
}

/// Liquid Glass with an explicit tint. The system handles Reduce Transparency
/// and Increase Contrast for `glassEffect`, so there is no custom fallback.
public extension View {
    func tlingoGlassSurface(
        cornerRadius: CGFloat,
        tint: Color = .clear,
        interactive: Bool = false
    ) -> some View {
        glassEffect(tlingoGlass(tint: tint, interactive: interactive), in: .rect(cornerRadius: cornerRadius))
    }

    func tlingoGlassCapsule(
        tint: Color = .clear,
        interactive: Bool = false
    ) -> some View {
        glassEffect(tlingoGlass(tint: tint, interactive: interactive), in: .capsule)
    }

    func tlingoGlassCircle(
        tint: Color = .clear,
        interactive: Bool = false
    ) -> some View {
        glassEffect(tlingoGlass(tint: tint, interactive: interactive), in: .circle)
    }
}

private func tlingoGlass(tint: Color, interactive: Bool) -> Glass {
    let tinted = Glass.regular.tint(tint)
    return interactive ? tinted.interactive() : tinted
}
