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

/// All copies share revocable process-only custody. Only a separate explicit tap in
/// the mounted Hub may invoke the acceptance port.
@MainActor
@Observable
final class PrivateInvitation {
    @ObservationIgnored private var token: PrivateCallCapability?
    private var request: PrivateCallCreateRequest?
    private var visit: UUID?
    private var port: ObjectIdentifier?
    private(set) var revision = UUID()
    private(set) var busy = false
    private(set) var reply: InvitationReply?
    private let deadline = ContinuousClock.now.advanced(by: .seconds(60))

    init(_ capability: PrivateCallCapability) { token = capability }
    var valid: Bool { ContinuousClock.now < deadline }

    func retire() {
        token = nil
        reply = .unavailable
        busy = false
        revision = UUID()
    }

    func submit(rendered: UUID, mounted: UUID, version: String, service: PrivateCallWireService,
                current: @escaping @MainActor () -> Bool) async {
        guard rendered == revision, valid, !busy, current(), let token,
              reply == nil || reply == .unknown else { return }
        let lookup = request != nil
        if !lookup {
            request = PrivateCallCreateRequest(requestId: UUID().uuidString.lowercased(), lexiconVersion: version)
            visit = mounted
            port = ObjectIdentifier(service)
        }
        guard let request, request.lexiconVersion == version, visit == mounted,
              port == ObjectIdentifier(service) else { retire(); return }
        let attempted = UUID()
        revision = attempted
        busy = true
        reply = .unknown
        defer {
            if revision == attempted { busy = false; revision = UUID() }
        }
        let result = try? await service.accept(token, request: request, lookup: lookup, current: {
            self.revision == attempted && self.valid && current()
        })
        guard revision == attempted, valid, current(), !Task.isCancelled, let result else { return }
        reply = result
        if result != .unknown { self.token = nil }
    }
}

struct PrivateCallIngressHandoff: Identifiable, Equatable {
    let id: UUID
    let rootVisit: UUID
    let owner: PrivateCallIngressOwner
    let invitation: PrivateInvitation

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.rootVisit == rhs.rootVisit && lhs.owner == rhs.owner && lhs.invitation === rhs.invitation
    }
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
        pending?.invitation.retire()
        handoff?.invitation.retire()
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
        let offer = PrivateCallIngressHandoff(id: UUID(), rootVisit: rootVisit, owner: owner,
                                               invitation: PrivateInvitation(capability))
        pending = offer
        let id = offer.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.pending?.id == id || self.handoff?.id == id else { return }
            self.revokeRoute()
        }
        return true
    }

    func isPending(_ offer: PrivateCallIngressHandoff, observedOwner: PrivateCallIngressOwner?) -> Bool {
        !permanentlyRetired && rootVisit == offer.rootVisit && firstOwner == offer.owner &&
            offer.invitation.valid && observedOwner == offer.owner && pending == offer && handoff == nil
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
            receipt.invitation.valid && observedOwner == receipt.owner && handoff == receipt && pending == nil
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
