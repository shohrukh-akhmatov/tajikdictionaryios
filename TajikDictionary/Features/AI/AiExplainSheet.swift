import SwiftUI

struct AiExplainSheet: View {
    let detail: EntryDetail
    let preferredLanguage: Language

    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @State private var selectedAction = "explain"
    @State private var userInput = ""
    @State private var compareWith = ""
    @State private var response: AiAssistantResponse?
    @State private var isLoading = false
    @State private var reported = false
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

                    Picker("Action", selection: $selectedAction) {
                        Text(AppLanguage.localized("Explain simply")).tag("explain")
                        Text(AppLanguage.localized("Compare words")).tag("compare")
                        Text(AppLanguage.localized("Check my sentence")).tag("correct")
                        Text(AppLanguage.localized("Written Role-play")).tag("roleplay")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedAction) { _, next in
                        if next == "explain" {
                            Task { await runQuery("explain") }
                        } else if next == "roleplay" {
                            turnIndex = 0
                            roleplayInput = ""
                            Task { await runQuery("roleplay") }
                        }
                    }

                    if selectedAction == "roleplay" {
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
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Write a sentence using \"\(detail.entry.headword)\"", text: $userInput, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(2...4)
                            Button(AppLanguage.localized("Check my sentence")) {
                                Task { await runQuery("correct") }
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(userInput.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
                        }
                    }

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
                                if response.source == "offline_grounded" && (selectedAction == "explain" || selectedAction == "compare") {
                                    Button(AppLanguage.localized("Ask AI deeper")) {
                                        Task { await runQuery(selectedAction, forceOnline: true) }
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        }
                        .padding(16)
                    }

                    HStack {
                        Button {
                            guard let response else { return }
                            reported = true
                            Task {
                                _ = await SupabaseSyncClient.shared.submitContentFeedback(
                                    installId: settings.installId,
                                    entryId: detail.entry.id,
                                    headword: detail.entry.headword,
                                    feedbackType: "ai_report",
                                    payload: ["action": selectedAction, "text": response.text]
                                )
                            }
                        } label: {
                            Label(reported ? AppLanguage.localized("Reported — thank you") : AppLanguage.localized("Report issue"), systemImage: "flag")
                                .font(.caption.weight(.medium))
                        }
                        .disabled(reported || response == nil)

                        Spacer()
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("AI Assistant"))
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
    }

    @MainActor
    private func runQuery(_ action: String, forceOnline: Bool = false) async {
        let isRoleplay = action == "roleplay"
        let goal = settings.aiMemoryEnabled ? (settings.learnerGoalTag.isEmpty ? "everyday" : settings.learnerGoalTag) : "general"
        if !forceOnline && (action == "explain" || action == "compare" || action == "explain_mistake") {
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
            isLoading = false
            return
        }
        isLoading = true
        response = await SupabaseSyncClient.shared.askAiAssistant(
            action: action,
            headword: detail.entry.headword,
            targetLang: isRoleplay ? settings.studyMode.partner.rawValue : detail.entry.language.rawValue,
            baseLang: settings.appLanguage.rawValue,
            pos: detail.entry.pos?.label,
            translations: translations,
            example: firstExample,
            learnerLevel: settings.placementLevel?.rawValue ?? "A1",
            learnerGoal: goal,
            userInput: action == "correct" ? userInput : (isRoleplay && turnIndex > 0 ? roleplayInput : nil),
            compareWith: action == "compare" ? compareWith : nil,
            scenario: isRoleplay ? scenario : nil,
            turnIndex: isRoleplay ? turnIndex : 0
        )
        if isRoleplay { roleplayInput = "" }
        isLoading = false
    }
}
