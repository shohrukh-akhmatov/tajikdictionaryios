import AVFoundation
import Foundation
import SwiftUI
import SwiftData

struct GradedStoryQuestion: Codable, Identifiable {
    var id: String
    var prompt: String
    var options: [String]
    var answerIndex: Int
    var explanation: String

    enum CodingKeys: String, CodingKey {
        case id, prompt, options, explanation
        case answerIndex = "answer_index"
    }
}

struct GradedStoryToken: Codable {
    var w: String
    var id: Int64
    var freq: Int
    var lemma: String
}

struct GradedStory: Codable, Identifiable {
    var id: String
    var level: String
    var title: String
    var genre: String
    var text: String
    var wordCount: Int
    var targetWords: [String]
    var questions: [GradedStoryQuestion]
    var connectedSpeechNotes: [String]
    var tokens: [GradedStoryToken]

    enum CodingKeys: String, CodingKey {
        case id, level, title, genre, text, questions, tokens
        case wordCount = "word_count"
        case targetWords = "target_words"
        case connectedSpeechNotes = "connected_speech_notes"
    }
}

enum GradedStoryNarrationInput {
    static func permitsVoice(language: String, isDefaultQuality: Bool, hasSpecialTraits: Bool) -> Bool {
        language == "en-US" && isDefaultQuality && !hasSpecialTraits
    }

