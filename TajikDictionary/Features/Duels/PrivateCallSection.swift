import Foundation
import Observation
import SwiftUI
import SwiftData
import UIKit

private struct PrivateCallServiceKey: EnvironmentKey {
    static let defaultValue: PrivateCallWireService? = nil
}

extension EnvironmentValues {
    /// Only a future verified authenticated provider can inject this service.
    /// The current production tree leaves it nil.
    var privateCallService: PrivateCallWireService? {
        get { self[PrivateCallServiceKey.self] }
        set { self[PrivateCallServiceKey.self] = newValue }
    }
}

enum PrivateCallStage: Equatable {
    case idle
    case createUnknown(PrivateCallCreateRequest)
    case waiting(PrivateCallWaiting)
    case statusUnknown(PrivateCallWaiting)
    case cancelUnknown(PrivateCallWaiting, PrivateCallCancelRequest)
    case reserved(callId: String, reservation: PrivateCallReservation)
    case reservedUnknown(callId: String, reservation: PrivateCallReservation)
    case recoverKnown(PrivateCallKnownCall)
    case recoverToken(PrivateCallKnownCall)
    case recoverCancel(PrivateCallKnownCall, PrivateCallCancelRequest)
    case closed
    case unavailable

    static func permitsIncoming(creatorStage: Self, creatorBusy: Bool) -> Bool {
        !creatorBusy && (creatorStage == .idle || creatorStage == .closed)
    }
}

/// Nonsecret evidence retained only in the original Hub lifetime.
struct PrivateCallKnownCall: Equatable {
    let request: PrivateCallCreateRequest
    let callId: String
    let expiresAtMs: Int64
}

/// One mounted creator state machine. Mutating requests are never retried
/// blindly: unknown acknowledgement retains the exact request for read-only
/// lookup. No client wall time, fake alias, implicit acceptance or timer.
@MainActor
@Observable
final class PrivateCallCreatorController {
    private(set) var stage: PrivateCallStage = .idle
    private(set) var revision = UUID()
    private(set) var busy = false
    private var operation: UUID?
    private var retired = false
    private var originalRequest: PrivateCallCreateRequest?
    private var origin: PrivateCallMountedScope?
    private var visit: UUID?
    private var usedVisits: Set<UUID> = []
    private var permanentlyBlocked = false

    private func serviceMatches(_ service: PrivateCallWireService) -> Bool {
        guard let origin else { return true }
        return origin.service === service
    }

    private func begin(_ rendered: UUID, service: PrivateCallWireService, current: () -> Bool) -> UUID? {
        guard !retired, !busy, revision == rendered, current() else { return nil }
        guard serviceMatches(service) else {
            permanentlyBlocked = true
            retire()
            stage = .unavailable
            originalRequest = nil
            return nil
        }
        let id = UUID()
        operation = id
        revision = UUID()
        busy = true
        return id
    }

    private func eligible(_ id: UUID, current: () -> Bool) -> Bool {
        !retired && operation == id && !Task.isCancelled && current()
    }

    private func finish(_ id: UUID) {
        guard operation == id else { return }
        operation = nil
        busy = false
        revision = UUID()
    }

    /// Admit a genuinely visible visit, never an ambient replacement owner or retired visit UUID.
    func mount(scope: PrivateCallMountedScope, visit: UUID) -> Bool {
        guard !permanentlyBlocked, self.visit == nil, !usedVisits.contains(visit) else { return false }
        if let origin, origin != scope {
            permanentlyBlocked = true
            retire()
            stage = .unavailable
            originalRequest = nil
            return false
        }
        origin = scope
        self.visit = visit
        retired = false
        revision = UUID()
        return true
    }

    /// Permanently block this controller if an observed owner/service/repository/lexicon
    /// diverges from the original mounted scope (prevents A->B->A revival).
    func invalidateIfScopeChanged(_ observed: PrivateCallMountedScope?) {
        guard let origin else { return }
        if observed != origin {
            permanentlyBlocked = true
            retire()
            stage = .unavailable
            originalRequest = nil
        }
    }

