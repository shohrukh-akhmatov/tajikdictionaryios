import SwiftUI
import SwiftData

struct WritingPrompt: Identifiable {
    let id: String
    let level: String
    let title: String
    let promptText: String
    let targetWords: [String]
}

struct WritingStudioOwner: Equatable {
    let settingsID: ObjectIdentifier
    let profileID: [UInt8]
    let profileCreatedAtMs: Int64
    let role: String
    let activation: UUID
    let session: UUID
    let mode: DictionaryMode
    let contextID: ObjectIdentifier
    let containerID: ObjectIdentifier

    @MainActor
    static func verified(_ origin: SavedWordProfileOrigin?, context: ModelContext,
                         settings: SettingsStore) -> Self? {
        guard let origin,
              origin.isCurrent(settings: settings, context: context),
              origin.profileID.utf8.elementsEqual(settings.activeProfileId.utf8) else { return nil }
        let profiles = settings.profiles.filter { $0.id.utf8.elementsEqual(origin.profileID.utf8) }
        guard profiles.count == 1, let profile = profiles.first,
              settings.registeredModelContainerID(for: profile.id) == origin.containerID else { return nil }
        return Self(settingsID: ObjectIdentifier(settings), profileID: Array(profile.id.utf8),
                    profileCreatedAtMs: profile.createdAtMs, role: profile.kind.rawValue,
                    activation: origin.activation, session: settings.practiceSessionID,
                    mode: settings.studyMode, contextID: ObjectIdentifier(context),
                    containerID: origin.containerID)
    }
}

/// Only the same live draft, prompt, mounted learner and visit may receive
/// advisory output. Edits rotate revision even on an A -> B -> A change.
struct WritingStudioCheck: Equatable {
    let owner: WritingStudioOwner
    let visit: UUID
    let revision: UUID
    let draft: [UInt8]
    let level: String
    let promptID: String
    let dueWords: [[UInt8]]
    let targetWords: [[UInt8]]

    func admits(_ current: Self?, isCancelled: Bool) -> Bool {
        !isCancelled && current == self
    }
}

