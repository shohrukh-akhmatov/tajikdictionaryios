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
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedAction) { _, next in
                        if next == "explain" {
                            Task { await runQuery("explain") }
                        }
                    }

                    if selectedAction == "compare" {
                        HStack {
                            TextField("Compare \"\(detail.entry.headword)\" with...", text: $compareWith)
                                .textFieldStyle(.roundedBorder)
                            Button("Go") {
                                Task { await runQuery("compare") }
                            }
                            .buttonStyle(.borderedProminent)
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
                            .buttonStyle(.borderedProminent)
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
                            Label(reported ? "Reported — thank you" : "Report issue", systemImage: "flag")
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
    private func runQuery(_ action: String) async {
        isLoading = true
        let goal = settings.aiMemoryEnabled ? (settings.learnerGoalTag.isEmpty ? "everyday" : settings.learnerGoalTag) : "general"
        response = await SupabaseSyncClient.shared.askAiAssistant(
            action: action,
            headword: detail.entry.headword,
            targetLang: detail.entry.language.rawValue,
            baseLang: settings.appLanguage.rawValue,
            pos: detail.entry.pos?.label,
            translations: translations,
            example: firstExample,
            learnerLevel: settings.placementLevel?.code ?? "A1",
            learnerGoal: goal,
            userInput: action == "correct" ? userInput : nil,
            compareWith: action == "compare" ? compareWith : nil
        )
        isLoading = false
    }
}