    func allowsVisit(_ expected: UUID) -> Bool { !permanentlyBlocked && !retired && visit == expected }

    func retire(expected: UUID? = nil) {
        if let expected, expected != visit { return }
        if let currentVisit = visit {
            usedVisits.insert(currentVisit)
        }
        retired = true
        visit = nil
        operation = nil
        busy = false
        // Preserve exactly the original request and call identifiers, never
        // a bearer. Unknown operations remain lookup-only on a later visit.
        switch stage {
        case .waiting(let receipt), .statusUnknown(let receipt):
            if let originalRequest {
                stage = .recoverKnown(.init(request: originalRequest, callId: receipt.callId,
                                            expiresAtMs: receipt.expiresAtMs))
            } else { permanentlyBlocked = true; stage = .unavailable }
        case .cancelUnknown(let receipt, let pending):
            if let originalRequest {
                stage = .recoverCancel(.init(request: originalRequest, callId: receipt.callId,
                                             expiresAtMs: receipt.expiresAtMs), pending)
            } else { permanentlyBlocked = true; stage = .unavailable }
        case .reserved(let callId, let reservation):
            stage = .reservedUnknown(callId: callId, reservation: reservation)
        case .recoverToken(let known): stage = .recoverKnown(known)
        default: break
        }
        revision = UUID()
    }

    /// New calls only after an explicit idle/closed/definite-unavailable state.
    /// A failed response/transport retains the same original request ID.
    func create(rendered: UUID, lexiconVersion: String, service: PrivateCallWireService,
                current: @escaping @MainActor () -> Bool) async {
        let request: PrivateCallCreateRequest
        let lookup: Bool
        let known: PrivateCallKnownCall?
        switch stage {
        case .idle, .closed, .unavailable:
            guard let value = PrivateCallCreateRequest(requestId: UUID().uuidString.lowercased(),
                                                       lexiconVersion: lexiconVersion) else { return }
            request = value
            lookup = false
            known = nil
        case .createUnknown(let value):
            guard value.lexiconVersion == lexiconVersion else { return }
            request = value
            lookup = true
            known = nil
        case .recoverToken(let value):
            guard value.request.lexiconVersion == lexiconVersion else {
                stage = .recoverKnown(value)
                revision = UUID()
                return
            }
            request = value.request
            lookup = true
            known = value
        default: return
        }
        guard let id = begin(rendered, service: service, current: current) else { return }
        originalRequest = request
        // Consume the waiting proof before suspension. Only an exact receipt restores the bearer.
        stage = known.map { .recoverKnown($0) } ?? .createUnknown(request)
        defer { finish(id) }
        guard eligible(id, current: current) else { return }
        do {
            let reply = try await service.create(request, lookup: lookup, current: { self.eligible(id, current: current) })
            guard eligible(id, current: current) else { return }
            switch reply {
            case .waiting(let receipt):
                guard known == nil || (known?.callId == receipt.callId && known?.expiresAtMs == receipt.expiresAtMs) else { return }
                stage = .waiting(receipt)
            case .unavailable: stage = .unavailable
            case .unknown: break // Same request remains retained, no remint.
            }
        } catch { /* Unknown acknowledgement remains read-only lookup only. */ }
    }

