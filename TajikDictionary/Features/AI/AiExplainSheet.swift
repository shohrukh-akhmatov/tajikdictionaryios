import SwiftUI
import SwiftData
import UIKit

struct AiFeedbackReportContext: Equatable {
    let activation: UUID
    let responseID: UUID
    let entryID: Int64
    let action: String
}

// Historical pure acknowledgement model retained for existing regression tests.
// The production view no longer binds or invokes this untrusted report flow.
struct AiFeedbackReportState {
    enum Status: Equatable { case ready, sending, sent, failed }

    private var pending: AiFeedbackReportContext?
    private var completed: AiFeedbackReportContext?
    private var succeeded = false

    func status(for context: AiFeedbackReportContext) -> Status {
        if pending != nil { return .sending }
        guard completed == context else { return .ready }
        return succeeded ? .sent : .failed
    }

    mutating func begin(_ context: AiFeedbackReportContext, isChild: Bool) -> Bool {
        guard !isChild, pending == nil, status(for: context) != .sent else { return false }
        pending = context
        return true
    }

    mutating func finish(_ context: AiFeedbackReportContext, success: Bool,
                         current: AiFeedbackReportContext?, isChild: Bool) {
        guard pending == context else { return }
        pending = nil
        guard !isChild, current == context else { return }
        completed = context
        succeeded = success
    }
}

/// Only a non-actionable local notice. It neither accepts a disclosure nor
/// establishes a reporting provider or durable acknowledgement.
struct AiFeedbackUnavailableReceipt: Equatable {
    let owner: EntryDetailActionReceipt
    let action: String

    func isVisible(current: EntryDetailActionReceipt?, action: String,
                   hasResponse: Bool, foreground: Bool) -> Bool {
        foreground && hasResponse && owner.role == .adult && current == owner &&
            self.action == action && (action == "explain" || action == "compare")
    }
}

/// Exact local role-play authority. Entitlement activation distinguishes
/// Plus -> Free -> Plus from an unchanged paid visit.
struct AiRoleplayAccess: Equatable {
    let owner: EntryDetailActionReceipt
    let plan: StudyPlan
    let entitlementActivation: UUID
}

enum AiExplainInputBudget {
    static let maximumBytes = 4_000

    static func permits(_ text: String) -> Bool {
        text.utf8.prefix(maximumBytes + 1).count <= maximumBytes
    }

    static func exactAdmittedMatch(_ lhs: String, _ rhs: String) -> Bool {
        permits(lhs) && permits(rhs) && lhs.utf8.elementsEqual(rhs.utf8)
    }

    static func admittedBytes(_ text: String) -> [UInt8]? {
        permits(text) ? Array(text.utf8) : nil
    }
}

struct AiRoleplaySnapshot: Equatable {
    let access: AiRoleplayAccess
    let visit: UUID
    let scenario: String
    let completedTurn: Int
    let draftRevision: UUID
    let draftBytes: [UInt8]
    let draftTooLarge: Bool

    init(access: AiRoleplayAccess, visit: UUID, scenario: String, completedTurn: Int,
         draftRevision: UUID, draftBytes: [UInt8], draftTooLarge: Bool = false) {
        self.access = access
        self.visit = visit
        self.scenario = scenario
        self.completedTurn = completedTurn
        self.draftRevision = draftRevision
        self.draftBytes = draftBytes
        self.draftTooLarge = draftTooLarge
    }
}

struct AiRoleplayRequest: Equatable {
    let id = UUID()
    let snapshot: AiRoleplaySnapshot

    func permits(current: AiRoleplaySnapshot?, active: Self?, cancelled: Bool) -> Bool {
        !cancelled && current == snapshot && active == self
    }
}

/// Retiring UI authority never releases still-running native analysis.
struct AiRoleplayWorkGate {
    enum Completion: Equatable { case wrongDrain, retired, rejected, accepted }
    private(set) var active: AiRoleplayRequest?
    private(set) var draining: UUID?

