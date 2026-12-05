//
//  LifetimeExitOfferView.swift
//  TLingo
//
//  Real 30-minute first-view Lifetime discount window (persisted in Keychain)
//  and the global top-right navigation bar countdown pill.
//

import Combine
import Security
import ShareCore
import StoreKit
import SwiftUI

/// Manages the real, one-time 30-minute Lifetime discount window.
/// The window starts the first time a free user views the paywall and is
/// persisted in Keychain so closing or reinstalling the app does not reset it.
@MainActor
final class LifetimeOfferWindow: ObservableObject {
    static let shared = LifetimeOfferWindow()

    static let duration: TimeInterval = 30 * 60
    static let urgentThreshold: TimeInterval = 5 * 60

    private static let service = "com.zanderwang.AITranslator.lifetimeWelcomeOffer"
    private static let account = "startedAt"

    @Published private(set) var expiresAt: Date?

    private init() {
        #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-TLingoDebugLifetimeOfferExpired") {
                expiresAt = Date().addingTimeInterval(-60)
                return
            }
            if args.contains("-TLingoDebugLifetimeOfferActive") {
                expiresAt = Date().addingTimeInterval(Self.duration - 2)
                return
            }
        #endif
        if let startedAt = Self.readStoredStartDate() {
            expiresAt = startedAt.addingTimeInterval(Self.duration)
        }
    }

    /// Starts the 30-minute window on the first paywall view for a free user.
    func startIfNeeded(isPremium: Bool, hasOfferProduct: Bool) {
        guard !isPremium, hasOfferProduct else { return }

        #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-TLingoDebugLifetimeOfferExpired") {
                expiresAt = Date().addingTimeInterval(-60)
                return
            }
            if args.contains("-TLingoDebugLifetimeOfferActive") {
                if expiresAt == nil {
                    expiresAt = Date().addingTimeInterval(Self.duration - 2)
                }
                return
            }
        #endif

        if let existing = Self.readStoredStartDate() {
            let expiry = existing.addingTimeInterval(Self.duration)
            if expiresAt != expiry {
                expiresAt = expiry
            }
            return
        }

        let now = Date()
        if Self.writeStartDateIfAbsent(now) {
            expiresAt = now.addingTimeInterval(Self.duration)
        } else if let existing = Self.readStoredStartDate() {
            expiresAt = existing.addingTimeInterval(Self.duration)
        }
    }

    func remaining(at now: Date = Date()) -> TimeInterval {
        guard let expiresAt else { return 0 }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    func isActive(at now: Date = Date(), isPremium: Bool) -> Bool {
        !isPremium && remaining(at: now) > 0
    }

    static func formattedCountdown(_ remaining: TimeInterval) -> String {
        let totalSeconds = max(0, Int(remaining.rounded(.down)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func discountPercent(regular: Product?, offer: Product?) -> Int? {
        guard let regular, let offer, regular.price > 0, offer.price < regular.price else {
            return nil
        }
        let saving = 1 - offer.price / regular.price
        let percent = Int(NSDecimalNumber(decimal: saving * 100).doubleValue.rounded(.down))
        return percent > 0 ? percent : nil
    }

    // MARK: - Keychain

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func readStoredStartDate() -> Date? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let string = String(data: data, encoding: .utf8),
              let timestamp = TimeInterval(string)
        else {
            return nil
        }
        return Date(timeIntervalSince1970: timestamp)
    }

    private static func writeStartDateIfAbsent(_ date: Date) -> Bool {
        var add = baseQuery
        add[kSecValueData as String] = Data(String(date.timeIntervalSince1970).utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - Global Top-Right Navigation Bar Pill

struct LifetimeOfferNavPill: View {
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var offerWindow = LifetimeOfferWindow.shared
    @ObservedObject private var storeManager = StoreManager.shared
    @ObservedObject private var entitlement = Entitlement.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = offerWindow.remaining(at: context.date)
            if !entitlement.isPro,
               remaining > 0,
               let offer = storeManager.lifetimeExitOfferProduct
            {
                let isUrgent = remaining <= LifetimeOfferWindow.urgentThreshold
                let countdown = LifetimeOfferWindow.formattedCountdown(remaining)

                Button(action: onTap) {
                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                            .font(.system(size: 11, weight: .bold))
                        Text(verbatim: countdown)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .foregroundStyle(foregroundColor(isUrgent: isUrgent))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(backgroundColor(isUrgent: isUrgent))
                    )
                    .overlay(
                        Capsule().stroke(borderColor(isUrgent: isUrgent), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(String(localized: "Limited-time Lifetime offer, \(countdown) remaining"))
                .accessibilityIdentifier("global_lifetime_offer_pill")
            }
        }
    }

    private func foregroundColor(isUrgent: Bool) -> Color {
        if isUrgent { return .white }
        return colorScheme == .dark
            ? Color(red: 244 / 255, green: 165 / 255, blue: 125 / 255)
            : Color(red: 180 / 255, green: 72 / 255, blue: 22 / 255)
    }

    private func backgroundColor(isUrgent: Bool) -> Color {
        let terracotta = Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
        if isUrgent { return terracotta }
        return terracotta.opacity(colorScheme == .dark ? 0.18 : 0.12)
    }

    private func borderColor(isUrgent: Bool) -> Color {
        if isUrgent { return .clear }
        let terracotta = Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
        return terracotta.opacity(colorScheme == .dark ? 0.42 : 0.34)
    }
}
