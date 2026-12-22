//
//  LanguageSwitcherView.swift
//  ShareCore
//

import SwiftUI

public enum LanguagePreferenceScope {
    case text
    case realtime
}

/// A language selector that adapts to the current action prompt's placeholders:
/// - Both languages (`{{sourceLanguage}}` + `{{targetLanguage}}`): `[Auto ▾]  →  [日本語 ▾]`
/// - Only one language: `Target:  [日本語 ▾]` (labeled single control, no arrow)
/// - App language (`{appLanguage}`): a static explanation-language caption, no controls
/// - No language placeholders: a static "language chosen by AI" caption, no controls
public struct LanguageSwitcherView: View {
    @ObservedObject private var preferences = AppPreferences.shared

    @State private var isTargetPickerPresented = false
    @State private var isSourcePickerPresented = false
    @State private var targetCode: String = ""
    @State private var sourceCode: String = ""
    @State private var swapCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let globeFont: Font
    let textFont: Font
    let chevronFont: Font
    let foregroundColor: Color?
    let showsControlBackgrounds: Bool
    /// Fits the control to the language names: no minimum width and no Detect/Auto badges.
    let hugsLanguageNames: Bool
    let swapButtonBackground: Color?
    let sourceOptions: [SourceLanguageOption]
    let targetOptions: [TargetLanguageOption]
    let disabledSourceOptions: Set<SourceLanguageOption>
    let preferenceScope: LanguagePreferenceScope
    let sourceFallbackTitle: String?
    let targetFallbackTitle: String?
    let isSourceSelectionDisabled: Bool
    let isTargetSelectionDisabled: Bool
    let isSwapDisabled: Bool
    /// Language placeholders used by the current action prompt.
    let languageDependencies: PromptLanguageDependencies
    /// When non-nil, target language was auto-corrected to this value.
    let resolvedTarget: TargetLanguageOption?
    /// Called when the user picks an override target from the resolved-target menu.
    let onOverrideTarget: ((TargetLanguageOption) -> Void)?
    /// When non-nil, the source selector shows this detected language instead of "Detect Language".
    let detectedSource: SourceLanguageOption?
    let suggestedSources: [SourceLanguageOption]
    let suggestedSourceOverride: SourceLanguageOption?
    let onSuggestedSource: ((SourceLanguageOption) -> Void)?
    let alternativeTarget: TargetLanguageOption?
    let onAlternativeTarget: ((TargetLanguageOption) -> Void)?
    let hasTemporaryTarget: Bool
    /// Called when the user picks a new source language (so callers can clear detectedSource state).
    let onSourceChanged: (() -> Void)?
    /// Called once after any source/target selection or swap changes.
    let onSelectionChanged: (() -> Void)?

    @ThemeColors private var colors: AppColorPalette

    public init(
        globeFont: Font = .system(size: 12),
        textFont: Font = .system(size: 13, weight: .medium),
        chevronFont: Font = .system(size: 8),
        foregroundColor: Color? = nil,
        showsControlBackgrounds: Bool = true,
        hugsLanguageNames: Bool = false,
        swapButtonBackground: Color? = nil,
        sourceOptions: [SourceLanguageOption] = SourceLanguageOption.allCases,
        targetOptions: [TargetLanguageOption] = TargetLanguageOption.selectionOptions,
        disabledSourceOptions: Set<SourceLanguageOption> = [],
        preferenceScope: LanguagePreferenceScope = .text,
        sourceFallbackTitle: String? = nil,
        targetFallbackTitle: String? = nil,
        isSourceSelectionDisabled: Bool = false,
        isTargetSelectionDisabled: Bool = false,
        isSwapDisabled: Bool = false,
        languageDependencies: PromptLanguageDependencies = .none,
        resolvedTarget: TargetLanguageOption? = nil,
        onOverrideTarget: ((TargetLanguageOption) -> Void)? = nil,
        detectedSource: SourceLanguageOption? = nil,
        suggestedSources: [SourceLanguageOption] = [],
        suggestedSourceOverride: SourceLanguageOption? = nil,
        onSuggestedSource: ((SourceLanguageOption) -> Void)? = nil,
        alternativeTarget: TargetLanguageOption? = nil,
        onAlternativeTarget: ((TargetLanguageOption) -> Void)? = nil,
        hasTemporaryTarget: Bool = false,
        onSourceChanged: (() -> Void)? = nil,
        onSelectionChanged: (() -> Void)? = nil
    ) {
        self.globeFont = globeFont
        self.textFont = textFont
        self.chevronFont = chevronFont
        self.foregroundColor = foregroundColor
        self.showsControlBackgrounds = showsControlBackgrounds
        self.hugsLanguageNames = hugsLanguageNames
        self.swapButtonBackground = swapButtonBackground
        self.sourceOptions = sourceOptions
        self.targetOptions = targetOptions
        self.disabledSourceOptions = disabledSourceOptions
        self.preferenceScope = preferenceScope
        self.sourceFallbackTitle = sourceFallbackTitle
        self.targetFallbackTitle = targetFallbackTitle
        self.isSourceSelectionDisabled = isSourceSelectionDisabled
        self.isTargetSelectionDisabled = isTargetSelectionDisabled
        self.isSwapDisabled = isSwapDisabled
        self.languageDependencies = languageDependencies
        self.resolvedTarget = resolvedTarget
        self.onOverrideTarget = onOverrideTarget
        self.detectedSource = detectedSource
        self.suggestedSources = suggestedSources
        self.suggestedSourceOverride = suggestedSourceOverride
        self.onSuggestedSource = onSuggestedSource
        self.alternativeTarget = alternativeTarget
        self.onAlternativeTarget = onAlternativeTarget
        self.hasTemporaryTarget = hasTemporaryTarget
        self.onSourceChanged = onSourceChanged
        self.onSelectionChanged = onSelectionChanged
    }

