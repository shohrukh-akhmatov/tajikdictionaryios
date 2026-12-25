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
    var sourceLanguage: Language? = nil

    func matches(owner: WordGameLaunchOrigin?, repositoryID: ObjectIdentifier?, text: String,
                 mode: DictionaryMode, generation: UUID, sourceVisit: UUID?, foreground: Bool,
                 sourceLanguage: Language? = nil) -> Bool {
        foreground && sourceVisit == self.sourceVisit && owner == self.owner && repositoryID == self.repositoryID &&
            text.utf8.elementsEqual(self.text.utf8) && mode == self.mode && generation == self.generation &&
            self.sourceLanguage == sourceLanguage
    }
}

/// A root cover is already an explicit owner-bound launch. The child may
/// validate its original receipt at first mount, never replace it with a
/// newly sampled learner. Legacy local Reader launches have no root receipt.
enum ReaderMountAdmission {
    static func owner(expected: WordGameLaunchOrigin?, observed: WordGameLaunchOrigin?,
                      initialMode: DictionaryMode?, expectedDictionaryActivation: UUID?,
                      observedDictionaryMode: DictionaryMode,
                      observedDictionaryActivation: UUID) -> WordGameLaunchOrigin? {
        guard let observed else { return nil }
        guard let expected else {
            return expectedDictionaryActivation == nil ? observed : nil
        }
        guard observed == expected, let initialMode else { return nil }
        if let expectedDictionaryActivation {
            guard observedDictionaryActivation == expectedDictionaryActivation,
                  initialMode == observedDictionaryMode else { return nil }
        } else {
            guard initialMode == expected.mode else { return nil }
        }
        return expected
    }

    static func stillCurrent(latched: WordGameLaunchOrigin?, expected: WordGameLaunchOrigin?,
                             observed: WordGameLaunchOrigin?, initialMode: DictionaryMode?,
                             expectedDictionaryActivation: UUID?, observedDictionaryMode: DictionaryMode,
                             observedDictionaryActivation: UUID) -> Bool {
        guard let latched else { return false }
        return owner(expected: expected, observed: observed, initialMode: initialMode,
            expectedDictionaryActivation: expectedDictionaryActivation,
            observedDictionaryMode: observedDictionaryMode,
            observedDictionaryActivation: observedDictionaryActivation) == latched
    }
}

enum ReaderForegroundVisitAdmission {
    static func reconcile(_ existing: UUID?, visible: Bool, foreground: Bool,
                          authorityCurrent: Bool, routeRetired: Bool) -> UUID? {
        guard visible, foreground, authorityCurrent, !routeRetired else { return nil }
        return existing ?? UUID()
    }

