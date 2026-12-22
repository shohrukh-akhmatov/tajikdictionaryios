import Foundation
import Observation
import SwiftData
import SwiftUI

/// Original registered adult Root learner, including exact raw identifier bytes.
struct PrivateCallIngressOwner: Equatable {
    let origin: WordGameLaunchOrigin
    let profileIDBytes: Data

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?) -> Self? {
        guard let mountedOrigin,
              let origin = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              origin.owner.kind == .adult,
              origin.owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              origin.owner.profileID.utf8.elementsEqual(mountedOrigin.profileID.utf8),
              registryMatches(settings.qualifiedStoreRegistrationObservation(), origin: origin) else { return nil }
        return .init(origin: origin, profileIDBytes: Data(origin.owner.profileID.utf8))
    }

    /// Reuse the accepted strict raw-registry validator, not a fallback
    /// LearnerProfile or a storage path/registration writer. No store open.
    static func registryMatches(_ observation: QualifiedStoreRegistrationObservation,
                                origin: WordGameLaunchOrigin) -> Bool {
        guard let registry = QualifiedStorePathAdmission.registeredIdentities(observation),
              observation.settingsID == origin.owner.settingsID,
              observation.activation == origin.owner.activation,
              registry.active.id.utf8.elementsEqual(origin.owner.profileID.utf8),
              registry.active.role == ProfileKind.adult.rawValue,
              origin.owner.kind == .adult, registry.active.createdAtMs == origin.owner.createdAtMs else { return false }
        return true
    }
}

/// The capability remains opaque, process-only, and never goes to legacy invite
/// state, defaults, persistence, display, logs, or a provider from this route.
struct PrivateCallIngressHandoff: Identifiable, Equatable {
    let id: UUID
    let rootVisit: UUID
    let owner: PrivateCallIngressOwner
    let capability: PrivateCallCapability
}

struct PrivateCallIngressContext {
    let handoff: PrivateCallIngressHandoff
    let parentCurrent: @MainActor () -> Bool
}

private struct PrivateCallIngressEnvironmentKey: EnvironmentKey {
    static var defaultValue: PrivateCallIngressContext? { nil }
}

extension EnvironmentValues {
    var privateCallIngressHandoff: PrivateCallIngressContext? {
        get { self[PrivateCallIngressEnvironmentKey.self] }
        set { self[PrivateCallIngressEnvironmentKey.self] = newValue }
    }
}

@MainActor
@Observable
final class PrivateCallIngressState {
    private var firstOwner: PrivateCallIngressOwner?
    private var didObserveMount = false
    private var permanentlyRetired = false
    private(set) var rootVisit: UUID?
    private(set) var routeEpoch = UUID()
    private(set) var pending: PrivateCallIngressHandoff?
    private(set) var handoff: PrivateCallIngressHandoff?

    func appear(_ observed: PrivateCallIngressOwner?) {
        guard !permanentlyRetired else { return }
        if !didObserveMount {
            didObserveMount = true
            firstOwner = observed
        }
        guard let firstOwner, firstOwner == observed, firstOwner.origin.owner.kind == .adult,
              rootVisit == nil else { return }
        rootVisit = UUID()
        routeEpoch = UUID()
    }

    func ownerChanged(_ observed: PrivateCallIngressOwner?) {
        guard didObserveMount, observed != firstOwner else { return }
        permanentlyRetired = true
        disappear()
    }

    func disappear() {
        rootVisit = nil
        revokeRoute()
    }

    /// All other VIEW events, modal/route departures and scene changes revoke
    /// both the open offer and any transferred receipt. No cleanup/persistence.
    func revokeRoute() {
        pending = nil
        handoff = nil
        routeEpoch = UUID()
    }

    /// Exact pre-existing rendered warm mount. New VIEW always retires the
    /// previous offer, even if its capability or current authority is invalid.
    @discardableResult
    func receive(_ capability: PrivateCallCapability?, renderedVisit: UUID?,
                 renderedEpoch: UUID, observedOwner: PrivateCallIngressOwner?) -> Bool {
        let eligible = !permanentlyRetired && rootVisit != nil && renderedVisit == rootVisit &&
            renderedEpoch == routeEpoch && observedOwner != nil && observedOwner == firstOwner
        revokeRoute()
        guard eligible, let capability, let owner = observedOwner, let rootVisit else { return false }
        pending = .init(id: UUID(), rootVisit: rootVisit, owner: owner, capability: capability)
        return true
    }

    func isPending(_ offer: PrivateCallIngressHandoff, observedOwner: PrivateCallIngressOwner?) -> Bool {
        !permanentlyRetired && rootVisit == offer.rootVisit && firstOwner == offer.owner &&
            observedOwner == offer.owner && pending == offer && handoff == nil
    }

    /// Explicit neutral Open button only. Transfer once, no network, no claim.
    func transfer(_ offer: PrivateCallIngressHandoff, observedOwner: PrivateCallIngressOwner?) -> Bool {
        guard isPending(offer, observedOwner: observedOwner) else { return false }
        pending = nil
        handoff = offer
        routeEpoch = UUID()
        return true
    }

    func isCurrent(_ receipt: PrivateCallIngressHandoff, observedOwner: PrivateCallIngressOwner?) -> Bool {
        !permanentlyRetired && rootVisit == receipt.rootVisit && firstOwner == receipt.owner &&
            observedOwner == receipt.owner && handoff == receipt && pending == nil
    }

    /// Stale close callbacks cannot dismiss a replacement offer/handoff.
    func close(_ receipt: PrivateCallIngressHandoff) {
        guard pending == receipt || handoff == receipt else { return }
        revokeRoute()
    }
}

struct PrivateCallIngressCopy {
    let open: String
    let offer: String
    let unavailable: String

    static func forLanguage(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            .init(open: "Open private challenge", offer: "Private challenge link. No match has started.",
                  unavailable: "Private challenge is unavailable here. No match has started.")
        case .russian:
            .init(open: "Открыть частный вызов", offer: "Ссылка на частный вызов. Матч ещё не начался.",
                  unavailable: "Частный вызов здесь недоступен. Матч не начался.")
        case .tajik:
            .init(open: "Кушодани даъвати хусусӣ", offer: "Пайванди даъвати хусусӣ. Бозӣ ҳанӯз оғоз нашудааст.",
                  unavailable: "Даъвати хусусӣ дар ин ҷо дастрас нест. Бозӣ оғоз нашудааст.")
        case .uzbek:
            .init(open: "Shaxsiy chaqiruvni ochish", offer: "Shaxsiy chaqiruv havolasi. O‘yin hali boshlanmagan.",
                  unavailable: "Shaxsiy chaqiruv bu yerda mavjud emas. O‘yin boshlanmagan.")
        }
    }
}
