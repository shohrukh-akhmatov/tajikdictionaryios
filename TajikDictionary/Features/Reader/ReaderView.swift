import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/** A generic word tap carries the same immutable Reader source as a practice tap. */
struct ReaderWordLookupSource {
    let owner: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let text: String
    let mode: DictionaryMode
    let generation: UUID
    let sourceVisit: UUID

    func matches(owner: WordGameLaunchOrigin?, repositoryID: ObjectIdentifier?, text: String,
                 mode: DictionaryMode, generation: UUID, sourceVisit: UUID?, foreground: Bool) -> Bool {
        foreground && sourceVisit == self.sourceVisit && owner == self.owner && repositoryID == self.repositoryID &&
            text.utf8.elementsEqual(self.text.utf8) && mode == self.mode && generation == self.generation
    }
}

enum ReaderPrivateText {
    static func visible(_ body: String, owner: WordGameMountedOwner?,
                        currentOwner: WordGameMountedOwner?, fallback: String) -> String {
        guard let owner else { return body }
        return owner == currentOwner ? body : fallback
    }

    static func shouldDiscard(owner: WordGameMountedOwner?, currentOwner: WordGameMountedOwner?) -> Bool {
        guard let owner, let currentOwner else { return false }
        return owner != currentOwner
    }
}

private let readerSamplePassages: [(String, String)] = [
    ("A1 Café", "Salom! Men bugun choy va non istayman. Rahmat, bu juda mazali. Good morning, can I have tea and fresh bread please?"),
    ("A2 Travel", "Imrӯz man ba bozor va ba istgoh meravam. Kitob dar xona ast. Today I take the bus to the station and meet my friend."),
    ("B1 News", "Сегодня утром в городе открылась новая библиотека и современный центр обучения языкам для всех возрастов."),
]

/** A Reader practice draft is read-only until the existing owned launch accepts it. */
struct ReaderPracticeBuildScope {
    let generation: UUID
    let sourceVisit: UUID
    let owner: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let text: String
    let mode: DictionaryMode

    func matches(generation: UUID, sourceVisit: UUID?, owner: WordGameLaunchOrigin?, repositoryID: ObjectIdentifier?,
                 text: String, mode: DictionaryMode, visible: Bool, pendingReceipt: Bool, cancelled: Bool) -> Bool {
        visible && !pendingReceipt && !cancelled && self.generation == generation && self.sourceVisit == sourceVisit &&
        self.owner == owner && self.owner.mode == self.mode &&
        self.repositoryID == repositoryID && self.text.utf8.elementsEqual(text.utf8) &&
        self.mode == mode
    }
}

/// Exact rendered library record, including persistent row identity. No stored
/// identifier alone can open or delete a different row in a replacement store.
struct ReaderLibraryRowSnapshot {
    let id: String
    let persistentID: PersistentIdentifier
    let title: String
    let format: String
    let body: String
    let scrollOffset: Int
    let totalTokens: Int
    let knownTokens: Int
    let updatedAt: Date

    @MainActor
    init(_ row: ReaderDocumentRecord) {
        id = row.id
        persistentID = row.persistentModelID
        title = row.title
        format = row.format
        body = row.bodyText
        scrollOffset = row.scrollOffset
        totalTokens = row.totalTokens
        knownTokens = row.knownTokens
        updatedAt = row.updatedAt
    }

    @MainActor
    func matches(_ row: ReaderDocumentRecord) -> Bool {
        row.persistentModelID == persistentID && id.utf8.elementsEqual(row.id.utf8) &&
        title.utf8.elementsEqual(row.title.utf8) && format.utf8.elementsEqual(row.format.utf8) &&
        body.utf8.elementsEqual(row.bodyText.utf8) && scrollOffset == row.scrollOffset &&
        totalTokens == row.totalTokens && knownTokens == row.knownTokens && updatedAt == row.updatedAt
    }
}