    /// A Share click performs an explicit current creator-status read first.
    /// Only the same verified waiting call and expiry may reuse its original
    /// creator bearer. No automatic polling or token renewal on status.
    func status(rendered: UUID, service: PrivateCallWireService, share: Bool,
                current: @escaping @MainActor () -> Bool, publishShare: (PrivateCallWaiting) -> Void) async {
        let receipt: PrivateCallWaiting?
        let previousReservation: PrivateCallReservation?
        let known: PrivateCallKnownCall?
        let callId: String
        switch stage {
        case .waiting(let value), .statusUnknown(let value):
            guard !share || stage == .waiting(value) else { return }
            receipt = value; previousReservation = nil; known = nil; callId = value.callId
        case .reserved(let id, let value), .reservedUnknown(let id, let value):
            guard !share else { return }
            receipt = nil; previousReservation = value; known = nil; callId = id
        case .recoverKnown(let value), .recoverToken(let value):
            guard !share else { return }
            receipt = nil; previousReservation = nil; known = value; callId = value.callId
        default: return
        }
        guard let id = begin(rendered, service: service, current: current) else { return }
        if let receipt { stage = .statusUnknown(receipt) }
        else if let previousReservation { stage = .reservedUnknown(callId: callId, reservation: previousReservation) }
        else if let known { stage = .recoverKnown(known) }
        defer { finish(id) }
        guard eligible(id, current: current) else { return }
        do {
            let reply = try await service.creatorStatus(callId: callId, current: { self.eligible(id, current: current) })
            guard eligible(id, current: current) else { return }
            switch reply {
            case .waiting(let returnedId, let expiresAtMs):
                if let known {
                    guard returnedId == known.callId, expiresAtMs == known.expiresAtMs else { return }
                    stage = .recoverToken(known)
                    return
                }
                guard let receipt, returnedId == receipt.callId, expiresAtMs == receipt.expiresAtMs else { return }
                stage = .waiting(receipt)
                if share, eligible(id, current: current) { publishShare(receipt) }
            case .reserved(let reservation):
                // A previously confirmed reservation is immutable. A waiting
                // response or changed allocation after it stays unconfirmed.
                guard previousReservation == nil || previousReservation == reservation else { return }
                // The reservation is not a ready/start response. Drop bearer.
                stage = .reserved(callId: callId, reservation: reservation)
            case .closed: stage = .closed
            case .unknown: break
            }
        } catch { /* Unconfirmed; no share, no new mutation. */ }
    }

    func cancel(rendered: UUID, service: PrivateCallWireService, current: @escaping @MainActor () -> Bool) async {
        let receipt: PrivateCallWaiting?
        let known: PrivateCallKnownCall?
        let request: PrivateCallCancelRequest
        let lookup: Bool
        switch stage {
        case .waiting(let value), .statusUnknown(let value):
            guard let next = PrivateCallCancelRequest(callId: value.callId,
                                                     requestId: UUID().uuidString.lowercased()) else { return }
            receipt = value; known = nil; request = next; lookup = false
        case .cancelUnknown(let value, let pending):
            receipt = value; known = nil; request = pending; lookup = true
        case .recoverCancel(let value, let pending):
            receipt = nil; known = value; request = pending; lookup = true
        default: return
        }
        guard let id = begin(rendered, service: service, current: current) else { return }
        if let receipt { stage = .cancelUnknown(receipt, request) }
        else if let known { stage = .recoverCancel(known, request) }
        defer { finish(id) }
        guard eligible(id, current: current) else { return }
        do {
            let reply = try await service.cancel(request, lookup: lookup, current: { self.eligible(id, current: current) })
            guard eligible(id, current: current) else { return }
            switch reply {
            case .cancelled: stage = .closed
            case .unavailable:
                // Definite denial is not closure; require explicit current
                // status before allowing any further invitation operation.
                if let receipt { stage = .statusUnknown(receipt) }
                else if let known { stage = .recoverKnown(known) }
            case .unknown: break
            }
        } catch { /* Preserve the exact cancellation request for lookup. */ }
    }
}

struct PrivateCallMountedScope: Equatable {
    let owner: WordGameLaunchOrigin
    let activeProfileID: Data
    let repository: AnyObject
    let lexiconVersion: String
    let service: AnyObject

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.activeProfileID == rhs.activeProfileID &&
            lhs.repository === rhs.repository && lhs.service === rhs.service &&
            lhs.lexiconVersion == rhs.lexiconVersion
    }
}

struct PrivateCallMountedReceipt {
    let scope: PrivateCallMountedScope
    let hubEpoch: UUID
    let visit: UUID
    let incomingHandoff: PrivateCallIngressHandoff?
    var lexiconVersion: String { scope.lexiconVersion }

    @MainActor
    func admitsIncoming(_ observed: PrivateCallIngressContext?) -> Bool {
        guard let incomingHandoff else { return observed == nil }
        guard let observed, observed.handoff == incomingHandoff,
              incomingHandoff.invitation.valid else { return false }
        return observed.parentCurrent()
    }

