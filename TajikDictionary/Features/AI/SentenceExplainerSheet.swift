import SwiftUI

struct SentenceExplainerSheet: View {
    let sentenceText: String
    var readerMode: DictionaryMode? = nil
    @State private var blocked = false
    var onClose: () -> Void = {}

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings

    @State private var tokens: [ExplainedSentenceToken] = []
    @State private var patterns: [SentenceGrammarPattern] = []
    @State private var selectedToken: ExplainedSentenceToken?
    @State private var tokenGloss: String?
    @State private var tokenIpa: String?
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AppCard(cornerRadius: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Target Sentence")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                Spacer()
                                Button {
                                    SpeechSpeaker.shared.speak(
                                        sentenceText,
                                        language: settings.studyMode.partner,
                                        rate: settings.avSpeechRate
                                    )
                                } label: {
                                    Label("Listen", systemImage: "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                            Text("\"\(sentenceText)\"")
                                .font(.title3.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                        .padding(16)
                    }

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Analyzing tokens & grammar offline…")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else {
                        Text("Tap a word to inspect POS & gloss")
                            .font(.headline)

                        FlowLayout(spacing: 8) {
                            ForEach(tokens) { tok in
                                let isSelected = selectedToken?.id == tok.id
                                Button {
                                    selectedToken = tok
                                    Task { await lookupGloss(for: tok) }
                                } label: {
                                    VStack(spacing: 2) {
                                        Text(tok.word)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Text(tok.pos)
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        isSelected ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                        in: RoundedRectangle(cornerRadius: 8)
                                    )
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }

                        if blocked {
                            StudyUpgrade("Unlock unlimited reader translations or try again tomorrow.")
                        } else if let tok = selectedToken {
                            AppCard(backgroundColor: AppTheme.accent.opacity(0.08)) {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(tok.word).font(.headline)
                                        PosBadge(label: tok.pos)
                                        if let tokenIpa, !tokenIpa.isEmpty {
                                            Text(tokenIpa)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        Spacer()
                                    }

                                    Text(tok.roleNote)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)

                                    if let tokenGloss, !tokenGloss.isEmpty {
                                        Text("Meaning: \(tokenGloss)")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(AppTheme.textPrimary)
                                    } else {
                                        Text("No exact dictionary gloss found for '\(tok.normalized)'.")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }

                                    if let gId = tok.grammarTopicId {
                                        NavigationLink {
                                            GrammarTopicLessonView(topicId: gId, repository: GrammarRepository())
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

                        if !patterns.isEmpty {
                            Text("Detected Grammar Patterns")
                                .font(.headline)
                                .padding(.top, 4)

                            ForEach(patterns) { pattern in
                                AppCard {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(pattern.title)
                                            .font(.subheadline.weight(.bold))
                                        Text(pattern.explanation)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                        NavigationLink {
                                            GrammarTopicLessonView(topicId: pattern.grammarTopicId, repository: GrammarRepository())
                                        } label: {
                                            Label("Open Lesson \(pattern.grammarTopicId)", systemImage: "arrow.right.circle.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                    }
                                    .padding(14)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .background(AppTheme.background)
            .navigationTitle("Sentence Breakdown")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onClose() }
                }
            }
            .task(id: sentenceText) {
                isLoading = true
                let analyzed = SentenceExplainerAnalyzer.analyze(sentence: sentenceText)
                tokens = analyzed.tokens
                patterns = analyzed.patterns
                selectedToken = readerMode == nil ? analyzed.tokens.first : nil
                isLoading = false
                if readerMode == nil, let first = analyzed.tokens.first {
                    await lookupGloss(for: first)
                }
            }
        }
    }

    @MainActor
    private func lookupGloss(for token: ExplainedSentenceToken) async {
        tokenGloss = nil
        tokenIpa = nil
        if let readerMode {
            blocked = false
            guard let (detail, summary) = try? await repository?.readingTranslation(token.normalized, mode: readerMode),
                  selectedToken?.id == token.id else { return }
            guard settings.consume(.translations) else { blocked = true; return }
            tokenGloss = summary
            tokenIpa = detail.entry.ipa
            return
        }
        guard !token.normalized.isEmpty,
              let outcome = try? await repository?.search(query: token.normalized, mode: settings.mode, limit: 3),
              let hit = outcome.results.first else {
            return
        }
        tokenGloss = hit.preview
        if let entry = try? await repository?.entry(id: hit.id) {
            tokenIpa = entry.ipa
        }
    }
}
