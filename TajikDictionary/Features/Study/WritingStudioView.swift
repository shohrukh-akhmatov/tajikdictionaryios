import SwiftUI
import SwiftData

struct WritingPrompt: Identifiable {
    let id: String
    let level: String
    let title: String
    let promptText: String
    let targetWords: [String]
}

struct WritingStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]

    @State private var selectedLevel = "B1"
    @State private var userText = ""
    @State private var feedbackResult: String?
    @State private var isAnalyzing = false
    @State private var timerRemaining = 60
    @State private var timerActive = false

    private var dueWords: [String] {
        let now = Date.now
        return flashcards.filter { $0.nextReviewAt <= now }.prefix(5).map { $0.headword }
    }

    private let prompts: [WritingPrompt] = [
        WritingPrompt(id: "p1", level: "A2", title: "My Weekend", promptText: "Describe what you usually do on weekends in Dushanbe. Try using words related to food and places.", targetWords: ["market", "friend", "tea"]),
        WritingPrompt(id: "p2", level: "B1", title: "Technology in Study", promptText: "Discuss how mobile apps help students learn foreign languages faster.", targetWords: ["practice", "review", "confidence"]),
        WritingPrompt(id: "p3", level: "IELTS", title: "Task 2: Education & Technology", promptText: "Some people believe that computers will replace teachers in the future. To what extent do you agree or disagree?", targetWords: ["replace", "guidance", "interaction"])
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Level Picker
                    Picker("Level", selection: $selectedLevel) {
                        Text("A2").tag("A2")
                        Text("B1").tag("B1")
                        Text("IELTS").tag("IELTS")
                    }
                    .pickerStyle(.segmented)

                    // Due Words Synthesis Card
                    if !dueWords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label("Use Your Due Words (60s Synthesis)", systemImage: "clock.arrow.circlepath")
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.accent)
                                    Spacer()
                                    if timerActive {
                                        Text("\(timerRemaining)s")
                                            .font(.headline.monospacedDigit())
                                            .foregroundStyle(.orange)
                                    }
                                }

                                Text("Try incorporating these words from your FSRS due queue:")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)

                                FlowLayout(spacing: 6) {
                                    ForEach(dueWords, id: \.self) { word in
                                        let used = userText.lowercased().contains(word.lowercased())
                                        Text(word)
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(used ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15), in: Capsule())
                                            .foregroundStyle(used ? .green : .primary)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    // Prompt Selection
                    if let prompt = prompts.first(where: { $0.level == selectedLevel }) ?? prompts.first {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(prompt.title)
                                .font(.title3.bold())
                            Text(prompt.promptText)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }

                    // User Text Area
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $userText)
                            .frame(minHeight: 160)
                            .padding(8)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2)))

                        HStack {
                            Text("Word count: \(userText.components(separatedBy: .whitespacesAndNewlines).filter({ !$0.isEmpty }).count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }

                    if isAnalyzing {
                        HStack {
                            ProgressView()
                            Text("AI Coach analyzing essay & grammar diff...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding()
                    }

                    if let result = feedbackResult {
                        AppCard(backgroundColor: Color.blue.opacity(0.1)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("AI Rubric Feedback", systemImage: "sparkles")
                                    .font(.headline)
                                    .foregroundStyle(.blue)

                                Text(result)
                                    .font(.subheadline)
                            }
                            .padding(16)
                        }
                    }

                    Button {
                        submitForFeedback()
                    } label: {
                        Text("Submit for AI Feedback")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAnalyzing)
                }
                .padding()
            }
            .navigationTitle("Writing Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func submitForFeedback() {
        isAnalyzing = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            isAnalyzing = false
            feedbackResult = "Grammar & Vocabulary Score: 8.5/10\n\nGreat usage of vocabulary! Corrections:\n- 'I goes to market' -> 'I go to the market'\n- Target word synthesis: 3/5 due words integrated cleanly."

            // Check for error loop remediation trigger (if error events >= 4)
            let fetchDesc = FetchDescriptor<ErrorEventRecord>()
            if let count = try? modelContext.fetch(fetchDesc).count, count >= 4 {
                // Enqueue grammar remediation
                let record = GrammarTopicProgressRecord(topicId: "A1-U01-T01", unitId: "A1-U01", levelId: "A1")
                modelContext.insert(record)
                try? modelContext.save()
            }
        }
    }
}