    @MainActor
    func retireInvitation() {
        // Never revoke a newer environment handoff from the old visit.
        incomingHandoff?.invitation.retire()
    }
}

private struct PrivateCallSharePresentation: Identifiable {
    let id = UUID()
    let receipt: PrivateCallWaiting
    let visit: UUID
}

/// Each exact request owns its own native dismissal; a late dismissal from
/// another share cannot clear a newer request or expose another bearer.
private struct PrivateCallShareHost: View {
    let share: PrivateCallSharePresentation
    let current: @MainActor () -> Bool
    let dismissed: @MainActor (PrivateCallSharePresentation) -> Void
    @State private var presented = true

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: $presented, onDismiss: { dismissed(share) }) {
                PrivateCallShareSheet(share: share, current: { presented && current() })
                    .id(share.id)
            }
    }
}

private struct PrivateCallShareSheet: UIViewControllerRepresentable {
    let share: PrivateCallSharePresentation
    let current: @MainActor () -> Bool

    func makeUIViewController(context: Context) -> UIViewController {
        guard UIApplication.shared.applicationState == .active, current(),
              let url = share.receipt.shareURL(isChild: false) else { return UIViewController() }
        return UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

/// Optional typed creator port integrated into the actual Duels Hub. Opening
/// this card never creates, reads, shares or claims a call, and nil service
/// never suggests eligibility or a live waiting call.
struct PrivateCallSection: View {
    let hubEpoch: UUID
    let hubCurrent: @MainActor (UUID) -> Bool

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.privateCallService) private var service
    @Environment(\.privateCallIngressHandoff) private var incoming
    @Environment(\.scenePhase) private var scenePhase

    let controller: PrivateCallCreatorController
    @State private var mounted: PrivateCallMountedReceipt?
    @State private var visible = false
    @State private var appearedEpoch: UUID?
    @State private var share: PrivateCallSharePresentation?

    @MainActor
    private var observedOwner: WordGameLaunchOrigin? {
        guard let owner = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              owner.owner.kind == .adult,
              owner.owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              let mountedOrigin, owner.owner.profileID.utf8.elementsEqual(mountedOrigin.profileID.utf8)
        else { return nil }
        return owner
    }

    @MainActor
    private var current: Bool {
        guard let mounted, let service, let engine = DuelWordEngine.shared,
              scenePhase == .active, UIApplication.shared.applicationState == .active,
              hubCurrent(mounted.hubEpoch), mounted.hubEpoch == hubEpoch,
              visible, controller.allowsVisit(mounted.visit), mounted.admitsIncoming(incoming),
              mounted.incomingHandoff == nil || PrivateCallStage.permitsIncoming(
                creatorStage: controller.stage, creatorBusy: controller.busy),
              let owner = observedOwner, owner == mounted.scope.owner,
              Data(owner.owner.profileID.utf8) == mounted.scope.activeProfileID,
              service === mounted.scope.service,
              engine === mounted.scope.repository,
              engine.lexiconVersion == mounted.lexiconVersion else { return false }
        return true
    }

    @MainActor
    private func observedScope() -> PrivateCallMountedScope? {
        guard let owner = observedOwner, let service, let engine = DuelWordEngine.shared,
              PrivateCallWire.validID(engine.lexiconVersion) else { return nil }
        return PrivateCallMountedScope(owner: owner, activeProfileID: Data(owner.owner.profileID.utf8),
                                       repository: engine, lexiconVersion: engine.lexiconVersion,
                                       service: service)
    }

    @MainActor
    private func retire() {
        let latestScope = observedScope()
        if let mounted {
            mounted.retireInvitation()
            controller.retire(expected: mounted.visit)
            if latestScope != mounted.scope {
                controller.invalidateIfScopeChanged(latestScope)
            }
        }
        mounted = nil
        share = nil
    }

    @MainActor
    private func admits(_ receipt: PrivateCallMountedReceipt) -> Bool {
        current && mounted?.visit == receipt.visit
    }

    @MainActor
    private func mountVisibleVisit() {
        guard visible, appearedEpoch == hubEpoch, mounted == nil,
              let owner = observedOwner, let service, let engine = DuelWordEngine.shared,
              PrivateCallWire.validID(engine.lexiconVersion),
              scenePhase == .active, UIApplication.shared.applicationState == .active,
              hubCurrent(hubEpoch) else { return }
        if let incoming {
            // A retained creator call must be resolved before accepting a
            // different challenge, even after a locally retired visit.
            guard PrivateCallStage.permitsIncoming(creatorStage: controller.stage, creatorBusy: controller.busy),
                  incoming.parentCurrent(), incoming.handoff.invitation.valid,
                  incoming.handoff.owner.origin == owner,
                  incoming.handoff.owner.profileIDBytes == Data(owner.owner.profileID.utf8) else { return }
        }
        let scope = PrivateCallMountedScope(owner: owner, activeProfileID: Data(owner.owner.profileID.utf8),
                                            repository: engine, lexiconVersion: engine.lexiconVersion,
                                            service: service)
        let visit = UUID()
        guard controller.mount(scope: scope, visit: visit) else { return }
        mounted = .init(scope: scope, hubEpoch: hubEpoch, visit: visit, incomingHandoff: incoming?.handoff)
    }

    var body: some View {
        let rendered = mounted
        let revision = controller.revision
        let owner = observedOwner
        if owner != nil {
            AppCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(AppLanguage.localized("Challenge by link")).font(.headline)
                    Text(AppLanguage.localized("Private English challenge (Classic)."))
                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    if let rendered, let service, admits(rendered) {
                        if let incoming {
                            invitationControls(incoming, rendered, service)
                        } else {
                            controls(rendered, revision: revision, service: service)
                        }
                    } else {
                        Text(AppLanguage.localized("Private challenges are unavailable."))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(16)
            }
            .onAppear {
                visible = true
                appearedEpoch = hubEpoch
                mountVisibleVisit()
            }
            .onDisappear { visible = false; appearedEpoch = nil; retire() }
            .onChange(of: current) { _, allowed in if !allowed, !current, mounted != nil { retire() } }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { retire() } else { mountVisibleVisit() }
            }
            .onChange(of: hubEpoch) { _, _ in retire() }
            .onChange(of: observedOwner) { _, _ in
                controller.invalidateIfScopeChanged(observedScope())
                retire()
            }
            .onChange(of: service.map(ObjectIdentifier.init)) { _, _ in
                controller.invalidateIfScopeChanged(observedScope())
                retire()
            }
            .onChange(of: incoming?.handoff) { _, expected in
                guard expected == incoming?.handoff else { return }
                if let mounted, mounted.incomingHandoff == expected, current { return }
                // The former invitation may have an unresolved acceptance.
                // Do not automatically mount the replacement until acceptor
                // recovery can prove that the earlier offer is reconciled.
                retire()
            }
            .background {
                if let presented = share {
                    PrivateCallShareHost(share: presented, current: {
                        current && mounted?.visit == presented.visit && share?.id == presented.id &&
                            controller.stage == .waiting(presented.receipt)
                    }, dismissed: { exact in
                        if share?.id == exact.id { share = nil }
                    }).id(presented.id)
                }
            }
        }
    }

