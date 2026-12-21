//
//  StoreManager.swift
//  ShareCore
//
//  Created by Codex on 2025/02/07.
//

import Combine
import Foundation
import os
import StoreKit

private let logger = os.Logger(category: "StoreManager")

/// Manages StoreKit 2 subscription state and purchasing.
@MainActor
public final class StoreManager: ObservableObject {
    public static let shared = StoreManager()

    // MARK: - Published State

    @Published public private(set) var isPremium: Bool = false
    @Published public private(set) var products: [Product] = []
    @Published public private(set) var purchaseError: String?
    @Published public private(set) var purchaseFailedDeviceVerification: Bool = false
    @Published public private(set) var isLoadingProducts: Bool = false
    @Published public private(set) var isPurchasing: Bool = false
    @Published public private(set) var activePremiumProductID: String?
    @Published public private(set) var premiumSourceDisplayName: String?
    @Published public private(set) var usageAppStoreSubjectID: String?

    // MARK: - Private

    private var transactionListener: Task<Void, Never>?
    private static let premiumKey = "is_premium_subscriber"
    private static let appAccountTokenKey = "storekit_app_account_token"
    private static let usageAppStoreSubjectIDKey = "usage.appstore.subject_id"
    /// `true` when running via TestFlight.
    ///
    /// Detection strategy:
    /// - iOS/iPadOS: App Store receipt path contains `sandboxReceipt`.
    /// - macOS: the receipt filename is identical to Mac App Store builds, so we additionally
    ///   check for `/TestFlight/` in the bundle path and fall back to the authoritative
    ///   `AppTransaction` environment probe, whose result is cached after launch.
    public static var isTestFlight: Bool {
        #if DEBUG
            return false
        #else
            if let receiptURL = Bundle.main.appStoreReceiptURL,
               receiptURL.path.contains("sandboxReceipt")
            {
                return true
            }
            #if os(macOS)
                if Bundle.main.bundlePath.contains("/TestFlight/") { return true }
            #endif
            return isTestFlightEnvironmentCached
        #endif
    }

    /// Cached because `isTestFlight` must stay synchronous, but the authoritative probe
    /// (`AppTransaction`) is async. Written once from the @MainActor init task; the Bool
    /// write is atomic on our target architectures.
    private nonisolated(unsafe) static var isTestFlightEnvironmentCached: Bool = false

    /// App Group copy of the `AppTransaction` TestFlight probe for extensions and later launches.
    nonisolated static let testFlightEnvironmentKey = "storekit_testflight_environment"

    #if DEBUG
        /// Debug builds grant local premium unless the developer toggles it off.
        @Published public private(set) var isDebugPremiumDisabled: Bool = false
        /// Set when a sandbox purchase succeeds while the Debug premium grant is off,
        /// so the UI can explain why premium does not unlock.
        @Published public var debugPurchasedProductID: String?

        private static let debugPremiumDisabledKey = "debug_premium_disabled"
    #endif

    /// Signed StoreKit transaction for the active premium product, sent to the
    /// Worker as proof of purchase. Shared through the App Group for extensions.
    public nonisolated static var premiumTransactionJWS: String? {
        AppPreferences.sharedDefaults.string(forKey: premiumTransactionJWSKey)
    }

    private nonisolated static let premiumTransactionJWSKey = "storekit_premium_transaction_jws"
    /// Last verified premium entitlement, kept so an empty `currentEntitlements`
    /// (e.g. storekitd reporting `noAccount`) doesn't reset premium before it expires.
    private static let premiumProductIDKey = "storekit_premium_product_id"
    private static let premiumExpirationKey = "storekit_premium_expiration"

    // MARK: - Init

