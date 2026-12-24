import SwiftUI
import HarperBridge

enum SentenceCheck {
    // Count punctuation runs once. Keep decimals, names and common titles intact.
    static func sentences(in input: String) -> [String] {
        let text = input.replacingOccurrences(
            of: #"(?i)(?<!\bMr)(?<!\bMs)(?<!\bDr)(?<!\bMrs)(?<!\bProf)\.(?!\d)|[!?\n\r…。！？]+"#,
            with: "\n", options: .regularExpression)
        return text.split(separator: "\n").compactMap { part in
            let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.range(of: "[a-zA-Z]", options: .regularExpression) != nil ? value : nil
        }
    }

    static func issues(in sentence: String) -> [WritingGrammarIssue] {
        WritingAnalyzer.analyze(text: sentence + ".", dueWords: [], targetWords: []).issues
    }
}

private struct CheckedSentenceResult: Identifiable {
    let id: Int
    let sentence: String
    let issues: [WritingGrammarIssue]
}

struct SentenceCheckView: View {
    @Environment(SettingsStore.self) private var settings
    @State private var draft = ""
    @State private var checked: [CheckedSentenceResult] = []
    @State private var isChecking = false
    @State private var checkTask: Task<Void, Never>?
    @State private var message: String?
    var word: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("English grammar check", systemImage: "text.badge.checkmark")
                .font(.headline)
            Text("Checks common English mistakes on this device. It can miss errors.")
                .font(.caption).foregroundStyle(.secondary)
            if let word { Text("Try using “\(word)” in a sentence.").font(.subheadline) }
            TextField("Yesterday I go to school.", text: $draft, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onChange(of: draft) { _, _ in
                    checkTask?.cancel()
                    checkTask = nil
                    isChecking = false
                    message = nil
                    checked = []
                }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let left = settings.remaining(.sentences, now: context.date)
                VStack(alignment: .leading, spacing: 8) {
                    if let left {
                        Text("\(left) of 3 free sentences left today").font(.caption)
                    }
                    if left == 0 {
                        StudyUpgrade("Check more sentences with Plus, or come back tomorrow.")
                    } else {
                        Button(action: check) {
                            HStack(spacing: 8) {
                                if isChecking {
                                    ProgressView().controlSize(.small)
                                }
                                Text("Check grammar")
                            }
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(isChecking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !checked.isEmpty)
                    }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            ForEach(checked) { result in
                Divider()
                Text(result.sentence).font(.subheadline.bold())
                if result.issues.isEmpty {
                    Text("No common mistakes found.").foregroundStyle(.secondary)
                }
                ForEach(result.issues) { issue in
                    Text("“\(issue.snippet)”").foregroundStyle(.orange)
                    if !issue.suggestion.isEmpty { Text(issue.localizedSuggestion) }
                    Text(issue.explanation).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onDisappear {
            checkTask?.cancel()
            checkTask = nil
        }
    }

    private func check() {
        guard checked.isEmpty, !isChecking else { return }
        guard draft.utf8.count <= 4000 else {
            message = "Please check a shorter passage."
            return
        }
        let sentences = SentenceCheck.sentences(in: draft)
        guard !sentences.isEmpty else {
            message = "Enter an English sentence to check."
            return
        }
        guard settings.consume(.sentences, count: sentences.count) else {
            message = "This passage has \(sentences.count) sentences. Shorten it to fit today’s allowance. No checks were used."
            return
        }
        let snapshot = draft
        message = nil
        isChecking = true
        checkTask = Task {
            let results = await HarperGrammarChecker.runOnGrammarThread {
                sentences.enumerated().map { index, sentence in
                    CheckedSentenceResult(id: index, sentence: sentence, issues: SentenceCheck.issues(in: sentence))
                }
            }
            guard !Task.isCancelled, draft == snapshot else { return }
            checked = results
            isChecking = false
            checkTask = nil
        }
    }
}