    @ViewBuilder
    private func invitationControls(_ context: PrivateCallIngressContext, _ rendered: PrivateCallMountedReceipt,
                                    _ service: PrivateCallWireService) -> some View {
        let invitation = context.handoff.invitation
        let revision = invitation.revision
        let eligible: @MainActor () -> Bool = {
            admits(rendered) && context.parentCurrent() && context.handoff.owner.origin == rendered.scope.owner &&
                context.handoff.owner.profileIDBytes == rendered.scope.activeProfileID
        }
        if !eligible() {
            Text(AppLanguage.localized("Private challenges are unavailable."))
        } else if invitation.busy {
            ProgressView()
        } else {
            switch invitation.reply {
            case .none, .some(.unknown):
                if invitation.reply == nil {
                    Text(AppLanguage.localized("English Classic. 30 seconds per turn, unrated. Play fairly and respectfully. Accepting marks you ready."))
                } else {
                    Text(AppLanguage.localized("Challenge status could not be confirmed."))
                }
                Button(invitation.reply == nil ? AppLanguage.localized("Accept challenge") : AppLanguage.localized("Check acceptance")) {
                    Task { @MainActor in
                        await invitation.submit(rendered: revision, mounted: rendered.visit, version: rendered.lexiconVersion,
                                                service: service, current: eligible)
                    }
                }
            case .some(.taken): Text(AppLanguage.localized("This challenge was already taken."))
            case .some(.reserved(let reservation)):
                ParticipantControls(reservation: reservation, slot: "acceptor", version: rendered.lexiconVersion,
                                    service: service, current: {
                    eligible() && invitation.reply == .reserved(reservation)
                }).id(rendered.visit)
            case .some(.unavailable): Text(AppLanguage.localized("Private challenges are unavailable."))
            }
        }
    }

