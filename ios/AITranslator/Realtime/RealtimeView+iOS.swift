#if os(iOS)
    import AVFoundation
    import AVKit
    import Combine
    import ReplayKit
    import ShareCore
    import Speech
    import SwiftUI
    import TipKit
    import Translation
    import UIKit

    struct RealtimeView: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.openURL) private var openURL
        @Environment(\.scenePhase) private var scenePhase
        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject private var store: RealtimeSessionStore
        @ObservedObject private var controlModel: RealtimeControlModel
        @StateObject private var pictureInPicture: RealtimePictureInPictureController
        @StateObject private var liveActivity: RealtimeLiveActivityController
        private let onShowSidebarTap: (() -> Void)?
        private let onHistoryTap: (() -> Void)?
        /// Set when presented full screen from Home; adds a Close button.
        private let onDismiss: (() -> Void)?
        @State private var isSettingsPresented = false
        @State private var isPaywallPresented = false
        @State private var settingsPath: [RealtimeSettingsRoute] = []
        @State private var settingsDetent: PresentationDetent = .medium
        @State private var showsSwapUnsupportedAlert = false
        @State private var isSourceLanguagePickerPresented = false
        @State private var isTargetLanguagePickerPresented = false
        @State private var controlDockHeight: CGFloat = 0
        private let cohereTranscribeTip = CohereTranscribeTip()
        private let voiceIsolationTip = VoiceIsolationTip()
        @State private var cohereDownload: RecognitionModelDownloadStatus?
        @State private var switchesToCohereAfterSession = false
        @State private var translationPack: TranslationPackState = .ready
        @State private var translationPackDownloadConfiguration: TranslationSession.Configuration?

        /// Apple Translate language pack readiness, checked before Start so a missing pack is
        /// downloaded up front instead of failing the start and offering a download afterwards.
        private enum TranslationPackState: Equatable {
            /// Installed, or no Apple Translate pack is needed for the current settings.
            case ready
            case needsDownload
            /// Waiting on the system download prompt.
            case downloading
            /// iOS keeps downloading after its prompt is dismissed while `LanguageAvailability`
            /// still reports `.supported`, so this state polls until the pack is installed.
            case downloadingInBackground
            case unsupported
        }

        private enum RealtimeSettingsRoute: Hashable {
            case recognitionModels
            case captionAppearance
        }

        private enum RealtimeTargetSelection: Hashable {
            case transcriptionOnly
            case language(TargetLanguageOption)
        }

        init(
            store: RealtimeSessionStore,
            controlModel: RealtimeControlModel,
            onShowSidebarTap: (() -> Void)? = nil,
            onHistoryTap: (() -> Void)? = nil,
            onDismiss: (() -> Void)? = nil
        ) {
            _store = ObservedObject(wrappedValue: store)
            _controlModel = ObservedObject(wrappedValue: controlModel)
            _pictureInPicture = StateObject(wrappedValue: RealtimePictureInPictureController(store: store))
            _liveActivity = StateObject(wrappedValue: RealtimeLiveActivityController(store: store))
            self.onShowSidebarTap = onShowSidebarTap
            self.onHistoryTap = onHistoryTap
            self.onDismiss = onDismiss
        }

        @ThemeColors private var colors: AppColorPalette

        var body: some View {
            captionPane
                .background {
                    // PiP can only start from an attached layer, and attaching it on Start loses the race
                    // against someone who leaves the app right away.
                    if preferences.realtimePictureInPictureEnabled {
                        RealtimePictureInPictureSourceView(controller: pictureInPicture)
                            .accessibilityHidden(true)
                    }
                }
                .translationTask(store.appleTranslationDownloadConfiguration) { session in
                    await store.prepareAppleTranslationLanguageDownload(using: session)
                }
                .translationTask(translationPackDownloadConfiguration) { session in
                    await downloadTranslationPack(using: session)
                }
                .task(id: translationPackKey) {
                    await refreshTranslationPack()
                }
                .task(id: translationPack) {
                    // Catches a download that finishes in the background or from Settings.
                    guard translationPack == .needsDownload || translationPack == .downloadingInBackground else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        await refreshTranslationPack()
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    controlDock
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlDockHeight = $0 }
                }
                .background(colors.background.ignoresSafeArea())
                .overlay(alignment: .topLeading) {
                    BroadcastPickerLauncher(trigger: $controlModel.broadcastPickerTrigger)
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .accessibilityHidden(true)
                }
                .navigationTitle("Realtime")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbar { realtimeToolbar }
                .sheet(isPresented: $isSettingsPresented) {
                    settingsSheet
                }
                .sheet(isPresented: Binding(
                    get: { isPaywallPresented && !isSettingsPresented },
                    set: { isPaywallPresented = $0 }
                )) {
                    PaywallView(context: .featureLocked(.realtime))
                }
                .onChange(of: controlModel.opensRecognitionModels, initial: true) { _, opens in
                    guard opens else { return }
                    controlModel.opensRecognitionModels = false
                    presentSettings(.recognitionModels)
                }
                .onAppear(perform: repairSameLanguageDirection)
                .onChange(of: isSessionActive) { _, isActive in
                    guard !isActive, switchesToCohereAfterSession else { return }
                    switchesToCohereAfterSession = false
                    useCohereTranscribe()
                }
                .task(id: cohereTranscribeTipKey) {
                    CohereTranscribeTip.updateEligibility(
                        source: preferences.realtimeSourceLanguage,
                        modelID: preferences.realtimeRecognitionModelID,
                        usesCloudModel: usesGeminiLive
                    )
                }
                .task(id: recognitionModelPrewarmKey) {
                    guard scenePhase == .active else { return }
                    await store.prewarmRecognitionModel()
                }
                .alert(
                    store.startFailureAlert?.title ?? "Realtime Failed",
                    isPresented: startFailureAlertPresentedBinding
                ) {
                    if store.startFailureAlert?.offersAppleTranslationDownload == true {
                        Button("Download") {
                            store.dismissStartFailureAlert()
                            store.allowAppleTranslationDownloadOnNextStart()
                            controlModel.sessionButtonTapped(store: store, preferences: preferences)
                        }
                    }
                    Button("OK", role: .cancel) {
                        store.dismissStartFailureAlert()
                    }
                } message: {
                    Text(store.startFailureAlert?.message ?? "")
                }
                .alert(
                    controlModel.startBlockedAlert?.title ?? "Cannot Start Realtime",
                    isPresented: startBlockedAlertPresentedBinding
                ) {
                    if controlModel.startBlockedAlert?.opensAppSettings == true {
                        Button("Open Settings") {
                            openAppSettings()
                            controlModel.startBlockedAlert = nil
                        }
                    }
                    Button("OK", role: .cancel) {
                        controlModel.startBlockedAlert = nil
                    }
                } message: {
                    Text(controlModel.startBlockedAlert?.message ?? "")
                }
        }

        @ToolbarContentBuilder
        private var realtimeToolbar: some ToolbarContent {
            if let onDismiss {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "chevron.down", action: onDismiss)
                        .tint(.primary)
                        .accessibilityIdentifier("realtime_close_button")
                }
            }
            if let onShowSidebarTap {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Show Sidebar", systemImage: "sidebar.left", action: onShowSidebarTap)
                        .accessibilityIdentifier("ipad_show_sidebar_button")
                }
            }
            if let onHistoryTap {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Realtime History", systemImage: "clock.arrow.circlepath", action: onHistoryTap)
                        .tint(.primary)
                        .accessibilityIdentifier("realtime_history_button")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if store.inputSource == .microphone && store.isRunning {
                    Button("Microphone Mode", systemImage: "mic") {
                        voiceIsolationTip.invalidate(reason: .actionPerformed)
                        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("realtime_microphone_mode_button")
                    .popoverTip(voiceIsolationTip) { action in
                        guard action.id == VoiceIsolationTip.openMicrophoneModesActionID else { return }
                        voiceIsolationTip.invalidate(reason: .actionPerformed)
                        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                    }
                    .task {
                        VoiceIsolationTip.updateEligibility()
                    }
                }
                RealtimeCaptionModeMenu(store: store) {
                    presentSettings(.captionAppearance)
                }
                .tint(.primary)
                Button("Realtime Options", systemImage: "slider.horizontal.3") {
                    presentSettings(nil)
                }
                .tint(.primary)
                .accessibilityIdentifier("realtime_options_button")
            }
        }

        /// Opens the options sheet, pushed to `route` at full height, or at its root at medium height.
        private func presentSettings(_ route: RealtimeSettingsRoute?) {
            settingsPath = route.map { [$0] } ?? []
            settingsDetent = route == nil ? .medium : .large
            isSettingsPresented = true
        }

        /// Downloads Cohere from the tip in place, with progress above the dock, then switches to it.
        private func tryCohereTranscribe() {
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            cohereDownload = RecognitionModelDownloadStatus()
            Task {
                let progress = Task {
                    while !Task.isCancelled {
                        if let status = await RecognitionModelStore.shared.downloadStatus(for: model), status.isActive {
                            cohereDownload = status
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                defer { progress.cancel() }
                do {
                    if !(await RecognitionModelStore.shared.isModelCached(model)) {
                        try await RecognitionModelStore.shared.downloadModel(model)
                    }
                    progress.cancel()
                    cohereDownload = nil
                    cohereTranscribeTip.invalidate(reason: .actionPerformed)
                    if isSessionActive {
                        switchesToCohereAfterSession = true
                    } else {
                        useCohereTranscribe()
                    }
                } catch {
                    progress.cancel()
                    let status = await RecognitionModelStore.shared.downloadStatus(for: model)
                    cohereDownload = status?.phase == .failed ? status : nil
                }
            }
        }

        private func useCohereTranscribe() {
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            guard model.supports(sourceLanguage: preferences.realtimeSourceLanguage) else { return }
            preferences.setRealtimeRecognitionModelID(model.id)
        }

        // MARK: - Control Dock

        private static let dockHeight: CGFloat = 56

        private var isSessionActive: Bool {
            store.isRunning || controlModel.isStartingRealtimeSession || store.isStopping
        }

        private var isSessionTransitioning: Bool {
            controlModel.isHandlingSessionTap || controlModel.isStartingRealtimeSession || store.isStopping
        }

        /// Bottom dock within thumb reach: one capsule on the left, the session control on the right.
        /// The capsule answers "what will be translated" while idle, then turns into a live readout of
        /// "what is happening" once a session starts, so the eye never has to leave this spot.
        private var controlDock: some View {
            VStack(spacing: 0) {
                if let cohereDownload, cohereDownload.isActive {
                    cohereDownloadRow(cohereDownload)
                } else if let message = cohereDownload?.errorMessage, !isSessionActive {
                    dockHint(message, systemImage: "exclamationmark.circle.fill", color: .orange)
                } else if shouldShowSetupHint, !isSessionActive {
                    dockHint(languageSelectionStatusText, systemImage: "exclamationmark.circle.fill", color: .orange)
                } else if let hint = translationPackHint, !isSessionActive {
                    dockHint(
                        hint,
                        systemImage: translationPackHintSystemImage,
                        color: translationPack == .unsupported ? .orange : colors.textSecondary
                    )
                }

                if store.isRunning, store.inputSource == .microphone {
                    RealtimeFaintSpeechHint(level: store.inputLevel, isActive: !store.isPaused, color: .orange)
                }

                dockRow
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .animation(.snappy, value: shouldShowSetupHint)
            .animation(.snappy, value: translationPack)
            .animation(.snappy, value: cohereDownload?.phase)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: isSessionActive)
            .animation(.snappy, value: store.isPaused)
            .animation(.snappy, value: store.autoPauseDeadline)
            .sensoryFeedback(trigger: store.isRunning) { _, isRunning in
                isRunning ? .start : .stop
            }
        }

        private func dockHint(_ text: String, systemImage: String, color: Color) -> some View {
            Label(text, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 10)
                .transition(.opacity)
        }

        private func cohereDownloadRow(_ status: RecognitionModelDownloadStatus) -> some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(RecognitionModelDescriptor.cohereTranscribe2Nano.title)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if status.phase != .preparing {
                            Text(status.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: status.fractionCompleted))
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(colors.textSecondary)
                    ProgressView(value: status.fractionCompleted)
                        .tint(colors.accent)
                }
                .accessibilityElement(children: .combine)

                Button("Cancel", systemImage: "xmark.circle.fill") {
                    Task { await RecognitionModelStore.shared.cancelDownload(.cohereTranscribe2Nano) }
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(colors.textSecondary)
                .buttonStyle(.plain)
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .tlingoGlassCapsule(tint: dockCapsuleTint)
            .padding(.bottom, 10)
            .transition(.opacity)
            .animation(.default, value: status.fractionCompleted)
        }

        private var dockRow: some View {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        if isSessionActive {
                            liveStatusCapsule
                                .transition(.blurReplace)
                        } else {
                            languageCapsule
                                .transition(.blurReplace)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.dockHeight)
                    .tlingoGlassCapsule(tint: dockCapsuleTint)

                    sessionControlButton
                }
            }
        }

        private var dockCapsuleTint: Color {
            colors.cardBackground.opacity(colorScheme == .dark ? 0.12 : 0.40)
        }

        /// Source and target share one capsule so the pair reads as a single direction, not two settings.
        private var languageCapsule: some View {
            HStack(spacing: 0) {
                sourceLanguageMenu
                swapLanguagesButton
                targetLanguageMenu
            }
            .padding(.horizontal, 4)
        }

        /// Languages are locked while running, so the capsule shows level, status, and pause instead.
        private var liveStatusCapsule: some View {
            HStack(spacing: 12) {
                RealtimeInputLevelIndicator(
                    level: store.inputLevel,
                    isActive: store.isRunning && !store.isPaused,
                    tint: store.isPaused ? colors.textSecondary : colors.accent,
                    barWidth: 3,
                    maxHeight: 22
                )

                VStack(alignment: .leading, spacing: 1) {
                    Group {
                        if let modelTitle = store.loadingRecognitionModelTitle {
                            RealtimeModelLoadingStatusText(modelTitle: modelTitle)
                        } else {
                            Text(store.statusText)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.textPrimary)
                    .contentTransition(.opacity)
                    if let modelLoad = store.recognitionModelLoad {
                        RealtimeModelLoadProgressView(
                            progress: modelLoad,
                            tint: colors.accent,
                            secondaryColor: colors.textSecondary
                        )
                    } else if let deadline = store.autoPauseDeadline {
                        Text("Pausing in \(Text(timerInterval: min(Date.now, deadline) ... deadline, countsDown: true))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .monospacedDigit()
                    } else {
                        HStack(spacing: 3) {
                            Text(sourceLanguageDisplayName)
                            if preferences.realtimeTranslationProvider.performsTranslation {
                                Text(verbatim: "→")
                                    .fixedSize()
                                Text(targetLanguageDisplayName)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(colors.textSecondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                HStack(spacing: 0) {
                    if store.isRunning {
                        RealtimeLatencyInfoButton(
                            latency: store.latency,
                            performsTranslation: preferences.realtimeTranslationProvider.performsTranslation
                        )
                        .transition(.scale.combined(with: .opacity))
                    }
                    if store.isRunning, store.inputSource != .iphoneAudio {
                        pauseButton
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
        }

        private var recognitionModelPrewarmKey: String {
            "\(preferences.realtimeRecognitionModelID)|\(store.inputSource.rawValue)|\(scenePhase == .active)|\(usesGeminiLive)"
        }

        private var pauseButton: some View {
            Button {
                RealtimeLog.log(
                    "session",
                    "pause button tapped running=\(store.isRunning) paused=\(store.isPaused) stopping=\(store.isStopping)"
                )
                store.togglePaused()
            } label: {
                Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(colors.textPrimary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .background(colors.textPrimary.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!controlModel.isPauseEnabled(for: store))
            .accessibilityLabel(store.isPaused ? "Resume" : "Pause")
            .accessibilityIdentifier("realtime_pause_button")
            .sensoryFeedback(.selection, trigger: store.isPaused)
        }

        /// Start and stop stay in the same spot; a spinner replaces the glyph while the session
        /// starts or saves, instead of dimming the whole screen.
        private var sessionControlButton: some View {
            Button {
                RealtimeLog.log(
                    "session",
                    """
                    session button tapped running=\(store.isRunning) starting=\(controlModel.isStartingRealtimeSession) \
                    stopping=\(store.isStopping) pending=\(controlModel.isHandlingSessionTap) pack=\(translationPack)
                    """
                )
                if !store.isRunning, translationPack == .needsDownload {
                    requestTranslationPackDownload()
                    return
                }
                controlModel.sessionButtonTapped(store: store, preferences: preferences)
            } label: {
                ZStack {
                    if isSessionTransitioning || isTranslationPackDownloading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: sessionControlSystemImage)
                            .font(.system(size: 22, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .foregroundStyle(.white)
                .frame(width: Self.dockHeight, height: Self.dockHeight)
                .tlingoGlassCircle(
                    tint: sessionControlTint,
                    interactive: true
                )
            }
            .buttonStyle(.plain)
            .disabled(isSessionTransitioning || (!store.isRunning && !canStartWithTranslationPack))
            .accessibilityLabel(sessionControlAccessibilityLabel)
            .accessibilityIdentifier("realtime_session_control_button")
        }

        private var sessionControlSystemImage: String {
            if store.isRunning {
                return "stop.fill"
            }
            if translationPack == .needsDownload {
                return "arrow.down"
            }
            return store.inputSource == .microphone ? "mic.fill" : "play.fill"
        }

        private var sessionControlAccessibilityLabel: LocalizedStringKey {
            if !store.isRunning, translationPack == .needsDownload {
                return "Download Languages"
            }
            return controlModel.startButtonTitle(for: store)
        }

        private var sessionControlTint: Color {
            let tint = store.isRunning || store.isStopping ? colors.error : colors.accent
            let isDimmed = isSessionTransitioning || (!store.isRunning && !canStartWithTranslationPack)
            return isDimmed ? tint.opacity(0.7) : tint
        }

        // MARK: - Apple Translate Language Pack

        private var translationPackKey: String {
            [
                preferences.realtimeSourceLanguage.rawValue,
                preferences.realtimeTargetLanguage.rawValue,
                preferences.realtimeTranslationProvider.rawValue,
                "\(scenePhase == .active)",
            ].joined(separator: "|")
        }

        private var translationPackStrategy: AppleTranslationAvailabilityStrategy {
            preferences.realtimeTranslationProvider == .appleTranslationRealtime ? .lowLatency : .automatic
        }

        private var isTranslationPackDownloading: Bool {
            !store.isRunning && (translationPack == .downloading || translationPack == .downloadingInBackground)
        }

        /// Start stays enabled for a missing pack because that tap downloads it.
        private var canStartWithTranslationPack: Bool {
            translationPack == .ready || translationPack == .needsDownload
        }

        private var translationPackHint: String? {
            switch translationPack {
            case .ready:
                nil
            case .needsDownload:
                String(
                    localized: "Download \(sourceLanguageDisplayName) and \(targetLanguageDisplayName) for Apple Translate to start."
                )
            case .downloading:
                String(localized: "Tap Download in the iOS prompt.")
            case .downloadingInBackground:
                String(localized: "iOS is downloading these languages. Realtime starts when they are ready.")
            case .unsupported:
                String(
                    localized: "Apple Translate does not support \(sourceLanguageDisplayName) to \(targetLanguageDisplayName). Pick another pair."
                )
            }
        }

        private var translationPackHintSystemImage: String {
            switch translationPack {
            case .unsupported: "exclamationmark.circle.fill"
            case .downloading, .downloadingInBackground: "arrow.down.circle"
            default: "arrow.down.circle.fill"
            }
        }

        private func refreshTranslationPack() async {
            guard scenePhase == .active, !store.isRunning,
                  preferences.realtimeTranslationProvider.usesAppleTextTranslation,
                  !LanguageDirectionSwap.isSameLanguage(
                      source: preferences.realtimeSourceLanguage,
                      target: preferences.realtimeTargetLanguage
                  ),
                  let source = preferences.realtimeSourceLanguage.localeLanguage,
                  AppleTranslationService.shared.isAvailable
            else {
                translationPack = .ready
                return
            }
            // Unknown statuses fall back to the start preflight, which reports its own errors.
            let status = try? await AppleTranslationService.shared.languageAvailabilityStatus(
                source: source,
                target: preferences.realtimeTargetLanguage.localeLanguage,
                strategy: translationPackStrategy
            )
            guard !Task.isCancelled else { return }
            switch status {
            case .supported:
                // Keep showing the download while iOS finishes it, and never interrupt a prompt.
                if translationPack != .downloadingInBackground, translationPack != .downloading {
                    translationPack = .needsDownload
                }
            case .unsupported:
                translationPack = .unsupported
            default:
                translationPack = .ready
            }
        }

        private func requestTranslationPackDownload() {
            guard let source = preferences.realtimeSourceLanguage.localeLanguage else { return }
            let target = preferences.realtimeTargetLanguage.localeLanguage
            var configuration: TranslationSession.Configuration = if #available(iOS 26.4, *),
                                                                     translationPackStrategy == .lowLatency
            {
                .init(source: source, target: target, preferredStrategy: .lowLatency)
            } else {
                .init(source: source, target: target)
            }
            // An unchanged configuration does not re-run the task; invalidate it to show the prompt again.
            if var previous = translationPackDownloadConfiguration,
               previous.source == configuration.source,
               previous.target == configuration.target
            {
                previous.invalidate()
                configuration = previous
            }
            RealtimeLog.log("session", "apple translate pack download requested strategy=\(translationPackStrategy)")
            translationPack = .downloading
            translationPackDownloadConfiguration = configuration
        }

        private func downloadTranslationPack(using session: TranslationSession) async {
            guard translationPack == .downloading else { return }
            do {
                try await session.prepareTranslation()
                RealtimeLog.log("session", "apple translate pack download prepared")
            } catch {
                // Includes a cancelled prompt; leave Download available to try again.
                RealtimeLog.log("session", "apple translate pack download failed error=\(error)")
                translationPack = .needsDownload
                await refreshTranslationPack()
                return
            }
            translationPack = .downloadingInBackground
            await refreshTranslationPack()
            if translationPack == .downloadingInBackground {
                RealtimeLog.log("session", "apple translate pack still downloading in background")
            }
        }

        private var sourceLanguageMenu: some View {
            Button {
                isSourceLanguagePickerPresented = true
            } label: {
                languageMenuLabel(
                    sourceLanguageDisplayName,
                    isMissing: preferences.realtimeSourceLanguage == .auto
                )
            }
            .buttonStyle(.plain)
            .disabled(store.isRunning)
            .accessibilityLabel("Source Language")
            .accessibilityValue(sourceLanguageDisplayName)
            .accessibilityIdentifier("realtime_source_language_menu")
            .sheet(isPresented: $isSourceLanguagePickerPresented) {
                LanguagePickerView(
                    selectedCode: realtimeSourceLanguageCodeBinding,
                    isPresented: $isSourceLanguagePickerPresented,
                    rows: realtimeSourceLanguageRows,
                    title: String(localized: "Select Source Language")
                )
                .presentationDetents([.medium, .large])
            }
        }

        private var targetLanguageMenu: some View {
            Button {
                isTargetLanguagePickerPresented = true
            } label: {
                languageMenuLabel(
                    targetLanguageDisplayName,
                    isMissing: preferences.realtimeTranslationProvider.performsTranslation &&
                        preferences.realtimeTargetLanguage == .appLanguage
                )
            }
            .buttonStyle(.plain)
            .disabled(targetLanguageSelectionDisabled)
            .accessibilityLabel("Target Language")
            .accessibilityValue(targetLanguageDisplayName)
            .accessibilityIdentifier("realtime_target_language_menu")
            .sheet(isPresented: $isTargetLanguagePickerPresented) {
                LanguagePickerView(
                    selectedCode: realtimeTargetCodeBinding,
                    isPresented: $isTargetLanguagePickerPresented,
                    rows: realtimeTargetLanguageRows,
                    title: String(localized: "Select Target Language")
                )
                .presentationDetents([.medium, .large])
            }
        }

        private static let transcriptionOnlyRowID = "transcription-only"

        private var realtimeSourceLanguageRows: [LanguageRow] {
            let unsupported = unsupportedRealtimeSourceLanguageOptions
            return SourceLanguageOption.realtimeSelectionOptions.map {
                LanguageRow(
                    source: $0,
                    disabledReason: unsupported.contains($0) ?
                        String(localized: "Not supported by selected recognition model") :
                        nil
                )
            }
        }

        private var realtimeTargetLanguageRows: [LanguageRow] {
            let transcriptionOnly = RealtimeTranslationProvider.transcriptionOnly
            let transcriptionRow = LanguageRow(
                id: Self.transcriptionOnlyRowID,
                primaryLabel: transcriptionOnly.title,
                secondaryLabel: String(localized: "Show captions without translation"),
                isDisabled: store.isRunning
            )
            return [transcriptionRow] + TargetLanguageOption.realtimeSelectionOptions.map {
                LanguageRow(
                    target: $0,
                    isDisabled: LanguageDirectionSwap.isSameLanguage(
                        source: preferences.realtimeSourceLanguage,
                        target: $0
                    )
                )
            }
        }

        private var realtimeSourceLanguageCodeBinding: Binding<String> {
            Binding(
                get: { preferences.realtimeSourceLanguage.rawValue },
                set: { code in
                    guard let option = SourceLanguageOption(rawValue: code),
                          option != preferences.realtimeSourceLanguage
                    else { return }
                    realtimeSourceLanguageBinding.wrappedValue = option
                }
            )
        }

        private var realtimeTargetCodeBinding: Binding<String> {
            Binding(
                get: {
                    switch realtimeTargetSelectionBinding.wrappedValue {
                    case .transcriptionOnly: Self.transcriptionOnlyRowID
                    case let .language(option): option.rawValue
                    }
                },
                set: { code in
                    if code == Self.transcriptionOnlyRowID {
                        realtimeTargetSelectionBinding.wrappedValue = .transcriptionOnly
                    } else if let option = TargetLanguageOption(rawValue: code) {
                        realtimeTargetSelectionBinding.wrappedValue = .language(option)
                    }
                }
            )
        }

        private func languageMenuLabel(_ title: String, isMissing: Bool) -> some View {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(colors.textSecondary)
            }
            .foregroundStyle(isMissing ? Color.orange : colors.textPrimary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }

        private var swapLanguagesButton: some View {
            Button(action: swapLanguages) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canSwapLanguages ? colors.textPrimary : colors.textSecondary)
                    .frame(width: 40, height: 40)
                    .background(colors.textPrimary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSwapLanguages && !isSwapBlockedByRecognitionModel)
            .sensoryFeedback(.selection, trigger: preferences.realtimeSourceLanguage)
            .accessibilityLabel("Swap languages")
            .accessibilityIdentifier("realtime_swap_languages_button")
            .alert("Can't Swap Languages", isPresented: $showsSwapUnsupportedAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The selected recognition model doesn't support the new source language. Choose another model in Settings.")
            }
        }

        private var sourceLanguageDisplayName: String {
            preferences.realtimeSourceLanguage == .auto
                ? String(localized: "Source")
                : preferences.realtimeSourceLanguage.primaryLabel
        }

        private var targetLanguageDisplayName: String {
            guard preferences.realtimeTranslationProvider.performsTranslation else {
                return RealtimeTranslationProvider.transcriptionOnly.title
            }
            return preferences.realtimeTargetLanguage == .appLanguage
                ? String(localized: "Target")
                : preferences.realtimeTargetLanguage.primaryLabel
        }

        private var targetLanguageSelectionDisabled: Bool {
            store.isRunning && preferences.realtimeTranslationProvider == .transcriptionOnly
        }

        private var canSwapLanguages: Bool {
            guard !store.isRunning,
                  preferences.realtimeTranslationProvider.performsTranslation,
                  preferences.realtimeSourceLanguage != .auto,
                  preferences.realtimeTargetLanguage != .appLanguage
            else {
                return false
            }
            let swapped = LanguageDirectionSwap.swapped(
                source: preferences.realtimeSourceLanguage,
                target: preferences.realtimeTargetLanguage
            )
            return SourceLanguageOption.realtimeSelectionOptions.contains(swapped.source) &&
                TargetLanguageOption.realtimeSelectionOptions.contains(swapped.target) &&
                !unsupportedRealtimeSourceLanguageOptions.contains(swapped.source)
        }

        private var isSwapBlockedByRecognitionModel: Bool {
            guard !store.isRunning,
                  preferences.realtimeTranslationProvider.performsTranslation,
                  preferences.realtimeSourceLanguage != .auto,
                  preferences.realtimeTargetLanguage != .appLanguage,
                  let swappedSource = SourceLanguageOption(rawValue: preferences.realtimeTargetLanguage.rawValue)
            else {
                return false
            }
            return unsupportedRealtimeSourceLanguageOptions.contains(swappedSource)
        }

        private func swapLanguages() {
            if isSwapBlockedByRecognitionModel {
                showsSwapUnsupportedAlert = true
                return
            }
            guard canSwapLanguages else { return }
            let swapped = LanguageDirectionSwap.swapped(
                source: preferences.realtimeSourceLanguage,
                target: preferences.realtimeTargetLanguage
            )
            preferences.setRealtimeSourceLanguage(swapped.source)
            preferences.setRealtimeTargetLanguage(swapped.target)
            store.languageSelectionDidChange()
        }

        /// Older settings could pair a language with itself (English → English (US)); pick a real target.
        private func repairSameLanguageDirection() {
            let source = preferences.realtimeSourceLanguage
            guard !store.isRunning,
                  LanguageDirectionSwap.isSameLanguage(source: source, target: preferences.realtimeTargetLanguage)
            else { return }
            let replacement = TargetLanguageOption.matchCandidates.first {
                TargetLanguageOption.realtimeSelectionOptions.contains($0)
                    && !LanguageDirectionSwap.isSameLanguage(source: source, target: $0)
            } ?? .appLanguage
            preferences.setRealtimeTargetLanguage(replacement)
            store.languageSelectionDidChange()
        }

        private func selectTranscriptionOnly() {
            preferences.setRealtimeTranslationProvider(.transcriptionOnly)
            store.languageSelectionDidChange()
        }

        private func selectTargetLanguage(_ option: TargetLanguageOption) {
            preferences.setRealtimeTargetLanguage(option)
            if preferences.realtimeTranslationProvider == .transcriptionOnly {
                preferences.setRealtimeTranslationProvider(.appleTranslator)
            }
            store.languageSelectionDidChange()
        }

        private var languageSelectionStatusText: String {
            controlModel.languageSelectionStatusText(preferences: preferences)
        }

        private var shouldShowSetupHint: Bool {
            !store.hasRequiredLanguageSelection
        }

        private var unsupportedRealtimeSourceLanguageOptions: Set<SourceLanguageOption> {
            let model = RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
            return Set(SourceLanguageOption.realtimeSelectionOptions.filter { !model.supports(sourceLanguage: $0) })
        }

        private var captionPane: some View {
            let lines = store.captionLines

            // Extends under the navigation bar and control dock; their heights become content insets
            // so captions scroll beneath both while the latest line stays above the dock.
            return ZStack {
                Group {
                    if store.splitsSourceAndTranslationCaptions {
                        RealtimeSideBySideCaptionView(
                            lines: lines,
                            style: sideBySideCaptionStyle,
                            bottomAccessoryHeight: controlDockHeight
                        )
                    } else {
                        RealtimeCaptionTextView(
                            lines: lines,
                            style: captionStyle,
                            bottomAccessoryHeight: controlDockHeight,
                            revision: store.captionRevision
                        )
                    }
                }
                .ignoresSafeArea(.container, edges: .vertical)

                if store.splitsSourceAndTranslationCaptions, !lines.isEmpty {
                    Rectangle()
                        .fill(colors.divider)
                        .frame(width: 1)
                        .allowsHitTesting(false)
                }

                if lines.isEmpty {
                    if store.isRunning {
                        ContentUnavailableView {
                            VStack(spacing: 16) {
                                RealtimeInputLevelIndicator(
                                    level: store.inputLevel,
                                    isActive: !store.isPaused,
                                    tint: colors.accent
                                )
                                Text(RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: true))
                            }
                        }
                    } else {
                        VStack(spacing: TLingoSpacing.md) {
                            ContentUnavailableView {
                                Label("Start Realtime Translation", systemImage: "captions.bubble")
                            } description: {
                                Text(emptyStateDescription)
                            } actions: {
                                emptyStateOptions
                            }
                            .fixedSize(horizontal: false, vertical: true)

                            if cohereDownload?.isActive != true {
                                TipView(cohereTranscribeTip, arrowEdge: .top) { action in
                                    guard action.id == CohereTranscribeTip.downloadActionID else { return }
                                    tryCohereTranscribe()
                                }
                                .tipBackground(colors.cardBackground)
                                .frame(maxWidth: 320)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(preferences.realtimeCaptionAppearance.captionBackgroundColor(fallback: colors.background))
        }

        private var emptyStateDescription: LocalizedStringKey {
            switch store.inputSource {
            case .iphoneAudio:
                "Captures sound playing on your iPhone. Great for videos and podcasts."
            case .microphone, .appleWatch:
                "Captures audio from your microphone. Great for travel."
            }
        }

        private var emptyStateOptions: some View {
            VStack(spacing: TLingoSpacing.md) {
                if RealtimeAudioInputSource.allCases.count > 1 {
                    Picker("Input", selection: inputSourceBinding) {
                        ForEach(RealtimeAudioInputSource.allCases) { source in
                            Text(source.title)
                                .tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                VStack(spacing: 0) {
                    // Model choice needs download and language checks, so it opens the model list.
                    if usesGeminiLive {
                        emptyStateOptionRow("Recognition", value: recognitionModelTitle) {
                            RecognitionLockedInfoButton()
                        }
                    } else {
                        Button {
                            presentSettings(.recognitionModels)
                        } label: {
                            emptyStateOptionRow("Recognition", value: recognitionModelTitle) {
                                emptyStateChevron
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Divider()

                    // A menu-style Picker swallows the next tap after a selection (the play button
                    // ignored its first tap), and its chevron can't match the row above.
                    Menu {
                        Picker("Translator", selection: translationProviderBinding) {
                            ForEach(store.inputSource.supportedTranslationProviders) { provider in
                                translationProviderLabel(provider)
                                    .tag(provider)
                            }
                        }
                    } label: {
                        emptyStateOptionRow("Translator", value: preferences.realtimeTranslationProvider.title) {
                            emptyStateChevron
                        }
                    }
                    .menuOrder(.fixed)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, TLingoSpacing.md)
                .background(
                    RoundedRectangle(cornerRadius: TLingoRadius.medium, style: .continuous)
                        .fill(colors.cardBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: TLingoRadius.medium, style: .continuous)
                                .stroke(colors.divider, lineWidth: 1)
                        )
                )
            }
            .frame(width: 320)
        }

        private var emptyStateChevron: some View {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
        }

        private func emptyStateOptionRow(
            _ title: LocalizedStringKey,
            value: String,
            @ViewBuilder accessory: () -> some View
        ) -> some View {
            LabeledContent(title) {
                HStack(spacing: TLingoSpacing.xxs) {
                    Text(value)
                        .multilineTextAlignment(.trailing)
                    accessory()
                }
                .foregroundStyle(colors.textSecondary)
            }
            .foregroundStyle(colors.textPrimary)
            .padding(.vertical, TLingoSpacing.sm)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }

        private var captionStyle: RealtimeCaptionTextView.Style {
            var style = RealtimeCaptionTextView.Style(
                palette: colors,
                appearance: preferences.realtimeCaptionAppearance,
                mode: store.resolvedCaptionDisplayMode
            )
            style.breaksSentences = usesGeminiLive
            return style
        }

        private var sideBySideCaptionStyle: RealtimeCaptionTextView.Style {
            var style = RealtimeCaptionTextView.Style(
                palette: colors,
                appearance: preferences.realtimeCaptionAppearance,
                mode: .bilingual
            )
            style.flowIntoColumns()
            style.breaksSentences = usesGeminiLive
            return style
        }

        private var settingsSheet: some View {
            NavigationStack(path: $settingsPath) {
                Form {
                    Group {
                        Section {
                            if RealtimeAudioInputSource.allCases.count > 1 {
                                Picker("Input", selection: inputSourceBinding) {
                                    ForEach(RealtimeAudioInputSource.allCases) { source in
                                        Label(source.title, systemImage: source.systemImage)
                                            .tag(source)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .disabled(store.isRunning)
                            }
                            if usesGeminiLive {
                                LabeledContent("Recognition") {
                                    HStack(spacing: TLingoSpacing.xxs) {
                                        Text("Recognized by Gemini Live")
                                        RecognitionLockedInfoButton()
                                    }
                                }
                            } else {
                                NavigationLink(value: RealtimeSettingsRoute.recognitionModels) {
                                    LabeledContent("Recognition") {
                                        Text(selectedRecognitionModel.title)
                                            .foregroundStyle(colors.accent)
                                    }
                                }
                            }
                            Picker("Translator", selection: translationProviderBinding) {
                                ForEach(store.inputSource.supportedTranslationProviders) { provider in
                                    translationProviderLabel(provider)
                                        .tag(provider)
                                }
                            }
                            .menuOrder(.fixed)
                            .disabled(store.isRunning)
                            if usesGeminiLive, store.inputSource == .microphone {
                                Toggle("Speak Translation", isOn: speechPlaybackBinding)
                                    .disabled(store.isRunning)
                            }
                        }

                        Section {
                            RealtimeSentenceBySentenceToggle(store: store, preferences: preferences)
                            NavigationLink("Appearance", value: RealtimeSettingsRoute.captionAppearance)
                        }

                        if AVPictureInPictureController.isPictureInPictureSupported() {
                            Section {
                                Toggle("Picture in Picture", isOn: pictureInPictureBinding)
                                if preferences.realtimePictureInPictureEnabled {
                                    Picker("Window Size", selection: pictureInPictureSizeBinding) {
                                        Text("Compact").tag(RealtimePictureInPictureSize.compact)
                                        Text("Standard").tag(RealtimePictureInPictureSize.standard)
                                        Text("Large").tag(RealtimePictureInPictureSize.large)
                                        Text("Portrait").tag(RealtimePictureInPictureSize.portrait)
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(colors.cardBackground)
                }
                .scrollContentBackground(.hidden)
                .background(colors.background.ignoresSafeArea())
                .navigationTitle("Realtime Options")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $isPaywallPresented) {
                    PaywallView(context: .featureLocked(.realtime))
                }
                .navigationDestination(for: RealtimeSettingsRoute.self) { route in
                    switch route {
                    case .recognitionModels:
                        RecognitionModelListView(
                            preferences: preferences,
                            models: store.inputSource.supportedRecognitionModels,
                            isDisabled: store.isRunning || store.isStopping,
                            offersCloudModels: true,
                            onPremiumRequired: { isPaywallPresented = true }
                        )
                        .navigationBarTitleDisplayMode(.inline)
                    case .captionAppearance:
                        RealtimeCaptionAppearanceEditor(
                            preferences: preferences,
                            mode: store.resolvedCaptionDisplayMode
                        )
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") {
                                    isSettingsPresented = false
                                }
                            }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            isSettingsPresented = false
                        }
                    }
                }
            }
            .tint(colors.accent)
            .presentationDetents([.medium, .large], selection: $settingsDetent)
        }

        private var cohereTranscribeTipKey: String {
            "\(preferences.realtimeSourceLanguage.rawValue)|\(preferences.realtimeRecognitionModelID)|\(usesGeminiLive)"
        }

        private var usesGeminiLive: Bool {
            preferences.realtimeTranslationProvider.streamsSpeechTranslation
        }

        private var recognitionModelTitle: String {
            usesGeminiLive ? preferences.realtimeTranslationProvider.title : selectedRecognitionModel.title
        }

        private var selectedRecognitionModel: RecognitionModelDescriptor {
            RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
        }

        private var inputSourceBinding: Binding<RealtimeAudioInputSource> {
            Binding(
                get: { store.inputSource },
                set: { source in
                    store.inputSource = source
                    if source == .iphoneAudio {
                        controlModel.enforceIPhoneAudioLocalRoute(preferences: preferences)
                    }
                }
            )
        }

        private var pictureInPictureBinding: Binding<Bool> {
            Binding(
                get: { preferences.realtimePictureInPictureEnabled },
                set: { preferences.setRealtimePictureInPictureEnabled($0) }
            )
        }

        private var pictureInPictureSizeBinding: Binding<RealtimePictureInPictureSize> {
            Binding(
                get: { preferences.realtimePictureInPictureSize },
                set: { preferences.setRealtimePictureInPictureSize($0) }
            )
        }

        private var speechPlaybackBinding: Binding<Bool> {
            Binding(
                get: { preferences.realtimeSpeechPlaybackEnabled },
                set: { preferences.setRealtimeSpeechPlaybackEnabled($0) }
            )
        }

        @ViewBuilder
        private func translationProviderLabel(_ provider: RealtimeTranslationProvider) -> some View {
            if provider.requiresPremium {
                Label(provider.title, systemImage: "crown.fill")
            } else {
                Text(provider.title)
            }
        }

        private var translationProviderBinding: Binding<RealtimeTranslationProvider> {
            Binding(
                get: { preferences.realtimeTranslationProvider },
                set: { provider in
                    guard !provider.requiresPremium || StoreManager.shared.isPremium else {
                        isPaywallPresented = true
                        return
                    }
                    preferences.setRealtimeTranslationProvider(provider)
                    store.languageSelectionDidChange()
                }
            )
        }

        private var realtimeSourceLanguageBinding: Binding<SourceLanguageOption> {
            Binding(
                get: { preferences.realtimeSourceLanguage },
                set: { option in
                    // Choosing the target as the source swaps the pair rather than translating into itself.
                    if LanguageDirectionSwap.isSameLanguage(source: option, target: preferences.realtimeTargetLanguage),
                       preferences.realtimeSourceLanguage != .auto
                    {
                        let swapped = LanguageDirectionSwap.swapped(
                            source: preferences.realtimeSourceLanguage,
                            target: preferences.realtimeTargetLanguage
                        )
                        preferences.setRealtimeTargetLanguage(swapped.target)
                    }
                    preferences.setRealtimeSourceLanguage(option)
                    store.languageSelectionDidChange()
                }
            )
        }

        private var realtimeTargetSelectionBinding: Binding<RealtimeTargetSelection> {
            Binding(
                get: {
                    preferences.realtimeTranslationProvider.performsTranslation
                        ? .language(preferences.realtimeTargetLanguage)
                        : .transcriptionOnly
                },
                set: { selection in
                    switch selection {
                    case .transcriptionOnly:
                        selectTranscriptionOnly()
                    case let .language(option):
                        selectTargetLanguage(option)
                    }
                }
            )
        }

        private var startFailureAlertPresentedBinding: Binding<Bool> {
            Binding(
                get: { store.startFailureAlert != nil },
                set: { isPresented in
                    if !isPresented {
                        store.dismissStartFailureAlert()
                    }
                }
            )
        }

        private var startBlockedAlertPresentedBinding: Binding<Bool> {
            Binding(
                get: { controlModel.startBlockedAlert != nil },
                set: { isPresented in
                    if !isPresented {
                        controlModel.startBlockedAlert = nil
                    }
                }
            )
        }

        private func openAppSettings() {
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            openURL(url)
        }
    }

    /// Shortens the model title (dropping the latency suffix, then trailing words) until the
    /// status fits one line, so the sentence itself is never truncated.
    private struct RecognitionLockedInfoButton: View {
        @State private var isPresented = false

        var body: some View {
            Button {
                isPresented = true
            } label: {
                Image(systemName: "info.circle")
                    .padding(TLingoSpacing.sm)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-TLingoSpacing.sm)
            .accessibilityLabel("Switch the translator to choose a recognition model.")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                Text("Switch the translator to choose a recognition model.")
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 240, alignment: .leading)
                    .padding(TLingoSpacing.md)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private struct RealtimeLatencyInfoButton: View {
        let latency: RealtimeLatency
        let performsTranslation: Bool

        @ThemeColors private var colors: AppColorPalette
        @State private var isPresented = false

        var body: some View {
            Button {
                isPresented = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.body)
                    .foregroundStyle(colors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Latency")
            .accessibilityIdentifier("realtime_latency_button")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                Grid(alignment: .leading, horizontalSpacing: TLingoSpacing.md, verticalSpacing: TLingoSpacing.xs) {
                    Text("Latency")
                        .font(.subheadline.weight(.semibold))
                    metric("Recognition", milliseconds: latency.recognitionMilliseconds)
                    if performsTranslation {
                        metric("Translation", milliseconds: latency.translationMilliseconds)
                    }
                }
                .foregroundStyle(Color.primary)
                .padding(TLingoSpacing.md)
                .presentationCompactAdaptation(.popover)
            }
        }

        private func metric(_ title: LocalizedStringKey, milliseconds: Int?) -> some View {
            GridRow {
                Text(title)
                    .foregroundStyle(Color.secondary)
                Text(milliseconds.map { "\($0) ms" } ?? "—")
                    .monospacedDigit()
                    .gridColumnAlignment(.trailing)
            }
            .font(.subheadline)
        }
    }

    private struct RealtimeModelLoadingStatusText: View {
        let modelTitle: String

        var body: some View {
            let candidates = abbreviatedTitles
            ViewThatFits(in: .horizontal) {
                ForEach(candidates.dropLast(), id: \.self) { title in
                    Text(RealtimeSessionStore.loadingRecognitionModelStatus(modelTitle: title))
                }
                Text(RealtimeSessionStore.loadingRecognitionModelStatus(modelTitle: candidates.last ?? modelTitle))
                    .truncationMode(.middle)
            }
        }

        private var abbreviatedTitles: [String] {
            var words = modelTitle.split(separator: " ")
            var titles = [modelTitle]
            if let last = words.last, last.hasSuffix("ms"), last.dropLast(2).allSatisfy(\.isNumber), words.count > 1 {
                words.removeLast()
                titles.append(words.joined(separator: " "))
            }
            while words.count > 1 {
                words.removeLast()
                titles.append(words.joined(separator: " "))
            }
            return titles
        }
    }

    /// Local model loads report no progress, so the bar extrapolates from the last measured load
    /// time; the first load only shows elapsed time.
    private struct RealtimeModelLoadProgressView: View {
        let progress: RealtimeModelLoadProgress
        let tint: Color
        let secondaryColor: Color

        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                HStack(spacing: 6) {
                    if let fraction = progress.fraction(at: context.date) {
                        ProgressView(value: fraction)
                            .tint(tint)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .contentTransition(.numericText(value: fraction))
                            .animation(.default, value: Int(fraction * 100))
                    } else {
                        Text(
                            Duration.seconds(Int(context.date.timeIntervalSince(progress.startedAt))),
                            format: .units(allowed: [.seconds], width: .abbreviated)
                        )
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(secondaryColor)
            }
        }
    }

    @MainActor
    final class RealtimeControlModel: ObservableObject {
        @Published var isStartingRealtimeSession = false
        /// Set synchronously on tap so the button turns into a spinner before the async work begins.
        @Published private(set) var isHandlingSessionTap = false
        @Published var broadcastPickerTrigger: UUID?
        @Published var startBlockedAlert: StartBlockedAlert?
        /// Set by a `tlingo://realtime/models` deep link; consumed by `RealtimeView`.
        @Published var opensRecognitionModels = false

        func handleRealtimeDeepLink(_ notification: Notification) {
            if notification.userInfo?[DeepLink.NotificationKey.opensRecognitionModels] as? Bool == true {
                opensRecognitionModels = true
            }
        }

        func startButtonTitle(for store: RealtimeSessionStore) -> LocalizedStringKey {
            if store.isStopping {
                return "Stopping"
            }
            if isStartingRealtimeSession {
                return "Starting"
            }
            return store.isRunning ? "Stop" : "Start"
        }

        func isPauseEnabled(for store: RealtimeSessionStore) -> Bool {
            store.isRunning && !store.isStopping && store.inputSource != .iphoneAudio
        }

        func languageSelectionStatusText(preferences: AppPreferences) -> String {
            if preferences.realtimeTranslationProvider == .transcriptionOnly {
                return String(localized: "Select a source language before starting realtime translation.")
            }
            return String(localized: "Choose source and target languages to start.")
        }

        func sessionButtonTapped(store: RealtimeSessionStore, preferences: AppPreferences) {
            guard !isHandlingSessionTap else {
                RealtimeLog.log("session", "session tap ignored reason=pending")
                return
            }
            isHandlingSessionTap = true
            let tappedAt = Date()
            Task {
                RealtimeLog.log("session", "session tap handling delayMs=\(Int(Date().timeIntervalSince(tappedAt) * 1000))")
                await handleStartButtonTapped(store: store, preferences: preferences)
                isHandlingSessionTap = false
                RealtimeLog.log(
                    "session",
                    """
                    session tap finished totalMs=\(Int(Date().timeIntervalSince(tappedAt) * 1000)) \
                    running=\(store.isRunning)
                    """
                )
            }
        }

        func handleStartButtonTapped(store: RealtimeSessionStore, preferences: AppPreferences) async {
            guard !store.isStopping else {
                RealtimeLog.log("session", "session tap ignored reason=stopping")
                return
            }
            if let alert = startBlockedAlertForCurrentState(store: store, preferences: preferences) {
                RealtimeLog.log("session", "session tap blocked alert=\(alert.title)")
                startBlockedAlert = alert
                return
            }

            if store.inputSource == .iphoneAudio, !store.isRunning {
                await startIPhoneAudioSession(store: store, preferences: preferences)
                return
            }

            await toggleRealtimeSession(store: store)
        }

        private func startBlockedAlertForCurrentState(
            store: RealtimeSessionStore,
            preferences: AppPreferences
        ) -> StartBlockedAlert? {
            guard !store.isRunning else { return nil }
            if isStartingRealtimeSession {
                return StartBlockedAlert(
                    title: String(localized: "Realtime Is Starting"),
                    message: String(localized: "Wait for the current startup attempt to finish before trying again.")
                )
            }

            if !store.hasRequiredLanguageSelection {
                return missingLanguageSelectionAlert(preferences: preferences)
            }
            return deniedPermissionAlert(store: store, preferences: preferences)
        }

        private func deniedPermissionAlert(
            store: RealtimeSessionStore,
            preferences: AppPreferences
        ) -> StartBlockedAlert? {
            if store.inputSource == .iphoneAudio {
                return speechPermissionAlert(
                    deniedMessage: String(localized: "Enable Speech Recognition access in Settings before starting iPhone Audio.")
                )
            }

            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .denied, .restricted:
                return StartBlockedAlert(
                    title: String(localized: "Microphone Permission Required"),
                    message: String(localized: "Enable Microphone access in Settings before starting realtime captions."),
                    opensAppSettings: true
                )
            case .authorized, .notDetermined:
                break
            @unknown default:
                return StartBlockedAlert(
                    title: String(localized: "Microphone Permission Required"),
                    message: String(
                        localized: "TLingo could not confirm Microphone access. Check Settings before starting realtime captions."
                    ),
                    opensAppSettings: true
                )
            }

            guard preferences.realtimeRecognitionEngine.requiresSpeechRecognitionPermission,
                  !preferences.realtimeTranslationProvider.streamsSpeechTranslation
            else {
                return nil
            }

            return speechPermissionAlert(
                deniedMessage: String(
                    localized: "Enable Speech Recognition access in Settings before starting Apple Speech realtime captions."
                )
            )
        }

        private func speechPermissionAlert(deniedMessage: String) -> StartBlockedAlert? {
            let message: String
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized, .notDetermined:
                return nil
            case .denied, .restricted:
                message = deniedMessage
            @unknown default:
                message = String(localized: "TLingo could not confirm Speech Recognition access. Check Settings before starting.")
            }
            return StartBlockedAlert(
                title: String(localized: "Speech Recognition Permission Required"),
                message: message,
                opensAppSettings: true
            )
        }

        private func missingLanguageSelectionAlert(preferences: AppPreferences) -> StartBlockedAlert {
            let needsSourceLanguage = preferences.realtimeSourceLanguage == .auto
            let needsTargetLanguage = preferences.realtimeTranslationProvider.performsTranslation &&
                preferences.realtimeTargetLanguage == .appLanguage

            switch (needsSourceLanguage, needsTargetLanguage) {
            case (true, true):
                return StartBlockedAlert(
                    title: String(localized: "Choose Languages"),
                    message: String(localized: "Select both source and target languages before starting realtime translation.")
                )
            case (true, false):
                return StartBlockedAlert(
                    title: String(localized: "Choose Source Language"),
                    message: String(localized: "Select a source language before starting realtime translation.")
                )
            case (false, true):
                return StartBlockedAlert(
                    title: String(localized: "Choose Target Language"),
                    message: String(localized: "Select a target language before starting realtime translation.")
                )
            case (false, false):
                return StartBlockedAlert(
                    title: String(localized: "Choose Languages"),
                    message: languageSelectionStatusText(preferences: preferences)
                )
            }
        }

        private func toggleRealtimeSession(store: RealtimeSessionStore) async {
            guard !store.isStopping else { return }
            if store.isIPhoneAudioBroadcastLive {
                // The picker's Stop Broadcast ends ReplayKit cleanly; the host finishes once it
                // polls the extension's stopped state.
                RealtimeLog.log("session", "stop via broadcast picker")
                broadcastPickerTrigger = UUID()
                return
            }
            if store.isRunning {
                await store.toggleRunning()
                return
            }
            guard !isStartingRealtimeSession else { return }

            isStartingRealtimeSession = true
            defer {
                isStartingRealtimeSession = false
            }

            await store.start()
        }

        private func startIPhoneAudioSession(store: RealtimeSessionStore, preferences: AppPreferences) async {
            guard !isStartingRealtimeSession, !store.isStopping else { return }

            isStartingRealtimeSession = true
            defer {
                isStartingRealtimeSession = false
            }

            enforceIPhoneAudioLocalRoute(preferences: preferences)
            // A missing language pack falls through: store.start() shows the alert that offers the download.
            if let failure = await RealtimeIPhoneAudioPreflight.evaluateAfterRequestingSpeechAuthorization(
                sourceLanguage: preferences.realtimeSourceLanguage,
                targetLanguage: preferences.realtimeTargetLanguage,
                requiresTranslation: preferences.realtimeTranslationProvider.usesAppleTextTranslation,
                requiresSpeechRecognition: RealtimeIPhoneAudioPreflight.requiresSpeechRecognition(preferences: preferences)
            ), failure != .translationPackNotInstalled {
                startBlockedAlert = StartBlockedAlert(
                    title: String(localized: "iPhone Audio Not Ready"),
                    message: failure
                        .errorDescription ?? String(localized: "iPhone Audio cannot start with the current settings."),
                    opensAppSettings: failure == .speechNotAuthorized
                )
                return
            }

            await store.start()
            guard store.startFailureAlert == nil else { return }
            broadcastPickerTrigger = UUID()
        }

        func enforceIPhoneAudioLocalRoute(preferences: AppPreferences) {
            if preferences.realtimeRecognitionEngine != .appleSpeech {
                preferences.setRealtimeRecognitionEngine(.appleSpeech)
            }
            let model = RecognitionModelStore.selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
            if model.runtime != .fluidAudio, model.runtime != .geminiTranscribeLive {
                preferences.setRealtimeRecognitionModelID(RecognitionModelDescriptor.appleSpeech.id)
            }
        }
    }

    struct StartBlockedAlert {
        let title: String
        let message: String
        var opensAppSettings = false
    }

    struct BroadcastPickerLauncher: UIViewRepresentable {
        @Binding var trigger: UUID?

        func makeUIView(context _: Context) -> RPSystemBroadcastPickerView {
            let view = RPSystemBroadcastPickerView(frame: .zero)
            view.preferredExtension = RealtimeSessionStore.broadcastUploadExtensionBundleIdentifier
            view.showsMicrophoneButton = false
            return view
        }

        func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {
            guard let trigger, context.coordinator.lastTrigger != trigger else { return }
            context.coordinator.lastTrigger = trigger

            DispatchQueue.main.async {
                let button = view.subviews.compactMap { $0 as? UIButton }.first
                button?.sendActions(for: .touchUpInside)
            }
        }

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        final class Coordinator {
            var lastTrigger: UUID?
        }
    }

#endif
