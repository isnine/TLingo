//
//  AppColors.swift
//  ShareCore
//
//  Created by Zander Wang on 2025/10/19.
//

import SwiftUI

// MARK: - Accent Theme

public enum AccentTheme: String, CaseIterable, Identifiable, Sendable {
    case orange
    case blue
    case purple
    case pink
    case green
    case red
    case teal
    case indigo

    public var id: String {
        rawValue
    }

    public var displayName: String {
        switch self {
        case .orange: return String(localized: "Sunset")
        case .blue: return String(localized: "Ocean")
        case .purple: return String(localized: "Lavender")
        case .pink: return String(localized: "Rose")
        case .green: return String(localized: "Forest")
        case .red: return String(localized: "Ruby")
        case .teal: return String(localized: "Teal")
        case .indigo: return String(localized: "Indigo")
        }
    }

    public var color: Color {
        switch self {
        case .orange: return sRGB(218, 119, 86)
        case .blue: return sRGB(82, 121, 248)
        case .purple: return sRGB(149, 97, 226)
        case .pink: return sRGB(226, 79, 120)
        case .green: return sRGB(52, 168, 83)
        case .red: return sRGB(211, 61, 61)
        case .teal: return sRGB(38, 166, 154)
        case .indigo: return sRGB(83, 82, 196)
        }
    }

    /// Darker variant used for filled controls and for accent text in light mode;
    /// every value keeps white text at or above 4.5:1.
    public var strongColor: Color {
        switch self {
        case .orange: return sRGB(181, 80, 46)
        case .blue: return sRGB(60, 104, 247)
        case .purple: return sRGB(142, 86, 224)
        case .pink: return sRGB(220, 44, 93)
        case .green: return sRGB(41, 133, 66)
        case .red: return sRGB(211, 61, 61)
        case .teal: return sRGB(29, 129, 119)
        case .indigo: return sRGB(83, 82, 196)
        }
    }

    public static let `default`: AccentTheme = .orange
}

/// An sRGB color from 0–255 channel values.
private func sRGB(_ red: Double, _ green: Double, _ blue: Double) -> Color {
    Color(red: red / 255, green: green / 255, blue: blue / 255)
}

public enum AppColors {
    private static let background = AdaptiveColor(light: sRGB(245, 242, 235), dark: sRGB(25, 24, 22))
    private static let cardBackground = AdaptiveColor(light: sRGB(252, 251, 247), dark: sRGB(35, 33, 30))
    private static let sidebarBackground = AdaptiveColor(light: sRGB(236, 232, 224), dark: sRGB(35, 33, 30))
    private static let inputBackground = AdaptiveColor(light: sRGB(253, 252, 249), dark: sRGB(43, 41, 37))
    private static let textPrimary = AdaptiveColor(light: sRGB(38, 35, 31), dark: sRGB(242, 239, 233))
    private static let textSecondary = AdaptiveColor(
        light: sRGB(60, 52, 42).opacity(0.68),
        dark: sRGB(242, 239, 233).opacity(0.65)
    )
    private static let chipSecondaryBackground = AdaptiveColor(
        light: sRGB(60, 48, 32).opacity(0.06),
        dark: sRGB(242, 239, 233).opacity(0.14)
    )
    private static let chipSecondaryText = AdaptiveColor(
        light: sRGB(38, 35, 31).opacity(0.82),
        dark: sRGB(242, 239, 233)
    )
    private static let divider = AdaptiveColor(
        light: sRGB(60, 48, 32).opacity(0.11),
        dark: sRGB(242, 239, 233).opacity(0.10)
    )
    private static let skeleton = AdaptiveColor(
        light: sRGB(60, 48, 32).opacity(0.08),
        dark: sRGB(242, 239, 233).opacity(0.11)
    )
    private static let success = AdaptiveColor(light: sRGB(51, 107, 66), dark: sRGB(89, 181, 119))
    private static let error = AdaptiveColor(light: sRGB(190, 69, 58), dark: sRGB(229, 117, 107))

    public static func palette(for colorScheme: ColorScheme) -> Palette {
        Palette(colorScheme: colorScheme, accentTheme: AppPreferences.shared.accentTheme)
    }

    public struct Palette {
        private let colorScheme: ColorScheme
        private let accentTheme: AccentTheme

        public init(colorScheme: ColorScheme, accentTheme: AccentTheme = .default) {
            self.colorScheme = colorScheme
            self.accentTheme = accentTheme
        }

        public var background: Color {
            AppColors.background.resolve(colorScheme)
        }

        public var cardBackground: Color {
            AppColors.cardBackground.resolve(colorScheme)
        }

        public var sidebarBackground: Color {
            AppColors.sidebarBackground.resolve(colorScheme)
        }

        public var inputBackground: Color {
            AppColors.inputBackground.resolve(colorScheme)
        }

        /// Accent for text, icons and tints. Light mode uses the stronger variant so
        /// links and icons stay legible on white.
        public var accent: Color {
            colorScheme == .dark ? accentTheme.color : accentTheme.strongColor
        }

        /// Fill behind `onAccent` content: selected chips, send buttons, primary capsules.
        public var accentFill: Color {
            accentTheme.strongColor
        }

        public var onAccent: Color {
            Color.white
        }

        public var textPrimary: Color {
            AppColors.textPrimary.resolve(colorScheme)
        }

        public var textSecondary: Color {
            AppColors.textSecondary.resolve(colorScheme)
        }

        public var chipPrimaryBackground: Color {
            accentFill
        }

        public var chipSecondaryBackground: Color {
            AppColors.chipSecondaryBackground.resolve(colorScheme)
        }

        public var chipPrimaryText: Color {
            onAccent
        }

        public var chipSecondaryText: Color {
            AppColors.chipSecondaryText.resolve(colorScheme)
        }

        public var divider: Color {
            AppColors.divider.resolve(colorScheme)
        }

        public var skeleton: Color {
            AppColors.skeleton.resolve(colorScheme)
        }

        public var success: Color {
            AppColors.success.resolve(colorScheme)
        }

        public var error: Color {
            AppColors.error.resolve(colorScheme)
        }
    }

    private struct AdaptiveColor {
        private let light: Color
        private let dark: Color

        init(light: Color, dark: Color) {
            self.light = light
            self.dark = dark
        }

        func resolve(_ colorScheme: ColorScheme) -> Color {
            switch colorScheme {
            case .light:
                return light
            case .dark:
                return dark
            @unknown default:
                return dark
            }
        }
    }
}

public typealias AppColorPalette = AppColors.Palette

/// Resolves the app palette for the current color scheme. Use as `@ThemeColors private var colors`.
@propertyWrapper
public struct ThemeColors: DynamicProperty {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var wrappedValue: AppColorPalette {
        AppColors.palette(for: colorScheme)
    }
}