    @ViewBuilder
    private func controls(_ rendered: PrivateCallMountedReceipt, revision: UUID, service: PrivateCallWireService) -> some View {
        if controller.busy { ProgressView() }
        switch controller.stage {
        case .idle:
            createButton(rendered, revision: revision, service: service, lookup: false)
        case .unavailable:
            Text(AppLanguage.localized("Private challenges are unavailable.")).font(.caption)
            createButton(rendered, revision: revision, service: service, lookup: false)
        case .closed:
            Text(AppLanguage.localized("Private challenge closed.")).font(.caption)
            createButton(rendered, revision: revision, service: service, lookup: false)
        case .createUnknown:
            Text(AppLanguage.localized("Challenge creation could not be confirmed.")).font(.caption)
            createButton(rendered, revision: revision, service: service, lookup: true)
        case .waiting:
            Text(AppLanguage.localized("Waiting for a private challenger.")).font(.caption)
            Button(AppLanguage.localized("Share challenge link")) {
                checkStatus(rendered, revision: revision, service: service, shareLink: true)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .disabled(controller.busy || share != nil)
            statusButton(rendered, revision: revision, service: service)
            cancelButton(rendered, revision: revision, service: service, lookup: false)
        case .statusUnknown:
            Text(AppLanguage.localized("Challenge status could not be confirmed.")).font(.caption)
            statusButton(rendered, revision: revision, service: service)
        case .cancelUnknown:
            Text(AppLanguage.localized("Challenge cancellation could not be confirmed.")).font(.caption)
            cancelButton(rendered, revision: revision, service: service, lookup: true)
        case .reserved(let call, let reservation):
            ParticipantControls(reservation: reservation, slot: "creator", version: rendered.lexiconVersion,
                                service: service, current: {
                admits(rendered) && incoming == nil && controller.revision == revision && !controller.busy &&
                    controller.stage == .reserved(callId: call, reservation: reservation)
            }).id(rendered.visit)
        case .recoverKnown:
            Text(AppLanguage.localized("Challenge status could not be confirmed.")).font(.caption)
            statusButton(rendered, revision: revision, service: service)
        case .recoverToken:
            Text(AppLanguage.localized("Challenge creation could not be confirmed.")).font(.caption)
            createButton(rendered, revision: revision, service: service, lookup: true)
            statusButton(rendered, revision: revision, service: service)
        case .recoverCancel:
            Text(AppLanguage.localized("Challenge cancellation could not be confirmed.")).font(.caption)
            cancelButton(rendered, revision: revision, service: service, lookup: true)
        case .reservedUnknown:
            Text(AppLanguage.localized("Challenge status could not be confirmed.")).font(.caption)
            statusButton(rendered, revision: revision, service: service)
        }
    }

    private func createButton(_ rendered: PrivateCallMountedReceipt, revision: UUID,
                              service: PrivateCallWireService, lookup: Bool) -> some View {
        Button(AppLanguage.localized(lookup ? "Check challenge creation" : "Create private challenge")) {
            guard admits(rendered), controller.revision == revision else { return }
            Task {
                await controller.create(rendered: revision, lexiconVersion: rendered.lexiconVersion,
                                        service: service, current: { admits(rendered) })
            }
        }
        .buttonStyle(.adaptiveBordered)
        .disabled(controller.busy)
    }

    private func statusButton(_ rendered: PrivateCallMountedReceipt, revision: UUID,
                              service: PrivateCallWireService) -> some View {
        Button(AppLanguage.localized("Check challenge status")) {
            checkStatus(rendered, revision: revision, service: service, shareLink: false)
        }
        .buttonStyle(.adaptivePlain)
        .disabled(controller.busy || share != nil)
    }

    private func checkStatus(_ rendered: PrivateCallMountedReceipt, revision: UUID,
                             service: PrivateCallWireService, shareLink: Bool) {
        guard admits(rendered), controller.revision == revision, share == nil else { return }
        Task {
            await controller.status(rendered: revision, service: service, share: shareLink,
                current: { admits(rendered) }, publishShare: { receipt in
                    if admits(rendered), share == nil {
                        share = .init(receipt: receipt, visit: rendered.visit)
                    }
                })
        }
    }

    private func cancelButton(_ rendered: PrivateCallMountedReceipt, revision: UUID,
                              service: PrivateCallWireService, lookup: Bool) -> some View {
        Button(AppLanguage.localized(lookup ? "Check cancellation" : "Cancel private challenge")) {
            guard admits(rendered), controller.revision == revision, share == nil else { return }
            Task {
                await controller.cancel(rendered: revision, service: service, current: { admits(rendered) })
            }
        }
        .buttonStyle(.adaptivePlain)
        .disabled(controller.busy)
    }
}

@MainActor
@Observable
final class ParticipantSession {
    typealias Operation = PrivateCallWireOperation