enum ReaderLibraryStorage {
    @MainActor
    static func read(_ expected: ReaderLibraryRowSnapshot, in container: ModelContainer,
                     current: () -> Bool) throws -> String {
        guard current() else { throw CancellationError() }
        let reader = ModelContext(container)
        let id = expected.id
        var query = FetchDescriptor<ReaderDocumentRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 2
        let rows = try reader.fetch(query)
        guard rows.count == 1, let row = rows.first, expected.matches(row), current()
        else { throw ReaderDocumentError.cannotReadFile }
        return row.bodyText
    }

    @MainActor
    static func delete(_ expected: ReaderLibraryRowSnapshot, in container: ModelContainer,
                       current: () -> Bool) throws {
        guard current() else { throw CancellationError() }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let id = expected.id
        var query = FetchDescriptor<ReaderDocumentRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 2
        let rows = try writer.fetch(query)
        guard rows.count == 1, let row = rows.first, expected.matches(row), current()
        else { throw ReaderDocumentError.cannotReadFile }
        writer.delete(row)
        do {
            guard current() else { throw CancellationError() }
            try writer.save()
        } catch {
            writer.rollback()
            throw error
        }
        // Throwing save plus independent current-container readback, never a
        // speculative UI removal or a retry of an unknown commit.
        let reader = ModelContext(container)
        guard try reader.fetch(query).isEmpty, current() else {
            throw ReaderDocumentError.cannotReadFile
        }
    }
}

