//
//  PaywallView.swift
//  TLingo
//
//  Paywall shell styled after the onboarding paper & receipt language;
//  the purchase body is PaywallAppStoreContent (StoreKit 2 IAP).
//

import ShareCore
import StoreKit
import SwiftUI

enum PaywallFeatureLockReason: Equatable {
    case general
    case realtime
    case premiumModels
    case history
}

enum PaywallPresentationContext: Equatable, Identifiable {
    case standard
    case firstRunOnboarding
    case lifetimeExitOffer
    case settingsUpgrade
    case featureLocked(PaywallFeatureLockReason)

    var id: String {
        switch self {
        case .standard: return "standard"
        case .firstRunOnboarding: return "firstRunOnboarding"
        case .lifetimeExitOffer: return "lifetimeExitOffer"
        case .settingsUpgrade: return "settingsUpgrade"
        case let .featureLocked(reason): return "featureLocked-\(reason)"
        }
    }

    static var featureLocked: PaywallPresentationContext {
        .featureLocked(.general)
    }

    var showsContinueFree: Bool {
        self == .firstRunOnboarding
    }

    var lockReason: PaywallFeatureLockReason? {
        if case let .featureLocked(reason) = self {
            return reason
        }
        return nil
    }
}

struct PaywallView: View {
    let context: PaywallPresentationContext
    let prioritizeLifetime: Bool
    let onContinueFree: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var storeManager = StoreManager.shared
    @ObservedObject private var entitlement = Entitlement.shared
    @ObservedObject private var offerWindow = LifetimeOfferWindow.shared

    @State private var selectedProduct: Product?
    @State private var selectedTrialDuration: String?
    @State private var celebrate = false
    @State private var didCelebrate = false

    init(
        context: PaywallPresentationContext = .standard,
        prioritizeLifetime: Bool = false,
        onContinueFree: (() -> Void)? = nil
    ) {
        self.context = context
        self.prioritizeLifetime = prioritizeLifetime
        self.onContinueFree = onContinueFree
    }

    @ThemeColors private var colors: AppColorPalette

    private var hasUpgradeOptions: Bool {
        currentTierPriority < 2
    }

    private var isShowingActiveExitOffer: Bool {
        context == .lifetimeExitOffer
            && !entitlement.isPro
            && offerWindow.isActive(isPremium: entitlement.isPro)
            && storeManager.lifetimeExitOfferProduct != nil
    }

    private var showsSubtitle: Bool {
        !hasUpgradeOptions
            || entitlement.isPro
            || isShowingActiveExitOffer
            || (context.lockReason != nil && context.lockReason != .general)
    }

    private var currentTierPriority: Int {
        guard let productID = storeManager.activePremiumProductID else { return -1 }
        return PremiumProduct.tierPriority(for: productID)
    }

    private var headlineText: LocalizedStringKey {
        guard hasUpgradeOptions else { return "Premium Active" }
        if entitlement.isPro {
            return "Upgrade Your Plan"
        }
        if isShowingActiveExitOffer {
            return "A one-time gift for you"
        }
        switch context.lockReason {
        case .realtime:
            return "Translate speech in real time"
        case .premiumModels:
            return "Unlock flagship AI models"
        case .history:
            return "Keep and review every translation"
        case .general, .none:
            return "Upgrade to TLingo Pro"
        }
    }

    private var subtitleText: LocalizedStringKey {
        guard hasUpgradeOptions else { return "Thank you for your support" }
        if entitlement.isPro {
            return "Switch to a higher tier for even more value"
        }
        if isShowingActiveExitOffer {
            return "We pay AI providers for every translation.\nSupport TLingo — this offer won't return."
        }
        switch context.lockReason {
        case .realtime:
            return "Live bilingual captions for meetings, videos, and talks"
        case .premiumModels:
            return "Compare top models for natural tone and nuance"
        case .history:
            return "Full history, audio review, and sync across devices"
        case .general, .none:
            return "One subscription across iPhone, iPad, and Mac"
        }
    }

