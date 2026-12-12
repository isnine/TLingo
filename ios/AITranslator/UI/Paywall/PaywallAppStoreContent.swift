//
//  PaywallAppStoreContent.swift
//  TLingo
//
//  App Store target paywall body: StoreKit 2 product list (Annual default +
//  real 30-minute Lifetime discount + Monthly), subscribe button,
//  dynamic single-line Guideline 3.1.2 disclosure, and legal footer.
//

import ShareCore
import StoreKit
import SwiftUI

struct PaywallAppStoreContent: View {
    let colors: AppColorPalette
    var usesPaperStyle = false
    var prioritizeLifetime = false
    var onDecline: (() -> Void)?
    @Binding var selectedProduct: Product?
    @Binding var selectedTrialDuration: String?

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var storeManager = StoreManager.shared
    @ObservedObject private var entitlement = Entitlement.shared
    @ObservedObject private var offerWindow = LifetimeOfferWindow.shared
    @State private var trialDurations: [String: String] = [:]

    private var currentTierPriority: Int {
        guard let productID = storeManager.activePremiumProductID else { return -1 }
        return PremiumProduct.tierPriority(for: productID)
    }

    private var hasUpgradeOptions: Bool {
        currentTierPriority < 2
    }

    private func isUpgrade(_ product: Product) -> Bool {
        PremiumProduct.tierPriority(for: product.id) > currentTierPriority
    }

    private var defaultProduct: Product? {
        if prioritizeLifetime {
            if let lifetime = activeLifetimeProduct(at: Date()), isUpgrade(lifetime) { return lifetime }
            if let annual = storeManager.annualProduct, isUpgrade(annual) { return annual }
            return nil
        }
        if let annual = storeManager.annualProduct, isUpgrade(annual) { return annual }
        if let lifetime = activeLifetimeProduct(at: Date()), isUpgrade(lifetime) { return lifetime }
        return nil
    }

