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
            await runQuery("explain")
        }
        .onAppear {
            guard reportVisit == nil else { return }
            let visit = UUID()
            reportVisit = visit
            originalReportOwner = EntryDetailActionReceipt.capture(
                settings: settings, context: modelContext, mountedOrigin: mountedOrigin,
                routeEntryID: detail.entry.id, routeVisitID: visit
            )
        }
        .onDisappear {
            reportVisit = nil
            originalReportOwner = nil
            unavailableNotice = nil
        }
    }

    @ViewBuilder
    private var actionPicker: some View {
        Picker("Action", selection: $selectedAction) {
            Text(AppLanguage.localized("Explain simply")).tag("explain")
            Text(AppLanguage.localized("Compare words")).tag("compare")
            Text(AppLanguage.localized("Check my sentence")).tag("correct")
            Text(AppLanguage.localized("Written Role-play")).tag("roleplay")
        }
        .pickerStyle(.menu)
        .onChange(of: settings.studyPlan) { _, plan in
            if selectedAction == "roleplay" {
                response = nil
                if plan >= .plus { Task { await runQuery("roleplay") } }
            }
        }
        .onChange(of: selectedAction) { _, next in
            response = nil
            unavailableNotice = nil
            if next == "explain" {
                Task { await runQuery("explain") }
            } else if next == "roleplay" && settings.plusActive {
                turnIndex = 0
                roleplayInput = ""
                Task { await runQuery("roleplay") }
            }
        }
    }

    @ViewBuilder
    private var roleplaySection: some View {
        if selectedAction == "roleplay" && !settings.plusActive {
            StudyUpgrade("Unlock written role-play to practise everyday conversations.")
        } else if selectedAction == "roleplay" {
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLanguage.localized("Written contextual production practice"))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.scenarios, id: \.id) { item in
                            let active = scenario == item.id
                            Button {
                                scenario = item.id
                                turnIndex = 0
                                roleplayInput = ""
                                Task { await runQuery("roleplay") }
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
                    TextField(AppLanguage.localized("Your reply…"), text: $roleplayInput, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                    Button(AppLanguage.localized("Send")) {
                        turnIndex += 1
                        Task { await runQuery("roleplay") }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(roleplayInput.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
                }
            }
        }
    }

    @ViewBuilder
    private var inputSection: some View {
        if selectedAction == "compare" {
            HStack {
                TextField("Compare \"\(detail.entry.headword)\" with...", text: $compareWith)
                    .textFieldStyle(.roundedBorder)
                Button("Go") {
                    Task { await runQuery("compare") }
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(compareWith.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
            }
        } else if selectedAction == "correct" {
            SentenceCheckView(word: detail.entry.language == .english ? detail.entry.headword : nil)
        }
    }

    @ViewBuilder
    private var responseSection: some View {
        if (response != nil || isLoading) && (selectedAction != "roleplay" || settings.plusActive) {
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

    @MainActor
    private func runQuery(_ action: String) async {
        guard action == selectedAction, action != "correct",
              action != "roleplay" || settings.plusActive else { return }
        unavailableNotice = nil
        let isRoleplay = action == "roleplay"
        let goal = settings.aiMemoryEnabled ? (settings.learnerGoalTag.isEmpty ? "everyday" : settings.learnerGoalTag) : "general"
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
        isLoading = true
        let result = await SupabaseSyncClient.shared.offlineStudyFeedback(
            action: action,
            headword: detail.entry.headword,
            targetLang: isRoleplay ? settings.studyMode.partner.rawValue : detail.entry.language.rawValue,
            baseLang: settings.appLanguage.rawValue,
            pos: detail.entry.pos?.label,
            translations: translations,
            example: firstExample,
            learnerLevel: settings.placementLevel?.rawValue ?? "A1",
            learnerGoal: goal,
            userInput: isRoleplay && turnIndex > 0 ? roleplayInput : nil,
            compareWith: action == "compare" ? compareWith : nil,
            scenario: isRoleplay ? scenario : nil,
            turnIndex: isRoleplay ? turnIndex : 0
        )
        if selectedAction == action && settings.plusActive { response = result }
        if isRoleplay { roleplayInput = "" }
        isLoading = false
    }
}
