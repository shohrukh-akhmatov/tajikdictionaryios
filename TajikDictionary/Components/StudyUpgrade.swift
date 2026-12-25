import Observation
import SwiftData
import SwiftUI
import UIKit

/// Swift String equality is canonical-equivalent; the explicit paywall route
/// also requires the original raw learner ID on both actual owner and mount.
enum StudyUpgradeOwnerBytes {
    static func matches(_ expected: WordGameMountedOwner, _ observed: WordGameMountedOwner?) -> Bool {
        guard let observed else { return false }
        return expected == observed && expected.profileID.utf8.elementsEqual(observed.profileID.utf8)
    }

    static func profileMatches(_ owner: WordGameMountedOwner, active: String?, mounted: String?) -> Bool {
        guard let active, let mounted else { return false }
        return owner.profileID.utf8.elementsEqual(active.utf8) &&
            owner.profileID.utf8.elementsEqual(mounted.utf8)
    }
}

/// The generic upgrade card may expose only its original live adult owner.
/// Each explicit presentation receives a frozen receipt, never a destination
/// that samples whichever learner happens to be current on appearance.
@Observable
final class StudyUpgradeVisit {
    private(set) var owner: WordGameMountedOwner?
    private(set) var token: UUID?
    private var started = false
    private var retired = false
    private var activeReceipt: PaywallAdultReceipt?

    enum FallbackMessage: Equatable {
        case none, askParent, reopen
    }

    /// A missing or retired owner is not proof the learner is a child.
    /// This only describes the existing route state and never grants access.
    func fallbackMessage(observedOwner: WordGameMountedOwner?, visible: Bool,
                         interactive: Bool) -> FallbackMessage {
        guard visible, interactive else { return .none }
        if observedOwner?.kind == .child { return .askParent }
        guard !retired, let owner, owner.kind == .adult,
              StudyUpgradeOwnerBytes.matches(owner, observedOwner), token != nil else {
            return .reopen
        }
        return .none
    }

    func begin(_ observed: WordGameMountedOwner?) {
        guard !retired else { return }
        if !started {
            started = true
            if let observed, observed.kind == .adult { owner = observed }
        }
        // A genuine new appearance may re-arm only the original exact owner.
        // A child, unknown, changed owner or old action can never mint this.
        guard let owner, StudyUpgradeOwnerBytes.matches(owner, observed), token == nil else { return }
        token = UUID()
    }

    func permitsButton(renderedOwner: WordGameMountedOwner?, renderedToken: UUID?,
                       observedOwner: WordGameMountedOwner?) -> Bool {
        guard !retired, let owner, let token, owner.kind == .adult else { return false }
        return StudyUpgradeOwnerBytes.matches(owner, renderedOwner) && StudyUpgradeOwnerBytes.matches(owner, observedOwner) &&
            renderedToken == token && activeReceipt == nil
    }

    func open(renderedOwner: WordGameMountedOwner?, renderedToken: UUID?,
              observedOwner: WordGameMountedOwner?) -> StudyUpgradePaywallRequest? {
        guard permitsButton(renderedOwner: renderedOwner, renderedToken: renderedToken, observedOwner: observedOwner),
              let owner, let token else { return nil }
        let receipt = PaywallAdultReceipt(id: UUID(), owner: owner)
        activeReceipt = receipt
        return .init(receipt: receipt, visit: token)
    }

    func permits(_ request: StudyUpgradePaywallRequest, observedOwner: WordGameMountedOwner?) -> Bool {
        !retired && token == request.visit && StudyUpgradeOwnerBytes.matches(request.receipt.owner, owner) &&
            StudyUpgradeOwnerBytes.matches(request.receipt.owner, observedOwner) &&
            request.receipt.matches(observedOwner: observedOwner, activeReceipt: activeReceipt)
    }

    func close(_ request: StudyUpgradePaywallRequest) {
        guard !retired, token == request.visit, activeReceipt == request.receipt,
              StudyUpgradeOwnerBytes.matches(request.receipt.owner, activeReceipt?.owner) else { return }
        activeReceipt = nil
        // A delayed button from before dismissal cannot open another sheet.
        token = UUID()
    }

    func endAppearance() {
        token = nil
        activeReceipt = nil
    }

    func retire() {
        retired = true
        endAppearance()
    }
}

struct StudyUpgradePaywallRequest: Identifiable, Equatable {
    let receipt: PaywallAdultReceipt
    let visit: UUID
    var id: UUID { receipt.id }

    func matchesDismissal(_ presented: Self?) -> Bool {
        self == presented && StudyUpgradeOwnerBytes.matches(receipt.owner, presented?.receipt.owner)
    }
}

/// Explicit expected-parent route. The existing paywall admits this exact
/// receipt only; there is no fallback to a newly captured owner on failure.
struct StudyUpgradePaywallAdmission {
    let request: StudyUpgradePaywallRequest
    let parentCurrent: @MainActor () -> Bool