    private var dueTodayText: String {
        guard let product = selectedProduct else { return "" }
        if selectedTrialDuration != nil {
            return Decimal.zero.formatted(product.priceFormatStyle)
        }
        return product.displayPrice
    }

    private struct LifetimeOfferBreakdown {
        let regularPrice: String
        let discountPercent: Int?
        let discountAmount: String
    }

    private var lifetimeOfferBreakdown: LifetimeOfferBreakdown? {
        guard selectedProduct?.id == LifetimeProduct.exitOffer.rawValue,
              let offer = selectedProduct,
              let regular = storeManager.lifetimeProduct,
              regular.price > offer.price
        else { return nil }
        let savings = regular.price - offer.price
        let percent = LifetimeOfferWindow.discountPercent(regular: regular, offer: offer)
        return LifetimeOfferBreakdown(
            regularPrice: regular.displayPrice,
            discountPercent: percent,
            discountAmount: (-savings).formatted(offer.priceFormatStyle)
        )
    }

    @ViewBuilder
    private var lifetimeOfferCountdownBadge: some View {
        if !entitlement.isPro,
           offerWindow.isActive(isPremium: entitlement.isPro),
           storeManager.lifetimeExitOfferProduct != nil
        {
            TimelineView(.periodic(from: LifetimeOfferWindow.alignedSecondStart, by: 1)) { timeline in
                let remaining = offerWindow.remaining(at: timeline.date)
                if remaining > 0 {
                    let isUrgent = remaining <= LifetimeOfferWindow.urgentThreshold
                    let countdown = LifetimeOfferWindow.formattedCountdown(remaining)
                    let terracotta = Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
                    let foreground: Color = if isUrgent {
                        .white
                    } else if colorScheme == .dark {
                        Color(red: 244 / 255, green: 165 / 255, blue: 125 / 255)
                    } else {
                        Color(red: 180 / 255, green: 72 / 255, blue: 22 / 255)
                    }
                    let background: Color = isUrgent
                        ? terracotta
                        : terracotta.opacity(colorScheme == .dark ? 0.18 : 0.12)
                    let border: Color = isUrgent
                        ? .clear
                        : terracotta.opacity(colorScheme == .dark ? 0.42 : 0.34)

                    HStack(spacing: 6) {
                        Image(systemName: "gift.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Offer ends in \(countdown)")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                    }
                    .foregroundStyle(foreground)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(background))
                    .overlay(Capsule().stroke(border, lineWidth: 1))
                    .accessibilityIdentifier("paywall_offer_countdown")
                }
            }
        }
    }

    var body: some View {
        layout
            .tint(colors.accent)
            .debugPurchaseAlert(isEnabled: true)
            .task(id: storeManager.products.map(\.id).joined(separator: "|")) {
                if storeManager.products.isEmpty {
                    await storeManager.loadProducts()
                }
            }
            .onChange(of: storeManager.activePremiumProductID) { _, newID in
                if newID != nil {
                    triggerCelebration()
                }
            }
            .onChange(of: entitlement.isPro) { wasPro, isPro in
                if !wasPro, isPro {
                    triggerCelebration()
                }
            }
    }

    private var purchaseContent: some View {
        PaywallAppStoreContent(
            colors: colors,
            usesPaperStyle: usesPaperStyle,
            prioritizeLifetime: prioritizeLifetime,
            selectedProduct: $selectedProduct,
            selectedTrialDuration: $selectedTrialDuration
        )
    }

    private var usesPaperStyle: Bool {
        #if os(iOS)
            true
        #else
            false
        #endif
    }

    @ViewBuilder
    private var celebrationOverlay: some View {
        if celebrate {
            CelebrationOverlay(colors: colors)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    #if os(iOS)
        private var paper: OnboardingPaperPalette {
            OnboardingPaperPalette(colorScheme: colorScheme)
        }

        private var layout: some View {
            NavigationStack {
                ZStack {
                    paper.background.ignoresSafeArea()

                    ScrollView {
                        VStack(spacing: 14) {
                            VStack(spacing: 5) {
                                Text(headlineText)
                                    .font(.system(size: 27, weight: .bold))
                                    .foregroundStyle(paper.title)
                                    .multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.85)
                                    .lineLimit(2)

                                if showsSubtitle {
                                    Text(subtitleText)
                                        .font(.system(size: 14))
                                        .foregroundStyle(paper.subtitle)
                                        .multilineTextAlignment(.center)
                                }
                            }
                            .padding(.horizontal, 20)

                            lifetimeOfferCountdownBadge

                            paywallReceiptCard
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        topHeaderBar
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        bottomStickyDock
                    }
                }
                .navigationTitle("")
                .toolbar(.hidden, for: .navigationBar)
                .overlay { celebrationOverlay }
            }
        }

        private var topHeaderBar: some View {
            HStack {
                DeviceFamilyChip()
                Spacer()
                closeButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 6)
        }

        private var paywallReceiptCard: some View {
            ReceiptPaper(
                width: 326,
                spacing: 10,
                insets: EdgeInsets(top: 10, leading: 18, bottom: 12, trailing: 18)
            ) {
                if context.lockReason == .realtime {
                    ReceiptHeader(number: 2) {
                        Text(verbatim: "LIVE CAPTIONS · EN → ZH")
                    } trailing: {
                        EmptyView()
                    }
                    ReceiptRule()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("“Let’s align on the Q4 launch timeline before we finalize pricing.”")
                            .font(.system(size: 12))
                            .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                        Text("“在确定最终定价之前，我们先对齐一下 Q4 的上线时间表。”")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(OnboardingPaperPalette.ink)
                    }

                    ReceiptRule()

                    VStack(alignment: .leading, spacing: 7) {
                        receiptCheckRow("Flagship AI Models")
                        receiptCheckRow("Works across iPhone, iPad, and Mac")
                    }
                } else {
                    ReceiptHeader(number: 1) {
                        Text(verbatim: "TLINGO PRO")
                    } trailing: {
                        EmptyView()
                    }
                    ReceiptRule()

                    ProBenefits()
                }

                if hasUpgradeOptions, !dueTodayText.isEmpty {
                    ReceiptRule()
                    VStack(spacing: 6) {
                        if let breakdown = lifetimeOfferBreakdown {
                            HStack {
                                Text("ORIGINAL")
                                Spacer(minLength: 8)
                                Text(verbatim: breakdown.regularPrice)
                                    .strikethrough()
                            }
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(OnboardingPaperPalette.inkSecondary)

                            HStack(spacing: 6) {
                                Text("DISCOUNT")
                                if let percent = breakdown.discountPercent {
                                    Text(verbatim: "-\(percent)%")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(OnboardingPaperPalette.accent))
                                }
                                Spacer(minLength: 8)
                                Text(verbatim: breakdown.discountAmount)
                            }
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OnboardingPaperPalette.accentDeep)
                        }

                        HStack {
                            Text("DUE TODAY")
                            Spacer(minLength: 8)
                            Text(verbatim: dueTodayText)
                                .foregroundStyle(
                                    selectedTrialDuration != nil
                                        ? OnboardingPaperPalette.success
                                        : OnboardingPaperPalette.ink
                                )
                        }
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                    }
                }
            }
        }

        private func receiptCheckRow(_ title: LocalizedStringKey) -> some View {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(OnboardingPaperPalette.accent)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OnboardingPaperPalette.ink)
                }
            }
        }

        private var bottomStickyDock: some View {
            VStack(spacing: 8) {
                purchaseContent

                if context.showsContinueFree, !entitlement.isPro {
                    Button {
                        close()
                    } label: {
                        Text("Continue Free")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(paper.subtitle)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 12)
            .background(
                (colorScheme == .dark ? Color(rgb: 0x181411) : Color(rgb: 0xF7F3EC))
                    .opacity(0.96)
                    .ignoresSafeArea(edges: .bottom)
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(
                        colorScheme == .dark
                            ? Color(rgb: 0xF3ECE3).opacity(0.1)
                            : OnboardingPaperPalette.rule.opacity(0.45)
                    )
                    .frame(height: 1)
            }
        }
    #else
        /// Two-pane sheet sized to its content: value proposition on the left,
        /// plans and checkout on the right, so no toolbar strips or empty bands.
        private var layout: some View {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        PaywallHero(
                            colors: colors,
                            headline: headlineText,
                            subtitle: subtitleText,
                            alignment: .leading
                        )
                        lifetimeOfferCountdownBadge
                        PaywallFeatures(colors: colors, showsCard: false)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 32)
                }
                .scrollIndicators(.never)
                .frame(width: 320)
                .background(
                    LinearGradient(
                        colors: [colors.accent.opacity(0.16), colors.accent.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                Divider()

                ViewThatFits(in: .vertical) {
                    purchaseColumn
                        .frame(maxHeight: .infinity)
                    ScrollView { purchaseColumn }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: 780, height: 580)
            .background(colors.background)
            .overlay(alignment: .topTrailing) {
                closeButton
                    .keyboardShortcut(.cancelAction)
                    .padding(14)
            }
            .overlay { celebrationOverlay }
        }

        private var purchaseColumn: some View {
            VStack(spacing: 16) {
                purchaseContent
            }
            .padding(.top, 48)
            .padding(.bottom, 24)
            .padding(.horizontal, 8)
        }
    #endif

    private var closeButton: some View {
        Button {
            close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
            #if os(iOS)
                .foregroundStyle(paper.subtitle)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.08)
                            : paper.paper.opacity(0.85)
                    )
                )
                .overlay(
                    Circle().stroke(
                        colorScheme == .dark
                            ? Color.white.opacity(0.14)
                            : OnboardingPaperPalette.ink.opacity(0.12),
                        lineWidth: 1
                    )
                )
            #else
                .foregroundStyle(colors.textSecondary.opacity(0.6))
                .frame(width: 32, height: 32)
                .tlingoGlassCircle(.control, interactive: true)
            #endif
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("Close")
    }

    private func close() {
        onContinueFree?()
        dismiss()
    }

    private func triggerCelebration() {
        guard !didCelebrate else { return }
        didCelebrate = true
        withAnimation(.easeOut(duration: 0.3)) {
            celebrate = true
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            dismiss()
        }
    }
}

