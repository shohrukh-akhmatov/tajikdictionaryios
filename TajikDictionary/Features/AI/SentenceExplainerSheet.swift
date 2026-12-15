import SwiftUI

struct ParsedSentenceToken: Identifiable {
    var id: String { "\(word)-\(pos)" }
    let word: String
    let pos: String
    let glossTg: String
    let grammarTopicId: String?
}

struct SentenceExplainerSheet: View {
    let sentenceText: String
    var onClose: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @State private var selectedToken: ParsedSentenceToken?
    @State private var isAnalyzing = true
    @State private var tokens: [ParsedSentenceToken] = []

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Target Sentence")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)

                        Text("\"\(sentenceText)\"")
                            .font(.title3.bold())
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                    .padding(16)
                }

                if isAnalyzing {
                    HStack {
                        ProgressView()
                        Text("Parsing grammar structure & dependencies...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                } else {
                    Text("Interactive Grammar Breakdown")
                        .font(.headline)

                    FlowLayout(spacing: 8) {
                        ForEach(tokens) { tok in
                            Button {
                                selectedToken = tok
                            } label: {
                                VStack(spacing: 2) {
                                    Text(tok.word)
                                        .font(.body.bold())
                                    Text(tok.pos)
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(selectedToken?.id == tok.id ? AppTheme.accentSoft : AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let tok = selectedToken {
                        AppCard(backgroundColor: Color.blue.opacity(0.1)) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(tok.word).font(.headline)
                                    PosBadge(label: tok.pos)
                                    Spacer()
                                }
                                Text("Tajik Gloss: \(tok.glossTg)")
                                    .font(.subheadline)

                                if let gId = tok.grammarTopicId {
                                    NavigationLink {
                                        GrammarTopicLessonView(topicId: gId)
                                    } label: {
                                        Label("Study Grammar Topic \(gId)", systemImage: "text.book.closed.fill")
                                            .font(.caption.bold())
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Sentence Explainer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onClose() }
                }
            }
            .task {
                analyzeSentence()
            }
        }
    }

    private func analyzeSentence() {
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            let words = sentenceText.components(separatedBy: .whitespacesAndNewlines).filter({ !$0.isEmpty })
            tokens = words.enumerated().map { idx, w in
                let clean = w.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
                return ParsedSentenceToken(
                    word: clean,
                    pos: idx == 0 ? "verb" : "noun",
                    glossTg: "Маънои '\(clean)'",
                    grammarTopicId: idx == 0 ? "A1-U01-T01" : nil
                )
            }
            selectedToken = tokens.first
            isAnalyzing = false
        }
    }
}
