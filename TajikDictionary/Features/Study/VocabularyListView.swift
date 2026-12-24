import SwiftData
import SwiftUI
import UIKit

private enum VocabFilter: String, CaseIterable, Identifiable {
    case all
    case due
    case weak
    case learning
    case mastered

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return AppLanguage.localized( "All")
        case .due: return AppLanguage.localized( "Due")
        case .weak: return AppLanguage.localized( "Weak")
        case .learning: return AppLanguage.localized( "Learning")
        case .mastered: return AppLanguage.localized( "Mastered")
        }
    }
}

struct VocabularyListView: View {
    private let qualifiedAdmission: QualifiedSavedPresentationAdmission?

    // Existing unactivated route remains intact. Only an explicit trusted
    // migrated mount may enter the preserved read-only snapshot path.
    init(qualifiedAdmission: QualifiedSavedPresentationAdmission? = nil) {
        self.qualifiedAdmission = qualifiedAdmission
    }

    var body: some View {
        if let qualifiedAdmission {
            QualifiedSavedSnapshotsView(page: .vocabulary, admission: qualifiedAdmission)
        } else {
            LegacyVocabularyListContent()
        }
    }
}

/// A legacy numeric ID is only a key for the original stored row. It is
/// never proof of a dictionary entry or a current meaning.
struct LegacyVocabularySnapshot: Equatable, Identifiable {
    let id: PersistentIdentifier
    let entryID: Int64
    let language: String
    let headword: String
    let preview: String
    let repetitions: Int
    let intervalDays: Int
    let easeFactor: Double
    let nextReviewAt: Date
    let masteryStage: Int
    let stabilityDays: Double
    let lapses: Int
    let lastReviewedAt: Date?
    let isKnownSkipped: Bool
    let difficulty: Double
    let vocabState: String
    let recognitionReps: Int
    let productionReps: Int
    let contextReps: Int
    let listeningReps: Int
    let isSuspended: Bool
    let formReps: Int
    let collocationReps: Int
    let calibratedGuesses: Int
    let overconfidentErrors: Int

    @MainActor init(_ row: FlashcardProgress) {
        id = row.persistentModelID; entryID = row.entryId
        language = row.lang; headword = row.headword; preview = row.preview
        repetitions = row.repetitions; intervalDays = row.intervalDays; easeFactor = row.easeFactor
        nextReviewAt = row.nextReviewAt; masteryStage = row.masteryStage; stabilityDays = row.stabilityDays
        lapses = row.lapses; lastReviewedAt = row.lastReviewedAt; isKnownSkipped = row.isKnownSkipped
        difficulty = row.difficulty; vocabState = row.vocabState
        recognitionReps = row.recognitionReps; productionReps = row.productionReps
        contextReps = row.contextReps; listeningReps = row.listeningReps; isSuspended = row.isSuspended
        formReps = row.formReps; collocationReps = row.collocationReps
        calibratedGuesses = row.calibratedGuesses; overconfidentErrors = row.overconfidentErrors
    }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.entryID == b.entryID && a.language.utf8.elementsEqual(b.language.utf8) &&
            a.headword.utf8.elementsEqual(b.headword.utf8) && a.preview.utf8.elementsEqual(b.preview.utf8) &&
            a.repetitions == b.repetitions && a.intervalDays == b.intervalDays && a.easeFactor == b.easeFactor &&
            a.nextReviewAt == b.nextReviewAt && a.masteryStage == b.masteryStage && a.stabilityDays == b.stabilityDays &&
            a.lapses == b.lapses && a.lastReviewedAt == b.lastReviewedAt && a.isKnownSkipped == b.isKnownSkipped &&
            a.difficulty == b.difficulty && a.vocabState.utf8.elementsEqual(b.vocabState.utf8) &&
            a.recognitionReps == b.recognitionReps && a.productionReps == b.productionReps &&
            a.contextReps == b.contextReps && a.listeningReps == b.listeningReps && a.isSuspended == b.isSuspended &&
            a.formReps == b.formReps && a.collocationReps == b.collocationReps &&
            a.calibratedGuesses == b.calibratedGuesses && a.overconfidentErrors == b.overconfidentErrors
    }

    // Legacy rows may encode Known/Suspended in either the explicit flag
    // or the stored raw state. Neither is evidence of an active review.
    var paused: Bool { isSuspended || vocabState == VocabState.suspended.rawValue }
    var known: Bool { isKnownSkipped || vocabState == VocabState.known.rawValue }

    func reviewed(at now: Date) -> Bool {
        guard let lastReviewedAt else { return false }
        return now.timeIntervalSinceReferenceDate.isFinite &&
            lastReviewedAt.timeIntervalSinceReferenceDate.isFinite && lastReviewedAt <= now
    }

    func due(at now: Date) -> Bool {
        !paused && !known && reviewed(at: now) &&
            nextReviewAt.timeIntervalSinceReferenceDate.isFinite && nextReviewAt <= now
    }
    func weak(at now: Date) -> Bool {
        !paused && !known && reviewed(at: now) &&
            (lapses > 0 || masteryStage <= 1 || stabilityDays < 2.0)
    }
}

