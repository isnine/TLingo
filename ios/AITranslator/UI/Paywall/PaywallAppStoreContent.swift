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
        if let id = selectedProduct?.id {
            selectedTrialDuration = trialDurations[id]
        } else {
            selectedTrialDuration = nil
        }
    }

    private func loadTrialDurations() async {
        var result: [String: String] = [:]
        for product in storeManager.subscriptionProducts {
            guard let subscription = product.subscription,
                  let offer = subscription.introductoryOffer,
                  offer.paymentMode == .freeTrial,
                  let duration = trialDurationText(offer.period)
            else { continue }
            if await subscription.isEligibleForIntroOffer {
                result[product.id] = duration
            }
        }
        trialDurations = result
        syncSelectedTrialDuration()
    }

    private func trialDurationText(_ period: Product.SubscriptionPeriod) -> String? {
        var components = DateComponents()
        switch period.unit {
        case .day: components.day = period.value
        case .week: components.weekOfMonth = period.value
        case .month: components.month = period.value
        case .year: components.year = period.value
        @unknown default: return nil
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .weekOfMonth, .month, .year]
        formatter.maximumUnitCount = 1
        return formatter.string(from: components)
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
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func lifetimeHeroRow(
        product: Product,
        regular: Product?,
        remaining: TimeInterval,
        isOfferActive: Bool
    ) -> some View {
        let isSelected = selectedProduct?.id == product.id
        let percent = isOfferActive ? LifetimeOfferWindow.discountPercent(regular: regular, offer: product) : nil
        let countdown = LifetimeOfferWindow.formattedCountdown(remaining)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .stroke(
                        isSelected ? (isOfferActive ? terracotta : selectedBorderColor) : unselectedBorderColor,
                        lineWidth: isSelected ? 6 : 1.5
                    )
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Lifetime")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(primaryText)

                        if isOfferActive {
                            let badge = percent.map { "-\($0)%" } ?? "OFFER"
                            Text(verbatim: badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(terracotta))
                        } else {
                            Text("BEST VALUE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(
                                    usesPaperStyle
                                        ? (colorScheme == .dark ? Color(red: 28 / 255, green: 28 / 255, blue: 34 / 255) : Color(red: 251 / 255, green: 248 / 255, blue: 241 / 255))
                                        : Color.white
                                )
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(selectedBorderColor))
                        }
                    }

                    if isOfferActive {
                        Text(verbatim: "\(countdown) left")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(terracottaText)
                            .lineLimit(1)
                    } else {
                        Text("One-time purchase")
                            .font(.system(size: 12))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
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
                        Text(product.displayPrice)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(primaryText)
                    }
                    Text("forever")
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        isOfferActive
                            ? terracotta.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : cardSurface
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        isSelected
                            ? (isOfferActive ? terracotta : selectedBorderColor)
                            : (isOfferActive ? terracotta.opacity(0.65) : unselectedBorderColor),
                        lineWidth: isSelected ? 2 : (isOfferActive ? 1.5 : 1)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_lifetime")
    }

    private func compactAnnualCard(product: Product) -> some View {
        let isSelected = selectedProduct?.id == product.id
        let perMonth = (product.price / 12).formatted(product.priceFormatStyle)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Annual")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(product.displayPrice)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                }

                Text("\(perMonth)/mo")
                    .font(.system(size: 11))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? selectedBorderColor : unselectedBorderColor, lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_annual")
    }

    private func annualHeroRow(product: Product) -> some View {
        let isSelected = selectedProduct?.id == product.id
        let trialText = trialDurations[product.id]
        let perMonth = (product.price / 12).formatted(product.priceFormatStyle)
        let badge = annualBadge(annual: product, monthly: storeManager.monthlyProduct)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .stroke(isSelected ? selectedBorderColor : unselectedBorderColor, lineWidth: isSelected ? 6 : 1.5)
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Annual")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(primaryText)

                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(
                                usesPaperStyle
                                    ? (colorScheme == .dark ? Color(red: 28 / 255, green: 28 / 255, blue: 34 / 255) : Color(red: 251 / 255, green: 248 / 255, blue: 241 / 255))
                                    : Color.white
                            )
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(selectedBorderColor))
                    }

                    if let trialText {
                        Text("\(perMonth)/mo · \(trialText) free trial")
                            .font(.system(size: 12))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    } else {
                        Text("\(perMonth)/mo, billed annually")
                            .font(.system(size: 12))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(product.displayPrice)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                    Text("/ year")
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? (usesPaperStyle ? cardSurface : colors.accent.opacity(0.08)) : cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? selectedBorderColor : unselectedBorderColor, lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_annual")
    }

    private func compactLifetimeCard(
        product: Product,
        regular: Product?,
        remaining: TimeInterval,
        isOfferActive: Bool
    ) -> some View {
        let isSelected = selectedProduct?.id == product.id
        let percent = isOfferActive ? LifetimeOfferWindow.discountPercent(regular: regular, offer: product) : nil
        let countdown = LifetimeOfferWindow.formattedCountdown(remaining)

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Lifetime")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isOfferActive, let regular {
                        Text(regular.displayPrice)
                            .font(.system(size: 11, design: .rounded))
                            .monospacedDigit()
                            .strikethrough()
                            .foregroundStyle(secondaryText)
                    }

                    Text(product.displayPrice)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                }

                if isOfferActive {
                    let offerLine = percent.map { "-\($0)% · \(countdown) left" } ?? "\(countdown) left"
                    Text(verbatim: offerLine)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(terracottaText)
                        .lineLimit(1)
                } else {
                    Text("One-time purchase")
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isOfferActive
                            ? terracotta.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : cardSurface
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        isSelected
                            ? (isOfferActive ? terracotta : selectedBorderColor)
                            : (isOfferActive ? terracotta.opacity(0.65) : unselectedBorderColor),
                        lineWidth: isSelected ? 2 : (isOfferActive ? 1.5 : 1)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_lifetime")
    }

    private func compactMonthlyCard(product: Product) -> some View {
        let isSelected = selectedProduct?.id == product.id

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedProduct = product
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Monthly")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(product.displayPrice)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                }

                Text("Billed monthly")
                    .font(.system(size: 11))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? selectedBorderColor : unselectedBorderColor, lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall_plan_monthly")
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
