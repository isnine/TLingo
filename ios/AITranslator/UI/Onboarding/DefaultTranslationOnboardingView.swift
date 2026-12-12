//
//  DefaultTranslationOnboardingView.swift
//  TLingo
//

#if os(iOS)
    import Combine
    import ImageIO
    import os
    import ShareCore
    import StoreKit
    import SwiftUI
    import Translation
    import UIKit
    import UserNotifications

    enum DefaultTranslationOnboardingOutcome {
        case dismissed
        case upgrade
    }

    private let defaultTranslationOnboardingLogger = os.Logger(
        subsystem: "com.zanderwang.AITranslator",
        category: "DefaultTranslationOnboarding"
    )

    private enum DTLayout {
        static let footerTopSpacing: CGFloat = 20
        static let primaryButtonHeight: CGFloat = 50
        static let introSpacing: CGFloat = 26
        static let dotsBottomSpacing: CGFloat = 10
        static let dotSize: CGFloat = 7
        static let modelsWidth: CGFloat = 290
        static let trialWidth: CGFloat = 320
    }

    struct DefaultTranslationOnboardingView: View {
        let onFinished: (DefaultTranslationOnboardingOutcome) -> Void

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.scenePhase) private var scenePhase
        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject private var storeManager = StoreManager.shared
        @ObservedObject private var entitlement = Entitlement.shared

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var step: Step = .intro
        @State private var showCelebration = false
        @State private var didUnlockPremiumInFlow = false
        @State private var didTriggerSuccessEffects = false
        @State private var hasCompletedTranslationDemo = false
        @State private var showSkipOption = false
        @State private var hasSelectedPracticeText = false
        @State private var practiceInputText: String = Self.practiceText
        @State private var premiumStage: PremiumStage?
        @State private var premiumModels: [ModelConfig] = []
        @State private var actionPreview = ActionSampler.Preview()
        @State private var freeModels: [ModelConfig] = []
        @State private var showCustomEndpointSheet = false
        @State private var experiencedModels: [String] = []
        @State private var notificationAuthorized: Bool?
        @State private var selectedPremiumIDs: Set<String> = []
        @State private var selectedPlanProduct: Product?
        @State private var purchasedTrialProduct: Product?
        /// Editable text the user can preview through the picked premium model.
        @State private var trialInputText: String = Self.grammarPracticeText
        @State private var trialSheetRequest: TrialSheetRequest?
        @State private var feedbackDraft: FeedbackMailDraft?
        @State private var hasLoadedTrialEligibility = false
        @State private var eligibleTrialProductIDs: Set<String> = []
        @State private var purchaseFailureAlert: PurchaseFailureAlert?
        /// True only while a network fetch is in flight for the premium model
        /// list. Cache-only loads keep this false so the picker doesn't flash a
        /// loading state on return visits.
        @State private var isLoadingPremiumModels = false
        /// Days-before-trial-end the user wants to be reminded. nil means no
        /// reminder ("Off") and is the default, so switching to a concrete day
        /// is what surfaces the notification permission prompt, in context.
        @State private var selectedReminderDaysBefore: Int?
        @State private var isOpeningSettings = false
        @State private var didLeaveForSettings = false

        private enum Step: Int, CaseIterable {
            case intro
            case tryIt
            case actions
            case settings
            case provider
            case success
        }

        private enum PremiumStage: Int, CaseIterable {
            case tryPremium
            case trialOffer
            case trialReminder
        }

        private struct TrialSheetRequest: Identifiable {
            let id = UUID()
            let mode: OnboardingTrialSheet.Mode
            let inputText: String
            let models: [ModelConfig]
        }

        private struct PurchaseFailureAlert: Identifiable {
            let id = UUID()
            let title: String
            let message: String
        }

        private var trialModels: [ModelConfig] {
            premiumModels.filter { $0.isPremium && selectedPremiumIDs.contains($0.id) }
        }

        private struct LayoutMetrics {
            let horizontalPadding: CGFloat
            let mediaWidth: CGFloat
            let topPadding: CGFloat
            let footerBottomPadding: CGFloat
            let fixedContentHeight: CGFloat

            init(size: CGSize, safeAreaInsets: EdgeInsets) {
                horizontalPadding = size.width >= 430 ? 28 : 20
                mediaWidth = min(size.width - horizontalPadding * 2, 380)
                // The GeometryReader already sits inside the safe area, so only pad
                // by the full floor where the device has no inset of its own.
                topPadding = safeAreaInsets.top > 0 ? 12 : 16
                footerBottomPadding = safeAreaInsets.bottom > 0 ? 8 : 16
                let fixedFooterHeight = DTLayout.footerTopSpacing
                    + DTLayout.primaryButtonHeight
                    + 14
                    + (DTLayout.dotSize + 16)
                    + footerBottomPadding
                fixedContentHeight = max(0, size.height - topPadding - fixedFooterHeight)
            }

            func heroScale() -> CGFloat {
                let hero = TypewriterHero.size
                let availableHeight = fixedContentHeight - DTLayout.introSpacing - 120
                return max(0, min(1, mediaWidth / hero.width, availableHeight / hero.height))
            }
        }

        private static var practiceFont: UIFont {
            UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .semibold))
        }

        private static let practiceText = "The quickest way to learn a language is to use it in real moments."
        private static let grammarPracticeText = "Yesterday I go to the library to study English. " +
            "My friend help me with my homework, and we was happy with the progress. " +
            "I want to practice more so I can speaks confidently."

        private var colors: AppColorPalette {
            AppColors.Palette(colorScheme: colorScheme, accentTheme: preferences.accentTheme)
        }

        private var paper: OnboardingPaperPalette {
            OnboardingPaperPalette(colorScheme: colorScheme)
        }

        var body: some View {
            GeometryReader { proxy in
                let metrics = LayoutMetrics(size: proxy.size, safeAreaInsets: proxy.safeAreaInsets)

                ZStack {
                    kraftBackground
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                            )
                        }

                    ViewThatFits(in: .vertical) {
                        fixedLayout(metrics: metrics)
                        scrollingLayout(metrics: metrics)
                    }

                    if step == .success, premiumStage == .trialOffer {
                        trialOfferChrome
                            .padding(.top, metrics.topPadding)
                            .padding(.horizontal, metrics.horizontalPadding)
                    }

                    if showCelebration {
                        CelebrationOverlay(
                            colors: colors,
                            title: didUnlockPremiumInFlow ? "Thank You for Subscribing!" : "TLingo is ready",
                            subtitle: didUnlockPremiumInFlow
                                ? "Premium features are now unlocked."
                                : "Selected text translation is working.",
                            toastTopInset: nil
                        )
                        .transition(.opacity)
                        .allowsHitTesting(false)
                    }
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .tint(OnboardingPaperPalette.accent)
            .onAppear {
                #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-TLingoOnboardingTrialOffer") {
                        applyDebugPage("trialOffer")
                    }
                    if let page = UserDefaults.standard.string(forKey: "TLingoOnboardingPage") {
                        applyDebugPage(page)
                    }
                #endif
                preferences.refreshFromDefaults()
                loadModelsIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, isOpeningSettings {
                    isOpeningSettings = false
                    didLeaveForSettings = true
                }
                if phase == .active {
                    preferences.refreshFromDefaults()
                }
            }
            .onChange(of: step) { _, newStep in
                if newStep == .tryIt {
                    showSkipOption = false
                }
                if newStep != .intro, newStep != .success {
                    loadModelsIfNeeded()
                }
            }
            .task(id: actionPreview.requestID) {
                guard let action = actionPreview.action, actionPreview.result == nil else { return }
                if freeModels.isEmpty {
                    await loadPremiumModels()
                }
                guard !Task.isCancelled else { return }
                guard let model = ModelConfig.onboardingFreeCloudModels(in: freeModels).first else {
                    actionPreview.result = .failure(String(localized: "No models available"))
                    return
                }
                let results = await LLMService.shared.perform(
                    text: ActionSampler.input,
                    with: action,
                    models: [model],
                    targetLanguageDescriptor: preferences.targetLanguage.promptDescriptor,
                    sourceLanguageDescriptor: SourceLanguageOption.english.promptDescriptor
                )
                guard !Task.isCancelled else { return }
                actionPreview.result = ActionSampler.Output(results.first)
            }
            .task(id: step) {
                guard step == .tryIt, !hasCompletedTranslationDemo,
                      (try? await Task.sleep(for: .seconds(2))) != nil,
                      !hasCompletedTranslationDemo
                else { return }
                animateStep {
                    showSkipOption = true
                }
            }
            .onChange(of: storeManager.isPremium) { _, isPremium in
                guard isPremium, step == .success, premiumStage == .trialOffer else { return }
                Task { await handlePremiumUnlocked() }
            }
            .task(id: step == .success && premiumStage == nil) {
                guard step == .success, premiumStage == nil else { return }
                if premiumModels.isEmpty {
                    await loadPremiumModels()
                }
                if !hasLoadedTrialEligibility {
                    await loadTrialProducts()
                }
            }
            .debugPurchaseAlert(isEnabled: trialSheetRequest == nil)
            .sheet(item: $trialSheetRequest) { request in
                OnboardingTrialSheet(mode: request.mode, inputText: request.inputText, trialModels: request.models) { models in
                    switch request.mode {
                    case .translation:
                        hasCompletedTranslationDemo = true
                    case .grammarCheck:
                        for model in models where model.isPremium && !experiencedModels.contains(model.displayName) {
                            experiencedModels.append(model.displayName)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showCustomEndpointSheet, onDismiss: {
                if CustomEndpointService.shared.configuration != nil {
                    advanceFromProvider()
                }
            }) {
                CustomEndpointSheet()
            }
            .sheet(item: $feedbackDraft) { draft in
                FeedbackMailComposerView(draft: draft) {
                    feedbackDraft = nil
                }
            }
            .alert(item: $purchaseFailureAlert) { alert in
                Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text("OK"))
                )
            }
        }

        private var trialOfferChrome: some View {
            VStack {
                HStack {
                    DeviceFamilyChip()
                        .allowsHitTesting(false)
                    Spacer(minLength: 0)
                    Button {
                        onFinished(.dismissed)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(paper.subtitle)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle().fill(
                                    colorScheme == .dark
                                        ? Color.white.opacity(0.08)
                                        : paper.paper.opacity(0.85)
                                )
                            )
                            .overlay(
                                Circle().stroke(
                                    OnboardingPaperPalette.rule.opacity(colorScheme == .dark ? 0.25 : 0.45),
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                Spacer(minLength: 0)
            }
        }

        private var kraftBase: Color {
            colorScheme == .dark ? Color(rgb: 0x281F18) : Color(rgb: 0xEFE0C8)
        }

        private var kraftBackground: some View {
            RadialGradient(
                colors: [colorScheme == .dark ? Color(rgb: 0x423328) : Color(rgb: 0xFCF4E7), kraftBase],
                center: UnitPoint(x: 0.36, y: 0.34),
                startRadius: 24,
                endRadius: 620
            )
            .overlay {
                Image("OnboardingKraft")
                    .resizable(resizingMode: .tile)
                    .blendMode(.softLight)
                    .opacity(colorScheme == .dark ? 0.34 : 0.23)
            }
        }

        private func animateStep(_ change: () -> Void) {
            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .smooth(duration: 0.45), change)
        }

        private func goTo(_ newStep: Step) {
            animateStep {
                step = newStep
            }
        }

        private func loadModelsIfNeeded() {
            if premiumModels.isEmpty, freeModels.isEmpty {
                Task { await loadPremiumModels() }
            }
        }

        private func fixedLayout(metrics: LayoutMetrics) -> some View {
            VStack(spacing: 0) {
                pageContent(metrics: metrics, fill: true)
                    .padding(.top, metrics.topPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if premiumStage != .trialReminder {
                    progressDots
                        .padding(.top, DTLayout.footerTopSpacing)
                        .padding(.bottom, DTLayout.dotsBottomSpacing)
                }

                footerControls
                    .padding(.top, premiumStage == .trialReminder ? DTLayout.footerTopSpacing : 0)
                    .padding(.bottom, metrics.footerBottomPadding)
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private func scrollingLayout(metrics: LayoutMetrics) -> some View {
            ScrollView {
                VStack(spacing: 0) {
                    pageContent(metrics: metrics, fill: false)
                        .padding(.top, metrics.topPadding)
                        .padding(.bottom, 110)
                }
                .padding(.horizontal, metrics.horizontalPadding)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: DTLayout.dotsBottomSpacing) {
                    if premiumStage != .trialReminder {
                        progressDots
                    }
                    footerControls
                }
                .padding(.horizontal, metrics.horizontalPadding)
                .padding(.bottom, metrics.footerBottomPadding)
                .padding(.top, 20)
                .background(kraftBase)
            }
        }

        private func pageContent(metrics: LayoutMetrics, fill: Bool) -> some View {
            scene(metrics: metrics, fill: fill)
                .id(progressIndex)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .modifier(active: PageTurn(angle: 22), identity: PageTurn(angle: 0)),
                    removal: .modifier(active: PageTurn(angle: -22), identity: PageTurn(angle: 0))
                ).combined(with: .opacity))
        }

        private struct PageTurn: ViewModifier {
            let angle: Double

            func body(content: Content) -> some View {
                content
                    .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.52)
                    .scaleEffect(angle == 0 ? 1 : 0.89)
                    .offset(x: angle * 4)
            }
        }

        @ViewBuilder
        private func scene(metrics: LayoutMetrics, fill: Bool) -> some View {
            switch step {
            case .intro:
                centeredContent(fill: fill) { introPage(metrics: metrics) }
            case .provider:
                centeredContent(fill: fill) { providerPage }
            case .settings:
                centeredContent(fill: fill) { settingsPage }
            case .actions:
                centeredContent(fill: fill) {
                    receiptPage("Custom Action") { ActionSampler(preview: $actionPreview) }
                }
            case .tryIt:
                centeredContent(fill: fill) { tryItPage }
            case .success:
                switch premiumStage {
                case .none:
                    centeredContent(fill: fill) { memberPage }
                case .tryPremium:
                    centeredContent(fill: fill) { tryPremiumPage }
                case .trialOffer:
                    centeredContent(fill: fill) { trialOfferPage }
                case .trialReminder:
                    centeredContent(fill: fill) { trialReminderPage }
                }
            }
        }

        @ViewBuilder
        private func centeredContent(fill: Bool, @ViewBuilder _ content: () -> some View) -> some View {
            if fill {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    content()
                    Spacer(minLength: 0)
                }
            } else {
                content()
            }
        }

        /// Total pages across the whole onboarding, including the premium
        /// sub-flow that follows the success step (excluding the post-purchase
        /// trial reminder screen).
        private var progressTotal: Int {
            isMember && premiumStage == nil ? Step.allCases.count : premiumBaseIndex + 2
        }

        /// Non-members skip the member page that `.success` shows on its own.
        private var premiumBaseIndex: Int {
            Step.allCases.count - 1
        }

        private var progressIndex: Int {
            premiumStage.map { premiumBaseIndex + $0.rawValue } ?? step.rawValue
        }

        private var progressDots: some View {
            HStack(spacing: 0) {
                ForEach(0 ..< progressTotal, id: \.self) { index in
                    Button {
                        goToPage(index)
                    } label: {
                        Capsule()
                            .fill(index == progressIndex ? paper.dotActive : paper.dotInactive)
                            .frame(width: index == progressIndex ? 20 : DTLayout.dotSize, height: DTLayout.dotSize)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .animation(.easeInOut(duration: 0.2), value: progressIndex)
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(index < progressIndex)
                    .accessibilityLabel("Go to step \(index + 1) of \(progressTotal)")
                }
            }
        }

        /// Tap a progress dot to jump back to an earlier page. Forward jumps are
        /// disabled so required steps (e.g. the system-translation trial) aren't
        /// skipped.
        private func goToPage(_ index: Int) {
            guard index < progressIndex else { return }
            animateStep {
                if index < premiumBaseIndex {
                    premiumStage = nil
                    step = Step(rawValue: index) ?? step
                } else {
                    step = .success
                    premiumStage = PremiumStage(rawValue: index - premiumBaseIndex)
                }
            }
        }

        private func introPage(metrics: LayoutMetrics) -> some View {
            let scale = metrics.heroScale()

            return VStack(spacing: DTLayout.introSpacing) {
                TypewriterHero()
                    .scaleEffect(scale, anchor: .top)
                    .frame(width: TypewriterHero.size.width * scale, height: TypewriterHero.size.height * scale)

                pageTitle("One sentence, many translations")
            }
        }

        private func pageTitle(_ title: LocalizedStringKey) -> some View {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(paper.title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }

        private func receiptPage(
            _ title: LocalizedStringKey,
            @ViewBuilder receipt: () -> some View
        ) -> some View {
            VStack(spacing: 28) {
                VStack(spacing: -26) {
                    receipt()
                        .modifier(PaperFeed())
                    ReceiptPrinter()
                }
                pageTitle(title)
            }
            .frame(maxWidth: .infinity)
        }

        private var modelsReceiptInsets: EdgeInsets {
            EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 18)
        }

        private var providerPage: some View {
            receiptPage("The latest models") {
                ReceiptPaper(width: DTLayout.modelsWidth, spacing: 2, insets: modelsReceiptInsets) {
                    ReceiptHeader(number: 5) {
                        Text(verbatim: "MODELS")
                    }
                    ReceiptRule()
                        .padding(.bottom, 4)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: "Gracias por tu ayuda.")
                            .fontWeight(.bold)
                        ForEach(["Thanks for your help.", "I appreciate your help."], id: \.self) { text in
                            HStack {
                                Image(systemName: "arrow.turn.down.right")
                                    .foregroundStyle(.indigo)
                                Text(verbatim: text)
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    ReceiptRule()
                        .padding(.vertical, 4)
                    if premiumModels.isEmpty, freeModels.isEmpty, isLoadingPremiumModels {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else {
                        ForEach(premiumModels, id: \.id) { model in
                            modelRow(model, tag: "PRO", isPro: true)
                        }
                        if !premiumModels.isEmpty, !freeModels.isEmpty {
                            ReceiptRule()
                                .padding(.vertical, 4)
                        }
                        ForEach(freeModels, id: \.id) { model in
                            modelRow(model, tag: "FREE", isPro: false)
                        }
                    }
                }
            }
        }

        /// A monogram + name row; catalog rows add a PRO/FREE tag, member rows have none.
        private func modelRow(_ model: ModelConfig, tag: String? = nil, isPro: Bool = false) -> some View {
            HStack(spacing: 12) {
                Text(verbatim: String(model.displayName.prefix(1)).uppercased())
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OnboardingPaperPalette.ink)
                    )
                    .accessibilityHidden(true)
                Text(model.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OnboardingPaperPalette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.88)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let tag {
                    Text(verbatim: tag)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isPro ? .white : OnboardingPaperPalette.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(isPro ? OnboardingPaperPalette.accent : OnboardingPaperPalette.ink.opacity(0.08))
                        )
                }
            }
            .padding(.vertical, tag == nil ? 10 : 6)
            .padding(.horizontal, 2)
        }

        private var settingsPage: some View {
            receiptPage("Use TLingo in every app") {
                ReceiptPaper(width: 310) {
                    ReceiptHeader(number: 4)
                    ReceiptRule()
                    Text("Settings › Apps › Default Apps")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    Image("DefaultTranslationSettings")
                        .resizable()
                        .scaledToFit()
                        .clipShape(shape)
                        .overlay(shape.stroke(.black.opacity(0.06), lineWidth: 1))
                        .accessibilityLabel(Text("Translation set to TLingo in Default Apps"))
                }
            }
        }

        private var tryItPage: some View {
            receiptPage(hasCompletedTranslationDemo ? "Ready" : "Try it now") {
                ReceiptPaper(width: 290) {
                    ReceiptHeader(number: 2, leading: { EmptyView() }, trailing: {
                        TrialWaitingDot(isDone: hasCompletedTranslationDemo)
                    })
                    ReceiptRule()
                    let gifShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    TranslationDemo()
                        .frame(width: 180, height: 240)
                        .clipShape(gifShape)
                        .overlay(gifShape.stroke(.black.opacity(0.08), lineWidth: 1))
                        .shadow(color: paper.shadow, radius: 3, x: 0, y: 2)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    ReceiptRule()
                    OnboardingTrialTextEditor(
                        text: $practiceInputText,
                        font: Self.practiceFont,
                        textColor: UIColor(OnboardingPaperPalette.ink),
                        isEditable: false,
                        textContainerInset: .zero,
                        lineFragmentPadding: 0,
                        customActionTitle: String(localized: "Translate"),
                        onCustomAction: { selectedText in
                            Task { await presentTranslationTrialSheet(inputText: selectedText) }
                        },
                        onFeedback: {
                            composeFeedbackEmail()
                        },
                        onSelect: {
                            hasSelectedPracticeText = true
                        }
                    )
                    .overlay(alignment: .topLeading) {
                        if !hasCompletedTranslationDemo, !hasSelectedPracticeText {
                            PracticeSelectionHint(phrase: "The quickest way", font: Self.practiceFont)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: hasSelectedPracticeText)
                    if hasCompletedTranslationDemo {
                        ReceiptStamp(title: "RECEIVED ✓")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.vertical, 6)
                    }
                }
            }
        }

        // MARK: - Premium try branch

        private var isMember: Bool {
            entitlement.isPro || storeManager.isPremium
        }

        private var memberPage: some View {
            receiptPage("You're a TLingo Pro member") {
                ReceiptPaper(width: DTLayout.modelsWidth, spacing: 6, insets: modelsReceiptInsets) {
                    ReceiptHeader(number: 6) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(OnboardingPaperPalette.accent)
                            .accessibilityLabel(Text("Premium Models"))
                    }
                    ReceiptRule()
                        .padding(.bottom, 4)
                    ForEach(premiumModels.filter { $0.isPremium && !$0.hidden }, id: \.id) { model in
                        modelRow(model)
                    }
                    ReceiptStamp(title: "UNLOCKED ✓")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.vertical, 8)
                }
            }
        }

        private var tryPremiumPage: some View {
            receiptPage("Try Grammar Check") {
                ReceiptPaper(width: 300) {
                    ReceiptHeader(number: 6) {
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    ReceiptRule()
                    OnboardingTrialTextEditor(
                        text: $trialInputText,
                        font: UIFontMetrics(forTextStyle: .body)
                            .scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular)),
                        textColor: UIColor(OnboardingPaperPalette.ink),
                        customActionTitle: String(localized: "Grammar Check"),
                        onCustomAction: { selectedText in
                            presentTrialSheet(inputText: selectedText)
                        },
                        onFeedback: {
                            composeFeedbackEmail()
                        }
                    )
                    .padding(.horizontal, -8)
                    ReceiptRule()
                    HStack {
                        Text(verbatim: "Yesterday I")
                        Text(verbatim: "go").strikethrough().foregroundStyle(.red)
                        Image(systemName: "arrow.right")
                        Text(verbatim: "went").bold().foregroundStyle(OnboardingPaperPalette.success)
                    }
                    if !trialModels.isEmpty {
                        Button {
                            presentTrialSheet(inputText: trialInputText)
                        } label: {
                            Label("Grammar Check", systemImage: "wand.and.stars")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(trialInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }

        private func composeFeedbackEmail() {
            feedbackDraft = FeedbackMail.makeDraft(isPremium: entitlement.isPro)
        }

        private func presentTranslationTrialSheet(inputText: String) async {
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if freeModels.isEmpty {
                await loadPremiumModels()
            }
            var models = ModelConfig.onboardingFreeCloudModels(in: freeModels)
            if AppleTranslationService.shared.isAvailable {
                let sourceLocale = SourceLanguageDetector.detectLocaleLanguage(of: trimmed)
                    ?? Locale.Language(identifier: "en")
                let targetLocale = preferences.targetLanguage.localeLanguage
                if sourceLocale.minimalIdentifier != targetLocale.minimalIdentifier {
                    let status = try? await AppleTranslationService.shared.languageAvailabilityStatus(
                        source: sourceLocale,
                        target: targetLocale
                    )
                    if status == .installed {
                        models.insert(ModelConfig.appleTranslate, at: 0)
                    }
                }
            }
            if models.isEmpty {
                models = [ModelConfig.microsoftTranslate]
            }
            trialSheetRequest = TrialSheetRequest(mode: .translation, inputText: trimmed, models: models)
        }

        private func presentTrialSheet(inputText: String) {
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            let models = trialModels
            guard !trimmed.isEmpty, !models.isEmpty else { return }
            trialSheetRequest = TrialSheetRequest(mode: .grammarCheck, inputText: trimmed, models: models)
        }

        private var activePlanProduct: Product? {
            selectedPlanProduct
                ?? storeManager.annualProduct
                ?? storeManager.monthlyProduct
                ?? storeManager.lifetimeProduct
        }

        private var activeTrialProduct: Product? {
            purchasedTrialProduct ?? storeManager.annualProduct
        }

        private func isEligibleForFreeTrial(_ product: Product?) -> Bool {
            product.map { eligibleTrialProductIDs.contains($0.id) } ?? false
        }

        /// Shared frame of the two Pro pages: headline, a "PRO" receipt and what sits below it.
        private func proReceiptPage(
            _ title: LocalizedStringKey,
            number: Int,
            @ViewBuilder receipt: () -> some View,
            @ViewBuilder below: () -> some View
        ) -> some View {
            let receiptContent = receipt()
            return VStack(spacing: 0) {
                pageTitle(title)
                    .padding(.top, 28)
                    .padding(.bottom, 16)

                VStack(spacing: -26) {
                    ReceiptPaper(
                        width: DTLayout.trialWidth,
                        spacing: 10,
                        insets: EdgeInsets(top: 14, leading: 20, bottom: 16, trailing: 20)
                    ) {
                        ReceiptHeader(number: number) {
                            Label("PRO", systemImage: "crown.fill")
                                .foregroundStyle(OnboardingPaperPalette.accentDeep)
                        }
                        receiptContent
                    }
                    .modifier(PaperFeed())
                    ReceiptPrinter()
                }

                below()
            }
            .frame(maxWidth: .infinity)
        }

        private var trialOfferPage: some View {
            proReceiptPage(trialOfferHeadline, number: 7) {
                ReceiptRule()
                ProBenefits(experiencedModels: experiencedModels)
                if let product = activePlanProduct {
                    let free = isEligibleForFreeTrial(product)
                    ReceiptRule()
                    HStack {
                        Text("DUE TODAY")
                        Spacer(minLength: 8)
                        Text(verbatim: free ? Decimal.zero.formatted(product.priceFormatStyle) : product.displayPrice)
                            .foregroundStyle(free ? OnboardingPaperPalette.success : OnboardingPaperPalette.ink)
                            .contentTransition(.numericText())
                    }
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                }
            } below: {
                trialPlansSection
                    .padding(.top, 16)
            }
        }

        private var trialReminderPage: some View {
            proReceiptPage("Thank You for Subscribing!", number: 8) {
                if let product = activeTrialProduct, let trialEnd = trialEndDate(for: product) {
                    ReceiptRule()
                    TrialTimeline(
                        startPrice: Decimal.zero.formatted(product.priceFormatStyle),
                        startDate: Self.timelineDateFormatter.string(from: Date()).uppercased(),
                        reminderDate: selectedReminderDate.map { Self.timelineDateFormatter.string(from: $0).uppercased() },
                        renewDate: Self.timelineDateFormatter.string(from: trialEnd).uppercased(),
                        renewPrice: trialRenewPriceLabel(for: product)
                    )
                    .padding(.vertical, 6)
                }
                ReceiptRule()
                Group {
                    if notificationAuthorized == false {
                        Text("Notifications are off. Allow them in Settings to get a reminder.")
                    } else if let reminderDate = selectedReminderDate {
                        Text("We'll remind you on \(Self.timelineDateFormatter.string(from: reminderDate)).")
                    } else {
                        Text("Would you like a reminder before your trial ends?")
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
            } below: {
                if !reminderOptions.isEmpty {
                    reminderPicker
                        .frame(width: 320)
                        .padding(.top, 22)
                }
            }
        }

        private var trialPlansSection: some View {
            VStack(spacing: 8) {
                if let annual = storeManager.annualProduct {
                    annualPlanCard(product: annual)
                }

                let lifetime = storeManager.lifetimeProduct
                let monthly = storeManager.monthlyProduct
                if lifetime != nil || monthly != nil {
                    HStack(spacing: 8) {
                        if let lifetime {
                            compactPlanCard(lifetime, title: "Lifetime", detail: "One-time purchase", identifier: "lifetime")
                        }
                        if let monthly {
                            compactPlanCard(monthly, title: "Monthly", detail: "Billed monthly", identifier: "monthly")
                        }
                    }
                }
            }
        }

        private func isPlanSelected(_ product: Product) -> Bool {
            activePlanProduct?.id == product.id
        }

        /// Selectable plan card chrome shared by the annual and compact plans.
        private func planButton(
            _ product: Product,
            radius: CGFloat,
            identifier: String,
            @ViewBuilder label: () -> some View
        ) -> some View {
            let isSelected = isPlanSelected(product)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let unselectedBorder = OnboardingPaperPalette.rule.opacity(colorScheme == .dark ? 0.35 : 0.65)
            return Button {
                withAnimation(.easeInOut(duration: 0.18)) { selectedPlanProduct = product }
            } label: {
                label()
                    .background(shape.fill(colorScheme == .dark ? Color(rgb: 0xF3ECE3).opacity(0.06) : paper.paper))
                    .overlay(shape.stroke(isSelected ? paper.buttonFill : unselectedBorder, lineWidth: isSelected ? 2 : 1))
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_plan_\(identifier)")
        }

        private func annualPlanCard(product: Product) -> some View {
            let isSelected = isPlanSelected(product)
            let perMonth = (product.price / 12).formatted(product.priceFormatStyle)
            let unselectedBorder = OnboardingPaperPalette.rule.opacity(colorScheme == .dark ? 0.35 : 0.65)

            return planButton(product, radius: 14, identifier: "annual") {
                HStack(spacing: 12) {
                    Circle()
                        .stroke(isSelected ? paper.buttonFill : unselectedBorder, lineWidth: isSelected ? 6 : 1.5)
                        .frame(width: 20, height: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Annual")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(paper.title)
                            Text(annualBadge(annual: product, monthly: storeManager.monthlyProduct))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(paper.buttonText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(paper.buttonFill))
                        }
                        if let trialText = trialDurationText(for: product) {
                            Text("Includes \(trialText) free trial")
                                .font(.system(size: 12))
                                .foregroundStyle(paper.subtitle)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(product.displayPrice)/yr")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(paper.title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(verbatim: "=\(String(localized: "\(perMonth)/mo"))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(paper.subtitle)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
            }
        }

        private func compactPlanCard(
            _ product: Product,
            title: LocalizedStringKey,
            detail: LocalizedStringKey,
            identifier: String
        ) -> some View {
            planButton(product, radius: 12, identifier: identifier) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(paper.title)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(product.displayPrice)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(paper.title)
                    }

                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(paper.subtitle)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            }
        }

        private func annualBadge(annual: Product, monthly: Product?) -> LocalizedStringKey {
            guard let monthly, monthly.price > 0 else { return "BEST VALUE" }
            let saving = 1 - annual.price / (monthly.price * 12)
            let percent = Int(NSDecimalNumber(decimal: saving * 100).doubleValue.rounded(.down))
            return percent > 0 ? "SAVE \(percent)%" : "BEST VALUE"
        }

        private var trialOfferHeadline: LocalizedStringKey {
            if !experiencedModels.isEmpty {
                return "Keep using the models you tried"
            }
            return isEligibleForFreeTrial(activePlanProduct) ? "Try Pro free" : "Upgrade to TLingo Pro"
        }

        private var trialPrimarySubtitle: String? {
            guard let product = activePlanProduct else { return nil }
            if LifetimeProduct.allIdentifiers.contains(product.id) {
                return String(localized: "One-time payment of \(product.displayPrice). No recurring charges.")
            }
            guard isEligibleForFreeTrial(product) else { return trialRenewPriceLabel(for: product) }
            let isAnnual = product.id == SubscriptionProduct.annual.rawValue
            if let duration = trialDurationText(for: product) {
                return isAnnual
                    ? String(localized: "Free today, \(product.displayPrice)/yr after \(duration)")
                    : String(localized: "Free today, \(product.displayPrice)/mo after \(duration)")
            }
            return isAnnual
                ? String(localized: "Free today, then \(product.displayPrice)/yr")
                : String(localized: "Free today, then \(product.displayPrice)/mo")
        }

        private func trialRenewPriceLabel(for product: Product) -> String {
            product.id == SubscriptionProduct.annual.rawValue
                ? String(localized: "\(product.displayPrice)/yr")
                : String(localized: "\(product.displayPrice)/mo")
        }

        private var selectedReminderDate: Date? {
            guard notificationAuthorized == true,
                  let days = selectedReminderDaysBefore,
                  let trialEnd = trialEndDate(for: activeTrialProduct)
            else { return nil }
            return reminderFireDate(daysBefore: days, trialEnd: trialEnd)
        }

        private var reminderPicker: some View {
            HStack(spacing: 10) {
                Image(systemName: "bell")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(paper.title)
                    .accessibilityHidden(true)

                Picker("Trial reminder", selection: $selectedReminderDaysBefore) {
                    ForEach(reminderOptions, id: \.daysBefore) { option in
                        Text(option.segmentLabel).tag(Optional(option.daysBefore))
                    }
                    Text("Off").tag(Int?.none)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: selectedReminderDaysBefore) { _, newValue in
                    // Surface the notification permission prompt in context the moment the
                    // user opts into a reminder, rather than deferring it to schedule time.
                    guard newValue != nil else { return }
                    notificationAuthorized = nil
                    Task {
                        let granted = await requestNotificationAuthorization()
                        guard selectedReminderDaysBefore == newValue else { return }
                        notificationAuthorized = granted
                        if !granted {
                            selectedReminderDaysBefore = nil
                        }
                    }
                }
            }
        }

        private var trialPrimaryTitle: LocalizedStringKey {
            if let product = activePlanProduct, isEligibleForFreeTrial(product) {
                if storeManager.isPurchasing {
                    return "Starting…"
                }
                if let duration = trialDurationText(for: product) {
                    return "Start \(duration) free trial"
                }
                return "Start free trial"
            }
            if storeManager.isPurchasing {
                return "Subscribing…"
            }
            let isLifetime = activePlanProduct.map { LifetimeProduct.allIdentifiers.contains($0.id) } ?? false
            return isLifetime ? "Unlock Lifetime" : "Continue"
        }

        /// The eligible free-trial introductory offer's period; nil when the product carries none.
        private func freeTrialPeriod(for product: Product?) -> Product.SubscriptionPeriod? {
            guard let product,
                  isEligibleForFreeTrial(product),
                  let offer = product.subscription?.introductoryOffer,
                  offer.paymentMode == .freeTrial
            else { return nil }
            return offer.period
        }

        private func trialDurationText(for product: Product?) -> String? {
            freeTrialPeriod(for: product)?.tlingoDurationText
        }

        private struct ReminderOption {
            let daysBefore: Int
            let segmentLabel: String
        }

        private static let timelineDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return formatter
        }()

        /// When the free trial would end, relative to now. nil when the
        /// resolved product carries no free-trial introductory offer.
        private func trialEndDate(for product: Product?) -> Date? {
            guard let components = freeTrialPeriod(for: product)?.tlingoDateComponents else { return nil }
            return Calendar.current.date(byAdding: components, to: Date())
        }

        /// Reminder fires at 9 AM local on the day `daysBefore` the trial ends.
        private func reminderFireDate(daysBefore: Int, trialEnd: Date) -> Date? {
            let calendar = Calendar.current
            guard let shifted = calendar.date(byAdding: .day, value: -daysBefore, to: trialEnd) else { return nil }
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: shifted)
        }

        private var reminderOptions: [ReminderOption] {
            reminderOptions(for: activeTrialProduct)
        }

        private func reminderOptions(for product: Product?) -> [ReminderOption] {
            guard let trialEnd = trialEndDate(for: product) else { return [] }
            let now = Date()
            return [2, 1].compactMap { days in
                guard let fireDate = reminderFireDate(daysBefore: days, trialEnd: trialEnd), fireDate > now else {
                    return nil
                }
                let segmentLabel = days == 1 ? String(localized: "1 day") : String(localized: "\(days) days")
                return ReminderOption(
                    daysBefore: days,
                    segmentLabel: segmentLabel
                )
            }
        }

        /// Requests local-notification authorization. Local notifications need
        /// no entitlement or Info.plist key — only this runtime authorization,
        /// and asking again once the status is determined is a no-op.
        @discardableResult
        private func requestNotificationAuthorization() async -> Bool {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }

        private func scheduleSelectedReminders() {
            guard let days = selectedReminderDaysBefore,
                  let trialEnd = trialEndDate(for: activeTrialProduct),
                  let fireDate = reminderFireDate(daysBefore: days, trialEnd: trialEnd),
                  fireDate > Date()
            else { return }

            Task {
                guard await requestNotificationAuthorization() else { return }
                let content = UNMutableNotificationContent()
                content.title = String(localized: "Your TLingo trial is ending")
                content.body = days == 1
                    ? String(localized: "Your free trial ends tomorrow. Tap to manage your subscription.")
                    : String(localized: "Your free trial ends in \(days) days. Tap to manage your subscription.")
                content.sound = .default
                TrialReminderNotification.configure(content)
                let triggerComponents = Calendar.current.dateComponents(
                    [.year, .month, .day, .hour, .minute],
                    from: fireDate
                )
                let trigger = UNCalendarNotificationTrigger(dateMatching: triggerComponents, repeats: false)
                let request = UNNotificationRequest(
                    identifier: TrialReminderNotification.identifier,
                    content: content,
                    trigger: trigger
                )
                try? await UNUserNotificationCenter.current().add(request)
            }
        }

        private func loadPremiumModels() async {
            var models = (ModelsService.shared.getCachedModels() ?? []).filter { !$0.hidden }
            if models.isEmpty {
                isLoadingPremiumModels = true
                defer { isLoadingPremiumModels = false }
                models = ((try? await ModelsService.shared.fetchModels()) ?? []).filter { !$0.hidden }
            }
            freeModels = models.filter { !$0.isPremium }
            // The picker showcases "power" models, so exclude nano-tier models.
            // Matched by naming convention (id contains "nano") since the model
            // list is fetched dynamically and carries no explicit tier field.
            let powerModels = models.filter { $0.isPremium && !$0.id.lowercased().contains("nano") }
            premiumModels = powerModels
            if selectedPremiumIDs.isEmpty {
                selectedPremiumIDs = Set(powerModels.prefix(4).map(\.id))
            }
        }

        private func loadTrialProducts() async {
            if storeManager.products.isEmpty {
                await storeManager.loadProducts()
            }

            if selectedPlanProduct == nil {
                selectedPlanProduct = storeManager.annualProduct
                    ?? storeManager.monthlyProduct
                    ?? storeManager.lifetimeProduct
            }

            var eligibleIDs: Set<String> = []
            for product in storeManager.subscriptionProducts {
                guard let subscription = product.subscription,
                      let offer = subscription.introductoryOffer,
                      offer.paymentMode == .freeTrial,
                      await subscription.isEligibleForIntroOffer
                else { continue }
                eligibleIDs.insert(product.id)
            }
            eligibleTrialProductIDs = eligibleIDs
            hasLoadedTrialEligibility = true
        }

        private func advanceFromTryPremium() {
            if isMember {
                animateStep {
                    premiumStage = nil
                }
                return
            }
            Task {
                if !hasLoadedTrialEligibility {
                    await loadTrialProducts()
                }
                animateStep {
                    premiumStage = .trialOffer
                }
            }
        }

        private func startSelectedPlanPurchase() async {
            guard let product = activePlanProduct else { return }
            purchasedTrialProduct = isEligibleForFreeTrial(product) ? product : nil
            await storeManager.purchase(product)
            await entitlement.refresh()
            #if DEBUG
                let shouldFinishForDebugDeviceVerification = storeManager.purchaseFailedDeviceVerification
            #else
                let shouldFinishForDebugDeviceVerification = false
            #endif
            if entitlement.isPro || storeManager.isPremium {
                defaultTranslationOnboardingLogger.info("Premium detected after onboarding purchase; advancing")
                await handlePremiumUnlocked()
            } else if shouldFinishForDebugDeviceVerification {
                defaultTranslationOnboardingLogger
                    .warning("Debug StoreKit invalidDeviceVerification; advancing onboarding test flow")
                await handlePremiumUnlocked()
            } else if let message = storeManager.purchaseError {
                purchasedTrialProduct = nil
                defaultTranslationOnboardingLogger
                    .error("Onboarding purchase failed without premium after refresh: \(message, privacy: .public)")
                purchaseFailureAlert = PurchaseFailureAlert(
                    title: String(localized: "Purchase Not Verified"),
                    message: String(
                        localized: "The App Store could not verify this purchase. Simulator StoreKit may fail test verification."
                    )
                )
            } else {
                purchasedTrialProduct = nil
                defaultTranslationOnboardingLogger
                    .info("Onboarding purchase returned without premium or error; waiting for transaction updates")
            }
        }

        private func handlePremiumUnlocked() async {
            guard !didUnlockPremiumInFlow else { return }
            defaultTranslationOnboardingLogger.info("Premium unlocked during onboarding")
            didUnlockPremiumInFlow = true
            let catalog = ModelsService.shared.getCachedModels() ?? []
            let base = preferences.enabledModelIDs.isEmpty
                ? ModelConfig.defaultEnabledModelIDs(cloudModels: catalog)
                : preferences.enabledModelIDs
            preferences.setEnabledModelIDs(base.union(selectedPremiumIDs))

            let shouldShowReminder = purchasedTrialProduct.map { product in
                trialEndDate(for: product) != nil && !reminderOptions(for: product).isEmpty
            } ?? false
            if shouldShowReminder {
                animateStep {
                    premiumStage = .trialReminder
                }
                return
            }

            await celebrateThenFinish()
        }

        private var footerControls: some View {
            VStack(spacing: 10) {
                switch step {
                case .intro:
                    primaryButton("Continue") { goTo(.tryIt) }
                case .tryIt:
                    if !hasCompletedTranslationDemo, showSkipOption {
                        Button("Skip for now") { goTo(.actions) }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(paper.secondaryText)
                            .frame(minHeight: 44)
                            .buttonStyle(.plain)
                            .transition(.opacity)
                    }
                    primaryButton("Continue", isDisabled: !hasCompletedTranslationDemo) { goTo(.actions) }
                case .actions:
                    primaryButton("Continue") { goTo(.settings) }
                case .settings:
                    if didLeaveForSettings {
                        primaryButton("Continue") { goTo(.provider) }
                        secondaryButton("Open Settings", action: openDefaultTranslationSettings)
                    } else {
                        primaryButton("Open Settings", action: openDefaultTranslationSettings)
                        secondaryButton("Skip for now") { goTo(.provider) }
                    }
                case .provider:
                    primaryButton("Use TLingo models", action: advanceFromProvider)
                    secondaryButton("I have my own provider") {
                        showCustomEndpointSheet = true
                    }
                case .success:
                    successFooter
                }
            }
        }

        private func advanceFromProvider() {
            animateStep {
                step = .success
                if !isMember {
                    premiumStage = .tryPremium
                }
            }
        }

        @ViewBuilder
        private var successFooter: some View {
            switch premiumStage {
            case .none:
                primaryButton("Start translating") {
                    Task { await celebrateThenFinish() }
                }
            case .tryPremium:
                primaryButton("Continue", action: advanceFromTryPremium)
                secondaryButton("Back") {
                    animateStep {
                        premiumStage = nil
                        step = .provider
                    }
                }
            case .trialOffer:
                primaryButton(
                    trialPrimaryTitle,
                    subtitle: trialPrimarySubtitle,
                    isDisabled: storeManager.isPurchasing || activePlanProduct == nil
                ) {
                    Task { await startSelectedPlanPurchase() }
                }
                trialLegalFooter
            case .trialReminder:
                primaryButton("Start translating") {
                    scheduleSelectedReminders()
                    onFinished(.dismissed)
                }
            }
        }

        private static let privacyPolicyURL = URL(
            string: "https://tlingo.zanderwang.com/privacy/"
        )!
        private static let termsOfUseURL = URL(
            string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"
        )!

        private var trialLegalFooter: some View {
            HStack(spacing: 6) {
                Button("Restore") {
                    Task {
                        await storeManager.restorePurchases()
                        await entitlement.refresh()
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(paper.title)
                .buttonStyle(.plain)
                .disabled(storeManager.isPurchasing)

                Text(verbatim: "·")
                Link("Terms of Use", destination: Self.termsOfUseURL)
                Text(verbatim: "·")
                Link("Privacy Policy", destination: Self.privacyPolicyURL)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(paper.subtitle)
            .padding(.top, 12)
        }

        private func primaryButton(
            _ title: LocalizedStringKey,
            subtitle: String? = nil,
            isDisabled: Bool = false,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                VStack(spacing: 2) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .opacity(0.8)
                    }
                }
                .foregroundStyle(paper.buttonText)
                .frame(maxWidth: .infinity)
                .frame(height: subtitle == nil ? DTLayout.primaryButtonHeight : 56)
                .background(Capsule().fill(isDisabled ? paper.disabledButtonFill : paper.buttonFill))
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
        }

        private func secondaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(paper.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        private func openDefaultTranslationSettings() {
            let settingsURL: URL?
            if #available(iOS 18.4, *) {
                settingsURL = URL(string: UIApplication.openDefaultApplicationsSettingsURLString)
            } else {
                settingsURL = URL(string: UIApplication.openSettingsURLString)
            }

            guard let settingsURL else { return }
            isOpeningSettings = true
            UIApplication.shared.open(settingsURL)
        }

        #if DEBUG
            private func applyDebugPage(_ page: String) {
                switch page {
                case "provider", "tryIt":
                    step = page == "provider" ? .provider : .tryIt
                    Task { await loadPremiumModels() }
                case "actions":
                    step = .actions
                case "settings":
                    step = .settings
                case "models":
                    step = .success
                case "tryPremium":
                    step = .success
                    premiumStage = .tryPremium
                    Task { await loadPremiumModels() }
                case "trialOffer", "trialOfferAfterDemo":
                    if page == "trialOfferAfterDemo" {
                        experiencedModels = ["Gemini 4 Hydrogen", "Gemini 4 Carbon"]
                    }
                    step = .success
                    premiumStage = .trialOffer
                    Task { await loadTrialProducts() }
                case "trialReminder":
                    step = .success
                    premiumStage = .trialReminder
                    Task {
                        await loadTrialProducts()
                        if let annual = storeManager.annualProduct {
                            purchasedTrialProduct = annual
                            eligibleTrialProductIDs.insert(annual.id)
                        }
                    }
                default:
                    break
                }
            }
        #endif

        private func celebrateThenFinish() async {
            guard !didTriggerSuccessEffects else { return }
            didTriggerSuccessEffects = true
            withAnimation(.easeOut(duration: 0.25)) {
                showCelebration = true
            }
            try? await Task.sleep(for: .milliseconds(1400))
            animateStep {
                showCelebration = false
            }
            onFinished(.dismissed)
        }
    }

    private struct TrialWaitingDot: View {
        let isDone: Bool

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Circle()
                .fill(isDone ? OnboardingPaperPalette.success : OnboardingPaperPalette.accentDeep)
                .frame(width: 7, height: 7)
                .phaseAnimator([1.0, 0.25]) { content, opacity in
                    content.opacity(isDone || reduceMotion ? 1 : opacity)
                } animation: { _ in
                    .linear(duration: 0.5)
                }
                .accessibilityHidden(true)
        }
    }

    /// Looping finger that long-presses and drags across the practice text so people know it is selectable.
    private struct PracticeSelectionHint: View {
        let phrase: String
        let font: UIFont

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private static let cycle: TimeInterval = 3.4

        var body: some View {
            if reduceMotion {
                frame(progress: 0.75)
            } else {
                TimelineView(.animation) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    frame(progress: time.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle)
                }
            }
        }

        private func frame(progress: Double) -> some View {
            let lineHeight = font.lineHeight
            let phraseWidth = (phrase as NSString).size(withAttributes: [.font: font]).width
            let firstWordWidth = ((phrase.split(separator: " ").first.map(String.init) ?? phrase) as NSString)
                .size(withAttributes: [.font: font]).width

            let approach = Self.ramp(progress, from: 0.05, to: 0.22)
            let pressed = progress > 0.24 && progress < 0.72
            let drag = Self.ramp(progress, from: 0.3, to: 0.62)
            let fadeOut = 1 - Self.ramp(progress, from: 0.86, to: 0.98)
            let highlightWidth = progress < 0.24 ? 0 : firstWordWidth + (phraseWidth - firstWordWidth) * drag
            let fingerX = (progress < 0.3 ? firstWordWidth / 2 : firstWordWidth / 2 + (phraseWidth - firstWordWidth / 2) * drag)
            let fingerY = lineHeight * 0.55 + 36 * (1 - approach)

            return ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(OnboardingPaperPalette.accent.opacity(0.22))
                    .frame(width: max(highlightWidth, 0), height: lineHeight)
                    .opacity(highlightWidth > 0 ? fadeOut : 0)

                Image(systemName: "hand.point.up.left.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(OnboardingPaperPalette.ink)
                    .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2)
                    .scaleEffect(pressed ? 0.88 : 1, anchor: .topLeading)
                    .offset(x: fingerX - 6, y: fingerY)
                    .opacity(approach * fadeOut)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }

        private static func ramp(_ value: Double, from start: Double, to end: Double) -> Double {
            let t = min(max((value - start) / (end - start), 0), 1)
            return t * t * (3 - 2 * t)
        }
    }

    private struct TranslationDemo: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var frame: CGImage?

        var body: some View {
            Color.white
                .overlay {
                    if let frame {
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .task(id: reduceMotion) {
                    guard let data = NSDataAsset(name: "DefaultTranslationHeroAnimation")?.data,
                          let source = CGImageSourceCreateWithData(data as CFData, nil)
                    else { return }
                    let count = CGImageSourceGetCount(source)
                    guard count > 0 else { return }
                    // Frame 54 shows the system Translate command above the selection.
                    var index = reduceMotion ? min(54, count - 1) : 0
                    while !Task.isCancelled {
                        frame = CGImageSourceCreateImageAtIndex(source, index, nil)
                        guard !reduceMotion else { return }
                        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                        let delay = gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.08
                        try? await Task.sleep(for: .seconds(max(0.02, delay)))
                        index = (index + 1) % count
                    }
                }
        }
    }
#endif