@MainActor
enum LegacyVocabularyReadStorage {
    /// Exact original mounted row read; never opens a dictionary or writes
    /// to SwiftData. Multiple or replaced identities are unavailable.
    static func read(_ expected: LegacyVocabularySnapshot, in container: ModelContainer,
                     current: () -> Bool) -> LegacyVocabularySnapshot? {
        guard current() else { return nil }
        let id = expected.entryID
        var request = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        request.fetchLimit = 2
        let reader = ModelContext(container)
        reader.autosaveEnabled = false
        guard let rows = try? reader.fetch(request), rows.count == 1, let row = rows.first,
              LegacyVocabularySnapshot(row) == expected, current() else { return nil }
        return expected
    }
}

struct LegacyVocabularyPresentation: Identifiable, Equatable {
    let id: UUID
    let owner: WordGameLaunchOrigin
    let visit: UUID
    let row: LegacyVocabularySnapshot

    func matches(owner: WordGameLaunchOrigin?, visit: UUID, row: LegacyVocabularySnapshot?,
                 foreground: Bool) -> Bool {
        foreground && self.owner == owner && self.visit == visit && self.row == row
    }
}

private enum LegacyVocabularyUnavailableReason {
    case practice
    case lookup

    var title: String {
        switch self {
        case .practice: return AppLanguage.localized("Could not load this practice round")
        case .lookup: return AppLanguage.localized("Dictionary lookup unavailable.")
        }
    }
}