    private struct BoundScope: Equatable {
        let reservation: PrivateCallReservation
        let slot: String
        let version: String
        let serviceID: ObjectIdentifier
    }

    private var boundScope: BoundScope?
    private var pending: (Operation, String?)?
    private var observed: Int64 = -1
    private var window: Range<Int64>?
    private var retired = false
    private(set) var revision = UUID()
    private(set) var reply: PrivateCallWire.ParticipantReply?
    private(set) var busy = false

    func retire() {
        retired = true
        busy = false
        revision = UUID()
    }

    var pendingLookupOperation: Operation? { pending?.0 }
    var pendingLookupRequestId: String? { pending?.1 }

    var actions: [Operation] {
        if retired || busy || reply == .closed { return [] }
        if case .started? = reply { return [] }
        if let pending { return [pending.0] }
        var result: [Operation] = [.reservationStatus]
        if case .status(let ready, _, _, let countdown, _)? = reply {
            if !ready { result.append(.join) }
            if countdown != nil { result.append(.startForParticipant) }
            result.append(.decline)
        } else if reply == .unknown {
            result.append(.lookupParticipantStartReceipt)
        }
        return result
    }

    func send(_ op: Operation, rendered: UUID, reservation: PrivateCallReservation, slot: String,
              version: String, service: PrivateCallWireService, current: @escaping @MainActor () -> Bool) async {
        guard !retired, revision == rendered, actions.contains(op), current(), !Task.isCancelled else { return }
        let candidateScope = BoundScope(reservation: reservation, slot: slot, version: version,
                                        serviceID: ObjectIdentifier(service))
        if let boundScope, boundScope != candidateScope {
            retire()
            return
        }
        boundScope = candidateScope
        switch op {
        case .join:
            guard pending == nil else { return }
            pending = (.lookupJoinReceipt, UUID().uuidString.lowercased())
        case .decline:
            guard pending == nil else { return }
            pending = (.lookupDeclineReceipt, UUID().uuidString.lowercased())
        case .startForParticipant:
            guard pending == nil else { return }
            pending = (.lookupParticipantStartReceipt, nil)
        case .lookupJoinReceipt, .lookupDeclineReceipt, .lookupParticipantStartReceipt:
            if let existing = pending {
                guard existing.0 == op else { return }
            }
        case .reservationStatus:
            guard pending == nil else { return }
        default:
            return
        }
        let ticket = UUID()
        revision = ticket
        busy = true
        reply = .unknown
        defer {
            if revision == ticket { busy = false; revision = UUID() }
        }
        guard let value = try? await service.participant(op, reservation, requestId: pending?.1,
            slot: slot, lexicon: version, current: { !self.retired && self.revision == ticket && current() }),
            !retired, revision == ticket, !Task.isCancelled, current(), value != .unknown else { return }
        if case .status(_, _, let time, let countdown, let expiry) = value {
            guard time >= observed else { return }
            if let window, countdown != window.lowerBound || expiry != window.upperBound { return }
            observed = time
            if let countdown, let expiry { window = countdown..<expiry }
        }
        if case .started(_, _, let start, _) = value, let window, !window.contains(start) { return }
        pending = nil
        reply = value
    }
}

private struct PrivateMatchPresentation: Identifiable {
    let id = UUID()
    let controller: PrivateMatchController
    let service: PrivateMatchWireService
}

private struct ParticipantControls: View {
    let reservation: PrivateCallReservation
    let slot: String
    let version: String
    let service: PrivateCallWireService
    let current: @MainActor () -> Bool
    @Environment(\.privateMatchService) private var matchService
    @State private var session = ParticipantSession()
    @State private var liveMatch: PrivateMatchPresentation?

