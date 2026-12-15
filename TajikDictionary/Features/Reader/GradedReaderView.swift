import SwiftUI
import SwiftData

struct GradedStory: Codable, Identifiable {
    var id: String
    var cefrLevel: String
    var title: String
    var content: String
    var translationTg: String?
    var targetChunks: [String]
    var audioPackFilename: String?
}

struct KnownCoverageCalculator {
    static func calculateCoverage(text: String, knownHeadwords: Set<String>) -> Double {
        let tokens = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return 1.0 }
        let knownCount = tokens.filter { knownHeadwords.contains($0) }.count
        return Double(knownCount) / Double(tokens.count)
    }
}

struct GradedReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]

    @State private var stories: [GradedStory] = []
    @State private var selectedStory: GradedStory?
    @State private var selectedChunk: String?
    @State private var minedChunks: Set<String> = []
    @State private var showTranslation = false
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    private var knownWords: Set<String> {
        Set(flashcards.filter { $0.isKnownSkipped || $0.masteryStage >= 2 || $0.repetitions >= 1 }.map { $0.headword.lowercased() })
    }

    var body: some View {
        NavigationStack {
            Group {
                if let story = selectedStory {
                    storyDetailView(story)
                } else {
                    storyListView
                }
            }
            .navigationTitle(selectedStory == nil ? AppLanguage.localized("Graded Readers") : (selectedStory?.title ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedStory != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Catalog") {
                            selectedStory = nil
                            audioPlayer.stop()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
            }
            .onAppear {
                loadBundledStories()
            }
        }
    }

    private var storyListView: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(stories) { story in
                    let coverage = KnownCoverageCalculator.calculateCoverage(text: story.content, knownHeadwords: knownWords)

                    Button {
                        selectedStory = story
                    } label: {
                        AppCard(cornerRadius: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    PosBadge(label: story.cefrLevel)
                                    Text(story.title)
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Text("\(Int(coverage * 100))% i+1")
                                        .font(.caption.bold())
                                        .foregroundStyle(coverage >= 0.95 ? .green : (coverage >= 0.85 ? .orange : .red))
                                }

                                Text(story.content)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(16)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private func storyDetailView(_ story: GradedStory) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    PosBadge(label: story.cefrLevel)
                    Spacer()
                    if let audio = story.audioPackFilename {
                        Button {
                            if audioPlayer.isPlaying {
                                audioPlayer.stop()
                            } else {
                                audioPlayer.play(filename: audio)
                            }
                        } label: {
                            Label(audioPlayer.isPlaying ? "Stop" : "Listen", systemImage: audioPlayer.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                }

                Text(story.content)
                    .font(.body)
                    .lineSpacing(8)
                    .foregroundStyle(AppTheme.textPrimary)

                if showTranslation, let tg = story.translationTg {
                    Divider()
                    Text(tg)
                        .font(.subheadline.italic())
                        .foregroundStyle(AppTheme.accent)
                }

                Button(showTranslation ? "Hide Translation" : "Show Translation") {
                    showTranslation.toggle()
                }
                .font(.caption.bold())
                .foregroundStyle(AppTheme.accent)

                if !story.targetChunks.isEmpty {
                    Divider()
                    Text("Key Chunks & Idioms")
                        .font(.headline)

                    FlowLayout(spacing: 8) {
                        ForEach(story.targetChunks, id: \.self) { chunk in
                            let isMined = minedChunks.contains(chunk)
                            Button {
                                mineChunk(chunk)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isMined ? "checkmark.circle.fill" : "plus.circle")
                                    Text(chunk)
                                }
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isMined ? Color.green.opacity(0.15) : AppTheme.accentSoft, in: Capsule())
                                .foregroundStyle(isMined ? .green : AppTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
        }
        .onDisappear {
            audioPlayer.stop()
        }
    }

    private func mineChunk(_ chunk: String) {
        minedChunks.insert(chunk)
        let card = FlashcardProgress(
            entryId: Int64(abs(chunk.hashValue)),
            lang: settings.studyMode.target.tag,
            headword: chunk,
            preview: "Mined Chunk Card",
            repetitions: 0,
            intervalDays: 0,
            easeFactor: 2.5,
            nextReviewAt: .now
        )
        card.vocabState = "LEARNING"
        modelContext.insert(card)
        try? modelContext.save()
    }

    private func loadBundledStories() {
        if let url = Bundle.main.url(forResource: "graded_readers", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([GradedStory].self, from: data) {
            stories = decoded
        } else {
            // Fallback starter stories
            stories = [
                GradedStory(
                    id: "story_1",
                    cefrLevel: "A1",
                    title: "A Day in Dushanbe",
                    content: "Today is a beautiful sunny day in Dushanbe. Anvar walks to the market to buy fresh fruits and tea. He says hello to his friend who works at the baker shop.",
                    translationTg: "Имрӯз дар Душанбе рӯзи зебои офтобӣ аст. Анвар ба бозор меравад то меваҳои тоза ва чой харад.",
                    targetChunks: ["sunny day", "walks to the market", "fresh fruits"],
                    audioPackFilename: "en_sentence_1.mp3"
                ),
                GradedStory(
                    id: "story_2",
                    cefrLevel: "A2",
                    title: "Learning Languages",
                    content: "Practice makes perfect when learning a new language. You should read books every day and review your vocabulary regularly to build confidence.",
                    translationTg: "Ҳангоми омӯзиши забони нав таҷриба калиди муваффақият аст.",
                    targetChunks: ["practice makes perfect", "build confidence", "review vocabulary"],
                    audioPackFilename: "en_sentence_2.mp3"
                )
            ]
        }
    }
}