    // Conservative app bound; the pinned bundled catalog fits without clipping.
    static func completeText(_ prose: String, voiceAvailable: Bool) -> String? {
        guard voiceAvailable, prose.utf16.count <= 4_096 else { return nil }
        let text = prose.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

struct GradedStoryNarrationOrigin: Equatable {
    let owner: WordGameLaunchOrigin
    let visit: UUID
    let storyID: [UInt8]
    let prose: [UInt8]
}

private struct GradedReadersEnvelope: Codable {
    var stories: [GradedStory]
}

struct KnownCoverageCalculator {
    private static let stopWords: Set<String> = [
        "a", "an", "the", "of", "to", "and", "or", "in", "on", "at", "for", "with", "from", "by",
        "as", "is", "are", "was", "were", "be", "been", "being", "it", "its", "he", "she", "they",
        "we", "you", "i", "me", "him", "her", "us", "them", "my", "your", "his", "our", "their",
        "this", "that", "these", "those", "not", "no", "do", "does", "did", "have", "has", "had",
        "can", "could", "will", "would", "but", "so", "if", "when", "where", "who", "what", "how",
    ]

    static func knownKeys(from flashcards: [FlashcardProgress]) -> Set<String> {
        Set(
            flashcards.filter {
                $0.isKnownSkipped || $0.vocabState == "KNOWN" || $0.vocabState == "REVIEW" || $0.stabilityDays >= 5.0 || $0.masteryStage >= 2
            }.map { TextNormalizer.searchKey($0.headword) }.filter { !$0.isEmpty }
        )
    }

    static func calculateCoverage(text: String, knownHeadwords: Set<String>) -> Double {
        let tokens = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return 1.0 }
        let knownCount = tokens.filter { $0.count <= 2 || stopWords.contains($0) || knownHeadwords.contains($0) }.count
        return Double(knownCount) / Double(tokens.count)
    }

    static func estimateCoverage(story: GradedStory, knownKeys: Set<String>, vocabFloorRank: Int) -> Int {
        let rawWords = story.text
            .components(separatedBy: .whitespacesAndNewlines)
            .map { TextNormalizer.searchKey($0) }
            .filter { !$0.isEmpty }
        guard !rawWords.isEmpty else { return 100 }

        let minFreqCutoff: Int = switch vocabFloorRank {
        case 4500...: 55
        case 2500...: 65
        case 1200...: 75
        case 500...: 85
        default: 101
        }
        let knownTokenWords = Set(
            story.tokens.filter { tok in
                let lemmaKey = TextNormalizer.searchKey(tok.lemma.isEmpty ? tok.w : tok.lemma)
                return knownKeys.contains(lemmaKey) || tok.freq >= minFreqCutoff
            }.map { TextNormalizer.searchKey($0.w) }
        )
        let knownCount = rawWords.filter { w in
            w.count <= 2 || stopWords.contains(w) || knownKeys.contains(w) || knownTokenWords.contains(w)
        }.count
        return min(100, max(0, Int((Double(knownCount) / Double(rawWords.count) * 100.0).rounded())))
    }
}

struct GradedReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.savedWordProfileOrigin) private var narrationMountedOrigin
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query private var chunkCards: [ChunkCardRecord]
    @Query private var storyProgress: [GradedStoryProgressRecord]

    @State private var stories: [GradedStory] = []
    @State private var levelFilter: String = "ALL"
    @State private var selectedStory: GradedStory?
    @State private var phraseMode = false
    @State private var spanStart: Int?
    @State private var spanEnd: Int?
    @State private var showSpeechNotes = false
    @State private var selectedAnswers: [String: Int] = [:]
    @State private var quizSubmitted = false
    @State private var quizScore = 0
    @State private var lookupTarget: ReadingTarget?
    @State private var statusBanner: String?
    @State private var storyNarrator: AVSpeechSynthesizer?
    @State private var narrationVisit: UUID?
    @State private var narrationCatalogConfirmed = false

    private var narrationOwner: WordGameLaunchOrigin? {
        WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: narrationMountedOrigin)
    }

    private func narrationOrigin(for story: GradedStory) -> GradedStoryNarrationOrigin? {
        guard narrationCatalogConfirmed, let owner = narrationOwner, let visit = narrationVisit, scenePhase == .active,
              lookupTarget == nil, let selectedStory,
              selectedStory.id.utf8.elementsEqual(story.id.utf8),
              selectedStory.text.utf8.elementsEqual(story.text.utf8),
              stories.contains(where: {
                  $0.id.utf8.elementsEqual(story.id.utf8) && $0.text.utf8.elementsEqual(story.text.utf8)
              }) else { return nil }
        return .init(owner: owner, visit: visit, storyID: Array(story.id.utf8), prose: Array(story.text.utf8))
    }

    private func retireStoryNarrationVisit() {
        stopStoryNarration()
        if narrationVisit != nil { narrationVisit = UUID() }
    }

    private var knownKeys: Set<String> {
        KnownCoverageCalculator.knownKeys(from: flashcards)
    }

    private var progressByStory: [String: GradedStoryProgressRecord] {
        Dictionary(uniqueKeysWithValues: storyProgress.map { ($0.storyId, $0) })
    }

    private var rankedStories: [(story: GradedStory, knownPct: Int, isIdeal: Bool)] {
        let floorRank = settings.diagnosticVocabFloorRank
        let mapped = stories.map { story in
            let pct = KnownCoverageCalculator.estimateCoverage(story: story, knownKeys: knownKeys, vocabFloorRank: floorRank)
            return (story: story, knownPct: pct, isIdeal: (95...98).contains(pct))
        }
        return mapped.sorted { lhs, rhs in
            if lhs.isIdeal != rhs.isIdeal { return lhs.isIdeal && !rhs.isIdeal }
            let dL = abs(lhs.knownPct - 96)
            let dR = abs(rhs.knownPct - 96)
            if dL != dR { return dL < dR }
            return lhs.story.id < rhs.story.id
        }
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
            .navigationTitle(selectedStory?.title ?? AppLanguage.localized("Graded Stories"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedStory != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Catalog") {
                            retireStoryNarrationVisit()
                            selectedStory = nil
                            SpeechSpeaker.shared.stop()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            stopStoryNarration()
                            narrationVisit = nil
                            dismiss()
                        }
                    }
                }
            }
            .sheet(item: $lookupTarget) { target in
                QuickLookupSheetView(query: target.word, readerMode: settings.studyMode) { _ in }
            }
            .onAppear {
                narrationVisit = UUID()
                loadBundledStories()
            }
            .onChange(of: narrationOwner) { _, _ in retireStoryNarrationVisit() }
            .onChange(of: scenePhase) { _, _ in retireStoryNarrationVisit() }
            .onChange(of: lookupTarget?.id) { _, _ in retireStoryNarrationVisit() }
            .onDisappear {
                stopStoryNarration()
                narrationVisit = nil
            }
        }
    }

    private var storyListView: some View {
        let filtered = levelFilter == "ALL"
            ? rankedStories
            : rankedStories.filter { $0.story.level.caseInsensitiveCompare(levelFilter) == .orderedSame }

        return ScrollView {
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["ALL", "A1", "A2", "B1", "B2", "C1"], id: \.self) { lvl in
                            Button {
                                levelFilter = lvl
                            } label: {
                                Text(lvl == "ALL" ? "All (\(stories.count))" : lvl)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(levelFilter == lvl ? AppTheme.accent : AppTheme.card, in: Capsule())
                                    .foregroundStyle(levelFilter == lvl ? .white : AppTheme.textPrimary)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }

                if !chunkCards.isEmpty {
                    AppCard(cornerRadius: 14, backgroundColor: AppTheme.accentSoft.opacity(0.45)) {
                        HStack {
                            Text("Mined FSRS Phrase Chunks")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            PosBadge(label: "\(chunkCards.count) saved")
                        }
                        .padding(12)
                    }
                }

                ForEach(filtered, id: \.story.id) { item in
                    let story = item.story
                    let prog = progressByStory[story.id]

                    Button {
                        phraseMode = false
                        spanStart = nil
                        spanEnd = nil
                        showSpeechNotes = false
                        selectedAnswers = [:]
                        quizSubmitted = false
                        statusBanner = nil
                        retireStoryNarrationVisit()
                        selectedStory = story
                    } label: {
                        AppCard(cornerRadius: 16, borderColor: item.isIdeal ? Color.green.opacity(0.45) : AppTheme.border) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    PosBadge(label: story.level)
                                    PosBadge(label: story.genre)
                                    if item.isIdeal {
                                        Text("Ideal i+1 Match")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.green.opacity(0.15), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                    Spacer()
                                    Text("\(item.knownPct)% known")
                                        .font(.caption.bold())
                                        .foregroundStyle(item.knownPct >= 95 ? .green : AppTheme.accent)
                                }

                                Text(story.title)
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)

                                Text(story.text)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                HStack {
                                    Text("\(story.wordCount) words · \(story.questions.count) Qs")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Spacer()
                                    if prog?.completed == true {
                                        Text("✓ \(prog?.comprehensionScore ?? 100)%")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                    .buttonStyle(.adaptivePlain)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private func storyDetailView(_ story: GradedStory) -> some View {
        let renderedOrigin = narrationOrigin(for: story)
        let hasNarrationInput = bundledNarrationText(for: story, voice: Self.narrationVoice()) != nil
        let canListen = hasNarrationInput && renderedOrigin != nil
        let storyWords = story.text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let selectedPhrase: String = {
            guard let s = spanStart, let e = spanEnd, !storyWords.isEmpty else { return "" }
            let lo = min(s, e)
            let hi = min(max(s, e), storyWords.count - 1)
            return storyWords[lo...hi].joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ",.!?;:\"'"))
        }()

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppCard(cornerRadius: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            PosBadge(label: story.level)
                            PosBadge(label: story.genre)
                            PosBadge(label: "\(story.wordCount)w")
                            Spacer()
                            if hasNarrationInput {
                                Button {
                                    guard let renderedOrigin,
                                          narrationOrigin(for: story) == renderedOrigin,
                                          let voice = Self.narrationVoice(),
                                          let text = bundledNarrationText(for: story, voice: voice) else { return }
                                    stopStoryNarration()
                                    // An explicit story request supersedes older word/lookup audio.
                                    SpeechSpeaker.shared.stop()
                                    SentenceAudioPlayer.shared.stop()
                                    let narrator = AVSpeechSynthesizer()
                                    narrator.usesApplicationAudioSession = false
                                    let utterance = AVSpeechUtterance(string: text)
                                    utterance.voice = voice
                                    utterance.rate = settings.avSpeechRate
                                    storyNarrator = narrator
                                    narrator.speak(utterance)
                                } label: {
                                    Label("Listen", systemImage: "play.circle.fill")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .disabled(!canListen)
                            }
                        }

                        if !hasNarrationInput {
                            Label(AppLanguage.localized("Story audio unavailable"), systemImage: "speaker.slash")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }

                        if !phraseMode { ReaderAllowanceLabel() }
                        Picker("Tap Mode", selection: $phraseMode) {
                            Text("Tap Word Lookup").tag(false)
                            Text("Mine Phrase (2–5w)").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: phraseMode) { _, _ in
                            spanStart = nil
                            spanEnd = nil
                        }

                        if phraseMode {
                            Text(selectedPhrase.isEmpty ? "Tap the first word, then the last word (2–5 words)." : "Selected: \"\(selectedPhrase)\"")
                                .font(.caption)
                                .foregroundStyle(AppTheme.accent)
                            if !selectedPhrase.isEmpty {
                                Button {
                                    Task { await savePhraseChunk(selectedPhrase, story: story) }
                                } label: {
                                    Label("Save Phrase to FSRS", systemImage: "bookmark.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                        }

                        if let statusBanner {
                            Text(statusBanner)
                                .font(.caption.bold())
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(14)
                }

                AppCard(cornerRadius: 18) {
                    BookProseTextView(
                        rawText: story.text,
                        spanStart: spanStart,
                        spanEnd: spanEnd,
                        fontScale: settings.fontScale.multiplier,
                        onTokenTap: { idx, raw in
                            if phraseMode {
                                if spanStart == nil || spanEnd != nil {
                                    spanStart = idx
                                    spanEnd = nil
                                } else if let s = spanStart {
                                    let lo = min(s, idx)
                                    let hi = min(max(s, idx), lo + 4)
                                    spanStart = lo
                                    spanEnd = hi
                                }
                            } else {
                                let lookup = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                                if !lookup.isEmpty {
                                    retireStoryNarrationVisit()
                                    lookupTarget = ReadingTarget(word: lookup)
                                }
                            }
                        }
                    )
                    .padding(18)
                }

                if !story.connectedSpeechNotes.isEmpty {
                    DisclosureGroup("Why did it sound like that?", isExpanded: $showSpeechNotes) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(story.connectedSpeechNotes, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14))
                }

                if !story.questions.isEmpty {
                    Text("Comprehension Check")
                        .font(.headline)

                    ForEach(Array(story.questions.enumerated()), id: \.element.id) { qIdx, q in
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(qIdx + 1). \(q.prompt)")
                                    .font(.subheadline.weight(.semibold))
                                ForEach(Array(q.options.enumerated()), id: \.offset) { oIdx, opt in
                                    let picked = selectedAnswers[q.id] == oIdx
                                    Button {
                                        guard !quizSubmitted else { return }
                                        selectedAnswers[q.id] = oIdx
                                    } label: {
                                        HStack {
                                            Image(systemName: picked ? "largecircle.fill.circle" : "circle")
                                                .foregroundStyle(picked ? AppTheme.accent : AppTheme.textSecondary)
                                            Text(opt)
                                                .font(.subheadline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            Spacer()
                                        }
                                        .padding(.vertical, 3)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                                if quizSubmitted {
                                    let ok = selectedAnswers[q.id] == q.answerIndex
                                    Text(ok ? "✓ \(q.explanation)" : "Answer: \(q.options[safe: q.answerIndex] ?? "") — \(q.explanation)")
                                        .font(.caption)
                                        .foregroundStyle(ok ? .green : .orange)
                                }
                            }
                            .padding(14)
                        }
                    }

                    if quizSubmitted {
                        AppCard(backgroundColor: Color.green.opacity(0.12)) {
                            HStack {
                                Text("Comprehension Score: \(quizScore)%")
                                    .font(.headline)
                                Spacer()
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                            }
                            .padding(14)
                        }
                    } else {
                        Button {
                            let correct = story.questions.filter { selectedAnswers[$0.id] == $0.answerIndex }.count
                            let pct = Int((Double(correct) / Double(max(1, story.questions.count)) * 100.0).rounded())
                            quizScore = pct
                            quizSubmitted = true
                            settings.saveGradedStoryProgress(context: modelContext, storyId: story.id, completed: true, comprehensionScore: pct)
                        } label: {
                            Text("Check Answers")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(selectedAnswers.count < story.questions.count)
                    }
                }
            }
            .padding()
        }
        .onDisappear {
            retireStoryNarrationVisit()
            SpeechSpeaker.shared.stop()
        }
    }

    private static func narrationVoice() -> AVSpeechSynthesisVoice? {
        // Query this device's inventory; Apple's custom provider voices are exposed as enhanced.
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                GradedStoryNarrationInput.permitsVoice(
                    language: $0.language,
                    isDefaultQuality: $0.quality == .default,
                    hasSpecialTraits: !$0.voiceTraits.isEmpty
                )
            }
            .min { $0.identifier < $1.identifier }
    }

    private func bundledNarrationText(for story: GradedStory, voice: AVSpeechSynthesisVoice?) -> String? {
        guard narrationCatalogConfirmed, stories.contains(where: {
            $0.id.utf8.elementsEqual(story.id.utf8) && $0.text.utf8.elementsEqual(story.text.utf8)
        }) else { return nil }
        return GradedStoryNarrationInput.completeText(story.text, voiceAvailable: voice != nil)
    }

    private func stopStoryNarration() {
        _ = storyNarrator?.stopSpeaking(at: .immediate)
        storyNarrator = nil
    }

    @MainActor
    private func savePhraseChunk(_ phrase: String, story: GradedStory) async {
        let hit = try? await repository?.search(query: phrase, mode: settings.studyMode, limit: 1).results.first
        let sentence = story.text.components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .first { $0.localizedCaseInsensitiveContains(phrase) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        settings.saveChunkCard(
            context: modelContext,
            phrase: phrase,
            baseEntryId: hit?.id,
            contextSentence: sentence,
            translationL1: hit?.preview ?? "",
            sourceType: "graded_reader",
            sourceId: story.id
        )
        statusBanner = "Saved phrase '\(phrase)' to FSRS"
        spanStart = nil
        spanEnd = nil
    }

    private func loadBundledStories() {
        retireStoryNarrationVisit()
        narrationCatalogConfirmed = false
        if let url = Bundle.main.url(forResource: "graded_readers", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let env = try? JSONDecoder().decode(GradedReadersEnvelope.self, from: data),
           !env.stories.isEmpty {
            stories = env.stories
            narrationCatalogConfirmed = true
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
