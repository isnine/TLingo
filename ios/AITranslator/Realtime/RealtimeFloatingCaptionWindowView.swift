#if os(macOS)
    import AppKit
    import ShareCore
    import SwiftUI

    struct RealtimeFloatingCaptionWindowView: View {
        private static let contentHorizontalMargin: CGFloat = 24
        private static let contentVerticalMargin: CGFloat = 18
        private static let topFadeHeight: CGFloat = 44

        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject var store: RealtimeSessionStore
        @State private var isHoveringCaptionWindow = false
        @State private var captionClearAnchor = RealtimeCaptionDisplayClearAnchor.empty
        @State private var targetScreenHasBuiltInNotch = false
        @State private var isCaptionAppearancePresented = false

        private var appearance: RealtimeCaptionAppearance {
            preferences.realtimeCaptionAppearance
        }

        private var captionLines: [RealtimeCaptionLine] {
            RealtimeCaptionDisplay.linesVisibleAfterClear(store.captionLines, anchor: captionClearAnchor)
        }

        private var captionWindowMode: RealtimeCaptionWindowMode {
            preferences.realtimeCaptionWindowMode
        }

        private var notchSize: CGSize {
            RealtimeNotchCaptionLayout.size(isCompact: !store.isRunning || (store.isPaused && captionLines.isEmpty))
        }

        var body: some View {
            Group {
                switch captionWindowMode {
                case .floating:
                    floatingCaptionBody
                case .notch:
                    notchCaptionBody
                }
            }
            .background(
                RealtimeFloatingWindowConfigurator(
                    mode: captionWindowMode,
                    privacyModeEnabled: preferences.realtimeCaptionPrivacyModeEnabled,
                    notchSize: notchSize,
                    targetScreenHasBuiltInNotch: $targetScreenHasBuiltInNotch
                )
            )
            .onChange(of: store.captionLines) {
                if store.captionLines.isEmpty {
                    captionClearAnchor = .empty
                }
            }
        }

        private var floatingCaptionBody: some View {
            captionPanel
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .frame(
                    minWidth: 420,
                    idealWidth: 760,
                    maxWidth: .infinity,
                    minHeight: 90,
                    idealHeight: 150,
                    maxHeight: .infinity
                )
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
                .overlay {
                    RealtimeFloatingCaptionDragSurface()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .overlay(alignment: .topTrailing) {
                    captionControls
                        .opacity(isHoveringCaptionWindow || isCaptionAppearancePresented ? 1 : 0)
                        .allowsHitTesting(isHoveringCaptionWindow || isCaptionAppearancePresented)
                        .accessibilityHidden(!isHoveringCaptionWindow && !isCaptionAppearancePresented)
                        .padding(.top, 24)
                        .padding(.trailing, 28)
                }
                .overlay(alignment: .topLeading) {
                    closeCaptionButton
                        .opacity(isHoveringCaptionWindow ? 1 : 0)
                        .allowsHitTesting(isHoveringCaptionWindow)
                        .accessibilityHidden(!isHoveringCaptionWindow)
                        .padding(.top, 24)
                        .padding(.leading, 28)
                }
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isHoveringCaptionWindow = hovering
                    }
                }
        }

        private var notchCaptionBody: some View {
            RealtimeNotchCaptionWindowContent(
                store: store,
                captionLines: captionLines,
                targetScreenHasBuiltInNotch: targetScreenHasBuiltInNotch,
                onToggleRecognition: toggleRecognition,
                onEndRecognition: { await store.endSession() },
                onClearCaptions: clearVisibleCaptions,
                onClose: closeFloatingCaptions
            )
        }

        private var captionPanel: some View {
            captionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.topFadeHeight)
                        Color.black
                    }
                }
                .background {
                    ZStack {
                        RealtimeCaptionBlurBackground()
                            .opacity(min(1, appearance.floatingBackgroundOpacity * 2))
                        appearance.captionBackgroundColor(fallback: .black).opacity(appearance.floatingBackgroundOpacity)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        }

        private var captionContent: some View {
            ZStack(alignment: .topLeading) {
                if store.splitsSourceAndTranslationCaptions {
                    RealtimeSplitCaptionScrollView(
                        lines: captionLines,
                        style: captionStyle,
                        showsDivider: store.isRunning || !captionLines.isEmpty
                    )
                } else {
                    RealtimeCaptionScrollView(lines: captionLines, style: captionStyle)
                }

                if captionLines.isEmpty, captionClearAnchor.isEmpty {
                    Text(RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: store.isRunning))
                        .font(Font(captionStyle.sourceFont))
                        .foregroundStyle(appearance.sourceTextColor(fallback: .white))
                        .opacity(0.72)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.contentHorizontalMargin)
                        .padding(.vertical, Self.contentVerticalMargin)
                        .allowsHitTesting(false)
                }
            }
        }

        /// Side by side, both columns share one size so a sentence pair wraps to similar heights.
        private var captionStyle: RealtimeCaptionScrollView.Style {
            let sizeScale = CGFloat(appearance.textSize / 22)
            let spacingScale = CGFloat(appearance.spacing.scale)
            let isSideBySide = store.splitsSourceAndTranslationCaptions
            let sourceColor = readableTextColor(appearance.sourceColor)
            let translationColor = readableTextColor(appearance.translationColor)

            return RealtimeCaptionScrollView.Style(
                sourceFont: RealtimeCaptionScrollView.Style.font(
                    size: (isSideBySide ? 17 : 19) * sizeScale,
                    weight: .medium,
                    design: appearance.fontDesign
                ),
                translationFont: RealtimeCaptionScrollView.Style.font(
                    size: (isSideBySide ? 17 : 24) * sizeScale,
                    weight: .semibold,
                    design: appearance.fontDesign
                ),
                sourceColor: NSColor(sourceColor?.color ?? .white.opacity(0.72)),
                translationColor: NSColor(translationColor?.color ?? .white),
                pendingColor: .white,
                sourceLineSpacing: 2 * spacingScale,
                translationLineSpacing: 2 * spacingScale,
                lineGap: 12 * spacingScale,
                horizontalPadding: Self.contentHorizontalMargin,
                verticalPadding: Self.contentVerticalMargin,
                alignsShortContentToBottom: false,
                isSelectable: false,
                sourcePendingColor: NSColor(sourceColor?.color ?? .white.opacity(0.72)),
                translationPendingColor: NSColor(translationColor?.color ?? .white)
            )
        }

        /// Caption colors are shared with the light main window; skip ones unreadable on this dark panel.
        private func readableTextColor(_ color: RealtimeCaptionColor?) -> RealtimeCaptionColor? {
            guard let color else { return nil }
            let background = appearance.backgroundColor ?? RealtimeCaptionColor(red: 0, green: 0, blue: 0)
            let lighter = max(color.relativeLuminance, background.relativeLuminance)
            let darker = min(color.relativeLuminance, background.relativeLuminance)
            return (lighter + 0.05) / (darker + 0.05) >= 3 ? color : nil
        }

        private var captionControls: some View {
            HStack(spacing: 8) {
                RealtimeFloatingCaptionModeButton(
                    store: store,
                    preferences: preferences,
                    isCaptionAppearancePresented: $isCaptionAppearancePresented
                )
                RealtimeCaptionWindowControls.recognitionButton(store: store, help: recognitionControlHelp) {
                    Task {
                        await toggleRecognition()
                    }
                }
                if store.isPaused {
                    RealtimeCaptionWindowControls.button("stop.fill", help: "End realtime translation") {
                        Task {
                            await store.endSession()
                        }
                    }
                    .disabled(store.isStopping)
                }
                RealtimeCaptionWindowControls.button("trash", help: "Clear captions on screen", action: clearVisibleCaptions)
                    .disabled(captionLines.isEmpty)
            }
        }

        private var recognitionControlHelp: String {
            if store.hasRequiredLanguageSelection {
                return RealtimeCaptionWindowControls.recognitionLabel(store)
            }
            return preferences.realtimeTranslationProvider.performsTranslation
                ? "Choose source and target languages to start"
                : "Choose source language to start"
        }

        private var closeCaptionButton: some View {
            RealtimeCaptionWindowControls.button("xmark", help: "Close captions", action: closeFloatingCaptions)
        }

        private func toggleRecognition() async {
            guard !store.isStopping else { return }
            if store.isRunning {
                store.togglePaused()
            } else {
                await store.start()
            }
        }

        private func closeFloatingCaptions() {
            store.showCaptions = RealtimeCaptionVisibility.closedValue(isVisible: store.showCaptions)
            RealtimeFloatingCaptionWindowController.close()
        }

        private func clearVisibleCaptions() {
            let lines = store.captionLines
            guard !lines.isEmpty else { return }
            captionClearAnchor = RealtimeCaptionDisplayClearAnchor(lines: lines)
        }
    }

    private struct RealtimeCaptionBlurBackground: NSViewRepresentable {
        func makeNSView(context _: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.state = .active
            view.appearance = NSAppearance(named: .darkAqua)
            return view
        }

        func updateNSView(_: NSVisualEffectView, context _: Context) {}
    }

    private extension RealtimeCaptionColor {
        /// WCAG relative luminance.
        var relativeLuminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    private struct RealtimeFloatingWindowConfigurator: NSViewRepresentable {
        let mode: RealtimeCaptionWindowMode
        let privacyModeEnabled: Bool
        let notchSize: CGSize
        @Binding var targetScreenHasBuiltInNotch: Bool

        func makeNSView(context _: Context) -> NSView {
            NSView()
        }

        func updateNSView(_ view: NSView, context _: Context) {
            Task { @MainActor in
                guard let window = view.window else { return }

                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.backgroundColor = .clear
                window.isOpaque = false
                window.hasShadow = false
                window.sharingType = privacyModeEnabled ? .none : .readOnly

                switch mode {
                case .floating:
                    configureFloating(window)
                case .notch:
                    configureNotch(window)
                }
                syncTargetScreenState(window)
            }
        }

        private func configureFloating(_ window: NSWindow) {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isMovableByWindowBackground = true
            window.styleMask.insert(.resizable)
            window.minSize = NSSize(width: 420, height: 120)
            keepWindowVisible(window)
        }

        private func configureNotch(_ window: NSWindow) {
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isMovableByWindowBackground = false
            window.styleMask.remove(.resizable)
            window.minSize = NSSize(width: notchSize.width, height: notchSize.height)
            positionNotchWindow(window)
        }

        private func keepWindowVisible(_ window: NSWindow) {
            guard let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame else { return }

            let inset: CGFloat = 16
            var frame = window.frame
            let maximumWidth = max(window.minSize.width, visibleFrame.width - inset * 2)
            let maximumHeight = max(window.minSize.height, visibleFrame.height - inset * 2)
            frame.size.width = min(max(frame.width, window.minSize.width), maximumWidth)
            frame.size.height = min(max(frame.height, window.minSize.height), maximumHeight)
            frame.origin.x = min(max(frame.origin.x, visibleFrame.minX + inset), visibleFrame.maxX - frame.width - inset)
            frame.origin.y = min(max(frame.origin.y, visibleFrame.minY + inset), visibleFrame.maxY - frame.height - inset)

            if frame != window.frame {
                window.setFrame(frame, display: true)
            }
        }

        private func positionNotchWindow(_ window: NSWindow) {
            guard let screen = window.screen ?? NSScreen.main else { return }
            let isCompact = notchSize == RealtimeNotchCaptionLayout.compactSize

            let frame = NSRect(
                x: RealtimeNotchCaptionLayout.originX(in: screen.frame, isCompact: isCompact),
                y: (screen.frame.maxY - notchSize.height).rounded(),
                width: notchSize.width,
                height: notchSize.height
            )
            if window.frame != frame {
                window.setFrame(frame, display: true)
            }
        }

        private func syncTargetScreenState(_ window: NSWindow) {
            let hasBuiltInNotch = mode == .notch && RealtimeNotchDisplay.hasBuiltInDisplayNotch(window.screen ?? NSScreen.main)
            if targetScreenHasBuiltInNotch != hasBuiltInNotch {
                targetScreenHasBuiltInNotch = hasBuiltInNotch
            }
        }
    }

    struct RealtimeFloatingCaptionModeButton: View {
        @ObservedObject var store: RealtimeSessionStore
        @ObservedObject var preferences: AppPreferences
        @Binding var isCaptionAppearancePresented: Bool

        var body: some View {
            RealtimeCaptionModeMenu(store: store) {
                isCaptionAppearancePresented = true
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .tint(.white)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background {
                Capsule()
                    .fill(Color.black.opacity(0.42))
            }
            .overlay {
                Capsule()
                    .stroke(Color.white.opacity(0.22), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 2)
            .popover(isPresented: $isCaptionAppearancePresented) {
                RealtimeCaptionAppearanceEditor(
                    preferences: preferences,
                    mode: store.resolvedCaptionDisplayMode
                )
                .frame(width: 380, height: 560)
            }
        }
    }

    /// Round hover controls shared by the floating and notch caption windows.
    @MainActor
    enum RealtimeCaptionWindowControls {
        static func icon(_ systemName: String) -> some View {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(Color.black.opacity(0.42))
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 2)
        }

        static func button(
            _ systemName: String,
            help: LocalizedStringKey,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                icon(systemName)
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(Text(help))
        }

        /// Start, pause or resume; `help` is shown verbatim.
        static func recognitionButton(
            store: RealtimeSessionStore,
            help: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                icon(recognitionSymbol(store))
            }
            .buttonStyle(.plain)
            .disabled(store.isStarting || store.isStopping || (!store.isRunning && !store.hasRequiredLanguageSelection))
            .help(help)
            .accessibilityLabel(Text(recognitionLabel(store)))
        }

        private static func recognitionSymbol(_ store: RealtimeSessionStore) -> String {
            if store.isStarting || store.isStopping {
                return "hourglass"
            }
            return store.isRunning && !store.isPaused ? "pause.fill" : "play.fill"
        }

        static func recognitionLabel(_ store: RealtimeSessionStore) -> String {
            if store.isStopping {
                return String(localized: "Stopping recognition")
            }
            if store.isRunning {
                return store.isPaused ? String(localized: "Resume recognition") : String(localized: "Pause recognition")
            }
            return String(localized: "Start recognition")
        }
    }
#endif
