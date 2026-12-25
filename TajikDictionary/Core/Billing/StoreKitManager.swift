import Foundation
import Observation
import StoreKit
import SwiftData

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

/// Release visibility is not entitlement state. Existing purchases and
/// restoration still recognize every historical product identifier.
enum StudyPlanOfferPolicy {
    static let offersEnabled = true
    static func offeredProducts(enabled: Bool = offersEnabled,
                                adsEnabled: Bool = AdConfig.isEnabled) -> [PlusProductId] {
        guard enabled else { return [] }
        return adsEnabled ? [.monthly, .yearly, .adFreeMonthly, .adFreeYearly] : [.monthly, .yearly]
    }
    static func permitsNewPurchase(_ product: PlusProductId,
                                   enabled: Bool = offersEnabled,
                                   adsEnabled: Bool = AdConfig.isEnabled) -> Bool {
        offeredProducts(enabled: enabled, adsEnabled: adsEnabled).contains(product)
    }
}

/// Immutable authority for one mounted adult paywall, using the actual registered profile/context.
struct PaywallAdultReceipt: Equatable {
    let id: UUID
    let owner: WordGameMountedOwner

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?, mountID: UUID) -> Self? {
        guard let owner = WordGameMountedOwner.capture(settings: settings, context: context, origin: mountedOrigin),
              owner.kind == .adult else { return nil }
        return .init(id: mountID, owner: owner)
    }

    func matches(observedOwner: WordGameMountedOwner?, activeReceipt: Self?) -> Bool {
        owner.kind == .adult && owner == observedOwner && self == activeReceipt
    }
}

/// This gate is only for initiating an OS operation. An already submitted
/// StoreKit transaction is still finished and its account entitlement
/// reconciled even when the app is temporarily inactive or the paywall closes.
enum PaywallStoreOperationAdmission {
    static func permits(expected: PaywallAdultReceipt, current: PaywallAdultReceipt?,
                        expectedScene: ObjectIdentifier?, observedScene: ObjectIdentifier?,
                        renderedEpoch: UUID, liveEpoch: UUID,
                        sceneActive: Bool, applicationActive: Bool) -> Bool {
        sceneActive && applicationActive && expected.owner.kind == .adult && expected == current &&
            expectedScene != nil && expectedScene == observedScene && renderedEpoch == liveEpoch
    }
}

enum PaywallRestoreStatus {
    static func message(syncSucceeded: Bool, plan: StudyPlan, adsRemoved: Bool) -> String {
        guard syncSucceeded else { return AppLanguage.localized("Purchases could not be restored. Please try again.") }
        return (plan != .free || adsRemoved) ? AppLanguage.localized("Purchases restored.") : AppLanguage.localized("No active purchases could be verified.")
    }
}

/// Entitlements belong to the installation's App Store account, not to one
/// learner or transient paywall. Only the most recent requested enumeration
/// may update them. Leaving a view cannot cancel account-wide confirmation
/// after an accepted StoreKit transaction.
@MainActor
final class StoreKitEntitlementRefresh {
    typealias Products = Set<PlusProductId>
    typealias Load = @MainActor () async -> Products?
    typealias Apply = @MainActor (Products) -> Bool

    private struct Pending {
        let id = UUID()
        let owner: ObjectIdentifier
        let load: Load
        let apply: Apply
    }

    private var newest: Pending?
    private var worker: Task<Void, Never>?
    private var confirmedOwner: ObjectIdentifier?

    /// Registers the newest request synchronously, before the caller can
    /// suspend. The returned waiter cannot cancel the shared worker.
    func submit(owner: ObjectIdentifier, load: @escaping Load,
                apply: @escaping Apply) -> @MainActor () async -> Bool {
        newest = Pending(owner: owner, load: load, apply: apply)
        if worker == nil {
            worker = Task { @MainActor in
                await self.drain()
            }
        }
        return { await self.waitForLatest(owner: owner) }
    }

    func isCurrent(owner: ObjectIdentifier) -> Bool {
        worker == nil && newest == nil && confirmedOwner == owner
    }

    private func waitForLatest(owner: ObjectIdentifier) async -> Bool {
        // A later request can register before a prior waiter resumes. Wait
        // for that worker too; never report a stale or other-store snapshot.
        while let work = worker {
            await work.value
        }
        return isCurrent(owner: owner)
    }

    private func drain() async {
        while let pending = newest {
            let active = await pending.load()
            // The async snapshot may have been superseded while suspended.
            guard newest?.id == pending.id else { continue }
            newest = nil
            // A failed/canceled loader does not manufacture an empty active
            // set, retry forever, or confirm a previous snapshot as new.
            if let active, !Task.isCancelled, pending.apply(active) {
                confirmedOwner = pending.owner
            } else {
                confirmedOwner = nil
            }
        }
        worker = nil
    }
}

@MainActor
@Observable
final class StoreKitManager {
    static let shared = StoreKitManager()