    @MainActor
    func permits(observedOwner: WordGameMountedOwner?, mountID: UUID?,
                 activeProfileID: String?, mountedProfileID: String?,
                 applicationActive: Bool, sceneActive: Bool) -> Bool {
        applicationActive && sceneActive && mountID == request.receipt.id &&
            StudyUpgradeOwnerBytes.profileMatches(request.receipt.owner, active: activeProfileID, mounted: mountedProfileID) &&
            StudyUpgradeOwnerBytes.matches(request.receipt.owner, observedOwner) && parentCurrent() &&
            request.receipt.matches(observedOwner: observedOwner, activeReceipt: request.receipt)
    }
}

/// Own one exact native sheet lifecycle. The local binding cannot clear a
/// newer request; the parent waits for this exact onDismiss before rearming.
private struct StudyUpgradePaywallHost: View {
    let request: StudyUpgradePaywallRequest
    let parentCurrent: @MainActor () -> Bool
    let dismissed: @MainActor (StudyUpgradePaywallRequest) -> Void
    @State private var presented = true

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: $presented, onDismiss: { dismissed(request) }) {
                PlusPaywallSheetView(upgradeAdmission: .init(request: request,
                    parentCurrent: { presented && parentCurrent() }))
                    .id(request.id)
            }
    }
}

struct StudyUpgrade: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var visit = StudyUpgradeVisit()
    @State private var presentation: StudyUpgradePaywallRequest?
    @State private var visible = false
    let message: LocalizedStringKey
    let pro: Bool
    let hiddenMessage: String?

    init(_ message: LocalizedStringKey, pro: Bool = false, hiddenMessage: String? = nil) {
        self.message = message
        self.pro = pro
        self.hiddenMessage = hiddenMessage
    }

    @MainActor
    private var observedOwner: WordGameMountedOwner? {
        guard let owner = WordGameMountedOwner.capture(settings: settings, context: context, origin: mountedOrigin),
              StudyUpgradeOwnerBytes.profileMatches(owner, active: settings.activeProfileId,
                                                    mounted: mountedOrigin?.profileID) else { return nil }
        return owner
    }

    @MainActor
    private var interactive: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    @MainActor
    private func parentCurrent(_ request: StudyUpgradePaywallRequest) -> Bool {
        StudyPlanOfferPolicy.offersEnabled && !pro && visible && interactive && presentation == request && visit.permits(request, observedOwner: observedOwner)
    }

    @MainActor
    private func dismissExact(_ request: StudyUpgradePaywallRequest) {
        guard request.matchesDismissal(presentation) else { return }
        visit.close(request)
        presentation = nil
    }

    private func endAppearance() {
        visit.endAppearance()
        presentation = nil
    }

    private func retire() {
        visit.retire()
        presentation = nil
    }

    var body: some View {
        if StudyPlanOfferPolicy.offersEnabled && !pro {
            offerBody
        } else {
            Text(hiddenMessage ?? AppLanguage.localized("This feature is not available right now."))
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var offerBody: some View {
        let renderedOwner = observedOwner
        let renderedToken = visit.token
        return VStack(alignment: .leading, spacing: 12) {
            Label(AppLanguage.localized("Jahon Plus"), systemImage: "sparkles")
                .font(.headline)
                .foregroundStyle(AppTheme.accent)
            Text(AppLanguage.localized("For a learner who wants more room to practice."))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if visible, interactive,
               visit.permitsButton(renderedOwner: renderedOwner, renderedToken: renderedToken, observedOwner: renderedOwner) {
                Button {
                    guard StudyPlanOfferPolicy.offersEnabled, !pro, visible, interactive, presentation == nil,
                          let request = visit.open(renderedOwner: renderedOwner, renderedToken: renderedToken,
                                                   observedOwner: observedOwner) else { return }
                    presentation = request
                } label: {
                    Label(AppLanguage.localized("View plans"), systemImage: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .tint(AppTheme.accent)
            } else {
                switch visit.fallbackMessage(observedOwner: renderedOwner, visible: visible, interactive: interactive) {
                case .none:
                    EmptyView()
                case .askParent:
                    Text(AppLanguage.localized("Ask a parent to manage subscriptions."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                case .reopen:
                    Text(AppLanguage.localized("Close this screen and try again."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            visible = true
            visit.begin(observedOwner)
            if !interactive { endAppearance() }
        }
        .onDisappear {
            visible = false
            endAppearance()
        }
        .onChange(of: renderedOwner.map { Data($0.profileID.utf8) }) { _, _ in
            if let owner = visit.owner, !StudyUpgradeOwnerBytes.matches(owner, observedOwner) { retire() }
        }
        .onChange(of: renderedOwner) { _, current in
            if let owner = visit.owner, !StudyUpgradeOwnerBytes.matches(owner, current) { retire() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { endAppearance() }
            else if visible, interactive { visit.begin(observedOwner) }
        }
        .background {
            if let request = presentation {
                StudyUpgradePaywallHost(request: request, parentCurrent: { parentCurrent(request) },
                                        dismissed: dismissExact)
                    .id(request.id)
            }
        }
    }
}

struct StudyLockScreen: View {
    @Environment(\.dismiss) private var dismiss
    let message: LocalizedStringKey

    var body: some View {
        NavigationStack {
            StudyUpgrade(message).padding()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}