    private func activeLifetimeProduct(at date: Date) -> Product? {
        if !entitlement.isPro,
           offerWindow.isActive(at: date, isPremium: entitlement.isPro),
           let offer = storeManager.lifetimeExitOfferProduct
        {
            return offer
        }
        return storeManager.lifetimeProduct
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let now = timeline.date
            let remaining = offerWindow.remaining(at: now)
            let isLifetimeOfferActive = !entitlement.isPro
                && remaining > 0
                && storeManager.lifetimeExitOfferProduct != nil

            VStack(spacing: 10) {
                if hasUpgradeOptions {
                    productsSection(now: now, remaining: remaining, isLifetimeOfferActive: isLifetimeOfferActive)
                    subscribeButton(isLifetimeOfferActive: isLifetimeOfferActive)
                    if let onDecline {
                        Button("I'm not ready to support TLingo yet", action: onDecline)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(secondaryText)
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                    }
                    if !prioritizeLifetime {
                        dynamicPriceDisclosure(isLifetimeOfferActive: isLifetimeOfferActive)
                    }
                    legalFooter
                } else {
                    currentPlanBadge
                    legalFooter
                }
            }
            .onChange(of: isLifetimeOfferActive) { _, isActive in
                guard !isActive,
                      selectedProduct?.id == LifetimeProduct.exitOffer.rawValue,
                      let regular = storeManager.lifetimeProduct
                else { return }
                selectedProduct = regular
            }
        }
        .task(id: storeManager.products.map(\.id).joined(separator: "|")) {
            await loadTrialDurations()
            if selectedProduct == nil {
                selectedProduct = defaultProduct
            }
            syncSelectedTrialDuration()
        }
        .onAppear {
            if selectedProduct == nil {
                selectedProduct = defaultProduct
            }
            syncSelectedTrialDuration()
        }
        .onChange(of: selectedProduct?.id) { _, _ in
            syncSelectedTrialDuration()
        }
    }

    private func syncSelectedTrialDuration() {
        selectedTrialDuration = selectedProduct.flatMap { trialDurations[$0.id] }
    }

    private func loadTrialDurations() async {
        var result: [String: String] = [:]
        for product in storeManager.subscriptionProducts {
            guard let subscription = product.subscription,
                  let offer = subscription.introductoryOffer,
                  offer.paymentMode == .freeTrial,
                  let duration = offer.period.tlingoDurationText
            else { continue }
            if await subscription.isEligibleForIntroOffer {
                result[product.id] = duration
            }
        }
        trialDurations = result
        syncSelectedTrialDuration()
    }

    // MARK: - Palette helpers

    private var primaryText: Color {
        guard usesPaperStyle else { return colors.textPrimary }
        return colorScheme == .dark ? .white : Color(red: 42 / 255, green: 38 / 255, blue: 34 / 255)
    }

    private var secondaryText: Color {
        guard usesPaperStyle else { return colors.textSecondary }
        return colorScheme == .dark
            ? Color(red: 199 / 255, green: 190 / 255, blue: 178 / 255)
            : Color(red: 107 / 255, green: 98 / 255, blue: 88 / 255)
    }

    private var cardSurface: Color {
        guard usesPaperStyle else { return colors.cardBackground }
        return colorScheme == .dark
            ? Color(red: 243 / 255, green: 236 / 255, blue: 227 / 255).opacity(0.06)
            : Color(red: 251 / 255, green: 248 / 255, blue: 241 / 255)
    }

    private var selectedBorderColor: Color {
        guard usesPaperStyle else { return colors.accent }
        return colorScheme == .dark
            ? Color(red: 243 / 255, green: 236 / 255, blue: 227 / 255)
            : Color(red: 42 / 255, green: 38 / 255, blue: 34 / 255)
    }

    private var unselectedBorderColor: Color {
        guard usesPaperStyle else { return colors.divider }
        return colorScheme == .dark
            ? Color(red: 243 / 255, green: 236 / 255, blue: 227 / 255).opacity(0.14)
            : Color(red: 181 / 255, green: 170 / 255, blue: 156 / 255).opacity(0.55)
    }

    private var terracotta: Color {
        Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
    }

    private var terracottaText: Color {
        colorScheme == .dark
            ? Color(red: 244 / 255, green: 165 / 255, blue: 125 / 255)
            : Color(red: 180 / 255, green: 72 / 255, blue: 22 / 255)
    }

    // MARK: - Products

    private func productsSection(now: Date, remaining: TimeInterval, isLifetimeOfferActive: Bool) -> some View {
        let annual = storeManager.annualProduct.flatMap { isUpgrade($0) ? $0 : nil }
        let monthly = storeManager.monthlyProduct.flatMap { isUpgrade($0) ? $0 : nil }
        let lifetime = activeLifetimeProduct(at: now).flatMap { isUpgrade($0) ? $0 : nil }

        return VStack(spacing: 8) {
            if prioritizeLifetime, let lifetime {
                lifetimeHeroRow(
                    product: lifetime,
                    regular: storeManager.lifetimeProduct,
                    remaining: remaining,
                    isOfferActive: isLifetimeOfferActive
                )

                if annual != nil || monthly != nil {
                    HStack(spacing: 8) {
                        if let annual {
                            compactAnnualCard(product: annual)
                        }
                        if let monthly {
                            compactMonthlyCard(product: monthly)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                if let annual {
                    annualHeroRow(product: annual)
                }

                if lifetime != nil || monthly != nil {
                    HStack(spacing: 8) {
                        if let lifetime {
                            compactLifetimeCard(
                                product: lifetime,
                                regular: storeManager.lifetimeProduct,
                                remaining: remaining,
                                isOfferActive: isLifetimeOfferActive
                            )
                        }
                        if let monthly {
                            compactMonthlyCard(product: monthly)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    /// Selectable plan chrome shared by every plan card. A live Lifetime offer tints the card terracotta.
    private func planButton(
        _ product: Product,
        radius: CGFloat,
        isOfferActive: Bool = false,
        highlightsSelection: Bool = false,
        identifier: String,
        @ViewBuilder label: () -> some View
    ) -> some View {
        let isSelected = selectedProduct?.id == product.id
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = isOfferActive
            ? terracotta.opacity(colorScheme == .dark ? 0.14 : 0.08)
            : (highlightsSelection && isSelected && !usesPaperStyle ? colors.accent.opacity(0.08) : cardSurface)
        let stroke = isSelected
            ? (isOfferActive ? terracotta : selectedBorderColor)
            : (isOfferActive ? terracotta.opacity(0.65) : unselectedBorderColor)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            label()
                .background(shape.fill(fill))
                .overlay(shape.stroke(stroke, lineWidth: isSelected ? 2 : (isOfferActive ? 1.5 : 1)))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_\(identifier)")
    }

    private func radio(for product: Product, isOfferActive: Bool = false) -> some View {
        let isSelected = selectedProduct?.id == product.id
        return Circle()
            .stroke(
                isSelected ? (isOfferActive ? terracotta : selectedBorderColor) : unselectedBorderColor,
                lineWidth: isSelected ? 6 : 1.5
            )
            .frame(width: 20, height: 20)
    }

    private func planBadge(_ text: Text, fill: Color, foreground: Color) -> some View {
        text
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(fill))
    }

    private var badgeForeground: Color {
        guard usesPaperStyle else { return .white }
        return colorScheme == .dark
            ? Color(red: 28 / 255, green: 28 / 255, blue: 34 / 255)
            : Color(red: 251 / 255, green: 248 / 255, blue: 241 / 255)
    }

    private func heroTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(primaryText)
    }

    private func heroDetail(_ text: Text) -> some View {
        text
            .font(.system(size: 12))
            .foregroundStyle(secondaryText)
            .lineLimit(1)
    }

    private func heroPrice(_ product: Product) -> some View {
        Text(product.displayPrice)
            .font(.system(size: 17, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(primaryText)
    }

    private func lifetimeHeroRow(
        product: Product,
        regular: Product?,
        remaining: TimeInterval,
        isOfferActive: Bool
    ) -> some View {
        let percent = isOfferActive ? LifetimeOfferWindow.discountPercent(regular: regular, offer: product) : nil
        let countdown = LifetimeOfferWindow.formattedCountdown(remaining)

        return planButton(product, radius: 14, isOfferActive: isOfferActive, identifier: "lifetime") {
            HStack(spacing: 12) {
                radio(for: product, isOfferActive: isOfferActive)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        heroTitle("Lifetime")

                        if isOfferActive {
                            planBadge(
                                Text(verbatim: percent.map { "-\($0)%" } ?? "OFFER"),
                                fill: terracotta,
                                foreground: .white
                            )
                        } else {
                            planBadge(Text("BEST VALUE"), fill: selectedBorderColor, foreground: badgeForeground)
                        }
                    }

                    if isOfferActive {
                        Text(verbatim: "\(countdown) left")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(terracottaText)
                            .lineLimit(1)
                    } else {
                        heroDetail(Text("One-time purchase"))
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if isOfferActive, let regular {
                            Text(regular.displayPrice)
                                .font(.system(size: 12, design: .rounded))
                                .monospacedDigit()
                                .strikethrough()
                                .foregroundStyle(secondaryText)
                        }
                        heroPrice(product)
                    }
                    Text("forever")
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
    }

    private func annualHeroRow(product: Product) -> some View {
        let perMonth = (product.price / 12).formatted(product.priceFormatStyle)

        return planButton(product, radius: 14, highlightsSelection: true, identifier: "annual") {
            HStack(spacing: 12) {
                radio(for: product)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        heroTitle("Annual")
                        planBadge(
                            Text(annualBadge(annual: product, monthly: storeManager.monthlyProduct)),
                            fill: selectedBorderColor,
                            foreground: badgeForeground
                        )
                    }

                    if let trialText = trialDurations[product.id] {
                        heroDetail(Text("\(perMonth)/mo · \(trialText) free trial"))
                    } else {
                        heroDetail(Text("\(perMonth)/mo, billed annually"))
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 0) {
                    heroPrice(product)
                    Text("/ year")
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    /// Small plan card: title and price on top, one detail line below.
    private func compactCard(
        _ product: Product,
        title: LocalizedStringKey,
        identifier: String,
        regular: Product? = nil,
        isOfferActive: Bool = false,
        @ViewBuilder detail: () -> some View
    ) -> some View {
        planButton(product, radius: 12, isOfferActive: isOfferActive, identifier: identifier) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(product.displayPrice)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                }

                if isOfferActive, let regular {
                    Text(regular.displayPrice)
                        .font(.system(size: 11, design: .rounded))
                        .monospacedDigit()
                        .strikethrough()
                        .foregroundStyle(secondaryText)
                }
                detail()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func compactDetail(_ text: Text) -> some View {
        text
            .font(.system(size: 11))
            .foregroundStyle(secondaryText)
            .lineLimit(1)
    }

    private func compactAnnualCard(product: Product) -> some View {
        let perMonth = (product.price / 12).formatted(product.priceFormatStyle)
        return compactCard(product, title: "Annual", identifier: "annual") {
            compactDetail(Text("\(perMonth)/mo"))
        }
    }

    private func compactLifetimeCard(
        product: Product,
        regular: Product?,
        remaining: TimeInterval,
        isOfferActive: Bool
    ) -> some View {
        let percent = isOfferActive ? LifetimeOfferWindow.discountPercent(regular: regular, offer: product) : nil
        let countdown = LifetimeOfferWindow.formattedCountdown(remaining)

        return compactCard(
            product,
            title: "Lifetime",
            identifier: "lifetime",
            regular: regular,
            isOfferActive: isOfferActive
        ) {
            if isOfferActive {
                Label(percent.map { "-\($0)% · \(countdown)" } ?? countdown, systemImage: "timer")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(terracottaText)
                    .lineLimit(1)
            } else {
                compactDetail(Text("One-time purchase"))
            }
        }
    }

    private func compactMonthlyCard(product: Product) -> some View {
        compactCard(product, title: "Monthly", identifier: "monthly") {
            compactDetail(Text("Billed monthly"))
        }
    }

    private func annualBadge(annual: Product, monthly: Product?) -> LocalizedStringKey {
        guard let monthly, monthly.price > 0 else { return "BEST VALUE" }
        let saving = 1 - annual.price / (monthly.price * 12)
        let percent = Int(NSDecimalNumber(decimal: saving * 100).doubleValue.rounded(.down))
        return percent > 0 ? "SAVE \(percent)%" : "BEST VALUE"
    }

    private func subscribeButtonTitle(for product: Product?) -> String {
        guard let product else { return String(localized: "Continue") }
        if let trial = trialDurations[product.id] {
            return String(localized: "Start \(trial) Free Trial")
        }
        if LifetimeProduct.allIdentifiers.contains(product.id) {
            return String(localized: "Unlock Lifetime — \(product.displayPrice)")
        }
        switch product.id {
        case SubscriptionProduct.annual.rawValue:
            return String(localized: "Continue Annual")
        default:
            return String(localized: "Continue")
        }
    }

    // MARK: - Subscribe button

    private func subscribeButton(isLifetimeOfferActive: Bool) -> some View {
        let hasSelection = selectedProduct != nil

        return Button {
            guard let product = selectedProduct else { return }
            Task { await storeManager.purchase(product) }
        } label: {
            HStack(spacing: 8) {
                if storeManager.isPurchasing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ctaForeground)
                }

                Text(storeManager.isPurchasing ? String(localized: "Processing") : subscribeButtonTitle(for: selectedProduct))
                    .font(.system(size: 16, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .foregroundStyle(hasSelection ? ctaForeground : secondaryText.opacity(0.6))
            .background {
                if usesPaperStyle {
                    Capsule().fill(hasSelection ? ctaBackground : selectedBorderColor.opacity(0.28))
                } else {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(hasSelection ? colors.accentFill : colors.divider)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(selectedProduct == nil || storeManager.isPurchasing)
        .padding(.horizontal, 20)
        .accessibilityIdentifier("paywall_subscribe_button")
    }

    private var ctaBackground: Color {
        guard usesPaperStyle else { return colors.accentFill }
        return colorScheme == .dark
            ? Color(red: 243 / 255, green: 236 / 255, blue: 227 / 255)
            : Color(red: 42 / 255, green: 38 / 255, blue: 34 / 255)
    }

    private var ctaForeground: Color {
        guard usesPaperStyle else { return .white }
        return colorScheme == .dark
            ? Color(red: 28 / 255, green: 28 / 255, blue: 34 / 255)
            : .white
    }

    // MARK: - Guideline 3.1.2 Single-Line Dynamic Price Disclosure

    private func dynamicPriceDisclosure(isLifetimeOfferActive: Bool) -> some View {
        Text(priceDisclosureLine(isLifetimeOfferActive: isLifetimeOfferActive))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(secondaryText)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
    }

    private func priceDisclosureLine(isLifetimeOfferActive: Bool) -> String {
        guard let product = selectedProduct else {
            return String(localized: "Cancel anytime in App Store settings.")
        }
        if LifetimeProduct.allIdentifiers.contains(product.id) {
            if isLifetimeOfferActive,
               product.id == LifetimeProduct.exitOffer.rawValue,
               let regular = storeManager.lifetimeProduct
            {
                return String(localized: "One-time payment. Price returns to \(regular.displayPrice) when timer ends.")
            }
            return String(localized: "One-time payment of \(product.displayPrice). No recurring charges.")
        }
        if let trial = trialDurations[product.id] {
            let period = product.id == SubscriptionProduct.annual.rawValue
                ? String(localized: "year")
                : String(localized: "month")
            return String(localized: "\(trial) free, then \(product.displayPrice)/\(period). Cancel anytime.")
        }
        if product.id == SubscriptionProduct.annual.rawValue {
            return String(localized: "\(product.displayPrice)/year, billed annually. Cancel anytime.")
        }
        return String(localized: "\(product.displayPrice)/month, billed monthly. Cancel anytime.")
    }

    // MARK: - Current plan badge (Lifetime)

    private var currentPlanBadge: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)

            Text("You have the best plan")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(primaryText)

            Text(entitlement.state.settingsSubtitle)
                .font(.system(size: 14))
                .foregroundStyle(secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(unselectedBorderColor, lineWidth: 1)
                )
        )
        .padding(.horizontal, 20)
    }

    // MARK: - Legal

    private static let privacyPolicyURL = URL(
        string: "https://tlingo.zanderwang.com/privacy/"
    )!
    private static let termsOfUseURL = URL(
        string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"
    )!

    private var legalFooter: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    Task { await storeManager.restorePurchases() }
                } label: {
                    Text("Restore")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(primaryText)
                }
                .buttonStyle(.plain)

                Text(verbatim: "·")
                Link("Terms of Use", destination: Self.termsOfUseURL)
                Text(verbatim: "·")
                Link("Privacy Policy", destination: Self.privacyPolicyURL)
            }
            .font(.system(size: 11))
            .foregroundStyle(secondaryText)

            if let id = selectedProduct?.id, !LifetimeProduct.allIdentifiers.contains(id) {
                Text("Subscriptions renew automatically unless canceled at least 24 hours before period end.")
                    .font(.system(size: 10))
                    .foregroundStyle(secondaryText.opacity(0.75))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 24)
    }
}

extension Product.SubscriptionPeriod {
    /// The period as `DateComponents`, shared by trial labels and trial-end date math. `.week` uses
    /// `weekOfMonth` (== `day * 7` for arithmetic) so the formatter can say "1 week" rather than "7 days".
    var tlingoDateComponents: DateComponents? {
        var components = DateComponents()
        switch unit {
        case .day: components.day = value
        case .week: components.weekOfMonth = value
        case .month: components.month = value
        case .year: components.year = value
        @unknown default: return nil
        }
        return components
    }

    /// Localized length such as "1 week" or "3 days".
    var tlingoDurationText: String? {
        guard let components = tlingoDateComponents else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .weekOfMonth, .month, .year]
        formatter.maximumUnitCount = 1
        return formatter.string(from: components)
    }
}