    private var resolvedColor: Color {
        foregroundColor ?? colors.textSecondary
    }

    private var usesCompactMetrics: Bool {
        globeFont == .system(size: 10)
    }

    private var chipHorizontalPadding: CGFloat {
        usesCompactMetrics || hugsLanguageNames ? 8 : 10
    }

    /// Fixed control height so the chip does not resize when switching actions/languages.
    private var chipHeight: CGFloat {
        usesCompactMetrics ? 28 : 34
    }

    /// Minimum chip width so short language names stay centered instead of hugging the text.
    private var chipMinWidth: CGFloat {
        if hugsLanguageNames {
            return 44
        }
        #if os(macOS)
            return usesCompactMetrics ? 60 : 68
        #else
            return usesCompactMetrics ? 72 : 96
        #endif
    }

    private var languageChipMaxWidth: CGFloat {
        usesCompactMetrics ? 116 : 156
    }

    private var directionalIconWidth: CGFloat {
        usesCompactMetrics || hugsLanguageNames ? 30 : 38
    }

    private var targetDisplayName: String {
        let target = selectedTargetLanguage
        guard targetOptions.contains(target) else {
            return targetFallbackTitle ?? target.primaryLabel
        }
        if target == .appLanguage {
            // Automatic target: show the language it translates into by default; the live
            // preview replaces it once the input's language is known.
            return (TargetLanguageOption.matchCandidates.first ?? .english).primaryLabel
        }
        return target.primaryLabel
    }

    private var usesAutomaticTarget: Bool {
        selectedTargetLanguage == .appLanguage && !hasTemporaryTarget
    }

    private var sourceDisplayName: String {
        let source = selectedSourceLanguage
        return sourceOptions.contains(source) ? source.primaryLabel : (sourceFallbackTitle ?? source.primaryLabel)
    }

    private var sourceRows: [LanguageRow] {
        sourceOptions.map {
            LanguageRow(
                source: $0,
                disabledReason: disabledSourceOptions.contains($0) ?
                    String(localized: "Not supported by selected recognition model") :
                    nil
            )
        }
    }

    private var effectiveSwapResult: LanguageDirectionSwap.Result {
        let effectiveResolvedSource = selectedSourceLanguage == .auto
            ? (suggestedSourceOverride ?? detectedSource)
            : nil
        let effectiveResolvedTarget: TargetLanguageOption? = if selectedTargetLanguage == .appLanguage {
            resolvedTarget ?? SourceLanguageDetector.resolveMatchTarget(
                sourceCode: (effectiveResolvedSource ?? selectedSourceLanguage) == .auto
                    ? nil
                    : (effectiveResolvedSource ?? selectedSourceLanguage).rawValue,
                candidates: TargetLanguageOption.matchCandidates
            )
        } else {
            nil
        }
        return LanguageDirectionSwap.swapped(
            source: selectedSourceLanguage,
            target: selectedTargetLanguage,
            resolvedSource: effectiveResolvedSource,
            resolvedTarget: effectiveResolvedTarget
        )
    }

