//
//  LifetimeExitOfferView.swift
//  TLingo
//

#if os(iOS)
    import Security
    import ShareCore
    import StoreKit
    import SwiftUI

    /// The discounted lifetime offer shown once, ever, when a free user closes the paywall.
    /// The shown flag lives in the Keychain so reinstalling does not bring the offer back.
    enum LifetimeExitOffer {
        static let duration: Duration = .seconds(15 * 60)

        private static let service = "com.zanderwang.AITranslator.lifetimeExitOffer"
        private static let account = "shown"

        private static var baseQuery: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
        }

        /// Returns true and records the presentation the first time it is called on this device.
        static func claimPresentation() -> Bool {
            var add = baseQuery
            add[kSecValueData as String] = Data("1".utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
    }

    struct LifetimeExitOfferPresentation: Identifiable {
        let id = UUID()
        let expiresAt: ContinuousClock.Instant
    }

    struct LifetimeExitOfferView: View {
        let colors: AppColorPalette
        let offer: Product
        let presentation: LifetimeExitOfferPresentation
        let onClose: () -> Void

        @ObservedObject private var storeManager = StoreManager.shared
        @State private var contentHeight: CGFloat = 400

        var body: some View {
            VStack(spacing: 18) {
                countdown

                Text("One-Time Offer")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(colors.textPrimary)

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let regular = storeManager.lifetimeProduct {
                        Text(regular.displayPrice)
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .strikethrough()
                            .foregroundColor(colors.textSecondary)
                    }
                    Text(offer.displayPrice)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundColor(colors.textPrimary)
                }

                Text("One-time purchase, forever yours")
                    .font(.system(size: 15))
                    .foregroundColor(colors.textSecondary)

                VStack(spacing: 4) {
                    Button {
                        Task { await storeManager.purchase(offer) }
                    } label: {
                        HStack(spacing: 8) {
                            if storeManager.isPurchasing {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(storeManager.isPurchasing ? String(localized: "Processing") : String(localized: "Unlock Lifetime"))
                                .font(.system(size: 17, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .foregroundColor(.white)
                        .tlingoGlassSurface(.prominent, cornerRadius: 15, interactive: !storeManager.isPurchasing)
                    }
                    .buttonStyle(.plain)
                    .disabled(storeManager.isPurchasing)

                    Button(action: onClose) {
                        Text("No Thanks")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(colors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(storeManager.isPurchasing)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(colors.background.ignoresSafeArea())
            .presentationDetents([.height(contentHeight)])
            .interactiveDismissDisabled(storeManager.isPurchasing)
            .debugPurchaseAlert()
            .task(id: storeManager.isPurchasing) {
                guard !storeManager.isPurchasing else { return }
                try? await Task.sleep(until: presentation.expiresAt, clock: .continuous)
                guard !Task.isCancelled else { return }
                onClose()
            }
        }

        private var countdown: some View {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let remaining = max(.zero, presentation.expiresAt - ContinuousClock.now)
                Label(remaining.formatted(.time(pattern: .minuteSecond)), systemImage: "timer")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
            }
        }
    }
#endif