    private(set) var products: [Product] = []
    private(set) var activeProducts: Set<PlusProductId> = []
    private(set) var isPurchasing = false
    private(set) var statusMessage: String?

    func canPurchase(_ productId: PlusProductId, in plan: StudyPlan, adsRemoved: Bool) -> Bool {
        guard StudyPlanOfferPolicy.permitsNewPurchase(productId) else { return false }
        if !productId.isUnlocked(in: plan, adsRemoved: adsRemoved) { return true }
        switch productId {
        case .adFreeYearly:
            return plan == .adFree && activeProducts.contains(.adFreeMonthly) && !activeProducts.contains(.adFreeYearly)
        case .yearly:
            return plan == .plus && activeProducts.contains(.monthly) && !activeProducts.contains(.yearly)
        case .proYearly:
            return plan == .pro && activeProducts.contains(.proMonthly) && !activeProducts.contains(.proYearly)
        default:
            return false
        }
    }
    private var catalogReceipt: PaywallAdultReceipt?
    private var statusReceipt: PaywallAdultReceipt?
    private var catalogRequestID = UUID()
    private var isLoadingCatalog = false
    private var updatesTask: Task<Void, Never>?
    private let entitlementRefresh = StoreKitEntitlementRefresh()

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

    func visibleProducts(for receipt: PaywallAdultReceipt) -> [Product] {
        catalogReceipt == receipt ? products.filter { product in
            PlusProductId(rawValue: product.id).map { StudyPlanOfferPolicy.permitsNewPurchase($0) } ?? false
        } : []
    }

    var catalogRequestInFlight: Bool { isLoadingCatalog }
    func catalogWasRequested(for receipt: PaywallAdultReceipt) -> Bool { catalogReceipt == receipt }
    func catalogIsLoading(for receipt: PaywallAdultReceipt) -> Bool { catalogReceipt == receipt && isLoadingCatalog }
    func visibleStatus(for receipt: PaywallAdultReceipt) -> String? { statusReceipt == receipt ? statusMessage : nil }

    /// Leaving a paywall retires only its UI data, never a submitted OS transaction.
    func retire(_ receipt: PaywallAdultReceipt) {
        if catalogReceipt == receipt {
            catalogRequestID = UUID()
            catalogReceipt = nil
            products = []
            isLoadingCatalog = false
        }
        if statusReceipt == receipt {
            statusReceipt = nil
            statusMessage = nil
        }
    }

    private func admitted(_ receipt: PaywallAdultReceipt, settings: SettingsStore,
                          context: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                          currentReceipt: @MainActor () -> PaywallAdultReceipt?) -> Bool {
        receipt.matches(observedOwner: WordGameMountedOwner.capture(
            settings: settings, context: context, origin: mountedOrigin
        ), activeReceipt: currentReceipt())
    }

