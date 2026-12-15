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
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]

    @State private var stories: [GradedStory] = []
    @State private var selectedStory: GradedStory?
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
            .background(AppTheme.background)
            .navigationTitle(selectedStory == nil ? AppLanguage.localized("Graded Readers") : (selectedStory?.title ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedStory != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Catalog") {
                            selectedStory = nil
                            audioPlayer.stop()
                            SpeechSpeaker.shared.stop()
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
                        showTranslation = false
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
                    Button {
                        if audioPlayer.isPlaying {
                            audioPlayer.stop()
                            SpeechSpeaker.shared.stop()
                        } else if let audio = story.audioPackFilename {
                            audioPlayer.play(filename: audio)
                            if audioPlayer.loadError != nil {
                                SpeechSpeaker.shared.speak(story.content, language: .english, rate: settings.avSpeechRate)
                            }
                        } else {
                            SpeechSpeaker.shared.speak(story.content, language: .english, rate: settings.avSpeechRate)
                        }
                    } label: {
                        Label(audioPlayer.isPlaying ? "Stop" : "Listen", systemImage: audioPlayer.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(AppTheme.accent)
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
                                Task { await mineChunk(chunk) }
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
            SpeechSpeaker.shared.stop()
        }
    }

    @MainActor
    private func mineChunk(_ chunk: String) async {
        minedChunks.insert(chunk)

        var resolvedId: Int64?
        var resolvedLang = settings.studyMode.partner.rawValue
        var resolvedHeadword = chunk
        var resolvedPreview = "Mined Graded-Reader Chunk"

        if let outcome = try? await repository?.search(query: chunk, mode: settings.studyMode, limit: 1),
           let hit = outcome.results.first {
            resolvedId = hit.id
            resolvedLang = hit.language.rawValue
            resolvedHeadword = hit.headword
            resolvedPreview = hit.preview
        }

        let targetId = resolvedId ?? Self.deterministicNegativeChunkId(chunk)
        let desc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == targetId })
        if (try? modelContext.fetch(desc).first) == nil {
            let card = FlashcardProgress(
                entryId: targetId,
                lang: resolvedLang,
                headword: resolvedHeadword,
                preview: resolvedPreview,
                repetitions: 0,
                intervalDays: 0,
                easeFactor: 2.5,
                nextReviewAt: .now
            )
            card.vocabState = "LEARNING"
            modelContext.insert(card)
            try? modelContext.save()
        }
    }

    /// Deterministic negative FNV-1a 64-bit hash so mined chunks never collide with SQLite positive IDs or change across launches.
    private static func deterministicNegativeChunkId(_ text: String) -> Int64 {
        var hash: UInt64 = 14695981039346656037
        for byte in text.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let positive31 = Int64(hash & 0x7FFF_FFFF) + 1
        return -positive31
    }

    private func loadBundledStories() {
        if let url = Bundle.main.url(forResource: "graded_readers", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([GradedStory].self, from: data) {
            stories = decoded
        } else {
            stories = [
                GradedStory(
                    id: "story_a1_market",
                    cefrLevel: "A1",
                    title: "Morning at the Market",
                    content: "Today is a bright sunny day in Dushanbe. Anvar walks to the green market to buy fresh fruit and warm bread. He greets the friendly baker and buys tea for his family.",
                    translationTg: "Имрӯз дар Душанбе рӯзи равшани офтобӣ аст. Анвар ба бозори сабз меравад, то меваи тоза ва нони гарм харад.",
                    targetChunks: ["sunny day", "fresh fruit", "warm bread"],
                    audioPackFilename: "en_sentence_1.mp3"
                ),
                GradedStory(
                    id: "story_a1_library",
                    cefrLevel: "A1",
                    title: "A Quiet Library",
                    content: "Madina goes to the city library every afternoon. She opens her English notebook, writes five new words, and listens carefully to short sentences on her phone.",
                    translationTg: "Мадина ҳар нисфирӯзӣ ба китобхонаи шаҳр меравад. Ӯ дафтари англисиашро мекушояд ва панҷ калимаи нав менависад.",
                    targetChunks: ["every afternoon", "new words", "short sentences"],
                    audioPackFilename: "en_sentence_2.mp3"
                ),
                GradedStory(
                    id: "story_a2_train",
                    cefrLevel: "A2",
                    title: "Catching the Morning Train",
                    content: "Farhod arrived at the station twenty minutes early so he would not miss the fast train. He checked his return ticket twice, bought a bottle of cold water, and waited on platform three.",
                    translationTg: "Фарҳод ба истгоҳ бист дақиқа барвақт расид, то аз қатори тез намонад. Ӯ чиптаи рафту баргаштро ду бор санҷид.",
                    targetChunks: ["arrived at", "fast train", "return ticket"],
                    audioPackFilename: "en_sentence_3.mp3"
                ),
                GradedStory(
                    id: "story_b1_habit",
                    cefrLevel: "B1",
                    title: "Small Habits, Steady Progress",
                    content: "Many learners give up because they try to study for two hours on a single Sunday instead of practicing ten minutes every day. Consistent review transfers words from short-term memory into active speech.",
                    translationTg: "Бисёр омӯзандагон даст мекашанд, зеро ба ҷои машқи даҳдақиқаинаи ҳаррӯза мекӯшанд дар як рӯз ду соат хонанд.",
                    targetChunks: ["give up", "instead of", "short-term memory"],
                    audioPackFilename: "en_sentence_4.mp3"
                ),
                GradedStory(
                    id: "story_b1_interview",
                    cefrLevel: "B1",
                    title: "Preparing for an Interview",
                    content: "Before an online job interview, prepare concrete examples of problems you have solved. Speaking clearly at a steady pace is much better than rushing through complicated vocabulary.",
                    translationTg: "Пеш аз мусоҳибаи корӣ мисолҳои мушаххаси масъалаҳои ҳалкардаатонро омода кунед.",
                    targetChunks: ["job interview", "concrete examples", "steady pace"],
                    audioPackFilename: "en_sentence_5.mp3"
                ),
                GradedStory(
                    id: "story_b2_bilingual",
                    cefrLevel: "B2",
                    title: "Why Context Unlocks Nuance",
                    content: "Memorizing isolated dictionary translations rarely prepares you for real conversations. Only when you encounter the same expression across stories, dialogues, and writing do you develop an intuitive feel for register.",
                    translationTg: "Аз ёд кардани тарҷумаҳои алоҳидаи луғат шуморо ба суҳбатҳои воқеӣ кам омода мекунад.",
                    targetChunks: ["real conversations", "same expression", "intuitive feel"],
                    audioPackFilename: "en_sentence_6.mp3"
                ),
            ]
        }
    }
}