    private var canSwapSelectedLanguages: Bool {
        guard sourceOptions.contains(selectedSourceLanguage),
              targetOptions.contains(selectedTargetLanguage)
        else {
            return false
        }
        let swapped = effectiveSwapResult
        let changesSelection = swapped.source != selectedSourceLanguage || swapped.target != selectedTargetLanguage
        return changesSelection
            && isSourceOptionEnabled(swapped.source)
            && targetOptions.contains(swapped.target)
            && !LanguageDirectionSwap.isSameLanguage(source: swapped.source, target: swapped.target)
    }

    private var isSwapButtonDisabled: Bool {
        isSwapDisabled || !canSwapSelectedLanguages
    }

    // MARK: - Layout selection

    private enum LayoutMode {
        case both
        case sourceOnly
        case targetOnly
        case appLanguage
        case auto
    }

    private var layoutMode: LayoutMode {
        switch (languageDependencies.usesSourceLanguage, languageDependencies.usesTargetLanguage) {
        case (true, true):
            .both
        case (true, false):
            .sourceOnly
        case (false, true):
            .targetOnly
        case (false, false):
            languageDependencies.usesAppLanguage ? .appLanguage : .auto
        }
    }

    private var layoutContent: some View {
        HStack(spacing: 6) {
            switch layoutMode {
            case .both:
                directionalLayout
            case .sourceOnly:
                sectionLabel(String(localized: "Source language:"))
                sourceButton()
            case .targetOnly:
                sectionLabel(String(localized: "Target language:"), foregroundColor: colors.accent)
                targetSection()
            case .appLanguage:
                captionLabel(String(localized: "Explanation language follows app language"))
            case .auto:
                captionLabel(String(localized: "Language chosen by AI"))
            }
        }
    }

