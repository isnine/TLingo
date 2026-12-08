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

    private enum Constants {
        enum Layout {
            static let wideWidthThreshold: CGFloat = 430
            static let horizontalPaddingWide: CGFloat = 28
            static let horizontalPaddingNarrow: CGFloat = 20
            static let mediaWidthMax: CGFloat = 380
            static let safeAreaPaddingFloor: CGFloat = 16
            static let topPaddingExtra: CGFloat = 12
            static let footerBottomPaddingExtra: CGFloat = 8
            static let compactHeightThreshold: CGFloat = 780
            static let contentTopSpacingCompact: CGFloat = 18
            static let contentTopSpacingRegular: CGFloat = 24

            static let footerBottomPadding: CGFloat = 14
            static let footerTopSpacing: CGFloat = 20
            static let scrollBottomInset: CGFloat = 110
            static let scrollFooterTopPadding: CGFloat = 20
            static let footerControlsSpacing: CGFloat = 10
            static let legalTopPadding: CGFloat = 12
            static let legalLinkSpacing: CGFloat = 6

            static let introSpacing: CGFloat = 26
            static let introTextReservedHeight: CGFloat = 176
            static let textBlockSpacing: CGFloat = 8
            static let bodyLineSpacing: CGFloat = 2

            static let primaryButtonHeight: CGFloat = 50
            static let secondaryButtonHeight: CGFloat = 42

            static let dotsBottomSpacing: CGFloat = 10
            static let receiptTitleSpacing: CGFloat = 28
            static let reminderTopSpacing: CGFloat = 22
            static let trialTitleTopSpacing: CGFloat = 24
            static let trialFeaturesTopSpacing: CGFloat = 16
            static let trialFeatureSpacing: CGFloat = 12

            static let dotSpacing: CGFloat = 8
            static let dotActiveWidth: CGFloat = 20
            static let dotSize: CGFloat = 7
            static let dotTouchHeight: CGFloat = dotSize + 16
        }

        enum Media {
            static let tryItGifSize = CGSize(width: 150, height: 200)
        }

        enum Receipt {
            static let settingsWidth: CGFloat = 310
            static let tryItWidth: CGFloat = 290
            static let modelsWidth: CGFloat = 290
            static let tryPremiumWidth: CGFloat = 300
            static let trialWidth: CGFloat = 320
            static let reminderWidth: CGFloat = 320
        }

        enum FontSize {
            static let pageTitle: CGFloat = 28
            static let body: CGFloat = 15
            static let caption: CGFloat = 14
            static let legalLink: CGFloat = 11
            static let primaryButton: CGFloat = 17
            static let secondaryButton: CGFloat = 15
        }

        enum Radius {
            static let receiptMedia: CGFloat = 10
            static let receiptGif: CGFloat = 8
        }

        enum Stroke {
            static let hairline: CGFloat = 1
        }

        enum Animation {
            static let stepTransition: Double = 0.2
            static let celebrationIn: Double = 0.25
        }

        enum Timing {
            static let skipRevealSecond = 2
            static let celebrationVisibleMs = 1400
        }

        enum GIF {
            static let defaultFrameDuration: TimeInterval = 0.08
            static let minimumFrameDuration: TimeInterval = 0.02
        }

        enum Premium {
            static let loadingVerticalPadding: CGFloat = 20
            static let monogramSize: CGFloat = 30
        }
    }

    struct DefaultTranslationOnboardingView: View {
        let onFinished: (DefaultTranslationOnboardingOutcome) -> Void

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.scenePhase) private var scenePhase
        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject private var storeManager = StoreManager.shared
        @ObservedObject private var entitlement = Entitlement.shared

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
        @State private var freeModels: [ModelConfig] = []
        @State private var showCustomEndpointSheet = false
        @State private var trialFeatures: [OnboardingFeature] = []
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

        private var selectablePremiumModels: [ModelConfig] {
            premiumModels.filter { $0.isPremium && (!$0.hidden || selectedPremiumIDs.contains($0.id)) }
        }

        private var trialModels: [ModelConfig] {
            selectablePremiumModels.filter { selectedPremiumIDs.contains($0.id) }
        }

        private struct LayoutMetrics {
            let horizontalPadding: CGFloat
            let mediaWidth: CGFloat
            let topPadding: CGFloat
            let contentTopSpacing: CGFloat
            let footerBottomPadding: CGFloat
            let fixedContentHeight: CGFloat

            init(size: CGSize, safeAreaInsets: EdgeInsets) {
                horizontalPadding = size.width >= Constants.Layout.wideWidthThreshold
                    ? Constants.Layout.horizontalPaddingWide
                    : Constants.Layout.horizontalPaddingNarrow
                mediaWidth = min(size.width - horizontalPadding * 2, Constants.Layout.mediaWidthMax)
                // The GeometryReader already sits inside the safe area, so only pad
                // by the full floor where the device has no inset of its own.
                topPadding = safeAreaInsets.top > 0 ? Constants.Layout.topPaddingExtra : Constants.Layout.safeAreaPaddingFloor
                contentTopSpacing = size.height < Constants.Layout.compactHeightThreshold
                    ? Constants.Layout.contentTopSpacingCompact
                    : Constants.Layout.contentTopSpacingRegular
                footerBottomPadding = safeAreaInsets.bottom > 0
                    ? Constants.Layout.footerBottomPaddingExtra
                    : Constants.Layout.safeAreaPaddingFloor

                let fixedFooterHeight = Constants.Layout.footerTopSpacing
                    + Constants.Layout.primaryButtonHeight
                    + Constants.Layout.footerBottomPadding
                    + Constants.Layout.dotTouchHeight
                    + footerBottomPadding
                fixedContentHeight = max(0, size.height - topPadding - fixedFooterHeight)
            }

            func mediaHeight(aspectRatio: CGFloat, maxHeight: CGFloat) -> CGFloat {
                min(mediaWidth / aspectRatio, maxHeight)
            }

            func heroScale() -> CGFloat {
                let hero = TypewriterHero.size
                let availableHeight = fixedContentHeight
                    - Constants.Layout.introSpacing
                    - Constants.Layout.introTextReservedHeight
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
                    paper.background
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            dismissKeyboard()
                        }

                    ViewThatFits(in: .vertical) {
                        fixedLayout(metrics: metrics)
                        scrollingLayout(metrics: metrics)
                    }

                    if step == .success, premiumStage == .trialOffer {
                        VStack {
                            HStack {
                                Text(verbatim: "IPHONE · IPAD · MAC")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(paper.subtitle)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(
                                            colorScheme == .dark
                                                ? Color.white.opacity(0.07)
                                                : paper.paper.opacity(0.85)
                                        )
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            OnboardingPaperPalette.rule.opacity(colorScheme == .dark ? 0.25 : 0.45),
                                            lineWidth: 1
                                        )
                                    )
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
                        .padding(.top, metrics.topPadding)
                        .padding(.horizontal, metrics.horizontalPadding)
                    }

                    if showCelebration {
                        CelebrationOverlay(
                            colors: colors,
                            title: celebrationTitle,
                            subtitle: celebrationSubtitle,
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
                        step = .success
                        premiumStage = .trialOffer
                        Task { await loadTrialProducts() }
                        Task { trialFeatures = (try? await OnboardingFeaturesService.fetch()) ?? [] }
                    }
                    if let page = UserDefaults.standard.string(forKey: "TLingoOnboardingPage") {
                        applyDebugPage(page)
                    }
                #endif
                preferences.refreshFromDefaults()
                if premiumModels.isEmpty, freeModels.isEmpty {
                    Task { await loadPremiumModels() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            .onChange(of: step) { _, newStep in
                switch newStep {
                case .tryIt:
                    showSkipOption = false
                    if premiumModels.isEmpty, freeModels.isEmpty {
                        Task { await loadPremiumModels() }
                    }
                case .provider, .settings:
                    if premiumModels.isEmpty, freeModels.isEmpty {
                        Task { await loadPremiumModels() }
                    }
                default:
                    break
                }
            }
            .task(id: step) {
                guard step == .tryIt, !hasCompletedTranslationDemo else { return }
                do {
                    try await Task.sleep(for: .seconds(Constants.Timing.skipRevealSecond))
                } catch {
                    return
                }
                guard !hasCompletedTranslationDemo else { return }
                withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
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
                if trialFeatures.isEmpty {
                    trialFeatures = (try? await OnboardingFeaturesService.fetch()) ?? []
                }
            }
            .debugPurchaseAlert(isEnabled: trialSheetRequest == nil)
            .sheet(item: $trialSheetRequest) { request in
                OnboardingTrialSheet(mode: request.mode, inputText: request.inputText, trialModels: request.models)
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

        private func dismissKeyboard() {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        @ViewBuilder
        private func fixedLayout(metrics: LayoutMetrics) -> some View {
            VStack(spacing: 0) {
                pageContent(metrics: metrics, fill: true)
                    .padding(.top, metrics.topPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if premiumStage != .trialReminder {
                    progressDots
                        .padding(.top, Constants.Layout.footerTopSpacing)
                        .padding(.bottom, Constants.Layout.dotsBottomSpacing)
                }

                footerControls
                    .padding(.top, premiumStage == .trialReminder ? Constants.Layout.footerTopSpacing : 0)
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
                        .padding(.bottom, Constants.Layout.scrollBottomInset)
                }
                .padding(.horizontal, metrics.horizontalPadding)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Constants.Layout.dotsBottomSpacing) {
                    if premiumStage != .trialReminder {
                        progressDots
                    }
                    footerControls
                }
                .padding(.horizontal, metrics.horizontalPadding)
                .padding(.bottom, metrics.footerBottomPadding)
                .padding(.top, Constants.Layout.scrollFooterTopPadding)
                .background(paper.solidBackground)
            }
        }

        @ViewBuilder
        private func pageContent(metrics: LayoutMetrics, fill: Bool) -> some View {
            switch step {
            case .intro:
                centeredContent(fill: fill) { introPage(metrics: metrics) }
            case .provider:
                centeredContent(fill: fill) { providerPage }
            case .settings:
                centeredContent(fill: fill) { settingsPage }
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
            if let premiumStage {
                return premiumBaseIndex + premiumStage.rawValue
            }
            return step.rawValue
        }

        private var progressDots: some View {
            HStack(spacing: 0) {
                ForEach(0 ..< progressTotal, id: \.self) { index in
                    Button {
                        goToPage(index)
                    } label: {
                        Capsule()
                            .fill(
                                index == progressIndex ? paper.dotActive : paper.dotInactive
                            )
                            .frame(
                                width: index == progressIndex ? Constants.Layout.dotActiveWidth : Constants.Layout.dotSize,
                                height: Constants.Layout.dotSize
                            )
                            .padding(.horizontal, Constants.Layout.dotSpacing / 2)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .animation(.easeInOut(duration: Constants.Animation.stepTransition), value: progressIndex)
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
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                let baseStepCount = premiumBaseIndex
                if index < baseStepCount {
                    premiumStage = nil
                    step = Step(rawValue: index) ?? step
                } else {
                    step = .success
                    premiumStage = PremiumStage(rawValue: index - baseStepCount)
                }
            }
        }

        private func introPage(metrics: LayoutMetrics) -> some View {
            let scale = metrics.heroScale()

            return VStack(spacing: Constants.Layout.introSpacing) {
                TypewriterHero()
                    .scaleEffect(scale, anchor: .top)
                    .frame(width: TypewriterHero.size.width * scale, height: TypewriterHero.size.height * scale)

                pageTitle("One sentence, many translations")
            }
        }

        private func pageTitle(_ title: LocalizedStringKey) -> some View {
            Text(title)
                .font(.system(size: Constants.FontSize.pageTitle, weight: .bold))
                .foregroundStyle(paper.title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }

        private func receiptPage(
            _ title: LocalizedStringKey,
            @ViewBuilder receipt: () -> some View
        ) -> some View {
            VStack(spacing: Constants.Layout.receiptTitleSpacing) {
                receipt()
                pageTitle(title)
            }
            .frame(maxWidth: .infinity)
        }

        private var providerPage: some View {
            receiptPage("The latest models") {
                ReceiptPaper(
                    width: Constants.Receipt.modelsWidth,
                    spacing: 2,
                    insets: EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 18)
                ) {
                    ReceiptHeader(number: 4) {
                        Text(verbatim: "MODELS")
                    }
                    ReceiptRule()
                        .padding(.bottom, 4)
                    if premiumModels.isEmpty, freeModels.isEmpty, isLoadingPremiumModels {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Constants.Premium.loadingVerticalPadding)
                    } else {
                        ForEach(premiumModels, id: \.id) { model in
                            catalogModelRow(model, tag: "PRO", isPro: true)
                        }
                        if !premiumModels.isEmpty, !freeModels.isEmpty {
                            ReceiptRule()
                                .padding(.vertical, 4)
                        }
                        ForEach(freeModels, id: \.id) { model in
                            catalogModelRow(model, tag: "FREE", isPro: false)
                        }
                    }
                }
            }
        }

        private func catalogModelRow(_ model: ModelConfig, tag: String, isPro: Bool) -> some View {
            HStack(spacing: 12) {
                Text(verbatim: String(model.displayName.prefix(1)).uppercased())
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: Constants.Premium.monogramSize, height: Constants.Premium.monogramSize)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OnboardingPaperPalette.ink)
                    )
                    .accessibilityHidden(true)
                Text(model.displayName)
                    .font(.system(size: Constants.FontSize.body, weight: .semibold))
                    .foregroundStyle(OnboardingPaperPalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: tag)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(isPro ? .white : OnboardingPaperPalette.inkSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isPro ? OnboardingPaperPalette.accent : OnboardingPaperPalette.ink.opacity(0.08)))
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
        }

        private var settingsPage: some View {
            receiptPage("Use TLingo in every app") {
                ReceiptPaper(width: Constants.Receipt.settingsWidth) {
                    ReceiptHeader(number: 3)
                    ReceiptRule()
                    Text("Settings › Apps › Default Apps")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                    Image("DefaultTranslationSettings")
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: Constants.Radius.receiptMedia, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Constants.Radius.receiptMedia, style: .continuous)
                                .stroke(.black.opacity(0.06), lineWidth: Constants.Stroke.hairline)
                        )
                        .accessibilityLabel(Text("Translation set to TLingo in Default Apps"))
                }
            }
        }

        private var tryItPage: some View {
            receiptPage(hasCompletedTranslationDemo ? "Ready" : "Try it now") {
                ReceiptPaper(width: Constants.Receipt.tryItWidth) {
                    ReceiptHeader(number: 2, leading: { EmptyView() }, trailing: {
                        TrialWaitingDot(isDone: hasCompletedTranslationDemo)
                    })
                    ReceiptRule()
                    AnimatedGIFView(assetName: "DefaultTranslationHeroAnimation")
                        .frame(width: Constants.Media.tryItGifSize.width, height: Constants.Media.tryItGifSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: Constants.Radius.receiptGif, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Constants.Radius.receiptGif, style: .continuous)
                                .stroke(.black.opacity(0.08), lineWidth: Constants.Stroke.hairline)
                        )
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
                    .overlay(alignment: .bottomTrailing) {
                        if hasCompletedTranslationDemo {
                            ReceiptStamp(title: "RECEIVED ✓")
                                .offset(x: 6, y: 12)
                        }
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
                ReceiptPaper(
                    width: Constants.Receipt.modelsWidth,
                    spacing: 6,
                    insets: EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 18)
                ) {
                    ReceiptHeader(number: 5) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(OnboardingPaperPalette.accent)
                            .accessibilityLabel(Text("Premium Models"))
                    }
                    ReceiptRule()
                        .padding(.bottom, 4)
                    ForEach(premiumModels.filter { $0.isPremium && !$0.hidden }, id: \.id) { model in
                        HStack(spacing: 12) {
                            Text(verbatim: String(model.displayName.prefix(1)).uppercased())
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: Constants.Premium.monogramSize, height: Constants.Premium.monogramSize)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(OnboardingPaperPalette.ink)
                                )
                                .accessibilityHidden(true)
                            Text(model.displayName)
                                .font(.system(size: Constants.FontSize.body, weight: .semibold))
                                .foregroundStyle(OnboardingPaperPalette.ink)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 2)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    ReceiptStamp(title: "UNLOCKED ✓")
                        .offset(x: 6, y: 12)
                }
            }
        }

        private var tryPremiumPage: some View {
            receiptPage("Try Grammar Check") {
                ReceiptPaper(width: Constants.Receipt.tryPremiumWidth) {
                    ReceiptHeader(number: 5) {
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
                        customActionTitle: String(localized: "Translate"),
                        onCustomAction: { selectedText in
                            presentTrialSheet(inputText: selectedText)
                        },
                        onFeedback: {
                            composeFeedbackEmail()
                        }
                    )
                    .padding(.horizontal, -8)
                }
            }
        }

        private func composeFeedbackEmail() {
            let draft = FeedbackMail.makeDraft(isPremium: entitlement.isPro)
            feedbackDraft = draft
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
            hasCompletedTranslationDemo = true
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
            guard let product else { return false }
            return eligibleTrialProductIDs.contains(product.id)
        }

        private var trialOfferPage: some View {
            VStack(spacing: 0) {
                pageTitle(trialOfferHeadline)
                    .padding(.top, 28)
                    .padding(.bottom, 16)

                ReceiptPaper(
                    width: Constants.Receipt.trialWidth,
                    spacing: 10,
                    insets: EdgeInsets(top: 14, leading: 20, bottom: 16, trailing: 20)
                ) {
                    ReceiptHeader(number: 6) {
                        Text(verbatim: "PRO")
                    }
                    if !trialFeatures.isEmpty {
                        ReceiptRule()
                        trialFeatureList
                            .padding(.top, 2)
                    }
                }

                trialPlansSection
                    .padding(.top, 16)
            }
            .frame(maxWidth: .infinity)
        }

        private var trialReminderPage: some View {
            VStack(spacing: 0) {
                pageTitle("Thank You for Subscribing!")
                    .padding(.top, 28)
                    .padding(.bottom, 16)

                ReceiptPaper(
                    width: Constants.Receipt.trialWidth,
                    spacing: 10,
                    insets: EdgeInsets(top: 14, leading: 20, bottom: 16, trailing: 20)
                ) {
                    ReceiptHeader(number: 7) {
                        Text(verbatim: "PRO")
                    }
                    if let product = activeTrialProduct, let trialEnd = trialEndDate(for: product) {
                        ReceiptRule()
                        TrialTimeline(
                            startDate: Self.timelineDateFormatter.string(from: Date()).uppercased(),
                            reminderDate: selectedReminderDate.map { Self.timelineDateFormatter.string(from: $0).uppercased() },
                            renewDate: Self.timelineDateFormatter.string(from: trialEnd).uppercased(),
                            renewPrice: trialRenewPriceLabel(for: product)
                        )
                        .padding(.vertical, 6)
                    }
                    ReceiptRule()
                    Group {
                        if let reminderDate = selectedReminderDate {
                            Text("We'll remind you on \(Self.timelineDateFormatter.string(from: reminderDate)).")
                        } else {
                            Text("We'll remind you before your trial ends, so you can cancel in time.")
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                }

                if !reminderOptions.isEmpty {
                    reminderPicker
                        .frame(width: Constants.Receipt.reminderWidth)
                        .padding(.top, Constants.Layout.reminderTopSpacing)
                }
            }
            .frame(maxWidth: .infinity)
        }

        private var planCardSurface: Color {
            colorScheme == .dark ? Color(rgb: 0xF3ECE3).opacity(0.06) : paper.paper
        }

        private var planCardUnselectedBorder: Color {
            OnboardingPaperPalette.rule.opacity(colorScheme == .dark ? 0.35 : 0.65)
        }

        private var trialPlansSection: some View {
            let annual = storeManager.annualProduct
            let lifetime = storeManager.lifetimeProduct
            let monthly = storeManager.monthlyProduct

            return VStack(spacing: 8) {
                if let annual {
                    annualPlanCard(product: annual)
                }

                if lifetime != nil || monthly != nil {
                    HStack(spacing: 8) {
                        if let lifetime {
                            compactLifetimePlanCard(product: lifetime)
                        }
                        if let monthly {
                            compactMonthlyPlanCard(product: monthly)
                        }
                    }
                }
            }
        }

        private func annualPlanCard(product: Product) -> some View {
            let isSelected = activePlanProduct?.id == product.id
            let perMonth = (product.price / 12).formatted(product.priceFormatStyle)
            let badge = annualBadge(annual: product, monthly: storeManager.monthlyProduct)
            let trialText = trialDurationText(for: product)

            return Button {
                withAnimation(.easeInOut(duration: 0.18)) { selectedPlanProduct = product }
            } label: {
                HStack(spacing: 12) {
                    Circle()
                        .stroke(isSelected ? paper.buttonFill : planCardUnselectedBorder, lineWidth: isSelected ? 6 : 1.5)
                        .frame(width: 20, height: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Annual")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(paper.title)
                            Text(badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(paper.buttonText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(paper.buttonFill))
                        }
                        if let trialText {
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
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(planCardSurface))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(isSelected ? paper.buttonFill : planCardUnselectedBorder, lineWidth: isSelected ? 2 : 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_plan_annual")
        }

        private func compactLifetimePlanCard(product: Product) -> some View {
            let isSelected = activePlanProduct?.id == product.id

            return Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedPlanProduct = product
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Lifetime")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(paper.title)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(product.displayPrice)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(paper.title)
                    }

                    Text("One-time purchase")
                        .font(.system(size: 11))
                        .foregroundStyle(paper.subtitle)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(planCardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isSelected ? paper.buttonFill : planCardUnselectedBorder, lineWidth: isSelected ? 2 : 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_plan_lifetime")
        }

        private func compactMonthlyPlanCard(product: Product) -> some View {
            let isSelected = activePlanProduct?.id == product.id

            return Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedPlanProduct = product
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Monthly")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(paper.title)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(product.displayPrice)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(paper.title)
                    }

                    Text("Billed monthly")
                        .font(.system(size: 11))
                        .foregroundStyle(paper.subtitle)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(planCardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isSelected ? paper.buttonFill : planCardUnselectedBorder, lineWidth: isSelected ? 2 : 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding_plan_monthly")
        }

        private func annualBadge(annual: Product, monthly: Product?) -> LocalizedStringKey {
            guard let monthly, monthly.price > 0 else { return "BEST VALUE" }
            let saving = 1 - annual.price / (monthly.price * 12)
            let percent = Int(NSDecimalNumber(decimal: saving * 100).doubleValue.rounded(.down))
            return percent > 0 ? "SAVE \(percent)%" : "BEST VALUE"
        }

        private var trialFeatureList: some View {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(trialFeatures) { feature in
                    if let (title, symbol) = Self.trialFeatureLabel(feature.id) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(OnboardingPaperPalette.accent)
                                .frame(width: 20, alignment: .center)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(OnboardingPaperPalette.ink)
                                if !feature.models.isEmpty {
                                    Text(verbatim: feature.models.joined(separator: " · "))
                                        .font(.system(size: 11))
                                        .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private static func trialFeatureLabel(_ id: String) -> (LocalizedStringKey, String)? {
            switch id {
            case "live_speech": ("Live speech translation", "mic")
            case "unlimited_translations": ("Unlimited translations", "text.alignleft")
            case "premium_models": ("Premium AI models", "sparkles")
            default: nil
            }
        }

        private var trialOfferHeadline: LocalizedStringKey {
            isEligibleForFreeTrial(activePlanProduct)
                ? "Try Pro free"
                : "Unlock every AI translation model"
        }

        private var trialPrimarySubtitle: String? {
            guard let product = activePlanProduct else { return nil }
            if LifetimeProduct.allIdentifiers.contains(product.id) {
                return String(localized: "One-time payment of \(product.displayPrice). No recurring charges.")
            }
            let isAnnual = product.id == SubscriptionProduct.annual.rawValue
            if isEligibleForFreeTrial(product) {
                if let duration = trialDurationText(for: product) {
                    return isAnnual
                        ? String(localized: "Free today, \(product.displayPrice)/yr after \(duration)")
                        : String(localized: "Free today, \(product.displayPrice)/mo after \(duration)")
                }
                return isAnnual
                    ? String(localized: "Free today, then \(product.displayPrice)/yr")
                    : String(localized: "Free today, then \(product.displayPrice)/mo")
            }
            return isAnnual
                ? String(localized: "\(product.displayPrice)/yr")
                : String(localized: "\(product.displayPrice)/mo")
        }

        private func trialRenewPriceLabel(for product: Product) -> String {
            product.id == SubscriptionProduct.annual.rawValue
                ? String(localized: "\(product.displayPrice)/yr")
                : String(localized: "\(product.displayPrice)/mo")
        }

        private var selectedReminderDate: Date? {
            guard let days = selectedReminderDaysBefore,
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
                    if newValue != nil { requestNotificationPermission() }
                }
            }
        }

        private var trialPrimaryTitle: LocalizedStringKey {
            guard let product = activePlanProduct else {
                return storeManager.isPurchasing ? "Subscribing…" : "Continue"
            }
            if isEligibleForFreeTrial(product) {
                if storeManager.isPurchasing {
                    return "Starting…"
                }
                if let duration = trialDurationText(for: product) {
                    return "Start \(duration) free trial"
                }
                return "Start free trial"
            }
            if LifetimeProduct.allIdentifiers.contains(product.id) {
                return storeManager.isPurchasing ? "Subscribing…" : "Unlock Lifetime"
            }
            return storeManager.isPurchasing ? "Subscribing…" : "Continue"
        }

        /// Maps a free-trial introductory offer's period to `DateComponents`,
        /// shared by the duration label and the trial-end date math so the two
        /// stay in sync. `.week` uses `weekOfMonth` (== `day * 7` for arithmetic)
        /// so the formatter can render "1 week" rather than "7 days".
        private func trialPeriodComponents(_ period: Product.SubscriptionPeriod) -> DateComponents? {
            var components = DateComponents()
            switch period.unit {
            case .day: components.day = period.value
            case .week: components.weekOfMonth = period.value
            case .month: components.month = period.value
            case .year: components.year = period.value
            @unknown default: return nil
            }
            return components
        }

        private func trialDurationText(for product: Product?) -> String? {
            guard let product,
                  isEligibleForFreeTrial(product),
                  let offer = product.subscription?.introductoryOffer,
                  offer.paymentMode == .freeTrial,
                  let components = trialPeriodComponents(offer.period)
            else { return nil }
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .full
            formatter.allowedUnits = [.day, .weekOfMonth, .month, .year]
            formatter.maximumUnitCount = 1
            return formatter.string(from: components)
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
            guard let product,
                  isEligibleForFreeTrial(product),
                  let offer = product.subscription?.introductoryOffer,
                  offer.paymentMode == .freeTrial,
                  let components = trialPeriodComponents(offer.period)
            else { return nil }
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

        /// Surface the notification permission prompt in context the moment the
        /// user opts into a reminder, rather than deferring it to schedule time.
        private func requestNotificationPermission() {
            Task { await requestNotificationAuthorization() }
        }

        private func scheduleSelectedReminders() {
            guard let days = selectedReminderDaysBefore,
                  let trialEnd = trialEndDate(for: activeTrialProduct),
                  let fireDate = reminderFireDate(daysBefore: days, trialEnd: trialEnd),
                  fireDate > Date()
            else { return }

            Task {
                guard await requestNotificationAuthorization() else { return }
                let center = UNUserNotificationCenter.current()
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
                try? await center.add(request)
            }
        }

        private func loadPremiumModels() async {
            let cached = (ModelsService.shared.getCachedModels() ?? []).filter { !$0.hidden }
            if !cached.isEmpty {
                applyCatalogModels(cached)
                return
            }
            isLoadingPremiumModels = true
            defer { isLoadingPremiumModels = false }
            let fetched = (try? await ModelsService.shared.fetchModels()) ?? []
            applyCatalogModels(fetched.filter { !$0.hidden })
        }

        private func applyCatalogModels(_ models: [ModelConfig]) {
            freeModels = models.filter { !$0.isPremium }
            applyPremiumModels(models.filter(\.isPremium))
        }

        private func applyPremiumModels(_ models: [ModelConfig]) {
            // The picker showcases "power" models, so exclude nano-tier models.
            // Matched by naming convention (id contains "nano") since the model
            // list is fetched dynamically and carries no explicit tier field.
            let powerModels = models.filter { !$0.id.lowercased().contains("nano") }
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
                withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                    premiumStage = nil
                }
                return
            }
            Task {
                if !hasLoadedTrialEligibility {
                    await loadTrialProducts()
                }
                withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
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
                withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                    premiumStage = .trialReminder
                }
                return
            }

            await celebrateThenFinish()
        }

        @ViewBuilder
        private var footerControls: some View {
            VStack(spacing: Constants.Layout.footerControlsSpacing) {
                switch step {
                case .intro:
                    primaryButton("Continue", action: advanceToTryIt)
                case .tryIt:
                    if !hasCompletedTranslationDemo, showSkipOption {
                        Button("Skip for now", action: advanceToSettings)
                            .font(.system(size: Constants.FontSize.caption, weight: .semibold))
                            .foregroundStyle(OnboardingPaperPalette.accentDeep)
                            .buttonStyle(.plain)
                            .transition(.opacity)
                    }
                    primaryButton("Continue", isDisabled: !hasCompletedTranslationDemo, action: advanceToSettings)
                case .settings:
                    if didLeaveForSettings {
                        primaryButton("Continue", action: advanceToProvider)
                        secondaryButton("Open Settings", action: openDefaultTranslationSettings)
                    } else {
                        primaryButton("Open Settings", action: openDefaultTranslationSettings)
                        secondaryButton("Skip for now", action: advanceToProvider)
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

        private func advanceToTryIt() {
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                step = .tryIt
            }
        }

        private func advanceToSettings() {
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                step = .settings
            }
        }

        private func advanceToProvider() {
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
                step = .provider
            }
        }

        private func advanceFromProvider() {
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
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
                primaryButton("Continue") {
                    advanceFromTryPremium()
                }
                secondaryButton("Back") {
                    withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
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
            HStack(spacing: Constants.Layout.legalLinkSpacing) {
                Button("Restore") {
                    Task {
                        await storeManager.restorePurchases()
                        await entitlement.refresh()
                    }
                }
                .font(.system(size: Constants.FontSize.legalLink, weight: .semibold))
                .foregroundStyle(paper.title)
                .buttonStyle(.plain)
                .disabled(storeManager.isPurchasing)

                Text(verbatim: "·")
                Link("Terms of Use", destination: Self.termsOfUseURL)
                Text(verbatim: "·")
                Link("Privacy Policy", destination: Self.privacyPolicyURL)
            }
            .font(.system(size: Constants.FontSize.legalLink, weight: .medium))
            .foregroundStyle(paper.subtitle)
            .padding(.top, Constants.Layout.legalTopPadding)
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
                        .font(.system(size: Constants.FontSize.primaryButton, weight: .semibold))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .opacity(0.8)
                    }
                }
                .foregroundStyle(paper.buttonText)
                .frame(maxWidth: .infinity)
                .frame(height: subtitle == nil ? Constants.Layout.primaryButtonHeight : 56)
                .background(Capsule().fill(isDisabled ? paper.disabledButtonFill : paper.buttonFill))
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
        }

        private func secondaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: Constants.FontSize.secondaryButton, weight: .medium))
                    .foregroundStyle(paper.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: Constants.Layout.secondaryButtonHeight)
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

        private func handleScenePhaseChange(_ phase: ScenePhase) {
            if phase == .background, isOpeningSettings {
                isOpeningSettings = false
                didLeaveForSettings = true
            }
            guard phase == .active else { return }
            preferences.refreshFromDefaults()
        }

        #if DEBUG
            private func applyDebugPage(_ page: String) {
                switch page {
                case "provider":
                    step = .provider
                    Task { await loadPremiumModels() }
                case "settings":
                    step = .settings
                case "tryIt":
                    step = .tryIt
                    Task { await loadPremiumModels() }
                case "models":
                    step = .success
                case "tryPremium":
                    step = .success
                    premiumStage = .tryPremium
                    Task { await loadPremiumModels() }
                case "trialOffer":
                    step = .success
                    premiumStage = .trialOffer
                    Task { await loadTrialProducts() }
                    Task { trialFeatures = (try? await OnboardingFeaturesService.fetch()) ?? [] }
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

        private var celebrationTitle: LocalizedStringKey {
            didUnlockPremiumInFlow ? "Thank You for Subscribing!" : "TLingo is ready"
        }

        private var celebrationSubtitle: LocalizedStringKey {
            didUnlockPremiumInFlow
                ? "Premium features are now unlocked."
                : "Selected text translation is working."
        }

        private func celebrateThenFinish() async {
            guard !didTriggerSuccessEffects else { return }
            didTriggerSuccessEffects = true
            withAnimation(.easeOut(duration: Constants.Animation.celebrationIn)) {
                showCelebration = true
            }
            try? await Task.sleep(for: .milliseconds(Constants.Timing.celebrationVisibleMs))
            withAnimation(.easeInOut(duration: Constants.Animation.stepTransition)) {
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

    private struct AnimatedGIFView: UIViewRepresentable {
        let assetName: String

        func makeUIView(context _: Context) -> UIImageView {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            imageView.backgroundColor = .clear
            imageView.image = animatedImage()
            imageView.startAnimating()
            return imageView
        }

        func updateUIView(_ imageView: UIImageView, context _: Context) {
            if imageView.image == nil {
                imageView.image = animatedImage()
            }
            imageView.startAnimating()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIImageView, context _: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }

        private func animatedImage() -> UIImage? {
            guard let data = NSDataAsset(name: assetName)?.data,
                  let source = CGImageSourceCreateWithData(data as CFData, nil)
            else { return nil }

            let frameCount = CGImageSourceGetCount(source)
            var frames: [UIImage] = []
            var duration = 0.0

            for index in 0 ..< frameCount {
                guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
                frames.append(UIImage(cgImage: cgImage))
                duration += frameDuration(at: index, source: source)
            }

            guard !frames.isEmpty else { return nil }
            return UIImage.animatedImage(with: frames, duration: duration)
        }

        private func frameDuration(at index: Int, source: CGImageSource) -> TimeInterval {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gifProperties = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            else { return Constants.GIF.defaultFrameDuration }

            let unclampedDelay = gifProperties[kCGImagePropertyGIFUnclampedDelayTime] as? TimeInterval
            let delay = gifProperties[kCGImagePropertyGIFDelayTime] as? TimeInterval
            let duration = unclampedDelay ?? delay ?? Constants.GIF.defaultFrameDuration
            return duration < Constants.GIF.minimumFrameDuration ? Constants.GIF.defaultFrameDuration : duration
        }
    }

    #Preview {
        DefaultTranslationOnboardingView { _ in }
    }
#endif