// MARK: - Debug purchase notice

extension View {
    @ViewBuilder
    func debugPurchaseAlert(isEnabled: Bool = true) -> some View {
        #if DEBUG
            modifier(DebugPurchaseAlert(isEnabled: isEnabled))
        #else
            self
        #endif
    }
}

#if DEBUG
    private struct DebugPurchaseAlert: ViewModifier {
        let isEnabled: Bool

        @ObservedObject private var storeManager = StoreManager.shared

        private var isPresented: Binding<Bool> {
            Binding(
                get: { isEnabled && storeManager.debugPurchasedProductID != nil },
                set: {
                    if !$0 {
                        storeManager.debugPurchasedProductID = nil
                    }
                }
            )
        }

        func body(content: Content) -> some View {
            content.alert(Text(verbatim: "Debug: Purchase Succeeded"), isPresented: isPresented) {
                Button(role: .cancel) {} label: { Text(verbatim: "OK") }
            } message: {
                Text(
                    verbatim: "\(storeManager.debugPurchasedProductID ?? "") was purchased in the StoreKit sandbox. Debug Premium is off, so Premium stays locked and this screen stays open. Release builds unlock Premium and close it."
                )
            }
        }
    }
#endif

// MARK: - Shared building blocks (macOS + Reusable Card)