    /// A missing observation is uncertain, not a new owner. A positively
    /// different physical receipt/repository permanently retires this route.
    static func positivelyReplaced<T: Equatable>(original: T?, observed: T?) -> Bool {
        guard let original, let observed else { return false }
        return original != observed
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

enum ReaderRawInputBudget {
    static let maximumBytes = 4_000

    static func admits<S: StringProtocol>(_ raw: S) -> Bool {
        raw.utf8.prefix(maximumBytes + 1).count <= maximumBytes
    }

    static func hasNonWhitespace(_ text: String) -> Bool {
        text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    enum Sentence: Equatable { case admitted(String), oversized, empty }

    /// Find the first complete sentence without materializing all other segments.
    static func firstSentence(in text: String) -> Sentence {
        let separators = CharacterSet(charactersIn: ".!?\n")
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        func segment(until end: String.Index) -> Sentence {
            let slice = scalars[start..<end]
            var bytes = 0
            for scalar in slice {
                let value = scalar.value
                bytes += value <= 0x7F ? 1 : value <= 0x7FF ? 2 : value <= 0xFFFF ? 3 : 4
                if bytes > maximumBytes { return .oversized }
            }
            let raw = String(slice)
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? .empty : .admitted(clean)
        }
        var index = start
        var segmentBytes = 0
        while index != scalars.endIndex {
            let scalar = scalars[index]
            if separators.contains(scalar) {
                let value = segment(until: index)
                if value != .empty { return value }
                start = scalars.index(after: index)
                segmentBytes = 0
            } else {
                let value = scalar.value
                segmentBytes += value <= 0x7F ? 1 : value <= 0x7FF ? 2 : value <= 0xFFFF ? 3 : 4
                if segmentBytes > maximumBytes { return .oversized }
            }
            scalars.formIndex(after: &index)
        }
        let value = segment(until: scalars.endIndex)
        if value != .empty { return value }
        let fallback = text.prefix(120)
        guard admits(fallback) else { return .oversized }
        let clean = String(fallback)
        return hasNonWhitespace(clean) ? .admitted(clean) : .empty
    }

    static func boundedToken(in text: NSString, range: NSRange) -> String? {
        guard range.length <= maximumBytes else { return nil }
        let word = text.substring(with: range)
        return admits(word) ? word : nil
    }

    static func tokenMatches(prose: String, index: Int, raw: String) -> Bool {
        guard index >= 0, admits(raw), let regex = try? NSRegularExpression(pattern: "\\S+") else { return false }
        let text = prose as NSString
        var ordinal = 0
        var matches = false
        regex.enumerateMatches(in: prose, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard let match else { return }
            if ordinal == index {
                matches = boundedToken(in: text, range: match.range)?.utf8.elementsEqual(raw.utf8) == true
                stop.pointee = true
            }
            ordinal += 1
        }
        return matches
    }
}

/// A passage supplies candidate words, not learner knowledge evidence. Preserve
/// distinct spellings rather than collapsing dictionary normalization aliases.
enum ReaderPracticeTokens {
    static func sameSpelling(_ lhs: String, _ rhs: String) -> Bool {
        lhs.lowercased() == rhs.lowercased()
    }

    struct Selection: Sendable {
        let candidates: [String]
        let oversizedUnresolved: Bool
    }

    static func candidates(in text: String) -> [String] { selection(in: text).candidates }

    static func selection(in text: String) -> Selection {
        var seen = Set<String>()
        var result: [String] = []
        var oversized = false
        var index = text.startIndex
        while index != text.endIndex, result.count < 60 {
            if text[index].isWhitespace {
                text.formIndex(after: &index)
                continue
            }
            let start = index
            repeat { text.formIndex(after: &index) }
            while index != text.endIndex && !text[index].isWhitespace
            let raw = text[start..<index]
            guard ReaderRawInputBudget.admits(raw) else { oversized = true; continue }
            let clean = String(raw).trimmingCharacters(in: .punctuationCharacters)
            guard clean.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
                  seen.insert(clean.lowercased()).inserted else { continue }
            result.append(clean)
        }
        return Selection(candidates: result, oversizedUnresolved: oversized)
    }
}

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

    func matchesSnapshot(_ other: ReaderLibraryRowSnapshot) -> Bool {
        persistentID == other.persistentID && id.utf8.elementsEqual(other.id.utf8) &&
        title.utf8.elementsEqual(other.title.utf8) && format.utf8.elementsEqual(other.format.utf8) &&
        body.utf8.elementsEqual(other.body.utf8) && scrollOffset == other.scrollOffset &&
        totalTokens == other.totalTokens && knownTokens == other.knownTokens && updatedAt == other.updatedAt
    }

    @MainActor
    func matches(_ row: ReaderDocumentRecord) -> Bool {
        row.persistentModelID == persistentID && id.utf8.elementsEqual(row.id.utf8) &&
        title.utf8.elementsEqual(row.title.utf8) && format.utf8.elementsEqual(row.format.utf8) &&
        body.utf8.elementsEqual(row.bodyText.utf8) && scrollOffset == row.scrollOffset &&
        totalTokens == row.totalTokens && knownTokens == row.knownTokens && updatedAt == row.updatedAt
    }
}

/// Scalar count and a bounded deterministic page; failed rows are not deleted
/// or silently skipped. Count and fetch share a clean context, not a promised
/// transactional snapshot across independent writers.
struct ReaderLibraryPagePlan: Equatable {
    static let size = 12
    let count: Int
    let offset: Int

    init?(count: Int, requestedOffset: Int) {
        guard count >= 0, requestedOffset >= 0 else { return nil }
        self.count = count
        let last = count == 0 ? 0 : ((count - 1) / Self.size) * Self.size
        offset = min((requestedOffset / Self.size) * Self.size, last)
    }

    var expectedRows: Int { min(Self.size, count - offset) }
    var previous: Int? { offset > 0 ? offset - Self.size : nil }
    var next: Int? { count - offset > Self.size ? offset + Self.size : nil }
}

struct ReaderLibraryPageRead {
    let plan: ReaderLibraryPagePlan?
    let rows: [ReaderLibraryRowSnapshot]?
}

struct ReaderLibraryPageReceipt {
    let revision: UUID
    let libraryVisit: UUID
    let owner: WordGameLaunchOrigin
    let contextID: ObjectIdentifier
    let read: ReaderLibraryPageRead
}

enum ReaderLibraryStorage {
    @MainActor
    static func page(in container: ModelContainer, requestedOffset: Int,
                     current: () -> Bool) -> ReaderLibraryPageRead? {
        guard current(), requestedOffset >= 0 else { return nil }
        let reader = ModelContext(container)
        reader.autosaveEnabled = false
        let count: Int
        do {
            count = try reader.fetchCount(FetchDescriptor<ReaderDocumentRecord>())
        } catch {
            return current() ? ReaderLibraryPageRead(plan: nil, rows: nil) : nil
        }
        guard current(), let plan = ReaderLibraryPagePlan(count: count, requestedOffset: requestedOffset)
        else { return nil }
        if plan.expectedRows == 0 { return ReaderLibraryPageRead(plan: plan, rows: []) }
        var descriptor = FetchDescriptor<ReaderDocumentRecord>(sortBy: [
            SortDescriptor(\ReaderDocumentRecord.updatedAt, order: .reverse),
            SortDescriptor(\ReaderDocumentRecord.id, order: .forward)
        ])
        descriptor.fetchLimit = ReaderLibraryPagePlan.size
        descriptor.fetchOffset = plan.offset
        do {
            let rows = try reader.fetch(descriptor)
            guard current() else { return nil }
            guard rows.count == plan.expectedRows,
                  rows.allSatisfy({ $0.modelContext === reader && !$0.isDeleted }),
                  Set(rows.map(\.persistentModelID)).count == rows.count,
                  rows.indices.allSatisfy({ index in
                      !rows[..<index].contains(where: { $0.id.utf8.elementsEqual(rows[index].id.utf8) })
                  }),
                  try reader.fetchCount(FetchDescriptor<ReaderDocumentRecord>()) == count else {
                return ReaderLibraryPageRead(plan: plan, rows: nil)
            }
            let snapshots = rows.map { ReaderLibraryRowSnapshot($0) }
            guard current() else { return nil }
            return ReaderLibraryPageRead(plan: plan, rows: snapshots)
        } catch {
            return current() ? ReaderLibraryPageRead(plan: plan, rows: nil) : nil
        }
    }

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
    let initialMode: DictionaryMode?
    let initialLaunchOwner: WordGameLaunchOrigin?
    let initialDictionaryActivation: UUID?

    init(initialMode: DictionaryMode? = nil, initialLaunchOwner: WordGameLaunchOrigin? = nil,
         initialDictionaryActivation: UUID? = nil) {
        self.initialMode = initialMode
        self.initialLaunchOwner = initialLaunchOwner
        self.initialDictionaryActivation = initialDictionaryActivation
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @State private var selectedPreset = ReaderSamplePreset.cafe
    @State private var sourceText = "" // exclusively private imported or edited text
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
    @State private var sentenceRouteRetired = false
    @State private var sentenceOwner: WordGameLaunchOrigin?
    @State private var sentenceRepositoryID: ObjectIdentifier?
    @State private var deckStatus: String?
    @State private var lookupNotice: String?
    @State private var importError: String?
    @State private var libraryError: String?
    @State private var libraryVisit: UUID?
    @State private var libraryRevision = UUID()
    @State private var libraryOffset = 0
    @State private var libraryPage: ReaderLibraryPageReceipt?
    @State private var activeLibraryRowID: PersistentIdentifier?
    @State private var isBuildingDeck = false
    @State private var showFileImporter = false
    @State private var importVisit: UUID?
    @State private var importing = false
    @State private var readerModeOverride: DictionaryMode?
    // On the first render, before onAppear, use the actual selected pair.
    private var readerMode: DictionaryMode {
        ReaderPairSelection.displayed(studyMode: sentenceOwner?.mode ?? settings.studyMode,
                                      initialMode: initialMode, localMode: readerModeOverride)
    }
    private var activeSample: ReaderSamplePreset { ReaderSamplePreset.resolved(selectedPreset, for: readerMode) }
    private var knownSourceLanguage: Language? { privateTextOwner == nil ? activeSample.language : nil }

    private func libraryPresentationCurrent(owner: WordGameLaunchOrigin, visit: UUID) -> Bool {
        guard visit == sentenceVisit, owner == sentenceOwner,
              UIApplication.shared.applicationState == .active, sentenceReaderAuthorityCurrent(),
              let mounted = WordGameLaunchOrigin.capture(settings: settings, context: modelContext,
                                                          origin: wordGameOrigin),
              owner.owner.profileID.utf8.elementsEqual(mounted.owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(owner.owner) else { return false }
        return true
    }

    // An old private body is hidden synchronously while the mounted owner is
    // unresolved or replaced; the owner observer separately clears stored UI state.
    private var text: String {
        guard let privateTextOwner else { return activeSample.text }
        let current = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        return ReaderPrivateText.visible(sourceText, owner: privateTextOwner, currentOwner: current,
            fallback: activeSample.text)
    }

    var body: some View {
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        let renderedMountedOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        let renderedText = text
        let renderedReaderMode = readerMode
        let renderedSourceLanguage = knownSourceLanguage
        let renderedRepository = repository
        let renderedGeneration = practiceBuildGeneration
        let renderedSentenceVisit = sentenceVisit
        let renderedLibraryRevision = libraryRevision
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("Sample", selection: Binding(get: { activeSample }, set: { preset in
                            guard renderedReaderMode == readerMode, renderedGeneration == practiceBuildGeneration,
                                  ReaderSamplePreset.available(for: readerMode).contains(preset) else { return }
                            if let privateTextOwner {
                                guard renderedMountedOwner == privateTextOwner,
                                      WordGameMountedOwner.capture(settings: settings, context: modelContext,
                                                                  origin: wordGameOrigin) == privateTextOwner else { return }
                            }
                            resetReaderSample(preset)
                        })) {
                            ForEach(ReaderSamplePreset.available(for: renderedReaderMode), id: \.self) { preset in
                                Text(verbatim: preset.shortTitle).tag(preset)
                                    .accessibilityLabel("\(preset.level) \(preset.language.displayName)")
                            }
                        }
                        .pickerStyle(.segmented)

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

                    if let renderedOrigin, let renderedSentenceVisit,
                       libraryPresentationCurrent(owner: renderedOrigin, visit: renderedSentenceVisit) {
                        if let page = libraryPage, libraryPageCurrent(page, visit: renderedSentenceVisit) {
                            if let rows = page.read.rows, !rows.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(rows, id: \.persistentID) { row in
                                            HStack(spacing: 6) {
                                                Button {
                                                    libraryAction(row, page: page, visit: renderedSentenceVisit, deleting: false)
                                                } label: {
                                                    Label(row.title, systemImage: "doc.text")
                                                        .font(.caption.weight(.semibold))
                                                        .lineLimit(1)
                                                        .minimumScaleFactor(0.65)
                                                }
                                                .buttonStyle(.adaptivePlain)

                                                Button {
                                                    libraryAction(row, page: page, visit: renderedSentenceVisit, deleting: true)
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
                            if page.read.rows == nil {
                                Text(AppLanguage.localized("Saved data unavailable"))
                                    .font(.caption).foregroundStyle(AppTheme.textSecondary)
                            }
                            HStack {
                                if let previous = page.read.plan?.previous {
                                    Button(AppLanguage.localized("Previous")) {
                                        moveLibraryPage(page, visit: renderedSentenceVisit, offset: previous)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                                if let plan = page.read.plan, plan.count > 0 {
                                    Text(verbatim: "\(plan.offset / ReaderLibraryPagePlan.size + 1) / \((plan.count - 1) / ReaderLibraryPagePlan.size + 1)")
                                        .font(.caption)
                                }
                                if let next = page.read.plan?.next {
                                    Button(AppLanguage.localized("Next")) {
                                        moveLibraryPage(page, visit: renderedSentenceVisit, offset: next)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                                Spacer()
                                Button(AppLanguage.localized(page.read.rows == nil ? "Retry" : "Refresh")) {
                                    moveLibraryPage(page, visit: renderedSentenceVisit, offset: page.read.plan?.offset ?? libraryOffset)
                                }
                                .buttonStyle(.adaptiveBordered)
                            }
                        } else {
                            ProgressView()
                        }
                    } else if sentenceOwnerLatched, sentenceReaderVisible, scenePhase == .active,
                              UIApplication.shared.applicationState == .active {
                        Text(AppLanguage.localized("Saved data unavailable"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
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
                            tapScope: .init(owner: renderedOrigin, repositoryID: renderedRepository.map { ObjectIdentifier($0) },
                                visit: renderedSentenceVisit, generation: renderedGeneration, mode: renderedReaderMode,
                                sourceLanguage: renderedSourceLanguage),
                            onOversizedTokenTap: {
                                guard let renderedOrigin, let renderedRepository, let renderedSentenceVisit,
                                      renderedSentenceVisit == sentenceVisit, renderedOrigin == sentenceOwner,
                                      sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
                                      lookupTarget == nil, !showGradedReader, practiceReceipt == nil,
                                      !showFileImporter, !importing, sentenceRequest == nil,
                                      text.utf8.elementsEqual(renderedText.utf8), readerMode == renderedReaderMode,
                                      renderedSourceLanguage == knownSourceLanguage,
                                      repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                                else { return }
                                lookupNotice = AppLanguage.localized("Please check a shorter passage.")
                            },
                            onTokenTap: { index, tok in
                                guard ReaderRawInputBudget.admits(tok) else { return }
                                let q = tok.trimmingCharacters(in: .punctuationCharacters)
                                if !q.isEmpty {
                                    guard let renderedOrigin, let renderedRepository, let renderedSentenceVisit,
                                          renderedSentenceVisit == sentenceVisit, renderedOrigin == sentenceOwner,
                                          sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
                                          lookupTarget == nil, !showGradedReader, practiceReceipt == nil,
                                          !showFileImporter, !importing, sentenceRequest == nil,
                                          text.utf8.elementsEqual(renderedText.utf8),
                                          ReaderRawInputBudget.tokenMatches(prose: renderedText, index: index, raw: tok),
                                          readerMode == renderedReaderMode,
                                          renderedSourceLanguage == knownSourceLanguage,
                                          repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                                    else { return }
                                    lookupNotice = nil
                                    rotateSentenceExplanation()
                                    guard let lookupVisit = sentenceVisit else { return }
                                    let generation = UUID()
                                    lookupGeneration = generation
                                    lookupSource = ReaderWordLookupSource(owner: renderedOrigin,
                                        repositoryID: ObjectIdentifier(renderedRepository), text: renderedText,
                                        mode: renderedReaderMode, generation: generation, sourceVisit: lookupVisit,
                                        sourceLanguage: renderedSourceLanguage)
                                    lookupTarget = ReadingTarget(word: q)
                                }
                            }
                        )
                        .padding(20)
                    }

                    if let lookupNotice {
                        Text(lookupNotice).font(.caption).foregroundStyle(AppTheme.textSecondary)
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
                              renderedSourceLanguage == knownSourceLanguage,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository)
                        else { return }
                        let firstSentence: String
                        switch ReaderRawInputBudget.firstSentence(in: renderedText) {
                        case .admitted(let value): firstSentence = value
                        case .oversized:
                            lookupNotice = AppLanguage.localized("Please check a shorter passage.")
                            return
                        case .empty: return
                        }
                        lookupNotice = nil
                        sentenceRequest = .init(owner: renderedOrigin, readerVisit: renderedSentenceVisit,
                            readerText: renderedText, sentence: firstSentence, mode: renderedReaderMode,
                            repositoryID: ObjectIdentifier(renderedRepository), sourceLanguage: renderedSourceLanguage)
                    } label: {
                        Label("Break down first sentence", systemImage: "text.magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(!ReaderRawInputBudget.hasNonWhitespace(text) ||
                              renderedOrigin == nil || renderedRepository == nil || renderedSentenceVisit == nil)

                    Button {
                        guard let renderedOrigin, let renderedSentenceVisit, let renderedRepository,
                              renderedOrigin == sentenceOwner, renderedSentenceVisit == sentenceVisit,
                              renderedGeneration == practiceBuildGeneration,
                              sentenceReaderAuthorityCurrent(), UIApplication.shared.applicationState == .active,
                              lookupTarget == nil, sentenceRequest == nil, practiceReceipt == nil,
                              !showGradedReader, !showFileImporter, !importing,
                              repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(renderedRepository),
                              readerMode == renderedReaderMode, text.utf8.elementsEqual(renderedText.utf8),
                              ReaderPairSelection.canOpenGradedReader(readerMode: renderedReaderMode,
                                                                      studyMode: renderedOrigin.mode)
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
                    .disabled(renderedOrigin == nil || renderedSentenceVisit == nil || renderedRepository == nil ||
                              !ReaderPairSelection.canOpenGradedReader(readerMode: renderedReaderMode,
                                                                       studyMode: renderedOrigin?.mode))
                    if let studyMode = renderedOrigin?.mode,
                       !ReaderPairSelection.canOpenGradedReader(readerMode: renderedReaderMode, studyMode: studyMode) {
                        if studyMode.partner != .english {
                            Text(AppLanguage.localized("Choose an English study language first."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        } else {
                            Text(verbatim: "\(AppLanguage.localized("Choose your language pair")): \(studyMode.compactTitle)")
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        }
                    }

                    Button {
                        guard privateTextOwner != nil || ReaderSamplePreset.allowsPractice(activeSample, for: renderedReaderMode),
                              let renderedOrigin, let renderedSentenceVisit,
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
                            await buildDeckFromPassage(launchOrigin: renderedOrigin,
                                                            renderedText: renderedText, renderedMode: renderedReaderMode,
                                                            renderedRepository: renderedRepository, generation: generation,
                                                            sourceVisit: practiceVisit)
                        }
                    } label: {
                        Label(AppLanguage.localized("Practice"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(isBuildingDeck || renderedOrigin == nil || renderedSentenceVisit == nil ||
                              renderedRepository == nil || renderedOrigin?.mode != renderedReaderMode ||
                              (privateTextOwner == nil && !ReaderSamplePreset.allowsPractice(activeSample, for: renderedReaderMode)) ||
                              !ReaderRawInputBudget.hasNonWhitespace(renderedText))

                    if privateTextOwner == nil, !ReaderSamplePreset.allowsPractice(activeSample, for: renderedReaderMode),
                       let practiceSample = ReaderSamplePreset.practiceSample(for: renderedReaderMode) {
                        Text(verbatim: "\(AppLanguage.localized("Practice")): \(practiceSample.shortTitle)")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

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
            .task(id: renderedLibraryRevision) {
                loadLibraryPage(revision: renderedLibraryRevision)
            }
            .onAppear {
                sentenceReaderVisible = true
                if !sentenceOwnerLatched {
                    sentenceOwnerLatched = true
                    let observed = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
                    sentenceOwner = ReaderMountAdmission.owner(expected: initialLaunchOwner, observed: observed,
                        initialMode: initialMode, expectedDictionaryActivation: initialDictionaryActivation,
                        observedDictionaryMode: settings.mode, observedDictionaryActivation: settings.dictionaryModeActivation)
                    sentenceRepositoryID = sentenceOwner == nil ? nil : repository.map { ObjectIdentifier($0) }
                }
                if readerModeOverride == nil {
                    readerModeOverride = readerMode
                    selectedPreset = activeSample
                }
                resumeSentenceVisit()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retireReaderForeground()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { resumeSentenceVisit() }
                else { retireReaderForeground() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                resumeSentenceVisit()
            }
            .onChange(of: renderedOrigin) { _, owner in
                if owner != sentenceOwner {
                    if ReaderForegroundVisitAdmission.positivelyReplaced(original: sentenceOwner, observed: owner) {
                        sentenceRouteRetired = true
                    }
                    practiceBuildGeneration = UUID()
                    retireSentenceExplanation()
                    retireWordLookup()
                } else {
                    resumeSentenceVisit()
                }
            }
            .onChange(of: renderedMountedOwner) { _, owner in
                // Unresolved authority hides the body without dropping unsaved
                // text. A positively different mounted owner retires it.
                if ReaderPrivateText.shouldDiscard(owner: privateTextOwner, currentOwner: owner) {
                    resetReaderSample(ReaderSamplePreset.resolved(.cafe, for: readerMode))
                    importError = nil
                    libraryError = nil
                }
            }
            .onChange(of: renderedRepository.map { ObjectIdentifier($0) }) { _, id in
                if id != sentenceRepositoryID {
                    if ReaderForegroundVisitAdmission.positivelyReplaced(original: sentenceRepositoryID, observed: id) {
                        sentenceRouteRetired = true
                    }
                    practiceBuildGeneration = UUID()
                    retireSentenceExplanation()
                    retireWordLookup()
                } else {
                    resumeSentenceVisit()
                }
            }
            .sheet(item: $lookupTarget, onDismiss: retireWordLookup) { target in
                if let source = lookupSource, wordLookupCurrent(source) {
                    QuickLookupSheetView(query: target.word, readerMode: source.mode,
                        readerSourceLanguage: source.sourceLanguage, readerParentCurrent: { wordLookupCurrent(source) }, readerExpectedOwner: source.owner.owner) { _ in }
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
                        invalidateLibraryPage(reset: true)
                        updateSentenceReaderText(content, privateOwner: owner)
                    } catch {
                        if visit == sentenceVisit, sentenceReaderAuthorityCurrent() {
                            invalidateLibraryPage(reset: true)
                            importError = String(localized: "Could not confirm the import. Check your library.")
                        }
                    }
                }
            }
        }
    }

    private func invalidateLibraryPage(reset: Bool = false) {
        libraryPage = nil
        if reset { libraryOffset = 0 }
        libraryRevision = UUID()
    }

    private func libraryPageCurrent(_ page: ReaderLibraryPageReceipt, visit: UUID) -> Bool {
        libraryPresentationCurrent(owner: page.owner, visit: visit) &&
        libraryVisit == page.libraryVisit && libraryRevision == page.revision &&
        ObjectIdentifier(modelContext) == page.contextID && libraryPage?.revision == page.revision
    }

    private func moveLibraryPage(_ page: ReaderLibraryPageReceipt, visit: UUID, offset: Int) {
        guard libraryPageCurrent(page, visit: visit), offset >= 0 else { return }
        libraryOffset = offset
        invalidateLibraryPage()
    }

    @MainActor
    private func loadLibraryPage(revision: UUID) {
        guard revision == libraryRevision, let libraryVisit, let owner = sentenceOwner,
              let visit = sentenceVisit, libraryPresentationCurrent(owner: owner, visit: visit) else { return }
        let context = modelContext
        func current() -> Bool {
            !Task.isCancelled && libraryRevision == revision && self.libraryVisit == libraryVisit &&
            ObjectIdentifier(modelContext) == ObjectIdentifier(context) &&
            libraryPresentationCurrent(owner: owner, visit: visit)
        }
        guard let read = ReaderLibraryStorage.page(in: context.container, requestedOffset: libraryOffset, current: current),
              current() else { return }
        if let offset = read.plan?.offset { libraryOffset = offset }
        libraryPage = ReaderLibraryPageReceipt(revision: revision, libraryVisit: libraryVisit,
            owner: owner, contextID: ObjectIdentifier(context), read: read)
    }

    @MainActor
    private func libraryAction(_ row: ReaderLibraryRowSnapshot, page: ReaderLibraryPageReceipt,
                               visit: UUID, deleting: Bool) {
        let owner = page.owner
        let capturedContext = modelContext
        func current() -> Bool {
            libraryPageCurrent(page, visit: visit) &&
            ObjectIdentifier(modelContext) == ObjectIdentifier(capturedContext) &&
            owner.isCurrent(settings: settings, context: capturedContext, origin: wordGameOrigin)
        }
        guard current(), let rows = libraryPage?.read.rows,
              rows.contains(where: { $0.matchesSnapshot(row) }) else { return }
        libraryError = nil
        do {
            if deleting {
                try ReaderLibraryStorage.delete(row, in: capturedContext.container, current: current)
                if current() {
                    // Republish only a fresh bounded read, never an optimistic list.
                    invalidateLibraryPage()
                    if activeLibraryRowID == row.persistentID {
                        activeLibraryRowID = nil
                        resetReaderSample(ReaderSamplePreset.resolved(.cafe, for: readerMode))
                    }
                }
            } else {
                let body = try ReaderLibraryStorage.read(row, in: capturedContext.container, current: current)
                guard current() else { return }
                updateSentenceReaderText(body, privateOwner: owner.owner) // durable row read; no recency mutation
                activeLibraryRowID = row.persistentID
            }
        } catch {
            if current() {
                invalidateLibraryPage()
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

    private func resetReaderSample(_ preset: ReaderSamplePreset) {
        if selectedPreset != preset || privateTextOwner != nil || !sourceText.isEmpty {
            activeLibraryRowID = nil
            practiceBuildGeneration = UUID()
            rotateSentenceExplanation()
            retireWordLookup()
        }
        selectedPreset = preset
        sourceText = ""
        privateTextOwner = nil
    }

    private func updateSentenceReaderText(_ value: String, privateOwner: WordGameMountedOwner) {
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
                foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
                sourceLanguage: knownSourceLanguage)
    }

    private func retireWordLookup() {
        lookupGeneration = UUID()
        lookupNotice = nil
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
        readerModeOverride = value
        // A mode change switches only public samples; it must not overwrite
        // an opened library document or text the learner imported/edited.
        selectedPreset = ReaderSamplePreset.resolved(selectedPreset, for: value)
    }

    private func rotateSentenceExplanation() {
        if sentenceVisit != nil { sentenceVisit = UUID() }
        sentenceRequest = nil
    }

    @MainActor
    private func sentenceReaderAuthorityCurrent() -> Bool {
        guard !sentenceRouteRetired, sentenceReaderVisible, scenePhase == .active, sentenceRepositoryID != nil,
              repository.map({ ObjectIdentifier($0) }) == sentenceRepositoryID else { return false }
        // The root cover's rendering is not a synchronization boundary.
        // Every asynchronous lookup/import completion and private action must
        // reject even a dictionary-mode A→B→A change before view recomposition.
        guard let latched = sentenceOwner,
              let observed = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
              latched.owner.profileID.utf8.elementsEqual(observed.owner.profileID.utf8) else { return false }
        return ReaderMountAdmission.stillCurrent(latched: latched, expected: initialLaunchOwner,
            observed: observed, initialMode: initialMode, expectedDictionaryActivation: initialDictionaryActivation,
            observedDictionaryMode: settings.mode, observedDictionaryActivation: settings.dictionaryModeActivation)
    }

    private func resumeSentenceVisit() {
        sentenceVisit = ReaderForegroundVisitAdmission.reconcile(sentenceVisit,
            visible: sentenceReaderVisible,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
            authorityCurrent: sentenceReaderAuthorityCurrent(), routeRetired: sentenceRouteRetired)
        if sentenceVisit != nil, libraryVisit == nil {
            libraryVisit = UUID()
            invalidateLibraryPage()
        }
    }

    private func retireReaderForeground() {
        guard sentenceVisit != nil || sentenceRequest != nil || lookupTarget != nil || libraryVisit != nil else { return }
        practiceBuildGeneration = UUID()
        retireSentenceExplanation()
        retireWordLookup()
    }

    private func retireSentenceExplanation() {
        sentenceVisit = nil
        sentenceRequest = nil
        libraryVisit = nil
        invalidateLibraryPage()
    }

    @MainActor
    private func sentenceExplanationCurrent(_ request: SentenceExplanationRequest) -> Bool {
        sentenceReaderAuthorityCurrent() && sentenceRequest?.id == request.id &&
            lookupTarget == nil && !showGradedReader && practiceReceipt == nil && !showFileImporter &&
            request.matches(owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
                visit: sentenceVisit, readerText: text, mode: readerMode,
                repositoryID: repository.map { ObjectIdentifier($0) }, sourceLanguage: knownSourceLanguage)
    }

    @MainActor
    private func readerPracticePresentationCurrent() -> Bool {
        sentenceReaderAuthorityCurrent() && UIApplication.shared.applicationState == .active &&
        lookupTarget == nil && sentenceRequest == nil && !showGradedReader && !showFileImporter && !importing
    }

    /// Resolve only exact, unique, base-language hits for the existing owned Reader
    /// practice route. No bulk favorites/cards are inserted from Reader text.
    @MainActor
    private func buildDeckFromPassage(launchOrigin: WordGameLaunchOrigin,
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
        // Coverage and unknown-word classification require qualified progress
        // evidence; this route only offers actual dictionary-backed practice.
        let selection = await Task.detached(priority: .userInitiated) {
            ReaderPracticeTokens.selection(in: renderedText)
        }.value
        // Hold the existing single physical build slot until this scan returns;
        // a retired visit must not publish even a read-only result.
        guard currentPractice() else { return }
        guard !selection.oversizedUnresolved else {
            deckStatus = AppLanguage.localized("Please check a shorter passage.")
            return
        }
        let passageTokens = selection.candidates

        var seenIds = Set<Int64>()
        var readerIdentities: [WordGameReaderLookupIdentity] = []
        var readerLookupUnresolved = false
        for tok in passageTokens where readerIdentities.count < 20 {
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
                  ReaderPracticeTokens.sameSpelling(hit.headword, tok) else {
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
            ? "Could not load this practice round" : "Nothing to practice yet")
    }

}

/// Material Reader route/input changes retire pending delayed gestures;
/// ordinary rendering updates keep the exact same generation.
struct BookProseTapScope: Equatable {
    let owner: WordGameLaunchOrigin?
    let repositoryID: ObjectIdentifier?
    let visit: UUID?
    let generation: UUID
    let mode: DictionaryMode
    var sourceLanguage: Language? = nil
    var phraseGeneration: UUID? = nil
    var publicReadOnly = false
}

struct BookProseTapGeneration {
    private(set) var revision = UUID()
    private var scope: BookProseTapScope
    private var text: String
    private var fontScale: CGFloat
    private var proseSize: CGFloat

    init(scope: BookProseTapScope, text: String, fontScale: CGFloat, proseSize: CGFloat) {
        self.scope = scope; self.text = text; self.fontScale = fontScale; self.proseSize = proseSize
    }
    mutating func update(scope: BookProseTapScope, text: String, fontScale: CGFloat, proseSize: CGFloat) -> Bool {
        guard self.scope != scope || !self.text.utf8.elementsEqual(text.utf8) ||
              self.fontScale != fontScale || self.proseSize != proseSize else { return false }
        self.scope = scope; self.text = text; self.fontScale = fontScale; self.proseSize = proseSize
        revision = UUID()
        return true
    }
    func admits(_ captured: UUID) -> Bool {
        revision == captured && scope.owner != nil && scope.repositoryID != nil && scope.visit != nil
    }
}

struct BookProseTextView: UIViewRepresentable {
    let rawText: String
    var spanStart: Int? = nil
    var spanEnd: Int? = nil
    var fontScale: CGFloat = 1.0
    let tapScope: BookProseTapScope
    @ScaledMetric(relativeTo: .body) private var proseSize: CGFloat = 18
    var onOversizedTokenTap: () -> Void = {}
    let onTokenTap: (Int, String) -> Void

    private static let tokenIndexKey = NSAttributedString.Key("ReaderTokenIndex")

    func makeCoordinator() -> Coordinator {
        Coordinator(onTokenTap: onTokenTap, onOversizedTokenTap: onOversizedTokenTap,
            generation: .init(scope: tapScope, text: rawText, fontScale: fontScale, proseSize: proseSize))
    }

    func makeUIView(context: Context) -> UITextView {
        // Hit testing uses TextKit 1. Avoid a layout-manager migration on the first tap.
        let tv = UITextView(usingTextLayoutManager: false)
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
        context.coordinator.installTapRecognizers([singleTap, doubleTap])

        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.updateTapScope(tapScope, text: rawText, fontScale: fontScale, proseSize: proseSize)
        context.coordinator.onTokenTap = onTokenTap
        context.coordinator.onOversizedTokenTap = onOversizedTokenTap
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
            regex.enumerateMatches(in: rawText, range: NSRange(location: 0, length: nsText.length)) { match, _, _ in
                guard let match else { return }
                let idx = tokens.count
                // Empty sentinel retains the token ordinal/range, never its oversized string.
                tokens.append(ReaderRawInputBudget.boundedToken(in: nsText, range: match.range) ?? "")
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
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTokenTap: (Int, String) -> Void
        var onOversizedTokenTap: () -> Void
        var tokens: [String] = []
        private var generation: BookProseTapGeneration
        private var tapRecognizers: [UITapGestureRecognizer] = []
        private struct Start { let revision: UUID; let bounds: CGSize }
        private var pending: [ObjectIdentifier: Start] = [:]

        init(onTokenTap: @escaping (Int, String) -> Void, onOversizedTokenTap: @escaping () -> Void = {},
             generation: BookProseTapGeneration) {
            self.onTokenTap = onTokenTap
            self.onOversizedTokenTap = onOversizedTokenTap
            self.generation = generation
        }

        func installTapRecognizers(_ recognizers: [UITapGestureRecognizer]) {
            tapRecognizers = recognizers
            for recognizer in recognizers { recognizer.delegate = self }
        }

        func updateTapScope(_ scope: BookProseTapScope, text: String, fontScale: CGFloat, proseSize: CGFloat) {
            guard generation.update(scope: scope, text: text, fontScale: fontScale, proseSize: proseSize) else { return }
            pending.removeAll()
            // Cancel only our own gesture sequences, including a delayed
            // single tap waiting for the old double-tap recognizer.
            for recognizer in tapRecognizers { recognizer.isEnabled = false }
            for recognizer in tapRecognizers { recognizer.isEnabled = true }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard tapRecognizers.contains(where: { $0 === gestureRecognizer }),
                  generation.admits(generation.revision), let view = gestureRecognizer.view else { return false }
            pending[ObjectIdentifier(gestureRecognizer)] = .init(revision: generation.revision, bounds: view.bounds.size)
            return true
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = recognizer.view as? UITextView,
                  let start = pending.removeValue(forKey: ObjectIdentifier(recognizer)),
                  generation.admits(start.revision), start.bounds == tv.bounds.size else { return }
            let location = recognizer.location(in: tv)
            var pos = location
            pos.x -= tv.textContainerInset.left
            pos.y -= tv.textContainerInset.top
            guard let hit = Self.tokenHit(at: pos, in: tv, tokens: tokens) else { return }
            if hit.word.isEmpty { onOversizedTokenTap() }
            else { onTokenTap(hit.index, hit.word) }
        }

        /// Coordinate in the text container. The nearest insertion point may
        /// belong to the next whitespace rather than the glyph actually hit.
        static func tokenHit(at pos: CGPoint, in tv: UITextView, tokens: [String]) -> (index: Int, word: String)? {
            let layoutManager = tv.layoutManager
            layoutManager.ensureLayout(for: tv.textContainer)
            let glyph = layoutManager.glyphIndex(for: pos, in: tv.textContainer)
            guard glyph < layoutManager.numberOfGlyphs,
                  layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                             in: tv.textContainer).contains(pos),
                  let attributed = tv.attributedText else { return nil }
            let charIndex = layoutManager.characterIndexForGlyph(at: glyph)
            guard charIndex < attributed.length else { return nil }
            var tokenRange = NSRange()
            guard let idx = attributed.attribute(BookProseTextView.tokenIndexKey, at: charIndex,
                                                  effectiveRange: &tokenRange) as? Int,
                  tokens.indices.contains(idx)
            else { return nil }
            let current = ReaderRawInputBudget.boundedToken(in: attributed.string as NSString, range: tokenRange)
            if tokens[idx].isEmpty {
                guard current == nil else { return nil }
                return (idx, "") // explicit oversized tap, never a lookup query
            }
            guard current?.utf8.elementsEqual(tokens[idx].utf8) == true else { return nil }
            return (idx, tokens[idx])
        }
    }
}
