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
    private var permanentlyBlocked = false

    private func begin(_ rendered: UUID, current: () -> Bool) -> UUID? {
        guard !retired, !busy, revision == rendered, current() else { return nil }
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

    /// Admit a genuinely visible visit, never an ambient replacement owner.
    func mount(scope: PrivateCallMountedScope, visit: UUID) -> Bool {
        guard !permanentlyBlocked, self.visit == nil else { return false }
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

    func allowsVisit(_ expected: UUID) -> Bool { !retired && visit == expected }

    func retire(expected: UUID? = nil) {
        if let expected, expected != visit { return }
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
            guard value.request.lexiconVersion == lexiconVersion else { return }
            request = value.request
            lookup = true
            known = value
        default: return
        }
        guard let id = begin(rendered, current: current) else { return }
        originalRequest = request
        stage = known.map { .recoverToken($0) } ?? .createUnknown(request)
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
        guard let id = begin(rendered, current: current) else { return }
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
        guard let id = begin(rendered, current: current) else { return }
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

private struct PrivateCallMountedReceipt {
    let scope: PrivateCallMountedScope
    let hubEpoch: UUID
    let visit: UUID
    var lexiconVersion: String { scope.lexiconVersion }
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
              visible, controller.allowsVisit(mounted.visit),
              let owner = observedOwner, owner == mounted.scope.owner,
              Data(owner.owner.profileID.utf8) == mounted.scope.activeProfileID,
              service === mounted.scope.service,
              engine === mounted.scope.repository,
              engine.lexiconVersion == mounted.lexiconVersion else { return false }
        return true
    }

    @MainActor
    private func retire() {
        if let mounted { controller.retire(expected: mounted.visit) }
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
        let scope = PrivateCallMountedScope(owner: owner, activeProfileID: Data(owner.owner.profileID.utf8),
                                            repository: engine, lexiconVersion: engine.lexiconVersion,
                                            service: service)
        let visit = UUID()
        guard controller.mount(scope: scope, visit: visit) else { return }
        mounted = .init(scope: scope, hubEpoch: hubEpoch, visit: visit)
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
                        controls(rendered, revision: revision, service: service)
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
            .onChange(of: current) { _, allowed in if !allowed, mounted != nil { retire() } }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { retire() } else { mountVisibleVisit() }
            }
            .onChange(of: hubEpoch) { _, _ in retire() }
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
        case .reserved:
            Text(AppLanguage.localized("Challenge reserved. Waiting for readiness."))
                .font(.caption)
            statusButton(rendered, revision: revision, service: service)
            // No Join/Start action until actual admitted participant flow
            // and sender alias/delivery are implemented and verified.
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