struct PaywallHero: View {
    let colors: AppColorPalette
    let headline: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var alignment: HorizontalAlignment = .center

    var body: some View {
        VStack(alignment: alignment, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(colors.accent)

            Text(headline)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(colors.textPrimary)

            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(colors.textSecondary)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
        }
        .padding(.top, 8)
    }
}

struct PaywallFeatures: View {
    let colors: AppColorPalette
    var showsCard = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            row(
                icon: "sparkles",
                title: "Flagship AI Models",
                description: "Compare top models for natural tone and nuance"
            )
            row(
                icon: "waveform.and.mic",
                title: "Real-Time Speech & Captions",
                description: "Live bilingual captions for meetings and videos"
            )
            row(
                icon: "macbook.and.iphone",
                title: "iPhone, iPad & Mac Included",
                description: "Always up-to-date, with Family Sharing on Annual"
            )
        }
        .padding(showsCard ? 20 : 0)
        .background(PaywallCard(colors: colors).opacity(showsCard ? 1 : 0))
    }

    private func row(icon: String, title: LocalizedStringKey, description: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(colors.accent)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
            }
        }
    }
}

/// Common card surface (rounded fill + 1pt divider stroke). Use as a
/// `.background()` for any boxed paywall section.
struct PaywallCard: View {
    let colors: AppColorPalette

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(colors.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.divider, lineWidth: 1)
            )
    }
}