@MainActor
private struct LegacyVocabularyListContent: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \FlashcardProgress.nextReviewAt) private var progress: [FlashcardProgress]

    @State private var filter: VocabFilter = .all
    @State private var searchText: String = ""
    @State private var mountedOwner: WordGameMountedOwner?
    @State private var ownerLatched = false
    @State private var visible = false
    @State private var visit = UUID()
    @State private var selectedSnapshot: LegacyVocabularyPresentation?
    @State private var unavailable = false
    @State private var unavailableReason: LegacyVocabularyUnavailableReason = .practice

    private var now: Date { .now }

    private var currentOrigin: WordGameLaunchOrigin? {
        WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
    }

    private func mountCurrent() -> Bool {
        visible && scenePhase == .active && UIApplication.shared.applicationState == .active &&
            mountedOwner != nil && currentOrigin?.owner == mountedOwner
    }

    private var filteredItems: [LegacyVocabularySnapshot] {
        guard mountCurrent() else { return [] }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return progress.map(LegacyVocabularySnapshot.init).filter { item in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .due: matchesFilter = item.due(at: now)
            case .weak: matchesFilter = item.weak(at: now)
            case .learning: matchesFilter = !item.paused && !item.known && item.masteryStage < 4
            case .mastered: matchesFilter = !item.paused && (item.known || item.masteryStage == 4)
            }
            guard matchesFilter else { return false }
            guard !trimmed.isEmpty else { return true }
            return item.headword.lowercased().contains(trimmed) || item.preview.lowercased().contains(trimmed)
        }
    }

    private var hasWeakWords: Bool {
        mountCurrent() && progress.map(LegacyVocabularySnapshot.init).contains { $0.weak(at: now) }
    }

    private func currentRow(_ expected: LegacyVocabularySnapshot) -> LegacyVocabularySnapshot? {
        guard mountCurrent() else { return nil }
        let rows = progress.filter { $0.entryId == expected.entryID }
        guard rows.count == 1, let row = rows.first else { return nil }
        let value = LegacyVocabularySnapshot(row)
        return value == expected ? value : nil
    }

    private func presentationCurrent(_ route: LegacyVocabularyPresentation) -> Bool {
        mountCurrent() && route.matches(owner: currentOrigin, visit: visit, row: currentRow(route.row),
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active)
    }

    private func retireVisit() {
        visit = UUID()
        selectedSnapshot = nil
        unavailable = false
    }

    private func openStoredSnapshot(_ route: LegacyVocabularyPresentation, practice: Bool) {
        guard selectedSnapshot == nil, presentationCurrent(route) else { return }
        guard LegacyVocabularyReadStorage.read(route.row, in: modelContext.container,
                current: { presentationCurrent(route) }) != nil, presentationCurrent(route) else {
            if presentationCurrent(route) {
                unavailableReason = practice ? .practice : .lookup
                unavailable = true
            }
            return
        }
        if practice {
            // No approved exact stored-priority launch currently exists.
            // Never reset mastery, force a due date or pass an unqualified
            // numeric ID into the WordGame.
            unavailableReason = .practice
            unavailable = true
        } else {
            selectedSnapshot = route
        }
    }

    var body: some View {
        let renderedOrigin = currentOrigin
        let renderedVisit = visit
        List {
            if !mountCurrent() {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                    systemImage: "exclamationmark.triangle")
            } else {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VocabFilter.allCases) { f in
                            let selected = filter == f
                            Button { filter = f } label: {
                                Text(f.title)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .foregroundStyle(selected ? .white : AppTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(selected ? AppTheme.accent : AppTheme.cardSubtle, in: Capsule())
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized("No words match"), systemImage: "books.vertical",
                    description: Text(AppLanguage.localized("Words you study in Word Trainer or Flashcards appear here."))
                )
            } else if let renderedOrigin {
                ForEach(filteredItems) { item in
                    let route = LegacyVocabularyPresentation(id: UUID(), owner: renderedOrigin, visit: renderedVisit, row: item)
                    Button {
                        openStoredSnapshot(route, practice: false)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.headword)
                                    .font(.headline)
                                if !item.preview.isEmpty {
                                    Text(item.preview)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.65)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                stageBadge(for: item)
                                Text(dueLabel(for: item))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.adaptivePlain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { openStoredSnapshot(route, practice: true) } label: {
                            Label(AppLanguage.localized("Practice"), systemImage: "arrow.counterclockwise")
                        }
                        .tint(.orange)
                    }
                }
            }
            }
        }
        .searchable(text: Binding(get: { mountCurrent() ? searchText : "" },
            set: { if mountCurrent() { searchText = $0 } }), prompt: Text(AppLanguage.localized("Filter vocabulary")))
        .scrollDismissesKeyboard(.immediately)
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized("My Vocabulary"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if mountCurrent() { StudyLanguageMenu(title: AppLanguage.localized("My Vocabulary")) }
            }
            if hasWeakWords {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLanguage.localized("Drill Weak")) {
                        guard mountCurrent(), renderedVisit == visit, renderedOrigin == currentOrigin else { return }
                        unavailableReason = .practice
                        unavailable = true // no numeric priority remap or destructive queue
                    }
                }
            }
        }
        .sheet(item: $selectedSnapshot, onDismiss: { selectedSnapshot = nil }) { route in
            NavigationStack {
                Group {
                if selectedSnapshot?.id == route.id && presentationCurrent(route) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(route.row.headword).font(.title2.bold())
                        if route.row.preview.isEmpty {
                            Text(AppLanguage.localized("No saved meaning")).foregroundStyle(.secondary)
                        } else {
                            Text(route.row.preview).font(.body)
                        }
                        HStack {
                            stageBadge(for: route.row)
                            Text(dueLabel(for: route.row)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(AppLanguage.localized("Current dictionary match unavailable"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(20)
                } else {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                        systemImage: "exclamationmark.triangle")
                }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppLanguage.localized("Done")) { selectedSnapshot = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert(unavailableReason.title, isPresented: $unavailable) {
            Button(AppLanguage.localized("Done"), role: .cancel) {}
        }
        .onAppear {
            visible = true
            if !ownerLatched {
                ownerLatched = true
                mountedOwner = currentOrigin?.owner
            }
        }
        .onDisappear {
            visible = false
            retireVisit()
        }
        .onChange(of: currentOrigin) { _, observed in
            retireVisit()
            if let mountedOwner, let observed, observed.owner != mountedOwner { searchText = "" }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in retireVisit() }
        .onChange(of: scenePhase) { _, _ in retireVisit() }
    }

    @ViewBuilder
    private func stageBadge(for item: LegacyVocabularySnapshot) -> some View {
        let (title, color): (String, Color) = {
            if item.paused { return (AppLanguage.localized("Paused"), .secondary) }
            if item.known { return (AppLanguage.localized("Known"), .green) }
            if item.masteryStage == 4 { return (AppLanguage.localized("Mastered"), .green) }
            if !(0...4).contains(item.masteryStage) { return (AppLanguage.localized("Could not load this practice round"), .secondary) }
            if item.lapses > 0 && item.masteryStage <= 1 && item.weak(at: now) { return (AppLanguage.localized("Weak"), .orange) }
            return ("\(AppLanguage.localized("Stage")) \(item.masteryStage)/4", .blue)
        }()
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func dueLabel(for item: LegacyVocabularySnapshot) -> String {
        if item.paused { return AppLanguage.localized("Paused") }
        if item.known { return AppLanguage.localized("Known") }
        if item.lastReviewedAt == nil { return AppLanguage.localized("Learning") }
        guard item.reviewed(at: now) else { return AppLanguage.localized("Could not load this practice round") }
        let interval = item.nextReviewAt.timeIntervalSince(now)
        guard interval.isFinite, abs(interval) < Double(Int.max / 2) else {
            return AppLanguage.localized("Could not load this practice round")
        }
        if interval <= 0 { return AppLanguage.localized("Due now") }
        let days = max(1, Int((interval / WordGameEngine.daySeconds).rounded()))
        return "+\(days)d"
    }
}