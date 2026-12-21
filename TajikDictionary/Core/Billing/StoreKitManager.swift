import Foundation
import Observation
import StoreKit

enum PlusProductId: String, CaseIterable, Identifiable {
    case adFreeMonthly = "jahon_adfree_monthly"
    case adFreeYearly = "jahon_adfree_yearly"
    case monthly = "zabonomuz_plus_monthly"
    case yearly = "zabonomuz_plus_yearly"
    case family = "zabonomuz_plus_family"
    case proMonthly = "jahon_pro_monthly"
    case proYearly = "jahon_pro_yearly"
    case removeAds = "zabonomuz_remove_ads"

    var id: String { rawValue }

    var isSubscription: Bool {
        self != .removeAds
    }

    var plan: StudyPlan {
        switch self {
        case .adFreeMonthly, .adFreeYearly: .adFree
        case .monthly, .yearly: .plus
        case .family: .pro
        case .proMonthly, .proYearly: .pro
        case .removeAds: .free
        }
    }

    func isUnlocked(in plan: StudyPlan, adsRemoved: Bool) -> Bool {
        if self == .removeAds || self.plan == .adFree { return adsRemoved || plan >= .adFree }
        return plan >= self.plan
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
                    await self?.recomputeEntitlements(settings: settings)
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
            statusMessage = "Couldn’t load plans. Please try again online."
        }
    }

    func purchase(_ productId: PlusProductId, settings: SettingsStore) async {
        guard !settings.activeProfile.isChild, productId.isSubscription, productId != .family,
              productId.plan != .adFree || AdConfig.isEnabled,
              !isPurchasing, !productId.isUnlocked(in: settings.studyPlan, adsRemoved: settings.adsRemoved) else { return }
        statusMessage = nil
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
                        await recomputeEntitlements(settings: settings)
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
        var active: Set<PlusProductId> = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result, tx.revocationDate == nil, !tx.isUpgraded,
                  let product = PlusProductId(rawValue: tx.productID) else { continue }
            active.insert(product)
        }
        apply(active, settings: settings, isRestore: isRestore)
    }

    func apply(_ active: Set<PlusProductId>, settings: SettingsStore, isRestore: Bool = false) {
        let plan = active.map(\.plan).max() ?? .free
        let removed = active.contains(.removeAds)
        settings.studyPlan = plan
        settings.adsRemoved = removed
        if isRestore {
            statusMessage = (plan != .free || removed) ? "Purchases restored." : "No prior purchases found."
        }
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
}