// MARK: - Celebration

/// Full-screen confetti burst + "Thank you" toast shown right after a
/// successful subscription / restore. Self-contained: pure SwiftUI, no
/// third-party deps. Auto-fades; caller dismisses the sheet on a timer.
struct CelebrationOverlay: View {
    let colors: AppColorPalette
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let toastTopInset: CGFloat?

    @State private var animate = false

    init(
        colors: AppColorPalette,
        title: LocalizedStringKey = "Thank You for Subscribing!",
        subtitle: LocalizedStringKey = "Premium features are now unlocked.",
        toastTopInset: CGFloat? = nil
    ) {
        self.colors = colors
        self.title = title
        self.subtitle = subtitle
        self.toastTopInset = toastTopInset
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.001)

            ConfettiBurst()

            VStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 56, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.yellow, Color.orange],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .scaleEffect(animate ? 1 : 0.4)
                    .opacity(animate ? 1 : 0)
                    .animation(.spring(response: 0.45, dampingFraction: 0.6), value: animate)

                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.textPrimary)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .tlingoGlassSurface(
                cornerRadius: 18,
                tint: colors.cardBackground.opacity(0.18)
            )
            .shadow(color: .black.opacity(0.18), radius: 20, x: 0, y: 8)
            .opacity(animate ? 1 : 0)
            .scaleEffect(animate ? 1 : 0.85)
            .animation(.spring(response: 0.5, dampingFraction: 0.75), value: animate)
            .padding(.top, toastTopInset ?? 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: toastTopInset == nil ? .center : .top)
        }
        .ignoresSafeArea()
        .onAppear { animate = true }
    }
}

/// Confetti falling once from the top edge, shared by celebrations and What's New.
struct ConfettiBurst: View {
    private static let pieces: [ConfettiPiece] = (0 ..< 70).map { _ in ConfettiPiece.random() }

    @State private var animate = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Self.pieces) { piece in
                    Rectangle()
                        .fill(piece.color)
                        .frame(width: piece.size.width, height: piece.size.height)
                        .rotationEffect(.degrees(animate ? piece.endRotation : piece.startRotation))
                        .position(
                            x: geo.size.width * piece.startX,
                            y: animate ? geo.size.height + 40 : -40
                        )
                        .opacity(animate ? 0 : 1)
                        .animation(
                            .easeIn(duration: piece.duration).delay(piece.delay),
                            value: animate
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { animate = true }
    }
}

private struct ConfettiPiece: Identifiable {
    let id = UUID()
    let color: Color
    let size: CGSize
    let startX: CGFloat
    let startRotation: Double
    let endRotation: Double
    let duration: Double
    let delay: Double

    static func random() -> ConfettiPiece {
        let palette: [Color] = [.pink, .orange, .yellow, .green, .blue, .purple, .red, .mint]
        let width = CGFloat.random(in: 6 ... 10)
        let height = CGFloat.random(in: 10 ... 16)
        return ConfettiPiece(
            color: palette.randomElement() ?? .yellow,
            size: CGSize(width: width, height: height),
            startX: CGFloat.random(in: 0 ... 1),
            startRotation: Double.random(in: 0 ... 360),
            endRotation: Double.random(in: 360 ... 1080),
            duration: Double.random(in: 1.2 ... 1.8),
            delay: Double.random(in: 0 ... 0.25)
        )
    }
}