    func loadProducts(settings: SettingsStore, receipt: PaywallAdultReceipt, context: ModelContext,
                      mountedOrigin: SavedWordProfileOrigin?,
                      currentReceipt: @MainActor () -> PaywallAdultReceipt?,
                      operationCurrent: @MainActor () -> Bool) async {
        let offerIDs = StudyPlanOfferPolicy.offeredProducts().map(\.rawValue)
        guard !offerIDs.isEmpty,
              admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin, currentReceipt: currentReceipt),
              operationCurrent(), !Task.isCancelled, !isPurchasing, !catalogIsLoading(for: receipt) else { return }
        let request = UUID()
        catalogRequestID = request
        catalogReceipt = receipt
        products = []
        isLoadingCatalog = true
        statusReceipt = receipt
        statusMessage = nil
        defer {
            if catalogRequestID == request { isLoadingCatalog = false }
        }
        do {
            guard operationCurrent(), !Task.isCancelled,
                  admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin,
                           currentReceipt: currentReceipt) else { return }
            let loaded = try await Product.products(for: offerIDs)
            guard catalogRequestID == request, catalogReceipt == receipt, !Task.isCancelled,
                  admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin, currentReceipt: currentReceipt) else { return }
            products = loaded.filter { offerIDs.contains($0.id) }
        } catch {
            guard catalogRequestID == request, catalogReceipt == receipt, !Task.isCancelled,
                  admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin, currentReceipt: currentReceipt) else { return }
            statusReceipt = receipt
            statusMessage = AppLanguage.localized("Couldn’t load plans. Please try again online.")
        }
    }

    func purchase(_ productId: PlusProductId, settings: SettingsStore,
                  receipt: PaywallAdultReceipt, context: ModelContext,
                  mountedOrigin: SavedWordProfileOrigin?,
                  currentReceipt: @MainActor () -> PaywallAdultReceipt?,
                  operationCurrent: @MainActor () -> Bool) async {
        func ownsUI() -> Bool {
            admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin, currentReceipt: currentReceipt)
        }
        func report(_ message: String?) {
            guard ownsUI() else { return }
            statusReceipt = receipt
            statusMessage = message
        }
        guard StudyPlanOfferPolicy.permitsNewPurchase(productId),
              ownsUI(), operationCurrent(), !Task.isCancelled, productId.isSubscription, productId != .family,
              productId.plan != .adFree || AdConfig.isEnabled,
              !isPurchasing, !isLoadingCatalog, canPurchase(productId, in: settings.studyPlan, adsRemoved: settings.adsRemoved) else { return }
        guard let product = visibleProducts(for: receipt).first(where: { $0.id == productId.rawValue }) else {
            report(AppLanguage.localized("Store catalog is loading — try again online."))
            return
        }
        report(nil)
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            guard StudyPlanOfferPolicy.permitsNewPurchase(productId), ownsUI(), operationCurrent(), !Task.isCancelled else { return }
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let tx):
                    // The accepted OS transaction must finish and account entitlements must
                    // be recomputed even if its original adult view has since gone away.
                    await tx.finish()
                    let refreshConfirmed = await recomputeEntitlements(settings: settings)
                    if tx.offerType == .introductory,
                       product.subscription?.introductoryOffer?.paymentMode == .freeTrial,
                       let expiry = tx.expirationDate {
                        // Preserve device-wide trial bookkeeping. The existing reminder helper
                        // awaits notification authorization without an owner fence; do not schedule
                        // a notification from this receipt until that separate boundary is guarded.
                        _ = await recordSubscriptionAndScheduleTrialReminderIfNeeded(
                            productId: productId, settings: settings, trialEnd: expiry, scheduleNotification: false
                        )
                    }
                    report(refreshConfirmed && entitlementRefresh.isCurrent(owner: ObjectIdentifier(settings))
                           && productId.isUnlocked(in: settings.studyPlan, adsRemoved: settings.adsRemoved)
                           ? AppLanguage.localized("Thank you! Unlocked.") : AppLanguage.localized("Purchase verified. Entitlement is not available yet."))
                case .unverified(let tx, _):
                    await tx.finish()
                    report(AppLanguage.localized("Purchase could not be verified."))
                }
            case .userCancelled:
                break
            case .pending:
                report(AppLanguage.localized("Purchase pending approval."))
            @unknown default:
                break
            }
        } catch {
            report(AppLanguage.localized("Purchase could not complete right now."))
        }
    }

    func restore(settings: SettingsStore, receipt: PaywallAdultReceipt, context: ModelContext,
                 mountedOrigin: SavedWordProfileOrigin?,
                 currentReceipt: @MainActor () -> PaywallAdultReceipt?,
                 operationCurrent: @MainActor () -> Bool) async {
        func ownsUI() -> Bool {
            admitted(receipt, settings: settings, context: context, mountedOrigin: mountedOrigin, currentReceipt: currentReceipt)
        }
        guard ownsUI(), operationCurrent(), !Task.isCancelled, !isPurchasing, !isLoadingCatalog else { return }
        statusReceipt = receipt
        statusMessage = nil
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            guard ownsUI(), operationCurrent(), !Task.isCancelled else { return }
            try await AppStore.sync()
            // Account-wide recomputation follows a successful authorized sync even if the
            // view has left; stale success UI is never transferred to another learner.
            let refreshConfirmed = await recomputeEntitlements(settings: settings)
            if ownsUI() {
                statusReceipt = receipt
                statusMessage = PaywallRestoreStatus.message(
                    syncSucceeded: refreshConfirmed && entitlementRefresh.isCurrent(owner: ObjectIdentifier(settings)),
                    plan: settings.studyPlan, adsRemoved: settings.adsRemoved)
            }
        } catch {
            if ownsUI() {
                statusReceipt = receipt
                statusMessage = PaywallRestoreStatus.message(syncSucceeded: false, plan: settings.studyPlan, adsRemoved: settings.adsRemoved)
            }
        }
    }

    @discardableResult
    func recomputeEntitlements(settings: SettingsStore) async -> Bool {
        let wait = entitlementRefresh.submit(owner: ObjectIdentifier(settings), load: {
            var active: Set<PlusProductId> = []
            for await result in Transaction.currentEntitlements {
                guard !Task.isCancelled else { return nil }
                guard case .verified(let tx) = result, tx.revocationDate == nil, !tx.isUpgraded,
                      let product = PlusProductId(rawValue: tx.productID) else { continue }
                active.insert(product)
            }
            return Task.isCancelled ? nil : active
        }, apply: { [weak self] active in
            guard let self else { return false }
            self.apply(active, settings: settings)
            return true
        })
        return await wait()
    }

    func apply(_ active: Set<PlusProductId>, settings: SettingsStore) {
        activeProducts = active
        let plan = active.map(\.plan).max() ?? .free
        let removed = active.contains(.removeAds)
        settings.studyPlan = plan
        settings.adsRemoved = removed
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
