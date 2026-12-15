import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private let readerSamplePassages: [(String, String)] = [
    ("A1 Café", "Salom! Men bugun choy va non istayman. Rahmat, bu juda mazali. Good morning, can I have tea and fresh bread please?"),
    ("A2 Travel", "Imrӯz man ba bozor va ba istgoh meravam. Kitob dar xona ast. Today I take the bus to the station and meet my friend."),
    ("B1 News", "Сегодня утром в городе открылась новая библиотека и современный центр обучения языкам для всех возрастов."),
]

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \ReaderDocumentRecord.updatedAt, order: .reverse) private var documents: [ReaderDocumentRecord]

    @State private var selectedPreset = 0
    @State private var text = readerSamplePassages[0].1
    @State private var tappedDetail: EntryDetail?
    @State private var showLookupSheet = false
    @State private var showGame = false
    @State private var showGradedReader = false
    @State private var sentenceToExplain: String?
    @State private var deckStatus: String?
    @State private var importError: String?
    @State private var isBuildingDeck = false
    @State private var builtDeckIds: [Int64] = []
    @State private var showFileImporter = false

    private var knownKeys: Set<String> {
        Set(
            flashcards
                .filter { $0.isKnownSkipped || $0.masteryStage >= 2 || $0.repetitions >= 1 }
                .map { TextNormalizer.searchKey($0.headword) }
        )
    }

    private var tokens: [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private var knownPercent: Int {
        guard !tokens.isEmpty else { return 0 }
        let known = tokens.filter { tok in
            let k = TextNormalizer.searchKey(tok)
            return k.count <= 2 || knownKeys.contains(k)
        }.count
        return min(100, max(0, Int((Double(known) / Double(tokens.count) * 100.0).rounded())))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("Sample", selection: $selectedPreset) {
                            ForEach(Array(readerSamplePassages.enumerated()), id: \.offset) { idx, item in
                                Text(item.0).tag(idx)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectedPreset) { _, idx in
                            text = readerSamplePassages[idx].1
                        }

                        Button {
                            showFileImporter = true
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.body.weight(.medium))
                                .padding(8)
                                .background(AppTheme.accent.opacity(0.12), in: Circle())
                        }
                    }

                    if !documents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(documents) { doc in
                                    HStack(spacing: 6) {
                                        Button {
                                            text = doc.bodyText
                                            doc.updatedAt = .now
                                            try? modelContext.save()
                                        } label: {
                                            Label(doc.title, systemImage: "doc.text")
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            modelContext.delete(doc)
                                            try? modelContext.save()
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.textSecondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(AppTheme.card, in: Capsule())
                                    .overlay(Capsule().stroke(AppTheme.border, lineWidth: 1))
                                }
                            }
                        }
                    }

                    if let importError {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    AppCard(backgroundColor: AppTheme.success.opacity(0.12)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("You know \(knownPercent)% of words in this text")
                                .font(.headline)
                                .foregroundStyle(AppTheme.textPrimary)
                            Text(AppLanguage.localized("Paste any text, tap words to save & learn"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .padding(14)
                    }

                    AppCard {
                        FlowLayout(spacing: 6) {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, tok in
                                let clean = TextNormalizer.searchKey(tok)
                                let isKnown = clean.count <= 2 || knownKeys.contains(clean)
                                Button {
                                    let q = tok.trimmingCharacters(in: .punctuationCharacters)
                                    Task { await lookupWord(q) }
                                } label: {
                                    Text(tok)
                                        .font(.body.weight(isKnown ? .regular : .semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(
                                            isKnown ? Color.clear : AppTheme.accentAmber.opacity(0.22),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }

                    TextEditor(text: $text)
                        .frame(minHeight: 90)
                        .padding(8)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.border))

                    Button {
                        let firstSentence = text
                            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .first(where: { !$0.isEmpty }) ?? String(text.prefix(120))
                        sentenceToExplain = firstSentence
                    } label: {
                        Label("Break down first sentence", systemImage: "text.magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        showGradedReader = true
                    } label: {
                        Label("Browse Graded Readers (i+1)", systemImage: "books.vertical")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        showGame = true
                    } label: {
                        Label(AppLanguage.localized("Practice unknown words"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        Task { await buildDeckFromUnknownWords() }
                    } label: {
                        Label(
                            isBuildingDeck ? AppLanguage.localized("Building deck…") : AppLanguage.localized("Build Study Deck from Unknown Words"),
                            systemImage: "rectangle.stack.badge.plus"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBuildingDeck)

                    if let deckStatus {
                        Text(deckStatus)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Contextual Reader"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
            .sheet(isPresented: $showLookupSheet) {
                if let detail = tappedDetail {
                    readerLookupSheet(detail)
                }
            }
            .sheet(isPresented: Binding(
                get: { sentenceToExplain != nil },
                set: { if !$0 { sentenceToExplain = nil } }
            )) {
                if let sentenceToExplain {
                    SentenceExplainerSheet(sentenceText: sentenceToExplain) {
                        self.sentenceToExplain = nil
                    }
                }
            }
            .fullScreenCover(isPresented: $showGradedReader) {
                GradedReaderView()
            }
            .fullScreenCover(isPresented: $showGame) {
                WordGameView(
                    source: builtDeckIds.isEmpty ? .saved : .smartMix,
                    roundSize: 10,
                    priorityCardIds: builtDeckIds
                )
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.plainText, .text, .utf8PlainText, UTType.pdf, UTType(filenameExtension: "epub")].compactMap { $0 }) { result in
                importError = nil
                if let url = try? result.get(), url.startAccessingSecurityScopedResource() {
                    defer { url.stopAccessingSecurityScopedResource() }
                    do {
                        let content = try DocumentTextExtractor.extractText(from: url)
                        text = content
                        let format = url.pathExtension.lowercased()
                        let doc = ReaderDocumentRecord(
                            title: url.lastPathComponent,
                            format: format,
                            bodyText: content,
                            scrollOffset: 0
                        )
                        modelContext.insert(doc)
                        try? modelContext.save()
                    } catch {
                        importError = error.localizedDescription
                    }
                }
            }
        }
    }

    /// Resolves every unknown token against the dictionary and queues up to 20 matches as flashcards.
    @MainActor
    private func buildDeckFromUnknownWords() async {
        isBuildingDeck = true
        defer { isBuildingDeck = false }
        let known = knownKeys
        var seenKeys = Set<String>()
        var unknownTokens: [String] = []
        for tok in tokens {
            let clean = tok.trimmingCharacters(in: .punctuationCharacters)
            let key = TextNormalizer.searchKey(clean)
            guard key.count > 2, !known.contains(key), seenKeys.insert(key).inserted else { continue }
            unknownTokens.append(clean)
        }

        var added = 0
        var seenIds = Set<Int64>()
        var newlyBuiltIds: [Int64] = []
        for tok in unknownTokens.prefix(60) where added < 20 {
            guard let outcome = try? await repository?.search(query: tok, mode: settings.mode, limit: 1),
                  let hit = outcome.results.first,
                  seenIds.insert(hit.id).inserted else { continue }
            insertWord(id: hit.id, lang: hit.language.rawValue, headword: hit.headword, preview: hit.preview)
            newlyBuiltIds.append(hit.id)
            added += 1
        }
        builtDeckIds = newlyBuiltIds
        try? modelContext.save()
        deckStatus = added == 0
            ? AppLanguage.localized("No new dictionary words found in this text.")
            : "\(added) \(AppLanguage.localized("words added to your study deck."))"
    }

    @MainActor
    private func lookupWord(_ query: String) async {
        guard !query.isEmpty,
              let outcome = try? await repository?.search(query: query, mode: settings.mode, limit: 3),
              let first = outcome.results.first,
              let detail = try? await repository?.detail(id: first.id, mode: settings.mode) else {
            return
        }
        tappedDetail = detail
        showLookupSheet = true
    }

    @ViewBuilder
    private func readerLookupSheet(_ detail: EntryDetail) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    LanguageTag(language: detail.entry.language)
                    Text(detail.entry.headword).font(.title2.bold())
                    Spacer()
                    if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                        Button {
                            SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                        } label: {
                            Image(systemName: "speaker.wave.2.fill").foregroundStyle(AppTheme.accent)
                        }
                    }
                }
                let preview = detail.translations.values.flatMap { $0 }.map(\.headword).prefix(4).joined(separator: ", ")
                Text(preview).font(.headline).foregroundStyle(AppTheme.textSecondary)
                Spacer()
                Button {
                    saveWord(detail, preview: preview)
                    showLookupSheet = false
                } label: {
                    Label(AppLanguage.localized("Save & Learn"), systemImage: "bookmark.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(20)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) { showLookupSheet = false }
                }
            }
        }
        .presentationDetents([.fraction(0.35)])
    }

    private func saveWord(_ detail: EntryDetail, preview: String) {
        insertWord(id: detail.entry.id, lang: detail.entry.language.rawValue, headword: detail.entry.headword, preview: preview)
        try? modelContext.save()
    }

    private func insertWord(id: Int64, lang: String, headword: String, preview: String) {
        let favDesc = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
        if (try? modelContext.fetch(favDesc).first) == nil {
            modelContext.insert(FavoriteItem(entryId: id, lang: lang, headword: headword, preview: preview))
            settings.clearDeletedFavoriteId(id)
        }
        let cardDesc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        if (try? modelContext.fetch(cardDesc).first) == nil {
            modelContext.insert(FlashcardProgress(entryId: id, lang: lang, headword: headword, preview: preview))
        }
    }
}
