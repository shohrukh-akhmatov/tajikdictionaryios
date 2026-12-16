import Foundation
import Observation
import StoreKit
import SwiftData

enum PlusProductId: String, CaseIterable, Identifiable {
    case monthly = "zabonomuz_plus_monthly"
    case yearly = "zabonomuz_plus_yearly"
    case family = "zabonomuz_plus_family"
    case removeAds = "zabonomuz_remove_ads"

    var id: String { rawValue }

    var isSubscription: Bool {
        self != .removeAds
    }

    var fallbackTitle: String {
        switch self {
        case .monthly: return "ZABONOMUZ Plus Monthly"
        case .yearly: return "ZABONOMUZ Plus Yearly"
        case .family: return "ZABONOMUZ Family (up to 3)"
        case .removeAds: return "Remove Ads Forever"
        }
    }

    var fallbackPrice: String {
        switch self {
        case .monthly: return "$2.99 / mo"
        case .yearly: return "$19.99 / yr"
        case .family: return "$29.99 / yr"
        case .removeAds: return "$3.99"
        }
    }
}

@MainActor
@Observable
final class StoreKitManager {
    static let shared = StoreKitManager()

    private(set) var products: [Product] = []
    private(set) var isPurchasing = false
    private(set) var statusMessage: String?
    private var updatesTask: Task<Void, Never>?

    private init() {}

    func startTransactionUpdatesListener(settings: SettingsStore) {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                switch result {
                case .verified(let tx):
                    await tx.finish()
                    if tx.revocationDate == nil {
                        self?.applyEntitlement(id: tx.productID, settings: settings)
                    } else {
                        await self?.recomputeEntitlements(settings: settings)
                    }
                case .unverified(let tx, _):
                    await tx.finish()
                }
            }
        }
    }

    func loadProducts() async {
        do {
            products = try await Product.products(for: PlusProductId.allCases.map(\.rawValue))
        } catch {
            // Keep catalog fallback prices available when offline or prior to App Store Connect setup.
        }
    }

    func purchase(_ productId: PlusProductId, settings: SettingsStore) async {
        isPurchasing = true
        defer { isPurchasing = false }
        if let product = products.first(where: { $0.id == productId.rawValue }) {
            do {
                let result = try await product.purchase()
                switch result {
                case .success(let verification):
                    switch verification {
                    case .verified(let tx):
                        await tx.finish()
                        applyEntitlement(id: productId.rawValue, settings: settings)
                        if tx.offerType == .introductory,
                           product.subscription?.introductoryOffer?.paymentMode == .freeTrial,
                           let expiry = tx.expirationDate {
                            _ = await recordSubscriptionAndScheduleTrialReminderIfNeeded(
                                productId: productId, settings: settings, trialEnd: expiry
                            )
                        }
                        statusMessage = "Thank you! Unlocked."
                    case .unverified(let tx, _):
                        await tx.finish()
                        statusMessage = "Purchase could not be verified."
                    }
                case .userCancelled:
                    break
                case .pending:
                    statusMessage = "Purchase pending approval."
                @unknown default:
                    break
                }
            } catch {
                statusMessage = "Purchase could not complete right now."
            }
        } else {
            statusMessage = "Store catalog is loading — try again online."
        }
    }

    func restore(settings: SettingsStore) async {
        try? await AppStore.sync()
        await recomputeEntitlements(settings: settings, isRestore: true)
    }

    func recomputeEntitlements(settings: SettingsStore, isRestore: Bool = false) async {
        var foundPlus = false
        var foundAdFree = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result {
                if tx.productID == PlusProductId.removeAds.rawValue {
                    foundAdFree = true
                } else if PlusProductId.allCases.contains(where: { $0.rawValue == tx.productID }) {
                    foundPlus = true
                    foundAdFree = true
                }
            }
        }
        settings.plusActive = foundPlus
        settings.adsRemoved = foundAdFree
        if isRestore {
            statusMessage = (foundPlus || foundAdFree) ? "Purchases restored." : "No prior purchases found."
        }
    }

    func redeem24hAdFreeWithCoins(settings: SettingsStore, context: ModelContext) -> Bool {
        let ok = settings.spendCoins(amount: 40, kind: "spend_ad_free_24h", reason: "24h Ad-Free Pass", context: context)
        if ok { settings.adFreeUntilEpoch = Date().timeIntervalSince1970 + 86_400 }
        return ok
    }

    @discardableResult
    func recordSubscriptionAndScheduleTrialReminderIfNeeded(
        productId: PlusProductId,
        settings: SettingsStore,
        trialEnd: Date?,
        now: Date = .now,
        scheduleNotification: Bool = true
    ) async -> Bool {
        guard productId.isSubscription, settings.trialStartEpoch == 0,
              let trialEnd, trialEnd > now else { return false }
        settings.trialStartEpoch = now.timeIntervalSince1970
        let delay = trialEnd.timeIntervalSince(now) - 2 * 86_400
        if scheduleNotification && delay > 0 {
            await AmbientNotificationManager.shared.scheduleTrialReminder(afterSeconds: delay)
        }
        return true
    }

    private func applyEntitlement(id: String, settings: SettingsStore) {
        if id == PlusProductId.removeAds.rawValue {
            settings.adsRemoved = true
        } else {
            settings.plusActive = true
            settings.adsRemoved = true
        }
    }
}
