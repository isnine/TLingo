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
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

@MainActor
final class LifetimeOfferWindow: ObservableObject {
    static let shared = LifetimeOfferWindow()

    static let duration: TimeInterval = 30 * 60
    static let urgentThreshold: TimeInterval = 5 * 60

    private static let service = "com.zanderwang.AITranslator.lifetimeWelcomeOffer"
    private static let account = "startedAt"
    private static let expiredAccount = "expired"

    @Published private(set) var expiresAt: Date?
    private var startedAt: Date?
    private var isExpiredLatched = false
    private var expirationTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        observeClockAndForeground()
        #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-TLingoDebugLifetimeOfferReset") {
                Self.deleteStoredOfferState()
                return
            }
            if args.contains("-TLingoDebugLifetimeOfferExpired") {
                isExpiredLatched = true
                expiresAt = Date().addingTimeInterval(-60)
                return
            }
            if args.contains("-TLingoDebugLifetimeOfferActive") {
                configureWindow(startedAt: Date().addingTimeInterval(-2), persistExpiration: false)
                return
            }
        #endif
        isExpiredLatched = Self.readExpiredFlag()
        if let startedAt = Self.readStoredStartDate() {
            configureWindow(startedAt: startedAt, persistExpiration: true)
        }
    }

    @discardableResult
    func startOnce(isPremium: Bool, hasOfferProduct: Bool) -> Bool {
        guard !isPremium, hasOfferProduct else { return false }

        #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-TLingoDebugLifetimeOfferExpired") {
                isExpiredLatched = true
                configureWindow(startedAt: nil, persistExpiration: false)
                return false
            }
            if args.contains("-TLingoDebugLifetimeOfferActive") {
                if expiresAt == nil {
                    configureWindow(startedAt: Date().addingTimeInterval(-2), persistExpiration: false)
                }
                return true
            }
        #endif

        if let existing = Self.readStoredStartDate() {
            let expiry = existing.addingTimeInterval(Self.duration)
            if expiresAt != expiry || startedAt != existing {
                configureWindow(startedAt: existing, persistExpiration: true)
            }
            return false
        }

        let now = Date()
        if Self.writeStartDateIfAbsent(now) {
            configureWindow(startedAt: now, persistExpiration: true)
            return true
        } else if let existing = Self.readStoredStartDate() {
            configureWindow(startedAt: existing, persistExpiration: true)
        }
        return false
    }

    private func observeClockAndForeground() {
        NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshExpiration()
            }
            .store(in: &cancellables)

        #if os(iOS)
            let foregroundNotification = UIApplication.willEnterForegroundNotification
        #elseif os(macOS)
            let foregroundNotification = NSApplication.willBecomeActiveNotification
        #endif
        #if os(iOS) || os(macOS)
            NotificationCenter.default.publisher(for: foregroundNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.refreshExpiration()
                }
                .store(in: &cancellables)
        #endif
    }

    private func configureWindow(startedAt: Date?, persistExpiration: Bool) {
        self.startedAt = startedAt
        expiresAt = startedAt?.addingTimeInterval(Self.duration)
        refreshExpiration(persistExpiration: persistExpiration)
    }

    private func refreshExpiration(now: Date = Date(), persistExpiration: Bool = true) {
        expirationTask?.cancel()
        expirationTask = nil

        guard let expiresAt else { return }
        if isExpiredLatched {
            objectWillChange.send()
            return
        }

        if now >= expiresAt {
            isExpiredLatched = true
            if persistExpiration {
                Self.writeExpiredIfAbsent()
            }
            objectWillChange.send()
            return
        }

        let delay = min(Self.duration, expiresAt.timeIntervalSince(now))
        expirationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay + 0.1))
            guard !Task.isCancelled else { return }
            self?.refreshExpiration(persistExpiration: persistExpiration)
        }
        objectWillChange.send()
    }

    func remaining(at now: Date = Date()) -> TimeInterval {
        guard !isExpiredLatched, let startedAt, let expiresAt, now >= startedAt else { return 0 }
        return min(Self.duration, max(0, expiresAt.timeIntervalSince(now)))
    }

    func isActive(at now: Date = Date(), isPremium: Bool) -> Bool {
        !isPremium && remaining(at: now) > 0
    }

    static func formattedCountdown(_ remaining: TimeInterval) -> String {
        let totalSeconds = min(Int(Self.duration), max(0, Int(remaining.rounded(.up))))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static var alignedSecondStart: Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate))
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

    private static var expiredQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: expiredAccount,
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

    private static func readExpiredFlag() -> Bool {
        var query = expiredQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    private static func writeExpiredIfAbsent() {
        var add = expiredQuery
        add[kSecValueData as String] = Data("1".utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(add as CFDictionary, nil)
    }

    #if DEBUG
        private static func deleteStoredOfferState() {
            SecItemDelete(baseQuery as CFDictionary)
            SecItemDelete(expiredQuery as CFDictionary)
        }
    #endif
}

// MARK: - Global Top-Right Navigation Bar Pill

struct LifetimeOfferNavPill: View {
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var offerWindow = LifetimeOfferWindow.shared
    @ObservedObject private var storeManager = StoreManager.shared
    @ObservedObject private var entitlement = Entitlement.shared

    var body: some View {
        TimelineView(.periodic(from: LifetimeOfferWindow.alignedSecondStart, by: 1)) { context in
            let remaining = offerWindow.remaining(at: context.date)
            if !entitlement.isPro,
               remaining > 0,
               let offer = storeManager.lifetimeExitOfferProduct
            {
                let isUrgent = remaining <= LifetimeOfferWindow.urgentThreshold
                let countdown = LifetimeOfferWindow.formattedCountdown(remaining)
                let percent = LifetimeOfferWindow.discountPercent(
                    regular: storeManager.lifetimeProduct,
                    offer: offer
                )

                Button(action: onTap) {
                    HStack(spacing: 5) {
                        Image(systemName: "gift.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(verbatim: percent.map { "-\($0)% · \(countdown)" } ?? countdown)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .foregroundStyle(foregroundColor(isUrgent: isUrgent))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(backgroundColor(isUrgent: isUrgent))
                    )
                    .overlay(
                        Capsule().stroke(borderColor(isUrgent: isUrgent), lineWidth: 1)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(String(localized: "Limited-time Lifetime offer, \(countdown) remaining"))
                .accessibilityIdentifier("global_lifetime_offer_pill")
            }
        }
    }

    private func foregroundColor(isUrgent: Bool) -> Color {
        if isUrgent {
            return .white
        }
        return colorScheme == .dark
            ? Color(red: 244 / 255, green: 165 / 255, blue: 125 / 255)
            : Color(red: 180 / 255, green: 72 / 255, blue: 22 / 255)
    }

    private func backgroundColor(isUrgent: Bool) -> Color {
        let terracotta = Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
        if isUrgent {
            return terracotta
        }
        return terracotta.opacity(colorScheme == .dark ? 0.18 : 0.12)
    }

    private func borderColor(isUrgent: Bool) -> Color {
        if isUrgent {
            return .clear
        }
        let terracotta = Color(red: 217 / 255, green: 98 / 255, blue: 43 / 255)
        return terracotta.opacity(colorScheme == .dark ? 0.42 : 0.34)
    }
}