    public var body: some View {
        glassLayoutContent
            .onAppear(perform: repairSameLanguageDirection)
            .sheet(isPresented: $isTargetPickerPresented) {
                LanguagePickerView(
                    selectedCode: $targetCode,
                    isPresented: $isTargetPickerPresented,
                    availableOptions: selectableTargetOptions,
                    title: String(localized: "Select Target Language")
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $isSourcePickerPresented) {
                LanguagePickerView(
                    selectedCode: $sourceCode,
                    isPresented: $isSourcePickerPresented,
                    rows: sourceRows,
                    suggestedCodes: selectedSourceLanguage == .auto ? suggestedSources.map(\.rawValue) : [],
                    title: String(localized: "Select Source Language")
                )
                .presentationDetents([.medium, .large])
            }
            .onChange(of: targetCode) {
                if let option = TargetLanguageOption(rawValue: targetCode), targetOptions.contains(option) {
                    let didChange = option != selectedTargetLanguage
                    // Picking over an auto-corrected target overrides this request instead of only saving it.
                    let override = resolvedOverrideTarget != nil && option != .appLanguage ? onOverrideTarget : nil
                    setTargetLanguage(option, reason: "LanguageSwitcher target picker")
                    if let override {
                        override(option)
                    } else if didChange {
                        onSelectionChanged?()
                    }
                }
            }
            .onChange(of: sourceCode) {
                if let option = SourceLanguageOption(rawValue: sourceCode), isSourceOptionEnabled(option) {
                    if option == suggestedSourceOverride {
                        return
                    }
                    if selectedSourceLanguage == .auto, suggestedSources.contains(option), let onSuggestedSource {
                        onSuggestedSource(option)
                        return
                    }
                    let didChange = option != selectedSourceLanguage
                    resolveTargetConflict(withNewSource: option)
                    setSourceLanguage(option, reason: "LanguageSwitcher source picker")
                    if didChange || suggestedSourceOverride != nil {
                        onSourceChanged?()
                        onSelectionChanged?()
                    }
                }
            }
    }

    private var glassLayoutContent: some View {
        GlassEffectContainer(spacing: 6) {
            layoutContent
        }
    }

    // MARK: - Captions without language controls

    private func captionLabel(_ text: String) -> some View {
        Text(text)
            .font(textFont)
            .foregroundStyle(resolvedColor.opacity(0.7))
            .lineLimit(1)
            .frame(height: chipHeight)
    }

    // MARK: - Section label for single-language layouts

    private func baseLabel(_ text: String, foregroundColor: Color? = nil) -> some View {
        Text(text)
            .font(textFont)
            .foregroundStyle(foregroundColor ?? resolvedColor)
            .lineLimit(1)
    }

    private func sectionLabel(_ text: String, foregroundColor: Color? = nil) -> some View {
        baseLabel(text, foregroundColor: foregroundColor)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func languageLabel(_ text: String) -> some View {
        baseLabel(text)
            .truncationMode(.tail)
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(chevronFont)
            .foregroundStyle(resolvedColor.opacity(0.6))
    }

    // MARK: - Directional layout: [Auto ▾] → [日本語 ▾]

    @ViewBuilder
    private var directionalLayout: some View {
        let content = HStack(spacing: 0) {
            sourceButton(style: .grouped)

            swapLanguagesButton

            targetSection(style: .grouped)
        }
        .padding(.horizontal, usesCompactMetrics ? 4 : 6)
        .frame(height: chipHeight)
        .fixedSize(horizontal: true, vertical: false)

        if showsControlBackgrounds {
            content
                .tlingoGlassCapsule(.control, interactive: true)
        } else {
            content
        }
    }

    private var swapIconSize: CGFloat {
        if swapButtonBackground != nil || hugsLanguageNames {
            return 13
        }
        return usesCompactMetrics ? 12 : 16
    }

    private var swapLanguagesButton: some View {
        Button(action: swapLanguages) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: swapIconSize, weight: .semibold))
                .foregroundStyle(swapButtonBackground == nil ? resolvedColor : colors.accent)
                .rotationEffect(.degrees(Double(swapCount) * 180))
                .animation(reduceMotion ? nil : .spring(duration: 0.35), value: swapCount)
                .frame(width: directionalIconWidth, height: chipHeight)
                .background {
                    if let swapButtonBackground {
                        Capsule()
                            .fill(swapButtonBackground)
                            .frame(height: 24)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSwapButtonDisabled)
        .opacity(isSwapButtonDisabled ? 0.55 : 1)
        .accessibilityLabel("Swap languages")
        .accessibilityIdentifier("language_switcher_swap_button")
        .sensoryFeedback(.selection, trigger: swapCount)
    }

    private func swapLanguages() {
        guard canSwapSelectedLanguages else { return }
        swapCount += 1
        let result = effectiveSwapResult
        let didChangeSource = result.source != selectedSourceLanguage
        let didChangeTarget = result.target != selectedTargetLanguage
        setSourceLanguage(result.source, reason: "LanguageSwitcher swap")
        setTargetLanguage(result.target, reason: "LanguageSwitcher swap")
        if didChangeSource || suggestedSourceOverride != nil {
            onSourceChanged?()
        }
        if didChangeSource || didChangeTarget {
            onSelectionChanged?()
        }
    }

    // MARK: - Source control

    private enum LanguageControlStyle: Equatable {
        case standalone
        case grouped
    }

    private var showsDetectedSource: Bool {
        selectedSourceLanguage == .auto && suggestedSourceOverride == nil && detectedSource != nil && detectedSource != .auto
    }

    private func sourceButton(style: LanguageControlStyle = .standalone) -> some View {
        Button {
            sourceCode = (suggestedSourceOverride ?? selectedSourceLanguage).rawValue
            isSourcePickerPresented = true
        } label: {
            languageControl(style: style) {
                HStack(spacing: 3) {
                    let showDetected = detectedSource != nil && detectedSource != selectedSourceLanguage
                    if showDetected, let detected = detectedSource {
                        if showsDetectedSource, !hugsLanguageNames {
                            languageModeBadge("Detect")
                        }
                        languageLabel(detected.primaryLabel)
                            .layoutPriority(1)
                    } else {
                        languageLabel(sourceDisplayName)
                            .layoutPriority(1)
                    }
                    if style == .standalone {
                        chevron
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(hugsLanguageNames && showsDetectedSource ? Text("Detect") : Text(verbatim: ""))
        .disabled(isSourceSelectionDisabled)
        .opacity(isSourceSelectionDisabled ? 0.55 : 1)
    }

    // MARK: - Target control

    @ViewBuilder
    private func targetSection(style: LanguageControlStyle = .standalone) -> some View {
        targetButton(style: style)
        if let alternativeTarget, let onAlternativeTarget {
            Button {
                onAlternativeTarget(alternativeTarget)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 32, height: chipHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Translate to \(alternativeTarget.primaryLabel)"))
            .help(Text("Translate to \(alternativeTarget.primaryLabel)"))
            .accessibilityIdentifier("language_switcher_alternative_target")
        }
    }

    private func targetButton(style: LanguageControlStyle) -> some View {
        Button {
            targetCode = selectedTargetLanguage.rawValue
            isTargetPickerPresented = true
        } label: {
            targetChip(resolvedOverrideTarget?.primaryLabel ?? targetDisplayName, style: style)
        }
        .buttonStyle(.plain)
        .accessibilityValue(hugsLanguageNames && usesAutomaticTarget ? Text("Auto") : Text(verbatim: ""))
        .disabled(isTargetSelectionDisabled)
        .opacity(isTargetSelectionDisabled ? 0.55 : 1)
    }

    /// The auto-corrected target shown in place of the preference, when the caller can override it.
    private var resolvedOverrideTarget: TargetLanguageOption? {
        guard let resolvedTarget, onOverrideTarget != nil, resolvedTarget != selectedTargetLanguage else { return nil }
        return resolvedTarget
    }

    private func targetChip(_ text: String, style: LanguageControlStyle = .standalone) -> some View {
        languageControl(style: style) {
            HStack(spacing: 3) {
                if usesAutomaticTarget, !hugsLanguageNames {
                    languageModeBadge("Auto")
                }
                languageLabel(text)
                    .layoutPriority(1)
                if style == .standalone {
                    chevron
                }
            }
        }
    }

    private func languageModeBadge(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(resolvedColor.opacity(0.7))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(resolvedColor.opacity(0.1), in: Capsule())
            .fixedSize()
    }

    @ViewBuilder
    private func languageControl(
        style: LanguageControlStyle,
        @ViewBuilder content: () -> some View
    ) -> some View {
        switch style {
        case .standalone:
            glassLanguageChip(content: content)
        case .grouped:
            languageChipFrame(content: content)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func glassLanguageChip(@ViewBuilder content: () -> some View) -> some View {
        if showsControlBackgrounds {
            languageChipFrame(content: content)
                .tlingoGlassCapsule(.control, interactive: true)
        } else {
            languageChipFrame(content: content)
        }
    }

    private func languageChipFrame(@ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.horizontal, chipHorizontalPadding)
            .frame(minWidth: chipMinWidth, maxWidth: languageChipMaxWidth, alignment: .center)
            .frame(height: chipHeight)
            // Hug content width (clamped to [min, max]) instead of greedily
            // expanding to maxWidth when the parent offers extra space.
            .fixedSize(horizontal: true, vertical: false)
    }

    private var selectedTargetLanguage: TargetLanguageOption {
        preferenceScope == .text ? preferences.targetLanguage : preferences.realtimeTargetLanguage
    }

    private var selectedSourceLanguage: SourceLanguageOption {
        preferenceScope == .text ? preferences.sourceLanguage : preferences.realtimeSourceLanguage
    }

    private func setTargetLanguage(_ option: TargetLanguageOption, reason: String) {
        switch preferenceScope {
        case .text:
            preferences.setTargetLanguage(option, reason: reason)
        case .realtime:
            preferences.setRealtimeTargetLanguage(option, reason: reason)
        }
    }

    private func setSourceLanguage(_ option: SourceLanguageOption, reason: String) {
        switch preferenceScope {
        case .text:
            preferences.setSourceLanguage(option, reason: reason)
        case .realtime:
            preferences.setRealtimeSourceLanguage(option, reason: reason)
        }
    }

    /// Targets that would just repeat the source language are not offered.
    private var selectableTargetOptions: [TargetLanguageOption] {
        targetOptions.filter {
            !LanguageDirectionSwap.isSameLanguage(source: selectedSourceLanguage, target: $0)
        }
    }

    /// Older settings could pair a language with itself; fall back to the automatic target.
    private func repairSameLanguageDirection() {
        guard LanguageDirectionSwap.isSameLanguage(source: selectedSourceLanguage, target: selectedTargetLanguage),
              targetOptions.contains(.appLanguage)
        else { return }
        setTargetLanguage(.appLanguage, reason: "LanguageSwitcher same-language repair")
        onSelectionChanged?()
    }

    /// Picking the current target as the source swaps the pair instead of leaving a no-op direction.
    private func resolveTargetConflict(withNewSource source: SourceLanguageOption) {
        guard LanguageDirectionSwap.isSameLanguage(source: source, target: selectedTargetLanguage) else { return }
        let previousSource = selectedSourceLanguage
        let replacement = previousSource == .auto
            ? TargetLanguageOption.appLanguage
            : LanguageDirectionSwap.swapped(source: previousSource, target: selectedTargetLanguage).target
        guard targetOptions.contains(replacement) else { return }
        setTargetLanguage(replacement, reason: "LanguageSwitcher source conflict")
    }

    private func isSourceOptionEnabled(_ option: SourceLanguageOption) -> Bool {
        sourceOptions.contains(option) && !disabledSourceOptions.contains(option)
    }
}
