import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let readerSamplePassages: [(String, String)] = [
    ("A1 Café", "Salom! Men bugun choy va non istayman. Rahmat, bu juda mazali. Good morning, can I have tea and fresh bread please?"),
    ("A2 Travel", "Imrӯz man ba bozor va ba istgoh meravam. Kitob dar xona ast. Today I take the bus to the station and meet my friend."),
    ("B1 News", "Сегодня утром в городе открылась новая библиотека и современный центр обучения языкам для всех возрастов."),
]

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \ReaderDocumentRecord.updatedAt, order: .reverse) private var documents: [ReaderDocumentRecord]

    @State private var selectedPreset = 0
    @State private var text = readerSamplePassages[0].1
    @State private var lookupTarget: ReadingTarget?
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var practiceReceipt: WordGameLaunchReceipt?
    @State private var practiceBuildGeneration = UUID()
    @State private var showGradedReader = false
    @State private var sentenceRequest: SentenceExplanationRequest?
    @State private var sentenceVisit: UUID?
    @State private var sentenceReaderVisible = false
    @State private var sentenceOwnerLatched = false
    @State private var sentenceOwner: WordGameLaunchOrigin?
    @State private var sentenceRepositoryID: ObjectIdentifier?
    @State private var deckStatus: String?
    @State private var importError: String?
    @State private var isBuildingDeck = false
    @State private var showFileImporter = false
    @State private var importVisit: UUID?
    @State private var importing = false
    @State private var readerMode: DictionaryMode = .tjEn
    @State private var readerModeInitialized = false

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

                    if !documents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(documents) { doc in
                                    HStack(spacing: 6) {
                                        Button {
                                            updateSentenceReaderText(doc.bodyText)
                                            doc.updatedAt = .now
                                            try? modelContext.save()
                                        } label: {
                                            Label(doc.title, systemImage: "doc.text")
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.65)
                                        }
                                        .buttonStyle(.adaptivePlain)

                                        Button {
                                            modelContext.delete(doc)
                                            try? modelContext.save()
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
                            Text(AppLanguage.localized("Paste any text, tap words to save & learn"))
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
                                    rotateSentenceExplanation()
                                    lookupTarget = ReadingTarget(word: q)
                                }
                            }
                        )
                        .padding(20)
                    }

                    TextEditor(text: Binding(get: { text }, set: updateSentenceReaderText))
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
                        rotateSentenceExplanation()
                        showGradedReader = true
                    } label: {
                        Label("Browse Graded Readers (i+1)", systemImage: "books.vertical")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)

                    Button {
                        guard let renderedOrigin, practiceReceipt == nil, !isBuildingDeck,
                              renderedGeneration == practiceBuildGeneration,
                              renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin),
                              text == renderedText, readerMode == renderedReaderMode else { return }
                        guard let renderedRepository, renderedOrigin.mode == renderedReaderMode,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository) else {
                            deckStatus = AppLanguage.localized("Could not load this practice round")
                            return
                        }
                        rotateSentenceExplanation()
                        let generation = UUID()
                        practiceBuildGeneration = generation
                        Task {
                            await buildDeckFromUnknownWords(practice: true, launchOrigin: renderedOrigin,
                                                            renderedText: renderedText, renderedMode: renderedReaderMode,
                                                            renderedRepository: renderedRepository, generation: generation)
                        }
                    } label: {
                        Label(AppLanguage.localized("Practice unknown words"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(isBuildingDeck)

                    Button {
                        Task { await buildDeckFromUnknownWords() }
                    } label: {
                        Label(
                            isBuildingDeck ? AppLanguage.localized("Building deck…") : AppLanguage.localized("Build Study Deck from Unknown Words"),
                            systemImage: "rectangle.stack.badge.plus"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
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
            .onChange(of: scenePhase) { _, phase in
                retireSentenceExplanation()
                if phase == .active, sentenceReaderAuthorityCurrent() { sentenceVisit = UUID() }
            }
            .onChange(of: renderedOrigin) { _, owner in
                if owner != sentenceOwner { retireSentenceExplanation() }
            }
            .onChange(of: renderedRepository.map { ObjectIdentifier($0) }) { _, id in
                if id != sentenceRepositoryID { retireSentenceExplanation() }
            }
            .sheet(item: $lookupTarget) { target in
                QuickLookupSheetView(query: target.word, readerMode: readerMode) { _ in }
            }
            .sheet(item: $sentenceRequest) { request in
                SentenceExplainerSheet(sentenceText: request.sentence, readerMode: request.mode,
                    readerRequest: request, parentCurrent: { sentenceExplanationCurrent(request) }) {
                    if sentenceRequest?.id == request.id { sentenceRequest = nil }
                }
                .id(request.id)
            }
            .fullScreenCover(isPresented: $showGradedReader) {
                GradedReaderView()
            }
            .fullScreenCover(item: $practiceReceipt) { receipt in
                WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .onDisappear {
                practiceBuildGeneration = UUID()
                sentenceReaderVisible = false
                retireSentenceExplanation()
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
                            guard url.startAccessingSecurityScopedResource() else {
                                throw ReaderDocumentError.cannotReadFile
                            }
                            defer { url.stopAccessingSecurityScopedResource() }
                            return try DocumentTextExtractor.extractText(from: url)
                        }.value
                        try Task.checkCancellation()
                        try Self.persistImport(in: modelContext.container, title: url.lastPathComponent,
                                               format: url.pathExtension.lowercased(), content: content) {
                            visit == sentenceVisit && sentenceReaderAuthorityCurrent()
                        }
                        updateSentenceReaderText(content)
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
    private func updateSentenceReaderText(_ value: String) {
        if !text.utf8.elementsEqual(value.utf8) {
            rotateSentenceExplanation()
        }
        text = value
    }

    private func updateSentenceReaderMode(_ value: DictionaryMode) {
        if readerMode != value {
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

    /// Resolves every unknown token against the dictionary and queues up to 20 matches as flashcards.
    @MainActor
    private func buildDeckFromUnknownWords(practice: Bool = false, launchOrigin: WordGameLaunchOrigin? = nil,
                                           renderedText: String? = nil, renderedMode: DictionaryMode? = nil,
                                           renderedRepository: DictionaryRepository? = nil, generation: UUID? = nil) async {
        guard !isBuildingDeck else { return }
        let originalText = renderedText ?? text
        let mode = renderedMode ?? readerMode
        func currentPractice() -> Bool {
            guard practice else { return true }
            guard let launchOrigin, let renderedRepository, let generation, practiceReceipt == nil else { return false }
            return generation == practiceBuildGeneration && launchOrigin.mode == mode
                && repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                && launchOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin)
                && originalText == text && mode == readerMode && !Task.isCancelled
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

        var added = 0
        var seenIds = Set<Int64>()
        var readerIdentities: [WordGameReaderLookupIdentity] = []
        var readerLookupUnresolved = false
        for tok in unknownTokens.prefix(60) where added < 20 {
            let lookupRepository = practice ? renderedRepository : repository
            let searchResult = try? await lookupRepository?.search(query: tok, mode: mode, limit: practice ? 2 : 1)
            guard currentPractice() else { return }
            if practice {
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
                if seenIds.insert(hit.id).inserted {
                    readerIdentities.append(identity)
                    added += 1
                }
                continue
            }
            guard let outcome = searchResult,
                  outcome.matchType == .direct || outcome.matchType == .stem,
                  let hit = outcome.results.first,
                  seenIds.insert(hit.id).inserted else { continue }
            guard text == originalText, readerMode == mode, !Task.isCancelled else { return }
            insertWord(id: hit.id, lang: hit.language.rawValue, headword: hit.headword, preview: hit.preview)
            added += 1
        }
        guard text == originalText, readerMode == mode, !Task.isCancelled else { return }
        if practice {
            guard currentPractice(), let launchOrigin, let renderedRepository else { return }
            if let batch = WordGameReaderBatch(mode: mode, repositoryID: ObjectIdentifier(renderedRepository), entries: readerIdentities),
               let receipt = launchOrigin.readerReceipt(batch) {
                deckStatus = nil
                practiceReceipt = receipt
                return
            }
            // No proven candidates; never save through the unrelated mounted context.
            deckStatus = AppLanguage.localized(readerLookupUnresolved || !readerIdentities.isEmpty
                ? "Could not load this practice round" : "No new dictionary words found in this text.")
            return
        }
        try? modelContext.save()
        deckStatus = added == 0
            ? AppLanguage.localized("No new dictionary words found in this text.")
            : "\(added) \(AppLanguage.localized("words added to your study deck."))"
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