    private var message: String.LocalizationValue {
        switch session.reply {
        case .closed?: return "Private challenge closed."
        case .started?:
            if matchService != nil, DuelWordEngine.shared != nil {
                return "Start confirmed. Ready to open live match."
            }
            return "Start confirmed. Live turns are unavailable."
        case .unknown?, .unavailable?: return "Challenge status could not be confirmed."
        case .status(let ready, _, _, let countdown, _)?:
            if countdown != nil { return "Both players confirmed readiness." }
            if ready { return "Ready. Waiting for the other player." }
            return "Challenge reserved. Waiting for readiness."
        default: return "Challenge reserved. Waiting for readiness."
        }
    }

    private func label(_ op: PrivateCallWireOperation) -> String.LocalizationValue {
        switch op {
        case .join: return "Join and confirm readiness"
        case .decline: return "Decline challenge"
        case .startForParticipant: return "Request match start"
        case .lookupParticipantStartReceipt: return "Check match start"
        default: return "Check challenge status"
        }
    }

    var body: some View {
        let revision = session.revision
        VStack(alignment: .leading) {
            if session.busy {
                ProgressView()
            } else {
                Text(AppLanguage.localized(message))
                if case .started? = session.reply,
                   let matchService, let engine = DuelWordEngine.shared {
                    Button(AppLanguage.localized("Open live match")) {
                        guard liveMatch == nil, current(),
                              let controller = PrivateMatchController(
                                matchId: reservation.matchId,
                                generation: reservation.generation,
                                slot: slot,
                                lexiconVersion: version,
                                resolver: DuelWordEnginePrivateMatchResolver(engine: engine)
                              ) else { return }
                        liveMatch = .init(controller: controller, service: matchService)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
                ForEach(session.actions, id: \.rawValue) { op in
                    Button(AppLanguage.localized(label(op))) {
                        Task { @MainActor in
                            await session.send(op, rendered: revision, reservation: reservation, slot: slot,
                                               version: version, service: service, current: current)
                        }
                    }
                }
            }
        }
        .onDisappear {
            liveMatch?.controller.retire()
            liveMatch = nil
            session.retire()
        }
        .onChange(of: current()) { _, allowed in
            if !allowed {
                liveMatch?.controller.retire()
                liveMatch = nil
                session.retire()
            }
        }
        .fullScreenCover(item: $liveMatch) { presentation in
            PrivateMatchView(
                controller: presentation.controller,
                service: presentation.service,
                parentCurrent: {
                    current() && liveMatch?.id == presentation.id && matchService === presentation.service
                },
                onClose: {
                    if liveMatch?.id == presentation.id {
                        liveMatch = nil
                    }
                }
            )
            .id(presentation.id)
        }
    }
}