/// The Read tab is a browse-only library, not an active reading session.
/// It owns one optional inline banner. Its buttons open the existing
/// owner-gated Reader routes; the actual reading/exercises remain ad-free.
struct ReadLibraryView: View {
    let readerAvailable: Bool
    let gradedReaderAvailable: Bool
    let onOpenReader: () -> Void
    let onOpenGradedReader: () -> Void
    let onOpenYou: () -> Void
    @Environment(SettingsStore.self) private var settings
    @State private var visible = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeader(title: AppLanguage.localized("Read"))
                    Button(action: onOpenReader) {
                        libraryCard(title: AppLanguage.localized("Contextual Reader"), icon: "doc.text")
                    }
                    .buttonStyle(.plain)
                    .disabled(!readerAvailable)
                    Button(action: onOpenGradedReader) {
                        libraryCard(title: AppLanguage.localized("Open Graded Readers"), icon: "books.vertical")
                    }
                    .buttonStyle(.plain)
                    .disabled(settings.activeProfile.isChild || !gradedReaderAvailable)
                    InlineBannerAd(placement: .readLibrary, admitted: { visible })
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Read"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .onAppear { visible = true }
            .onDisappear { visible = false }
        }
    }

    private func libraryCard(title: String, icon: String) -> some View {
        AppCard {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(AppTheme.accent)
                Text(title).font(.headline).foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(AppTheme.textSecondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

@MainActor
struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \ReaderDocumentRecord.updatedAt, order: .reverse) private var documents: [ReaderDocumentRecord]

    @State private var selectedPreset = 0
    @State private var sourceText = readerSamplePassages[0].1
    @State private var privateTextOwner: WordGameMountedOwner?
    @State private var lookupTarget: ReadingTarget?
    @State private var lookupSource: ReaderWordLookupSource?
    @State private var lookupGeneration = UUID()
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var practiceReceipt: WordGameLaunchReceipt?
    @State private var practiceBuildGeneration = UUID()
    @State private var showGradedReader = false
    @State private var gradedLaunchReceipt: GradedReaderLaunchReceipt?
    @State private var sentenceRequest: SentenceExplanationRequest?
    @State private var sentenceVisit: UUID?
    @State private var sentenceReaderVisible = false
    @State private var sentenceOwnerLatched = false
    @State private var sentenceOwner: WordGameLaunchOrigin?
    @State private var sentenceRepositoryID: ObjectIdentifier?
    @State private var deckStatus: String?
    @State private var importError: String?
    @State private var libraryError: String?
    @State private var activeLibraryRowID: PersistentIdentifier?
    @State private var isBuildingDeck = false
    @State private var showFileImporter = false
    @State private var importVisit: UUID?
    @State private var importing = false
    @State private var readerMode: DictionaryMode = .tjEn
    @State private var readerModeInitialized = false

    // An old private body is hidden synchronously while the mounted owner is
    // unresolved or replaced; the owner observer separately clears stored UI state.
    private var text: String {
        guard let privateTextOwner else { return sourceText }
        let current = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        return ReaderPrivateText.visible(sourceText, owner: privateTextOwner, currentOwner: current,
            fallback: readerSamplePassages[0].1)
    }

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
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        let renderedMountedOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        let renderedText = text
        let renderedReaderMode = readerMode
        let renderedRepository = repository
        let renderedGeneration = practiceBuildGeneration
        let renderedSentenceVisit = sentenceVisit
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
                            updateSentenceReaderText(readerSamplePassages[idx].1)
                        }

                        Button {
                            guard !importing, let renderedSentenceVisit, renderedSentenceVisit == sentenceVisit,
                                  sentenceReaderAuthorityCurrent() else { return }
                            rotateSentenceExplanation()
                            importVisit = sentenceVisit
                            showFileImporter = true
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.body.weight(.medium))
                                .padding(8)
                                .background(AppTheme.accent.opacity(0.12), in: Circle())
                        }
                    }

                    if let renderedOrigin, renderedOrigin == sentenceOwner,
                       let renderedSentenceVisit, renderedSentenceVisit == sentenceVisit,
                       sentenceReaderAuthorityCurrent(), !documents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(documents) { doc in
                                    let row = ReaderLibraryRowSnapshot(doc)
                                    HStack(spacing: 6) {
                                        Button {
                                            libraryAction(row, owner: renderedOrigin, visit: renderedSentenceVisit,
                                                          deleting: false)
                                        } label: {
                                            Label(row.title, systemImage: "doc.text")
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.65)
                                        }
                                        .buttonStyle(.adaptivePlain)

                                        Button {
                                            libraryAction(row, owner: renderedOrigin, visit: renderedSentenceVisit,
                                                          deleting: true)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.textSecondary)
                                        }
                                        .buttonStyle(.adaptivePlain)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(AppTheme.card, in: Capsule())
                                    .overlay(Capsule().stroke(AppTheme.border, lineWidth: 1))
                                }
                            }
                        }
                    }

                    if let libraryError {
                        Text(libraryError)
                            .font(.caption)
                            .foregroundStyle(.red)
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
                            ReaderAllowanceLabel()
                            Text(AppLanguage.localized("Tap Word Lookup"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .padding(14)
                    }

                    AppCard {
                        BookProseTextView(
                            rawText: text,
                            fontScale: settings.fontScale.multiplier,
                            onTokenTap: { _, tok in
                                let q = tok.trimmingCharacters(in: .punctuationCharacters)
                                if !q.isEmpty {
                                    guard let renderedOrigin, let renderedRepository, let renderedSentenceVisit,
                                          renderedSentenceVisit == sentenceVisit, renderedOrigin == sentenceOwner,
                                          sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
                                          lookupTarget == nil, !showGradedReader, practiceReceipt == nil,
                                          !showFileImporter, !importing, sentenceRequest == nil,
                                          text.utf8.elementsEqual(renderedText.utf8), readerMode == renderedReaderMode,
                                          repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                                    else { return }
                                    rotateSentenceExplanation()
                                    guard let lookupVisit = sentenceVisit else { return }
                                    let generation = UUID()
                                    lookupGeneration = generation
                                    lookupSource = ReaderWordLookupSource(owner: renderedOrigin,
                                        repositoryID: ObjectIdentifier(renderedRepository), text: renderedText,
                                        mode: renderedReaderMode, generation: generation, sourceVisit: lookupVisit)
                                    lookupTarget = ReadingTarget(word: q)
                                }
                            }
                        )
                        .padding(20)
                    }

                    TextEditor(text: Binding(get: { text }, set: editSentenceReaderText))
                        .disabled(!sentenceReaderAuthorityCurrent())
                        .frame(minHeight: 90)
                        .padding(8)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.border))

                    Button {
                        guard let renderedOrigin, let renderedRepository, let renderedSentenceVisit,
                              sentenceRequest == nil, sentenceVisit == renderedSentenceVisit,
                              sentenceOwner == renderedOrigin, sentenceRepositoryID == ObjectIdentifier(renderedRepository),
                              lookupTarget == nil, !showGradedReader, practiceReceipt == nil, !showFileImporter,
                              sentenceReaderVisible, scenePhase == .active,
                              renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin),
                              text.utf8.elementsEqual(renderedText.utf8), readerMode == renderedReaderMode,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                        else { return }
                        let firstSentence = renderedText
                            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .first(where: { !$0.isEmpty }) ?? String(renderedText.prefix(120))
                        guard !firstSentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        sentenceRequest = .init(owner: renderedOrigin, readerVisit: renderedSentenceVisit,
                            readerText: renderedText, sentence: firstSentence, mode: renderedReaderMode,
                            repositoryID: ObjectIdentifier(renderedRepository))
                    } label: {
                        Label("Break down first sentence", systemImage: "text.magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              renderedOrigin == nil || renderedRepository == nil || renderedSentenceVisit == nil)

                    Button {
                        guard let renderedOrigin, let renderedSentenceVisit, let renderedRepository,
                              renderedOrigin == sentenceOwner, renderedSentenceVisit == sentenceVisit,
                              renderedGeneration == practiceBuildGeneration,
                              sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
                              lookupTarget == nil, sentenceRequest == nil, practiceReceipt == nil,
                              !showGradedReader, !showFileImporter, !importing,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository),
                              readerMode == renderedReaderMode, text.utf8.elementsEqual(renderedText.utf8)
                        else { return }
                        // This is the original explicit Browse admission; the
                        // Graded screen must not resample a later learner.
                        gradedLaunchReceipt = GradedReaderLaunchReceipt(id: UUID(), owner: renderedOrigin,
                            readerVisit: renderedSentenceVisit, repositoryID: ObjectIdentifier(renderedRepository))
                        practiceBuildGeneration = UUID()
                        rotateSentenceExplanation()
                        showGradedReader = true
                    } label: {
                        Label("Browse Graded Readers (i+1)", systemImage: "books.vertical")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(renderedOrigin == nil || renderedSentenceVisit == nil || renderedRepository == nil)

                    Button {
                        guard let renderedOrigin, let renderedSentenceVisit,
                              renderedSentenceVisit == sentenceVisit, renderedOrigin == sentenceOwner,
                              readerPracticePresentationCurrent(), practiceReceipt == nil, !isBuildingDeck,
                              renderedGeneration == practiceBuildGeneration,
                              renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin),
                              text.utf8.elementsEqual(renderedText.utf8), readerMode == renderedReaderMode else { return }
                        guard let renderedRepository, renderedOrigin.mode == renderedReaderMode,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository) else {
                            deckStatus = AppLanguage.localized("Could not load this practice round")
                            return
                        }
                        rotateSentenceExplanation()
                        guard let practiceVisit = sentenceVisit else { return }
                        let generation = UUID()
                        practiceBuildGeneration = generation
                        Task {
                            await buildDeckFromUnknownWords(launchOrigin: renderedOrigin,
                                                            renderedText: renderedText, renderedMode: renderedReaderMode,
                                                            renderedRepository: renderedRepository, generation: generation,
                                                            sourceVisit: practiceVisit)
                        }
                    } label: {
                        Label(AppLanguage.localized("Practice unknown words"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(isBuildingDeck)

                    // Bulk save has no safe exact-owner batch writer. Keep
                    // the independently admitted Reader practice journey.
                    // Generic Reader lookup remains read-only until an owned save route exists.
                    Text(AppLanguage.localized("Tap Word Lookup"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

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
                    Button(AppLanguage.localized("Done")) { retireSentenceExplanation(); dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ModeSwitcher(mode: Binding(get: { readerMode }, set: updateSentenceReaderMode))
                }
            }
            .onAppear {
                if (!readerModeInitialized) {
                    updateSentenceReaderMode(settings.mode)
                    readerModeInitialized = true
                }
                sentenceReaderVisible = true
                if !sentenceOwnerLatched {
                    sentenceOwnerLatched = true
                    sentenceOwner = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
                    sentenceRepositoryID = repository.map { ObjectIdentifier($0) }
                }
                if sentenceVisit == nil, sentenceReaderAuthorityCurrent() { sentenceVisit = UUID() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                practiceBuildGeneration = UUID()
                retireSentenceExplanation()
                retireWordLookup()
            }
            .onChange(of: scenePhase) { _, phase in
                practiceBuildGeneration = UUID()
                retireSentenceExplanation()
                retireWordLookup()
                if phase == .active, sentenceReaderAuthorityCurrent() { sentenceVisit = UUID() }
            }
            .onChange(of: renderedOrigin) { _, owner in
                if owner != sentenceOwner {
                    practiceBuildGeneration = UUID()
                    retireSentenceExplanation()
                    retireWordLookup()
                }
            }
            .onChange(of: renderedMountedOwner) { _, owner in
                // Unresolved authority hides the body without dropping unsaved
                // text. A positively different mounted owner retires it.
                if ReaderPrivateText.shouldDiscard(owner: privateTextOwner, currentOwner: owner) {
                    selectedPreset = 0
                    updateSentenceReaderText(readerSamplePassages[0].1)
                    importError = nil
                    libraryError = nil
                }
            }
            .onChange(of: renderedRepository.map { ObjectIdentifier($0) }) { _, id in
                if id != sentenceRepositoryID {
                    practiceBuildGeneration = UUID()
                    retireSentenceExplanation()
                    retireWordLookup()
                }
            }
            .sheet(item: $lookupTarget, onDismiss: retireWordLookup) { target in
                if let source = lookupSource, wordLookupCurrent(source) {
                    QuickLookupSheetView(query: target.word, readerMode: source.mode,
                        readerParentCurrent: { wordLookupCurrent(source) }, readerExpectedOwner: source.owner.owner) { _ in }
                        .id(source.generation)
                } else {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                }
            }
            .sheet(item: $sentenceRequest) { request in
                SentenceExplainerSheet(sentenceText: request.sentence, readerMode: request.mode,
                    readerRequest: request, parentCurrent: { sentenceExplanationCurrent(request) }) {
                    if sentenceRequest?.id == request.id { sentenceRequest = nil }
                }
                .id(request.id)
            }
            .fullScreenCover(isPresented: $showGradedReader, onDismiss: { gradedLaunchReceipt = nil }) {
                if let receipt = gradedLaunchReceipt {
                    GradedReaderView(launchReceipt: receipt).id(receipt.id)
                } else {
                    VStack {
                        ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                            systemImage: "exclamationmark.triangle")
                        Button(AppLanguage.localized("Close")) { showGradedReader = false }
                            .buttonStyle(.adaptiveBordered)
                    }
                }
            }
            .fullScreenCover(item: $practiceReceipt) { receipt in
                WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .onDisappear {
                practiceBuildGeneration = UUID()
                sentenceReaderVisible = false
                retireSentenceExplanation()
                retireWordLookup()
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.plainText, .text, .utf8PlainText, UTType.pdf, UTType(filenameExtension: "epub")].compactMap { $0 }) { result in
                guard let visit = importVisit, !importing else { return }
                importVisit = nil
                guard visit == sentenceVisit, sentenceReaderAuthorityCurrent() else { return }
                importError = nil
                guard let url = try? result.get() else { return }
                importing = true
                Task { @MainActor in
                    defer { importing = false }
                    do {
                        let content = try await Task.detached(priority: .userInitiated) {
                            let accessed = url.startAccessingSecurityScopedResource()
                            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                            return try DocumentTextExtractor.extractText(from: url)
                        }.value
                        try Task.checkCancellation()
                        try Self.persistImport(in: modelContext.container, title: url.lastPathComponent,
                                               format: url.pathExtension.lowercased(), content: content) {
                            visit == sentenceVisit && sentenceReaderAuthorityCurrent()
                        }
                        guard visit == sentenceVisit, sentenceReaderAuthorityCurrent(),
                              let owner = sentenceOwner?.owner else { return }
                        updateSentenceReaderText(content, privateOwner: owner)
                    } catch {
                        if visit == sentenceVisit, sentenceReaderAuthorityCurrent() {
                            importError = String(localized: "Could not confirm the import. Check your library.")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private func libraryAction(_ row: ReaderLibraryRowSnapshot, owner: WordGameLaunchOrigin,
                               visit: UUID, deleting: Bool) {
        let capturedContext = modelContext
        func current() -> Bool {
            visit == sentenceVisit && owner == sentenceOwner && sentenceReaderAuthorityCurrent() &&
            ObjectIdentifier(modelContext) == ObjectIdentifier(capturedContext) &&
            owner.isCurrent(settings: settings, context: capturedContext, origin: wordGameOrigin)
        }
        guard current() else { return }
        libraryError = nil
        do {
            if deleting {
                try ReaderLibraryStorage.delete(row, in: capturedContext.container, current: current)
                // @Query refreshes from persistence; do not publish an optimistic list.
                if current(), activeLibraryRowID == row.persistentID {
                    activeLibraryRowID = nil
                    updateSentenceReaderText(readerSamplePassages[0].1)
                }
            } else {
                let body = try ReaderLibraryStorage.read(row, in: capturedContext.container, current: current)
                guard current() else { return }
                updateSentenceReaderText(body, privateOwner: owner.owner) // durable row read; no recency mutation
                activeLibraryRowID = row.persistentID
            }
        } catch {
            if current() {
                libraryError = AppLanguage.localized("Could not confirm the library change. Reopen Reader.")
            }
        }
    }

    @MainActor
    static func persistImport(in container: ModelContainer, id: String = UUID().uuidString, title: String,
                              format: String, content: String, current: () -> Bool) throws {
        guard current() else { throw CancellationError() }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        var query = FetchDescriptor<ReaderDocumentRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 2
        guard try writer.fetch(query).isEmpty else { throw ReaderDocumentError.invalidFormat }
        writer.insert(ReaderDocumentRecord(id: id, title: title, format: format, bodyText: content))
        guard current() else { throw CancellationError() }
        try writer.save()
        let reader = ModelContext(container)
        let rows = try reader.fetch(query)
        guard rows.count == 1, let row = rows.first, row.title.utf8.elementsEqual(title.utf8),
              row.format == format, row.bodyText.utf8.elementsEqual(content.utf8), row.scrollOffset == 0,
              current() else { throw ReaderDocumentError.cannotReadFile }
    }

    // Synchronous changes retire old rendered controls even across A→B→A.
    // A new explicit tap in this same visible Reader may use the new direction/text.
    @MainActor
    private func editSentenceReaderText(_ value: String) {
        guard sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
              let owner = sentenceOwner?.owner else { return }
        updateSentenceReaderText(value, privateOwner: owner)
    }

    private func updateSentenceReaderText(_ value: String, privateOwner: WordGameMountedOwner? = nil) {
        if !sourceText.utf8.elementsEqual(value.utf8) || privateTextOwner != privateOwner {
            activeLibraryRowID = nil
            practiceBuildGeneration = UUID() // text A→B→A must not revive a previous draft
            rotateSentenceExplanation()
            retireWordLookup()
        }
        privateTextOwner = privateOwner
        sourceText = value
    }

    @MainActor
    private func wordLookupCurrent(_ source: ReaderWordLookupSource) -> Bool {
        sentenceReaderAuthorityCurrent() && sentenceOwner == source.owner && lookupTarget != nil &&
            !showGradedReader && practiceReceipt == nil && !showFileImporter && !importing && sentenceRequest == nil &&
            source.matches(owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
                repositoryID: repository.map { ObjectIdentifier($0) }, text: text, mode: readerMode,
                generation: lookupGeneration, sourceVisit: sentenceVisit,
                foreground: scenePhase == .active && UIApplication.shared.applicationState == .active)
    }

    private func retireWordLookup() {
        lookupGeneration = UUID()
        lookupSource = nil
        lookupTarget = nil
    }

    private func updateSentenceReaderMode(_ value: DictionaryMode) {
        if readerMode != value {
            practiceBuildGeneration = UUID()
            retireWordLookup()
            if sentenceVisit != nil { sentenceVisit = UUID() }
            sentenceRequest = nil
        }
        readerMode = value
    }

    private func rotateSentenceExplanation() {
        if sentenceVisit != nil { sentenceVisit = UUID() }
        sentenceRequest = nil
    }

    @MainActor
    private func sentenceReaderAuthorityCurrent() -> Bool {
        sentenceReaderVisible && scenePhase == .active && sentenceOwner != nil &&
            sentenceOwner?.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin) == true &&
            sentenceRepositoryID != nil && repository.map { ObjectIdentifier($0) } == sentenceRepositoryID
    }

    private func retireSentenceExplanation() {
        sentenceVisit = nil
        sentenceRequest = nil
    }

    @MainActor
    private func sentenceExplanationCurrent(_ request: SentenceExplanationRequest) -> Bool {
        sentenceReaderAuthorityCurrent() && sentenceRequest?.id == request.id &&
            lookupTarget == nil && !showGradedReader && practiceReceipt == nil && !showFileImporter &&
            request.matches(owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
                visit: sentenceVisit, readerText: text, mode: readerMode,
                repositoryID: repository.map { ObjectIdentifier($0) })
    }

    @MainActor
    private func readerPracticePresentationCurrent() -> Bool {
        sentenceReaderAuthorityCurrent() && UIApplication.shared.applicationState == .active &&
        lookupTarget == nil && sentenceRequest == nil && !showGradedReader && !showFileImporter && !importing
    }

    /// Resolve only exact, unique, base-language hits for the existing owned Reader
    /// practice route. No bulk favorites/cards are inserted from Reader text.
    @MainActor
    private func buildDeckFromUnknownWords(launchOrigin: WordGameLaunchOrigin,
                                            renderedText: String, renderedMode: DictionaryMode,
                                            renderedRepository: DictionaryRepository, generation: UUID,
                                            sourceVisit: UUID) async {
        guard !isBuildingDeck else { return }
        let mode = renderedMode
        let scope = ReaderPracticeBuildScope(generation: generation, sourceVisit: sourceVisit, owner: launchOrigin,
            repositoryID: ObjectIdentifier(renderedRepository), text: renderedText, mode: mode)
        func currentPractice() -> Bool {
            scope.matches(generation: practiceBuildGeneration, sourceVisit: sentenceVisit,
                owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
                repositoryID: repository.map({ ObjectIdentifier($0) }), text: text, mode: readerMode,
                visible: readerPracticePresentationCurrent() && sentenceOwner == launchOrigin,
                pendingReceipt: practiceReceipt != nil, cancelled: Task.isCancelled)
        }
        guard currentPractice() else { return }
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

        var seenIds = Set<Int64>()
        var readerIdentities: [WordGameReaderLookupIdentity] = []
        var readerLookupUnresolved = false
        for tok in unknownTokens.prefix(60) where readerIdentities.count < 20 {
            let searchResult = try? await renderedRepository.search(query: tok, mode: mode, limit: 2)
            guard currentPractice() else { return }
            guard let outcome = searchResult else {
                readerLookupUnresolved = true
                continue
            }
            if outcome.results.isEmpty { continue }
            // Never turn a top-ranked prefix, stem, homograph or partner-side
            // lookup into a new stored base-language identity.
            guard outcome.matchType == .direct, outcome.results.count == 1,
                  let hit = outcome.results.first,
                  TextNormalizer.searchKey(hit.headword) == TextNormalizer.searchKey(tok) else {
                readerLookupUnresolved = true
                continue
            }
            let identity = WordGameReaderLookupIdentity(entryID: hit.id, language: hit.language,
                                                        headword: hit.headword, preview: hit.preview)
            guard identity.isValid(in: mode) else {
                readerLookupUnresolved = true
                continue
            }
            if seenIds.insert(hit.id).inserted { readerIdentities.append(identity) }
        }
        guard currentPractice() else { return }
        if let batch = WordGameReaderBatch(mode: mode, repositoryID: ObjectIdentifier(renderedRepository), entries: readerIdentities),
           let receipt = launchOrigin.readerReceipt(batch) {
            deckStatus = nil
            practiceReceipt = receipt
            return
        }
        deckStatus = AppLanguage.localized(readerLookupUnresolved || !readerIdentities.isEmpty
            ? "Could not load this practice round" : "No new dictionary words found in this text.")
    }

}

struct BookProseTextView: UIViewRepresentable {
    let rawText: String
    var spanStart: Int? = nil
    var spanEnd: Int? = nil
    var fontScale: CGFloat = 1.0
    @ScaledMetric(relativeTo: .body) private var proseSize: CGFloat = 18
    let onTokenTap: (Int, String) -> Void

    private static let tokenIndexKey = NSAttributedString.Key("ReaderTokenIndex")

    func makeCoordinator() -> Coordinator {
        Coordinator(onTokenTap: onTokenTap)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isScrollEnabled = false
        tv.isSelectable = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        tv.addGestureRecognizer(singleTap)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        tv.addGestureRecognizer(doubleTap)

        // UIKit does not make the single-tap recognizer wait for the double-tap
        // recognizer by default. Without this, one double tap fires three callbacks
        // (two single taps + the double tap) and launches two lookup tasks.
        singleTap.require(toFail: doubleTap)

        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTokenTap = onTokenTap
        let (attributed, tokens) = buildAttributedText()
        context.coordinator.tokens = tokens
        uiView.attributedText = attributed
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    private func buildAttributedText() -> (NSAttributedString, [String]) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 8
        paragraph.paragraphSpacing = 10

        let baseDescriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body)
        let serifDescriptor = baseDescriptor.withDesign(.serif) ?? baseDescriptor
        let font = UIFont(descriptor: serifDescriptor, size: proseSize * fontScale)

        let result = NSMutableAttributedString(
            string: rawText,
            attributes: [
                .font: font,
                .foregroundColor: UIColor(AppTheme.textPrimary),
                .paragraphStyle: paragraph,
            ]
        )

        var tokens: [String] = []
        if let regex = try? NSRegularExpression(pattern: "\\S+") {
            let nsText = rawText as NSString
            let matches = regex.matches(in: rawText, range: NSRange(location: 0, length: nsText.length))
            for (idx, match) in matches.enumerated() {
                let tok = nsText.substring(with: match.range)
                tokens.append(tok)
                result.addAttribute(Self.tokenIndexKey, value: idx, range: match.range)

                let inSpan: Bool = {
                    guard let s = spanStart else { return false }
                    guard let e = spanEnd else { return idx == s }
                    return idx >= min(s, e) && idx <= max(s, e)
                }()

                if inSpan {
                    result.addAttribute(.backgroundColor, value: UIColor(AppTheme.accent).withAlphaComponent(0.25), range: match.range)
                }
            }
        }
        return (result, tokens)
    }

    @MainActor
    final class Coordinator: NSObject {
        var onTokenTap: (Int, String) -> Void
        var tokens: [String] = []

        init(onTokenTap: @escaping (Int, String) -> Void) {
            self.onTokenTap = onTokenTap
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = recognizer.view as? UITextView else { return }
            let location = recognizer.location(in: tv)
            let layoutManager = tv.layoutManager
            var pos = location
            pos.x -= tv.textContainerInset.left
            pos.y -= tv.textContainerInset.top
            let glyph = layoutManager.glyphIndex(for: pos, in: tv.textContainer)
            guard glyph < layoutManager.numberOfGlyphs,
                  layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                             in: tv.textContainer).contains(pos) else { return }
            let charIndex = layoutManager.characterIndex(
                for: pos,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            guard charIndex < tv.attributedText.length else { return }
            if let idx = tv.attributedText.attribute(BookProseTextView.tokenIndexKey, at: charIndex, effectiveRange: nil) as? Int,
               idx >= 0, idx < tokens.count {
                onTokenTap(idx, tokens[idx])
            }
        }
    }
}