    private init() {
        #if DEBUG
            #if os(iOS)
                if DebugStreamingRenderView.isEnabled { return }
            #endif
            // Auto-enable premium in development builds unless user toggled it off
            isDebugPremiumDisabled = AppPreferences.sharedDefaults.bool(forKey: Self.debugPremiumDisabledKey)
                || ProcessInfo.processInfo.arguments.contains("-TLingoDebugFreeUser")
            if isDebugPremiumDisabled {
                isPremium = false
                logger.debug("DEBUG build – premium disabled via override toggle")
            } else {
                isPremium = true
                premiumSourceDisplayName = String(localized: "Debug")
                AppPreferences.sharedDefaults.set(true, forKey: Self.premiumKey)
                logger.debug("DEBUG build – premium auto-enabled")
            }

            transactionListener = listenForTransactions()
            Task {
                await loadProducts()
            }
        #else
            // Read cached premium status from App Group defaults
            isPremium = AppPreferences.sharedDefaults.bool(forKey: Self.premiumKey)
            activePremiumProductID = AppPreferences.sharedDefaults.string(forKey: Self.premiumProductIDKey)
            usageAppStoreSubjectID = AppPreferences.sharedDefaults.string(forKey: Self.usageAppStoreSubjectIDKey)
            // Earlier builds let TestFlight testers grant premium locally.
            AppPreferences.sharedDefaults.removeObject(forKey: "testflight_premium_override")

            // Start listening for transaction updates
            transactionListener = listenForTransactions()

            // Check current entitlements on launch
            Task {
                await resolveTestFlightEnvironment()
                await checkSubscriptionStatus()
                await loadProducts()
            }
        #endif
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: - Load Products

    public func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let storeProducts = try await Product.products(
                for: PremiumProduct.allIdentifiers
            )

            logger
                .info(
                    "Loaded \(storeProducts.count) products: \(storeProducts.map(\.id).joined(separator: ", "), privacy: .public)"
                )

            // Sort: monthly first, then annual, then lifetime
            let order = [
                SubscriptionProduct.monthly.rawValue,
                SubscriptionProduct.annual.rawValue,
                LifetimeProduct.lifetime.rawValue,
            ]
            let rank = { (product: Product) in order.firstIndex(of: product.id) ?? order.count }
            products = storeProducts.sorted { rank($0) < rank($1) }
        } catch {
            logger.error("Failed to load products: \(error, privacy: .public)")
        }
    }

    // MARK: - Purchase

    @discardableResult
    public func purchase(_ product: Product) async -> Bool {
        isPurchasing = true
        purchaseError = nil
        purchaseFailedDeviceVerification = false
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase(options: [.appAccountToken(Self.appAccountToken())])

            switch result {
            case let .success(verification):
                let transaction = try checkVerified(verification)
                updateUsageSubject(from: transaction)
                if PremiumProduct.allIdentifiers.contains(transaction.productID) {
                    activePremiumProductID = transaction.productID
                    updatePremiumStatus(true)
                }
                await checkSubscriptionStatus(including: (transaction, verification.jwsRepresentation))
                await transaction.finish()
                #if DEBUG
                    if isDebugPremiumDisabled {
                        debugPurchasedProductID = transaction.productID
                    }
                #endif
                logger.info("Purchase successful: \(product.id, privacy: .public)")
                return true

            case .userCancelled:
                logger.debug("Purchase cancelled by user")

            case .pending:
                // Approval or payment confirmation comes later, through `Transaction.updates`.
                logger.notice("Purchase pending approval: \(product.id, privacy: .public)")

            @unknown default:
                logger.error("Unknown purchase result: \(product.id, privacy: .public)")
            }
            return false
        } catch {
            purchaseError = error.localizedDescription
            purchaseFailedDeviceVerification = Self.isInvalidDeviceVerification(error)
            logger.error("Purchase failed: \(error, privacy: .public)")
            return false
        }
    }

    // MARK: - Restore Purchases

    public func restorePurchases() async {
        isPurchasing = true
        purchaseError = nil
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await checkSubscriptionStatus()
            logger.info("Restore completed")
        } catch {
            purchaseError = error.localizedDescription
            logger.error("Restore failed: \(error, privacy: .public)")
        }
    }

    // MARK: - Check Subscription Status

    public func refreshSubscriptionStatus() async {
        #if !DEBUG
            await resolveTestFlightEnvironment()
        #endif
        await checkSubscriptionStatus()
    }

    public func checkSubscriptionStatus() async {
        await checkSubscriptionStatus(including: nil)
    }

    /// `verified` is a transaction just delivered by `Product.purchase` or `Transaction.updates`;
    /// see `PremiumEntitlementResolver` for why it is passed separately.
    private func checkSubscriptionStatus(including verified: (transaction: Transaction, jws: String)?) async {
        #if DEBUG
            let hasDebugPremium = !isDebugPremiumDisabled
            premiumSourceDisplayName = hasDebugPremium ? String(localized: "Debug") : nil
            updatePremiumStatus(hasDebugPremium)
        #else
            premiumSourceDisplayName = nil
            var entitlements: [PremiumEntitlementCandidate] = []

            for await result in Transaction.currentEntitlements {
                guard let transaction = verifiedTransaction(result),
                      PremiumProduct.allIdentifiers.contains(transaction.productID) else { continue }
                updateUsageSubject(from: transaction)
                entitlements.append(Self.candidate(transaction, jws: result.jwsRepresentation))
            }

            let defaults = AppPreferences.sharedDefaults
            let resolution = PremiumEntitlementResolver.resolve(
                verified: verified.map { Self.candidate($0.transaction, jws: $0.jws) },
                currentEntitlements: entitlements,
                cache: defaults.string(forKey: Self.premiumProductIDKey).map {
                    CachedPremiumEntitlement(
                        productID: $0,
                        expirationDate: (defaults.object(forKey: Self.premiumExpirationKey) as? Double)
                            .map(Date.init(timeIntervalSince1970:))
                    )
                },
                wasPremium: isPremium,
                now: Date()
            )

            // Unchanged writes still post `UserDefaults.didChangeNotification`,
            // which makes `AppPreferences` re-read every key.
            switch resolution {
            case let .active(entitlement):
                let expiration = entitlement.expirationDate?.timeIntervalSince1970
                if defaults.string(forKey: Self.premiumProductIDKey) != entitlement.productID {
                    defaults.set(entitlement.productID, forKey: Self.premiumProductIDKey)
                }
                if defaults.object(forKey: Self.premiumExpirationKey) as? Double != expiration {
                    defaults.set(expiration, forKey: Self.premiumExpirationKey)
                }
                if Self.premiumTransactionJWS != entitlement.jws {
                    defaults.set(entitlement.jws, forKey: Self.premiumTransactionJWSKey)
                }
                activePremiumProductID = entitlement.productID
                updatePremiumStatus(true)

            case let .cached(productID):
                // Keep the cached JWS; the Worker still decides whether it is valid.
                logger.info("No current entitlements; keeping cached premium \(productID, privacy: .public)")
                activePremiumProductID = productID

            case .inactive:
                if defaults.object(forKey: Self.premiumProductIDKey) != nil {
                    defaults.removeObject(forKey: Self.premiumProductIDKey)
                    defaults.removeObject(forKey: Self.premiumExpirationKey)
                }
                if Self.premiumTransactionJWS != nil {
                    defaults.removeObject(forKey: Self.premiumTransactionJWSKey)
                }
                activePremiumProductID = nil
                updatePremiumStatus(false)
            }
        #endif
    }

    private static func candidate(_ transaction: Transaction, jws: String) -> PremiumEntitlementCandidate {
        PremiumEntitlementCandidate(
            productID: transaction.productID,
            jws: jws,
            expirationDate: transaction.expirationDate,
            isRevoked: transaction.revocationDate != nil
        )
    }

    // MARK: - TestFlight Environment Probe

    /// Authoritative TestFlight detection via `AppTransaction` (covers macOS, where the
    /// receipt filename heuristic can't distinguish TestFlight from Mac App Store).
    /// Also restores a previously saved TestFlight override that the synchronous
    /// `isTestFlight` check may have missed before this probe completed.
    private func resolveTestFlightEnvironment() async {
        do {
            let verification = try await AppTransaction.shared
            let transaction = try checkVerified(verification)
            Self.isTestFlightEnvironmentCached = transaction.environment == .sandbox
            AppPreferences.sharedDefaults.set(Self.isTestFlightEnvironmentCached, forKey: Self.testFlightEnvironmentKey)
            logger.info("AppTransaction environment: \(String(describing: transaction.environment), privacy: .public)")
        } catch {
            logger.error("AppTransaction probe failed: \(error, privacy: .public)")
        }
    }

    // MARK: - Debug Premium Toggle

    #if DEBUG
        /// Toggles the local Debug-build premium grant. Returns the new premium state.
        @discardableResult
        public func toggleDebugPremium() -> Bool {
            let disabled = !isDebugPremiumDisabled
            isDebugPremiumDisabled = disabled
            AppPreferences.sharedDefaults.set(disabled, forKey: Self.debugPremiumDisabledKey)
            premiumSourceDisplayName = disabled ? nil : String(localized: "Debug")
            updatePremiumStatus(!disabled)
            return !disabled
        }
    #endif

    // MARK: - Transaction Listener

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if let transaction = await self.verifiedTransaction(result) {
                    // currentEntitlements omits refunded transactions, so the revocation is only visible here.
                    await self.checkSubscriptionStatus(including: (transaction, result.jwsRepresentation))
                    await transaction.finish()
                }
            }
        }
    }

    // MARK: - Helpers

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case let .unverified(_, error):
            throw error
        case let .verified(safe):
            return safe
        }
    }

    /// Logs a transaction that fails verification: it unlocks nothing, which otherwise looks like a lost purchase.
    private func verifiedTransaction(_ result: VerificationResult<Transaction>) -> Transaction? {
        do {
            return try checkVerified(result)
        } catch {
            logger.error(
                """
                Ignored unverified transaction \(result.unsafePayloadValue.productID, privacy: .public): \
                \(error, privacy: .public)
                """
            )
            return nil
        }
    }

    private static func isInvalidDeviceVerification(_ error: Error) -> Bool {
        String(reflecting: error).contains("invalidDeviceVerification")
    }

    private func updatePremiumStatus(_ newValue: Bool) {
        guard isPremium != newValue else { return }
        isPremium = newValue
        if !newValue {
            activePremiumProductID = nil
            premiumSourceDisplayName = nil
        }
        AppPreferences.sharedDefaults.set(newValue, forKey: Self.premiumKey)
        AppPreferences.sharedDefaults.synchronize()
        logger.info("Premium status updated: \(newValue, privacy: .public)")
    }

    private static func appAccountToken() -> UUID {
        if let existing = AppPreferences.sharedDefaults.string(forKey: appAccountTokenKey).flatMap(UUID.init(uuidString:)) {
            return existing
        }

        let token = UUID()
        AppPreferences.sharedDefaults.set(token.uuidString, forKey: appAccountTokenKey)
        return token
    }

    private func updateUsageSubject(from transaction: Transaction) {
        let subjectID = transaction.appAccountToken.map { "appstore:\($0.uuidString.lowercased())" }
            ?? "appstore-original:\(transaction.originalID)"
        guard usageAppStoreSubjectID != subjectID else { return }
        usageAppStoreSubjectID = subjectID
        AppPreferences.sharedDefaults.set(subjectID, forKey: Self.usageAppStoreSubjectIDKey)
    }

    // MARK: - Convenience

    /// Monthly product, if available.
    public var monthlyProduct: Product? {
        product(SubscriptionProduct.monthly.rawValue)
    }

    /// Annual product, if available.
    public var annualProduct: Product? {
        product(SubscriptionProduct.annual.rawValue)
    }

    /// Lifetime product, if available.
    public var lifetimeProduct: Product? {
        product(LifetimeProduct.lifetime.rawValue)
    }

    /// Discounted lifetime product for the paywall exit offer, if available.
    public var lifetimeExitOfferProduct: Product? {
        product(LifetimeProduct.exitOffer.rawValue)
    }

    private func product(_ id: String) -> Product? {
        products.first { $0.id == id }
    }

    /// Subscription-only products (excludes lifetime).
    public var subscriptionProducts: [Product] {
        products.filter { SubscriptionProduct.allIdentifiers.contains($0.id) }
    }
}
