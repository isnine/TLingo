#if os(macOS)
    import AppKit
    import CoreGraphics
    import ShareCore
    import SwiftUI

    @MainActor
    enum RealtimeNotchDisplay {
        static func preferredScreen() -> NSScreen? {
            let screens = NSScreen.screens
            return screens.first(where: { hasBuiltInDisplayNotch($0) })
                ?? screens.first(where: { isBuiltIn($0) })
                ?? NSScreen.main
                ?? screens.first
        }

        static func hasBuiltInDisplayNotch(_ screen: NSScreen?) -> Bool {
            guard let screen, isBuiltIn(screen) else { return false }
            let hasAuxiliaryTopArea = screen.auxiliaryTopLeftArea?.isEmpty == false ||
                screen.auxiliaryTopRightArea?.isEmpty == false
            return screen.safeAreaInsets.top > 0 &&
                hasAuxiliaryTopArea
        }

        static func isBuiltIn(_ screen: NSScreen) -> Bool {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
        }
    }

    enum RealtimeNotchCaptionLayout {
        static let expandedSize = CGSize(width: 600, height: 150)
        static let compactSize = CGSize(width: 268, height: 38)
        static let compactTrailingExtension: CGFloat = 48

        static func size(isCompact: Bool) -> CGSize {
            isCompact ? compactSize : expandedSize
        }

        static func originX(in screenFrame: CGRect, isCompact: Bool) -> CGFloat {
            let centeredWidth = isCompact ? compactSize.width - compactTrailingExtension : expandedSize.width
            return (screenFrame.midX - centeredWidth / 2).rounded()
        }
    }

    private struct RealtimeNotchCaptionGroupWindow {
        let groups: [[RealtimeCaptionLine]]
        let startIndex: Int
    }

    struct RealtimeNotchCaptionWindowContent: View {
        private static let maximumVisibleCaptionLineCount = 6

        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject var store: RealtimeSessionStore
        let captionLines: [RealtimeCaptionLine]
        let targetScreenHasBuiltInNotch: Bool
        let onToggleRecognition: () async -> Void
        let onEndRecognition: () async -> Void
        let onClearCaptions: () -> Void
        let onClose: () -> Void

        @State private var isHovering = false
        @State private var captionScrollOffset = 0
        @State private var isCaptionAppearancePresented = false

        private var appearance: RealtimeCaptionAppearance {
            preferences.realtimeCaptionAppearance
        }

        private var spacingScale: CGFloat {
            CGFloat(appearance.spacing.scale)
        }

        var body: some View {
            let shape = RealtimeNotchCaptionShape()

            ZStack {
                shape
                    .fill(Color.black.opacity(0.98))
                shape
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                    .mask(
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 2)
                            Color.white
                        }
                    )

                captionLayer
                    .padding(captionPadding)
                    .clipped()

                if !isCompact {
                    controls
                        .opacity(isHovering || isCaptionAppearancePresented ? 1 : 0)
                        .allowsHitTesting(isHovering || isCaptionAppearancePresented)
                        .accessibilityHidden(!isHovering && !isCaptionAppearancePresented)
                        .padding(.top, 8)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }

                if !isCompact, shouldShowScrollControls {
                    scrollControls
                        .opacity(isHovering ? 1 : 0)
                        .allowsHitTesting(isHovering)
                        .accessibilityHidden(!isHovering)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
            }
            .frame(width: layoutSize.width, height: layoutSize.height)
            .contentShape(shape)
            .allowsWindowActivationEvents(true)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.25)) {
                    isHovering = hovering
                }
            }
            .onChange(of: captionLines) {
                captionScrollOffset = captionLines.isEmpty ? 0 : min(captionScrollOffset, maxCaptionScrollOffset)
            }
            .onChange(of: isCompact) {
                if isCompact {
                    captionScrollOffset = 0
                }
            }
            .animation(.easeInOut(duration: 0.22), value: isCompact)
        }

        private var isCompact: Bool {
            !store.isRunning || (store.isPaused && captionLines.isEmpty)
        }

        private var layoutSize: CGSize {
            RealtimeNotchCaptionLayout.size(isCompact: isCompact)
        }

        private var captionPadding: EdgeInsets {
            isCompact
                ? EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 8)
                : EdgeInsets(top: targetScreenHasBuiltInNotch ? 42 : 12, leading: 22, bottom: 4, trailing: 58)
        }

        @ViewBuilder
        private var captionLayer: some View {
            if isCompact {
                compactCaptionContent
            } else {
                captionContent
            }
        }

        private var compactCaptionContent: some View {
            HStack(spacing: 8) {
                if targetScreenHasBuiltInNotch {
                    Spacer(minLength: 0)
                } else {
                    Text(compactCaptionText)
                        .font(appearanceFont(size: 13, weight: .semibold))
                        .foregroundStyle(compactCaptionColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                recognitionControlButton
                if store.isPaused {
                    endRecognitionButton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }

        private var compactCaptionLine: RealtimeCaptionLine? {
            guard let group = visibleCaptionGroups.last else { return nil }
            return group.last(where: { $0.kind == .translation }) ?? group.last(where: { $0.kind == .source })
        }

        private var compactCaptionText: String {
            compactCaptionLine?.text ?? RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: store.isRunning)
        }

        private var compactCaptionColor: Color {
            let fallback = Color.white.opacity(0.78)
            return compactCaptionLine?.kind == .translation
                ? appearance.translationTextColor(fallback: fallback)
                : appearance.sourceTextColor(fallback: fallback)
        }

        private var captionContent: some View {
            let groups = visibleCaptionGroups

            return VStack(alignment: .leading, spacing: 4 * spacingScale) {
                if groups.isEmpty {
                    Text(RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: store.isRunning))
                        .font(appearanceFont(size: 15, weight: .semibold))
                        .foregroundStyle(appearance.sourceTextColor(fallback: .white.opacity(0.78)))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                        captionGroup(group, isCurrent: index == groups.count - 1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }

        private var visibleCaptionGroups: [[RealtimeCaptionLine]] {
            captionGroupWindow.groups
        }

        private var captionGroupWindow: RealtimeNotchCaptionGroupWindow {
            let groups = captionGroups
            guard !groups.isEmpty else {
                return RealtimeNotchCaptionGroupWindow(groups: [], startIndex: 0)
            }

            // Same bound as `maxCaptionScrollOffset`, without regrouping every caption line.
            let endIndex = max(1, groups.count - min(captionScrollOffset, max(groups.count - 1, 0)))
            var remainingLineCount = Self.maximumVisibleCaptionLineCount
            var visibleGroups: [[RealtimeCaptionLine]] = []
            var startIndex = endIndex

            for index in groups[..<endIndex].indices.reversed() {
                guard remainingLineCount > 0 else { break }

                let group = groups[index]
                let lineCount = group.count
                guard lineCount <= remainingLineCount else {
                    guard visibleGroups.isEmpty else { break }
                    visibleGroups.insert(Array(group.suffix(remainingLineCount)), at: 0)
                    startIndex = index
                    break
                }
                visibleGroups.insert(group, at: 0)
                startIndex = index
                remainingLineCount -= lineCount
            }

            return RealtimeNotchCaptionGroupWindow(groups: visibleGroups, startIndex: startIndex)
        }

        private var captionGroups: [[RealtimeCaptionLine]] {
            var groups: [[RealtimeCaptionLine]] = []
            var currentGroup: [RealtimeCaptionLine] = []

            for line in captionLines where !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A source line, or a second translation, starts a new group.
                if line.kind == .source || currentGroup.contains(where: { $0.kind == .translation }), !currentGroup.isEmpty {
                    groups.append(currentGroup)
                    currentGroup = []
                }
                currentGroup.append(line)
            }
            if !currentGroup.isEmpty {
                groups.append(currentGroup)
            }
            return groups
        }

        private var maxCaptionScrollOffset: Int {
            max(captionGroups.count - 1, 0)
        }

        private var canScrollCaptionsUp: Bool {
            captionGroupWindow.startIndex > 0
        }

        private var canScrollCaptionsDown: Bool {
            captionScrollOffset > 0
        }

        private var shouldShowScrollControls: Bool {
            canScrollCaptionsUp || canScrollCaptionsDown
        }

        private var scrollControls: some View {
            VStack(spacing: 6) {
                scrollButton(systemName: "chevron.up", isEnabled: canScrollCaptionsUp, help: "Scroll captions up") {
                    guard canScrollCaptionsUp else { return }
                    captionScrollOffset = min(captionScrollOffset + 1, maxCaptionScrollOffset)
                }
                scrollButton(systemName: "chevron.down", isEnabled: canScrollCaptionsDown, help: "Scroll captions down") {
                    guard canScrollCaptionsDown else { return }
                    captionScrollOffset = max(captionScrollOffset - 1, 0)
                }
            }
        }

        private func scrollButton(
            systemName: String,
            isEnabled: Bool,
            help: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                RealtimeCaptionWindowControls.icon(systemName)
                    .opacity(isEnabled ? 1 : 0.36)
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .help(help)
            .accessibilityLabel(Text(help))
        }

        private func captionGroup(_ group: [RealtimeCaptionLine], isCurrent: Bool) -> some View {
            let isBilingual = isBilingualCaptionGroup(group)

            return VStack(alignment: .leading, spacing: spacingScale) {
                if let source = group.last(where: { $0.kind == .source }) {
                    captionLine(source, isCurrent: isCurrent, isBilingual: isBilingual)
                }
                if let translation = group.last(where: { $0.kind == .translation }) {
                    captionLine(translation, isCurrent: isCurrent, isBilingual: isBilingual)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func captionLine(_ line: RealtimeCaptionLine, isCurrent: Bool, isBilingual: Bool) -> some View {
            Text(line.text)
                .font(appearanceFont(size: isCurrent ? 16 : 12, weight: line.kind == .source ? .semibold : .bold))
                .foregroundStyle(captionForegroundStyle(for: line, isCurrent: isCurrent))
                .lineSpacing(max(0, 3 * (spacingScale - 1)))
                // Bilingual groups split the current caption's room between source and translation.
                .lineLimit(isCurrent ? (isBilingual ? 3 : Self.maximumVisibleCaptionLineCount) : 1)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func isBilingualCaptionGroup(_ group: [RealtimeCaptionLine]) -> Bool {
            group.contains(where: { $0.kind == .source }) && group.contains(where: { $0.kind == .translation })
        }

        private func appearanceFont(size: CGFloat, weight: NSFont.Weight) -> Font {
            Font(RealtimeCaptionScrollView.Style.font(
                size: size * CGFloat(appearance.textSize / 22),
                weight: weight,
                design: appearance.fontDesign
            ))
        }

        private func captionForegroundStyle(for line: RealtimeCaptionLine, isCurrent: Bool) -> Color {
            let opacity = line.kind == .source ? (isCurrent ? 0.7 : 0.48) : (isCurrent ? 1 : 0.62)
            let selectedColor = line.kind == .source ? appearance.sourceColor : appearance.translationColor
            guard let selectedColor else { return .white.opacity(opacity) }
            return selectedColor.color.opacity(opacity * (line.isPending ? 0.85 : 1))
        }

        private var controls: some View {
            HStack(spacing: 8) {
                RealtimeFloatingCaptionModeButton(
                    store: store,
                    preferences: preferences,
                    isCaptionAppearancePresented: $isCaptionAppearancePresented
                )
                recognitionControlButton
                RealtimeCaptionWindowControls.button("trash", help: "Clear captions on screen", action: onClearCaptions)
                    .disabled(captionLines.isEmpty)
                RealtimeCaptionWindowControls.button("xmark", help: "Close captions", action: onClose)
            }
        }

        private var recognitionControlButton: some View {
            RealtimeCaptionWindowControls.recognitionButton(store: store, help: recognitionControlHelp) {
                Task {
                    await onToggleRecognition()
                }
            }
        }

        private var endRecognitionButton: some View {
            RealtimeCaptionWindowControls.button("stop.fill", help: "End realtime translation") {
                Task {
                    await onEndRecognition()
                }
            }
            .disabled(store.isStopping)
        }

        private var recognitionControlHelp: String {
            if store.hasRequiredLanguageSelection {
                return RealtimeCaptionWindowControls.recognitionLabel(store)
            }
            return store.primaryLaneConfiguration?.translationProvider.performsTranslation == false
                ? "Choose source language to start"
                : "Choose source and target languages to start"
        }
    }
#endif