    mutating func begin(_ snapshot: AiRoleplaySnapshot) -> AiRoleplayRequest? {
        guard active == nil, draining == nil, !snapshot.draftTooLarge,
              snapshot.draftBytes.count <= AiExplainInputBudget.maximumBytes else { return nil }
        let request = AiRoleplayRequest(snapshot: snapshot)
        active = request
        draining = request.id
        return request
    }

    mutating func retire() { active = nil }

    mutating func finish(_ request: AiRoleplayRequest, current: AiRoleplaySnapshot?,
                         cancelled: Bool) -> Completion {
        guard draining == request.id else { return .wrongDrain }
        draining = nil
        guard active == request else { return .retired }
        let accepted = request.permits(current: current, active: active, cancelled: cancelled)
        active = nil
        return accepted ? .accepted : .rejected
    }
}

@MainActor
struct AiExplainSheet: View {
    let detail: EntryDetail
    let preferredLanguage: Language

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SettingsStore.self) private var settings
    @State private var selectedAction = "explain"
    @State private var compareWith = ""
    @State private var response: AiAssistantResponse?
    @State private var isLoading = false
    @State private var reportVisit: UUID?
    @State private var originalReportOwner: EntryDetailActionReceipt?
    @State private var unavailableNotice: AiFeedbackUnavailableReceipt?
    @State private var scenario = "cafe"
    @State private var turnIndex = 0
    @State private var roleplayInput = ""
    @State private var roleplayAccess: AiRoleplayAccess?
    @State private var roleplayVisit: UUID?
    @State private var roleplayDraftRevision = UUID()
    @State private var roleplayWork = AiRoleplayWorkGate()
    @State private var roleplayTask: Task<Void, Never>?

    private static let scenarios: [(id: String, label: String.LocalizationValue)] = [
        ("cafe", "Café"),
        ("airport", "Airport"),
        ("job_interview", "Job"),
        ("doctor", "Doctor"),
        ("housing", "Housing"),
    ]

    private var translations: [String] {
        let list = detail.translations[preferredLanguage] ?? detail.translations.values.flatMap { $0 }
        var seen = Set<String>()
        return list.map(\.headword).filter { seen.insert($0).inserted }.prefix(5).map { $0 }
    }

    private var firstExample: String? {
        guard let ex = detail.examples.first else { return nil }
        let parts = [ex.tg, ex.en, ex.ru, ex.uz].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(AppTheme.success)
                        Text(AppLanguage.localized("Grounded in verified dictionary"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AppTheme.success.opacity(0.12), in: Capsule())

                    actionPicker
                    roleplaySection
                    inputSection
                    responseSection
                    feedbackSection
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Study assistant"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
        .task(id: detail.entry.id) {
            runQuery("explain")
        }
        .onAppear {
            guard reportVisit == nil else { return }
            let visit = UUID()
            reportVisit = visit
            originalReportOwner = EntryDetailActionReceipt.capture(
                settings: settings, context: modelContext, mountedOrigin: mountedOrigin,
                routeEntryID: detail.entry.id, routeVisitID: visit
            )
            resumeRoleplay()
        }
        .onChange(of: currentReportOwner) { _, observed in
            if let originalReportOwner, observed != originalReportOwner {
                retireRoleplay(clearPrivate: true)
            }
        }
        .onChange(of: settings.writingAccessActivation) { _, _ in
            if selectedAction == "roleplay" {
                retireRoleplay(clearPrivate: true)
                resumeRoleplay()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resumeRoleplay() }
            else { retireRoleplay(clearPrivate: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireRoleplay(clearPrivate: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            resumeRoleplay()
        }
        .onDisappear {
            retireRoleplay(clearPrivate: true)
            reportVisit = nil
            originalReportOwner = nil
            unavailableNotice = nil
        }
    }

    @ViewBuilder
    private var actionPicker: some View {
        Picker("Action", selection: Binding(
            get: { selectedAction },
            set: { next in
                guard selectedAction != next, next != "roleplay" || settings.plusActive || StudyPlanOfferPolicy.offersEnabled else { return }
                // Retire synchronously, including action-away-and-back
                // before SwiftUI publishes an onChange callback.
                retireRoleplay(clearPrivate: true)
                selectedAction = next
                response = nil
                unavailableNotice = nil
                if next == "explain" {
                    runQuery("explain")
                } else if next == "roleplay" {
                    resumeRoleplay()
                }
            }
        )) {
            Text(AppLanguage.localized("Explain simply")).tag("explain")
            Text(AppLanguage.localized("Compare words")).tag("compare")
            Text(AppLanguage.localized("Check my sentence")).tag("correct")
            if settings.plusActive || StudyPlanOfferPolicy.offersEnabled || selectedAction == "roleplay" {
                Text(AppLanguage.localized("Written Role-play")).tag("roleplay")
            }
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private var roleplaySection: some View {
        if selectedAction == "roleplay" && !settings.plusActive {
            StudyUpgrade("Unlock written role-play to practise everyday conversations.")
        } else if selectedAction == "roleplay", let rendered = currentRoleplaySnapshot {
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLanguage.localized("Written contextual production practice"))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.scenarios, id: \.id) { item in
                            let active = scenario == item.id
                            Button {
                                chooseRoleplayScenario(item.id, rendered: rendered)
                            } label: {
                                Text(AppLanguage.localized(item.label))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        active ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }
                HStack {
                    TextField(AppLanguage.localized("Your reply…"), text: Binding(
                        get: { roleplayControlsAreCurrent(rendered) ? roleplayInput : "" },
                        set: { editRoleplayDraft($0, rendered: rendered) }
                    ), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                    Button {
                        sendRoleplayReply(rendered)
                    } label: {
                        if roleplayWork.draining != nil {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel(AppLanguage.localized("Thinking with dictionary facts…"))
                        } else {
                            Text(AppLanguage.localized("Send"))
                        }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(rendered.draftTooLarge || roleplayInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || roleplayWork.draining != nil)
                }
                if rendered.draftTooLarge {
                    Text(AppLanguage.localized("Please check a shorter passage."))
                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                }
            }
        } else if selectedAction == "roleplay" {
            Text(AppLanguage.localized("Close this screen and try again."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var inputSection: some View {
        if selectedAction == "compare" {
            HStack {
                TextField("Compare \"\(detail.entry.headword)\" with...", text: Binding(
                    get: { compareWith },
                    set: { value in
                        guard !AiExplainInputBudget.exactAdmittedMatch(compareWith, value) else { return }
                        compareWith = value
                        response = nil
                        unavailableNotice = nil
                    }
                ))
                    .textFieldStyle(.roundedBorder)
                Button("Go") {
                    runQuery("compare")
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(!AiExplainInputBudget.permits(compareWith) ||
                          compareWith.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
            }
            if !AiExplainInputBudget.permits(compareWith) {
                Text(AppLanguage.localized("Please check a shorter passage."))
                    .font(.caption).foregroundStyle(AppTheme.textSecondary)
            }
        } else if selectedAction == "correct" {
            SentenceCheckView(word: detail.entry.language == .english ? detail.entry.headword : nil)
        }
    }

    @ViewBuilder
    private var responseSection: some View {
        if (response != nil || isLoading) && (selectedAction != "roleplay" || currentRoleplaySnapshot != nil) {
            AppCard(backgroundColor: AppTheme.cardSubtle) {
                VStack(alignment: .leading, spacing: 8) {
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Thinking with dictionary facts…")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    } else if let response {
                        Text(response.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondary)
                        Text(response.text)
                            .font(.body)
                            .foregroundStyle(AppTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
        }
    }

    private var currentReportOwner: EntryDetailActionReceipt? {
        guard let reportVisit else { return nil }
        return EntryDetailActionReceipt.capture(
            settings: settings, context: modelContext, mountedOrigin: mountedOrigin,
            routeEntryID: detail.entry.id, routeVisitID: reportVisit
        )
    }

    private var reportForeground: Bool {
        reportVisit != nil && scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    @ViewBuilder
    private var feedbackSection: some View {
        if let unavailableNotice, unavailableNotice.isVisible(
            current: currentReportOwner, action: selectedAction,
            hasResponse: response != nil && !isLoading, foreground: reportForeground
        ) {
            Label(AppLanguage.localized("Explanation reporting is unavailable right now."), systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var currentRoleplayAccess: AiRoleplayAccess? {
        guard let originalReportOwner, currentReportOwner == originalReportOwner,
              settings.plusActive else { return nil }
        return .init(owner: originalReportOwner, plan: settings.studyPlan,
                     entitlementActivation: settings.writingAccessActivation)
    }

    private var currentRoleplaySnapshot: AiRoleplaySnapshot? {
        guard selectedAction == "roleplay", reportForeground,
              let access = roleplayAccess, access == currentRoleplayAccess,
              let visit = roleplayVisit else { return nil }
        let admitted = AiExplainInputBudget.admittedBytes(roleplayInput)
        return .init(access: access, visit: visit, scenario: scenario, completedTurn: turnIndex,
                     draftRevision: roleplayDraftRevision, draftBytes: admitted ?? [], draftTooLarge: admitted == nil)
    }

    /// Repeated keystrokes from the same text field are valid before a
    /// re-render, but callbacks from an old scenario/visit/turn are not.
    private func roleplayControlsAreCurrent(_ rendered: AiRoleplaySnapshot) -> Bool {
        guard let current = currentRoleplaySnapshot else { return false }
        return current.access == rendered.access && current.visit == rendered.visit &&
            current.scenario == rendered.scenario && current.completedTurn == rendered.completedTurn
    }

    private func cancelRoleplayRequest() {
        roleplayWork.retire()
        // The worker may still be draining synchronous native grammar
        // analysis. Do not release its exact drain token on cancellation.
        roleplayTask?.cancel()
        isLoading = false
    }

    private func retireRoleplay(clearPrivate: Bool) {
        roleplayVisit = nil
        cancelRoleplayRequest()
        if clearPrivate {
            roleplayAccess = nil
            roleplayDraftRevision = UUID()
            roleplayInput = ""
            turnIndex = 0
            scenario = "cafe"
            if selectedAction == "roleplay" { response = nil }
        }
    }

    private func resumeRoleplay() {
        guard selectedAction == "roleplay", reportForeground,
              let access = currentRoleplayAccess else { return }
        if roleplayAccess != access {
            retireRoleplay(clearPrivate: true)
            roleplayAccess = access
        }
        if roleplayVisit == nil { roleplayVisit = UUID() }
        if response == nil { showRoleplayPrompt() }
    }

    private var learnerGoal: String {
        settings.aiMemoryEnabled ? (settings.learnerGoalTag.isEmpty ? "everyday" : settings.learnerGoalTag) : "general"
    }

    private func showRoleplayPrompt() {
        guard currentRoleplaySnapshot != nil else { return }
        // A turn-zero prompt needs no asynchronous writing analysis. This is
        // the same offline fallback used by offlineStudyFeedback for nil input.
        response = SupabaseSyncClient.offlineGroundedFallback(
            action: "roleplay", headword: detail.entry.headword,
            pos: detail.entry.pos?.label, translations: translations, example: firstExample,
            baseLang: settings.appLanguage.rawValue, learnerLevel: settings.placementLevel?.rawValue ?? "A1",
            learnerGoal: learnerGoal, userInput: nil, compareWith: nil, scenario: scenario,
            targetLang: settings.studyMode.partner.rawValue
        )
    }

    private func chooseRoleplayScenario(_ next: String, rendered: AiRoleplaySnapshot) {
        guard roleplayControlsAreCurrent(rendered), next != scenario else { return }
        cancelRoleplayRequest()
        roleplayVisit = UUID()
        roleplayDraftRevision = UUID()
        scenario = next
        turnIndex = 0
        roleplayInput = ""
        response = nil
        showRoleplayPrompt()
    }

    private func editRoleplayDraft(_ value: String, rendered: AiRoleplaySnapshot) {
        guard roleplayControlsAreCurrent(rendered),
              !AiExplainInputBudget.exactAdmittedMatch(roleplayInput, value) else { return }
        // Exact draft ABA is retired synchronously, not by a deferred observer.
        roleplayDraftRevision = UUID()
        cancelRoleplayRequest()
        roleplayInput = value
    }

    private func sendRoleplayReply(_ rendered: AiRoleplaySnapshot) {
        guard currentRoleplaySnapshot == rendered,
              !isLoading, !rendered.draftTooLarge,
              rendered.draftBytes.count <= AiExplainInputBudget.maximumBytes,
              rendered.completedTurn < Int.max else { return }
        let submitted = String(decoding: rendered.draftBytes, as: UTF8.self)
        guard !submitted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let request = roleplayWork.begin(rendered) else { return }
        isLoading = true
        // Values are captured before suspension; only the exact current
        // request may publish feedback or advance the committed turn.
        let headword = detail.entry.headword
        let pos = detail.entry.pos?.label
        let verifiedTranslations = translations
        let example = firstExample
        let learnerLevel = settings.placementLevel?.rawValue ?? "A1"
        let goal = learnerGoal
        let baseLanguage = settings.appLanguage.rawValue
        let targetLanguage = rendered.access.owner.studyMode.partner.rawValue
        roleplayTask = Task { @MainActor in
            guard request.permits(current: currentRoleplaySnapshot,
                                  active: roleplayWork.active, cancelled: Task.isCancelled) else {
                finishRoleplayReply(request, result: nil)
                return
            }
            let result = await SupabaseSyncClient.shared.offlineStudyFeedback(
                action: "roleplay", headword: headword, targetLang: targetLanguage,
                baseLang: baseLanguage, pos: pos, translations: verifiedTranslations,
                example: example, learnerLevel: learnerLevel, learnerGoal: goal,
                userInput: submitted, scenario: rendered.scenario, turnIndex: rendered.completedTurn + 1
            )
            finishRoleplayReply(request, result: result)
        }
    }

    private func finishRoleplayReply(_ request: AiRoleplayRequest, result: AiAssistantResponse?) {
        // Release the exact worker only when it has returned. The pure gate
        // separates drain ownership from authority to publish feedback.
        let completion = roleplayWork.finish(request, current: currentRoleplaySnapshot,
                                             cancelled: Task.isCancelled || result == nil)
        guard completion != .wrongDrain else { return }
        roleplayTask = nil
        guard completion != .retired else { return }
        isLoading = false
        guard completion == .accepted, let result else { return }
        response = result
        turnIndex = request.snapshot.completedTurn + 1
        roleplayDraftRevision = UUID()
        roleplayInput = ""
    }

    @MainActor
    private func runQuery(_ action: String) {
        guard action == selectedAction, action == "explain" || action == "compare" else { return }
        if action == "compare" {
            guard AiExplainInputBudget.permits(compareWith),
                  !compareWith.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        }
        unavailableNotice = nil
        let goal = learnerGoal
        if action == "explain" || action == "compare" {
            response = SupabaseSyncClient.offlineGroundedFallback(
                action: action,
                headword: detail.entry.headword,
                pos: detail.entry.pos?.label,
                translations: translations,
                example: firstExample,
                baseLang: settings.appLanguage.rawValue,
                learnerLevel: settings.placementLevel?.rawValue ?? "A1",
                learnerGoal: goal,
                userInput: nil,
                compareWith: action == "compare" ? compareWith : nil,
                targetLang: detail.entry.language.rawValue
            )
            if reportForeground, let owner = originalReportOwner, owner.role == .adult,
               currentReportOwner == owner {
                unavailableNotice = .init(owner: owner, action: action)
            }
            isLoading = false
            return
        }
    }
}