struct WritingStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Query private var flashcards: [FlashcardProgress]

    @State private var selectedLevel = "B1"
    @State private var userText = ""
    @State private var suggestions: [WritingGrammarIssue]?
    @State private var resultCheck: WritingStudioCheck?
    @State private var activeCheckID: UUID?
    @State private var isAnalyzing = false
    @State private var analysisTask: Task<Void, Never>?
    @State private var timerRemaining = 60
    @State private var timerActive = false
    @State private var timerTask: Task<Void, Never>?
    @State private var owner: WritingStudioOwner?
    @State private var didCaptureOwner = false
    @State private var visit: UUID?
    @State private var revision = UUID()

    private var currentOwner: WritingStudioOwner? {
        WritingStudioOwner.verified(mountedOrigin, context: modelContext, settings: settings)
    }

    private var ownsMountedStore: Bool {
        settings.plusActive && visit != nil && owner != nil && owner == currentOwner
    }

    private var currentCheck: WritingStudioCheck? {
        guard ownsMountedStore, let owner, let visit else { return nil }
        return WritingStudioCheck(owner: owner, visit: visit, revision: revision,
                                  draft: Array(userText.utf8), level: selectedLevel,
                                  promptID: activePrompt.id,
                                  dueWords: dueWords.map { Array($0.utf8) },
                                  targetWords: activePrompt.targetWords.map { Array($0.utf8) })
    }

    private func ownsVisit(_ expected: UUID?) -> Bool {
        expected != nil && visit == expected && ownsMountedStore
    }

    private func draftBinding(_ expected: UUID?) -> Binding<String> {
        Binding(get: { ownsVisit(expected) ? userText : "" }, set: { proposed in
            guard ownsVisit(expected), !userText.utf8.elementsEqual(proposed.utf8) else { return }
            invalidateAnalysis()
            userText = proposed
        })
    }

    private func levelBinding(_ expected: UUID?) -> Binding<String> {
        Binding(get: { selectedLevel }, set: { proposed in
            guard ownsVisit(expected), prompts.contains(where: { $0.level == proposed }),
                  proposed != selectedLevel else { return }
            invalidateAnalysis()
            selectedLevel = proposed
        })
    }

    private func invalidateAnalysis() {
        revision = UUID()
        analysisTask?.cancel()
        analysisTask = nil
        activeCheckID = nil
        isAnalyzing = false
        suggestions = nil
        resultCheck = nil
    }

    private func revokeVisit() {
        visit = nil
        timerActive = false
        timerTask?.cancel()
        timerTask = nil
        invalidateAnalysis()
    }

    private var dueWords: [String] {
        guard ownsMountedStore else { return [] }
        let now = Date.now
        return flashcards
            .filter { !$0.isKnownSkipped && $0.nextReviewAt <= now }
            .prefix(5)
            .map(\.headword)
    }

    private let prompts: [WritingPrompt] = [
        WritingPrompt(
            id: "p_a2_weekend",
            level: "A2",
            title: "My Weekend Routine",
            promptText: "Describe what you usually do on weekends. Try to use past or present tense cleanly and include all target words.",
            targetWords: ["market", "friend", "tea"]
        ),
        WritingPrompt(
            id: "p_b1_study",
            level: "B1",
            title: "Learning Languages Offline",
            promptText: "Explain how daily reading, listening, and active writing help students build fluency faster.",
            targetWords: ["practice", "review", "confidence"]
        ),
        WritingPrompt(
            id: "p_ielts_edu",
            level: "IELTS",
            title: "Task 2: Teachers & Technology",
            promptText: "Some people believe digital tools will replace classroom teachers in the future. To what extent do you agree or disagree?",
            targetWords: ["replace", "guidance", "interaction"]
        ),
    ]

    private var activePrompt: WritingPrompt {
        prompts.first(where: { $0.level == selectedLevel }) ?? prompts[0]
    }

    var body: some View {
        Group {
            if !settings.plusActive {
                StudyLockScreen(message: "Unlock Writing Studio, timed prompts and offline feedback.")
            } else if ownsMountedStore {
                studio
            } else {
                NavigationStack {
                    if didCaptureOwner {
                        Button(AppLanguage.localized("Close")) { dismiss() }
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .onAppear {
            if !didCaptureOwner {
                didCaptureOwner = true
                owner = currentOwner
            }
            if visit == nil, owner != nil, owner == currentOwner { visit = UUID() }
        }
        .onChange(of: currentOwner) { _, _ in
            if owner != currentOwner { revokeVisit() }
        }
        .onChange(of: settings.plusActive) { _, unlocked in
            revokeVisit()
            if unlocked, owner != nil, owner == currentOwner { visit = UUID() }
        }
        .onDisappear { revokeVisit() }
    }

    private var studio: some View {
        let renderedVisit = visit
        let renderedCheck = currentCheck
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Level", selection: levelBinding(renderedVisit)) {
                        Text("A2").tag("A2")
                        Text("B1").tag("B1")
                        Text("IELTS").tag("IELTS")
                    }
                    .pickerStyle(.segmented)

                    if !dueWords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("Use Your Due Words (60s Sprint)", systemImage: "clock.arrow.circlepath")
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.accent)
                                    Spacer()
                                    Button {
                                        toggleTimer(renderedVisit)
                                    } label: {
                                        Text(timerActive ? "\(timerRemaining)s · Stop" : (timerRemaining < 60 ? "Resume \(timerRemaining)s" : "Start 60s"))
                                            .font(.caption.monospacedDigit().bold())
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(timerActive ? Color.orange.opacity(0.2) : AppTheme.card, in: Capsule())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }

                                Text(AppLanguage.localized("Writing Studio highlights word matches, not correct usage."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)

                                FlowLayout(spacing: 6) {
                                    ForEach(dueWords, id: \.self) { word in
                                        let used = userText.lowercased().contains(word.lowercased())
                                        Text(word)
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(used ? AppTheme.accent.opacity(0.2) : AppTheme.card, in: Capsule())
                                            .foregroundStyle(used ? AppTheme.accent : AppTheme.textPrimary)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(activePrompt.title)
                                .font(.title3.bold())
                            Text(activePrompt.promptText)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)

                            FlowLayout(spacing: 6) {
                                ForEach(activePrompt.targetWords, id: \.self) { w in
                                    let used = userText.lowercased().contains(w.lowercased())
                                    Text(w)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(used ? AppTheme.accent.opacity(0.18) : AppTheme.cardSubtle, in: Capsule())
                                        .foregroundStyle(used ? AppTheme.accent : AppTheme.textSecondary)
                                }
                            }
                        }
                        .padding(14)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: draftBinding(renderedVisit))
                            .frame(minHeight: 160)
                            .padding(8)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border))

                        let words = userText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                        HStack {
                            Text("Word count: \(words)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            if timerRemaining == 0 {
                                Text("Time up — submit whenever ready!")
                                    .font(.caption.bold())
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    Button {
                        evaluateWriting(renderedCheck)
                    } label: {
                        HStack(spacing: 8) {
                            if isAnalyzing {
                                ProgressView().controlSize(.small)
                            }
                            Text(AppLanguage.localized("Check writing offline"))
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .disabled(isAnalyzing || renderedCheck == nil || userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let issues = suggestions, let resultCheck,
                       resultCheck.admits(currentCheck, isCancelled: false) {
                        AppCard(backgroundColor: Color.blue.opacity(0.08)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(AppLanguage.localized("Practice notes"), systemImage: "note.text")
                                    .font(.headline)
                                Text(AppLanguage.localized("These offline tips check a few patterns. Reread your draft to see whether each highlighted word fits what you meant."))
                                    .font(.subheadline)
                                if issues.isEmpty {
                                    Text(AppLanguage.localized("No common patterns were flagged. Your writing has not been graded."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }

                                ForEach(issues) { issue in
                                    Divider()
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\"\(issue.snippet)\"")
                                            .font(.caption.bold())
                                            .foregroundStyle(.orange)
                                        Text(issue.suggestion)
                                            .font(.caption)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
                .padding()
            }
            .background(AppTheme.background)
            .navigationTitle("Writing Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { revokeVisit(); dismiss() }
                }
            }
        }
    }

    private func toggleTimer(_ expected: UUID?) {
        guard ownsVisit(expected) else { return }
        if timerActive {
            timerActive = false
            timerTask?.cancel()
            return
        }
        if timerRemaining == 0 {
            timerRemaining = 60
        }
        timerActive = true
        timerTask?.cancel()
        timerTask = Task { @MainActor in
            while ownsVisit(expected) && timerActive && timerRemaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled && ownsVisit(expected) && timerActive else { break }
                timerRemaining = max(0, timerRemaining - 1)
                if timerRemaining == 0 {
                    timerActive = false
                }
            }
        }
    }

    private func evaluateWriting(_ expected: WritingStudioCheck?) {
        guard let expected, expected.admits(currentCheck, isCancelled: false),
              !isAnalyzing, !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        timerActive = false
        timerTask?.cancel()

        let textSnapshot = String(decoding: expected.draft, as: UTF8.self)
        let dueSnapshot = expected.dueWords.map { String(decoding: $0, as: UTF8.self) }
        let targetSnapshot = expected.targetWords.map { String(decoding: $0, as: UTF8.self) }
        let checkID = UUID()
        activeCheckID = checkID
        suggestions = nil
        resultCheck = nil
        isAnalyzing = true

        analysisTask = Task { @MainActor in
            let result = await WritingAnalyzer.analyzeAsync(
                text: textSnapshot,
                dueWords: dueSnapshot,
                targetWords: targetSnapshot
            )
            // An obsolete completion must not clear a newer request.
            guard activeCheckID == checkID else { return }
            activeCheckID = nil
            analysisTask = nil
            isAnalyzing = false
            guard expected.admits(currentCheck, isCancelled: Task.isCancelled) else { return }
            suggestions = result.issues
            resultCheck = expected
        }
    }
}
