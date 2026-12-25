import Foundation
import Combine
import SwiftData
import SwiftUI
import UIKit

/// Exact rendered row identity, including the physical SwiftData identity.
struct HistoryRemovalSnapshot: Equatable {
    let persistentID: PersistentIdentifier
    let entryID: Int64
    let lang: [UInt8], headword: [UInt8], preview: [UInt8]
    let viewedAt: Date
    let lookupCount: Int

    @MainActor init?(_ row: HistoryItem) {
        guard !row.isDeleted, row.entryId > 0, row.lookupCount > 0,
              row.viewedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        persistentID = row.persistentModelID
        entryID = row.entryId
        lang = Array(row.lang.utf8); headword = Array(row.headword.utf8); preview = Array(row.preview.utf8)
        viewedAt = row.viewedAt; lookupCount = row.lookupCount
    }

    /// Bound the mounted read while preserving one overflow sentinel. Never
    /// silently display a truncated list as the complete clearable history.
    static func displayFetchDescriptor() -> FetchDescriptor<HistoryItem> {
        var descriptor = FetchDescriptor<HistoryItem>(sortBy: [
            SortDescriptor(\HistoryItem.viewedAt, order: .reverse),
            SortDescriptor(\HistoryItem.entryId, order: .forward),
        ])
        descriptor.fetchLimit = HistoryItem.maxItems + 1
        return descriptor
    }

    @MainActor static func capture(_ rows: [HistoryItem]) -> [Self]? {
        guard rows.count <= HistoryItem.maxItems else { return nil }
        let values = rows.compactMap { Self($0) }
        guard values.count == rows.count, Set(values.map(\.entryID)).count == values.count,
              Set(values.map(\.persistentID)).count == values.count else { return nil }
        return values.sorted { $0.entryID < $1.entryID }
    }
}

enum HistoryRemovalOutcome: Equatable { case confirmed, unavailable, unconfirmed }

/// Isolated writer: never deletes a borrowed UI model or rolls back its context.
@MainActor enum HistoryOwnedRemovalWriter {
    static func remove(_ expected: [HistoryRemovalSnapshot], all: Bool, in container: ModelContainer,
                       authorize: () -> Bool, renderedCurrent: () -> Bool) -> HistoryRemovalOutcome {
        guard authorize(), renderedCurrent(), !expected.isEmpty, expected.count <= HistoryItem.maxItems,
              all || expected.count == 1, Set(expected.map(\.entryID)).count == expected.count,
              Set(expected.map(\.persistentID)).count == expected.count else { return .unavailable }
        var query: FetchDescriptor<HistoryItem>
        if all {
            query = FetchDescriptor<HistoryItem>()
            query.fetchLimit = HistoryItem.maxItems + 1
        } else {
            let entryID = expected[0].entryID
            query = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.entryId == entryID })
            query.fetchLimit = 2
        }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let rows: [HistoryItem]
        do { rows = try writer.fetch(query) } catch { return .unavailable }
        guard HistoryRemovalSnapshot.capture(rows) == expected.sorted(by: { $0.entryID < $1.entryID }),
              authorize(), renderedCurrent() else { return .unavailable }
        for row in rows { writer.delete(row) }
        guard authorize(), renderedCurrent() else { writer.rollback(); return .unavailable }
        do { try writer.save() } catch { writer.rollback(); return .unconfirmed }
        let reader = ModelContext(container)
        reader.autosaveEnabled = false
        guard authorize(), let remaining = try? reader.fetch(query), remaining.isEmpty,
              authorize() else { return .unconfirmed }
        return .confirmed
    }
}

private struct HistoryRemovalRequest: Equatable {
    let owner: WordGameMountedOwner
    let visit: UUID
    let revision: UUID
    let rows: [HistoryRemovalSnapshot]
    let all: Bool
}

/// Historical rows have no old package fingerprint. This assertion only
/// confirms matching displayed bytes in the repository's current package;
/// it never repairs or reassigns the historical record.
struct HistoryCurrentEntryAssertion: Equatable {
    let entryID: Int64
    let lang: [UInt8]
    let headword: [UInt8]
    let preview: [UInt8]

    func fields(mode: DictionaryMode) -> (language: Language, headword: String, preview: String)? {
        guard entryID > 0, let rawLanguage = String(bytes: lang, encoding: .utf8),
              let language = Language(rawValue: rawLanguage), mode.languages.contains(language),
              let word = String(bytes: headword, encoding: .utf8),
              let meaning = String(bytes: preview, encoding: .utf8),
              QualifiedFavoriteSnapshotFields.validRequiredText(word),
              QualifiedFavoriteSnapshotFields.validRequiredText(meaning) else { return nil }
        return (language, word, meaning)
    }

    func matchesCurrent(_ proof: QualifiedFavoriteSnapshotProof?, mode: DictionaryMode) -> Bool {
        guard let proof, let fields = fields(mode: mode), proof.identity.entryID == entryID,
              proof.mode == mode,
              proof.previewTarget == mode.translationTarget(for: fields.language).rawValue else { return false }
        return proof.lang.utf8.elementsEqual(lang) && proof.headword.utf8.elementsEqual(headword) &&
            proof.preview.utf8.elementsEqual(preview)
    }
}

private struct HistoryLookupRequest: Equatable {
    let id = UUID()
    let row: HistoryRemovalRequest
    let assertion: HistoryCurrentEntryAssertion
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    let modeActivation: UUID
}

struct HistoryVerifiedDestination: Hashable {
    let id: UUID
    let entryID: Int64
    let owner: WordGameMountedOwner
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    let modeActivation: UUID

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func matches(owner current: WordGameMountedOwner?, repositoryID currentRepository: ObjectIdentifier?,
                 mode currentMode: DictionaryMode, activation: UUID) -> Bool {
        guard let current else { return false }
        return owner == current && owner.profileID.utf8.elementsEqual(current.profileID.utf8) &&
            repositoryID == currentRepository && mode == currentMode && modeActivation == activation
    }
}

/// A History source visit retires on navigation. Verify the physical owner,
/// repository and exact dictionary-mode activation again at the destination.
struct HistoryVerifiedEntryView: View {
    let destination: HistoryVerifiedDestination
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin

    var body: some View {
        if let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin),
           settings.activeProfileId.utf8.elementsEqual(owner.profileID.utf8),
           settings.admitsMountedProfileAuthority(owner),
           destination.matches(owner: owner, repositoryID: repository.map { ObjectIdentifier($0) },
                               mode: settings.mode, activation: settings.dictionaryModeActivation) {
            EntryDetailView(entryId: destination.entryID)
        } else {
            ContentUnavailableView(AppLanguage.localized("Current dictionary match unavailable"), systemImage: "clock")
        }
    }
}

struct HistoryView: View {
    @State private var navigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            HistoryPane(onOpenVerifiedEntry: { destination in
                guard navigationPath.isEmpty else { return false }
                navigationPath.append(destination)
                return true
            })
                .navigationTitle(AppLanguage.localized("History"))
                .navigationDestination(for: HistoryVerifiedDestination.self) { HistoryVerifiedEntryView(destination: $0) }
        }
    }
}

/// Reusable 200-entry lookup history pane embedded inside Dictionary -> History.
struct HistoryPane: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.scenePhase) private var scenePhase
    @State private var saveFailed = false
    @State private var mountedOwner: WordGameMountedOwner?
    @State private var visit: UUID?
    @State private var revision = UUID()
    @State private var visible = false
    @State private var clearRequest: HistoryRemovalRequest?
    @State private var confirmedRemoved: [HistoryRemovalSnapshot] = []
    @State private var removalUnconfirmed = false
    @State private var lookupRequest: HistoryLookupRequest?
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupUnavailable = false
    @State private var openingDestination = false
    let onOpenVerifiedEntry: (HistoryVerifiedDestination) -> Bool
    @Query private var history: [HistoryItem]
    @Query private var favorites: [FavoriteItem]
    @State private var showClearConfirm = false

    init(onOpenVerifiedEntry: @escaping (HistoryVerifiedDestination) -> Bool) {
        self.onOpenVerifiedEntry = onOpenVerifiedEntry
        _history = Query(HistoryRemovalSnapshot.displayFetchDescriptor(), transaction: nil)
    }

    private var currentOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin)
    }

    private var admitsMounted: Bool {
        visible && scenePhase == .active && UIApplication.shared.applicationState == .active &&
            mountedOwner != nil && currentOwner == mountedOwner && visit != nil
    }

    private var visibleRows: [HistoryItem]? {
        guard admitsMounted, history.allSatisfy({ $0.modelContext === modelContext && !$0.isDeleted }),
              HistoryRemovalSnapshot.capture(history) != nil else { return nil }
        return history.filter { row in
            guard let snapshot = HistoryRemovalSnapshot(row) else { return false }
            return !confirmedRemoved.contains(snapshot)
        }
    }

    var body: some View {
        let renderedOwner = admitsMounted ? mountedOwner : nil
        let renderedVisit = visit
        let renderedRevision = revision
        let renderedRepository = repository
        let renderedMode = settings.mode
        let renderedModeActivation = settings.dictionaryModeActivation
        let visibleHistory = visibleRows
        let rows = visibleHistory ?? []
        let renderedHistory = visibleHistory.flatMap(HistoryRemovalSnapshot.capture)
        let referencedIDs = Set(rows.map(\.entryId))
        let byID = Dictionary(grouping: favorites.filter {
            referencedIDs.contains($0.entryId) && $0.modelContext === modelContext && !$0.isDeleted
        }, by: \.entryId)
        VStack(spacing: 0) {
            if renderedHistory != nil, !rows.isEmpty {
                HStack {
                    Text("\(rows.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Button(AppLanguage.localized("Clear")) {
                        guard let owner = renderedOwner, let visit = renderedVisit, let renderedHistory else { return }
                        let request = HistoryRemovalRequest(owner: owner, visit: visit, revision: renderedRevision,
                            rows: renderedHistory, all: true)
                        guard requestCurrent(request) else { return }
                        clearRequest = request
                        showClearConfirm = true
                    }
                    .font(.subheadline.weight(.medium))
                    .disabled(removalUnconfirmed)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            if renderedHistory == nil {
                ContentUnavailableView(AppLanguage.localized("History"), systemImage: "clock")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else if rows.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized("No history yet"),
                    systemImage: "clock",
                    description: Text(AppLanguage.localized("Words you open will appear here."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(rows, id: \.entryId) { item in
                            AppCard {
                                let renderedRow = HistoryRemovalSnapshot(item)
                                let favorite = byID[item.entryId]?.first
                                let isSaved = favorite?.lang == item.lang && favorite?.headword == item.headword && favorite?.preview == item.preview
                                HStack(spacing: 8) {
                                    Button {
                                        guard let owner = renderedOwner, let visit = renderedVisit,
                                              let renderedRow, let renderedRepository else { return }
                                        let row = HistoryRemovalRequest(owner: owner, visit: visit, revision: renderedRevision,
                                            rows: [renderedRow], all: false)
                                        openCurrentEntry(row, repository: renderedRepository,
                                                         mode: renderedMode, activation: renderedModeActivation)
                                    } label: {
                                        HStack(spacing: 4) {
                                            WordRowView(
                                                language: item.language,
                                                headword: item.lookupCount >= 2 ? "\(item.headword) · \(item.lookupCount)×" : item.headword,
                                                pos: nil,
                                                preview: item.preview
                                            )
                                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                            if let renderedRow, lookupRequest?.row.rows == [renderedRow] {
                                                ProgressView().controlSize(.small)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(renderedRepository == nil || lookupRequest != nil || openingDestination)

                                    Button {
                                        guard let owner = renderedOwner, let visit = renderedVisit, let renderedRow else { return }
                                        let request = HistoryRemovalRequest(owner: owner, visit: visit, revision: renderedRevision,
                                            rows: [renderedRow], all: false)
                                        guard requestCurrent(request, forRemoval: false) else { return }
                                        toggleFavorite(item: item, isSaved: isSaved, request: request)
                                    } label: {
                                        Image(systemName: isSaved ? "star.fill" : "star")
                                            .font(.subheadline)
                                            .foregroundStyle(isSaved ? AppTheme.accent : AppTheme.textSecondary)
                                            .frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .accessibilityLabel(isSaved ? AppLanguage.localized("Remove from saved words") : AppLanguage.localized("Save word"))
                                    .accessibilityValue(item.headword)

                                    Button {
                                        guard let owner = renderedOwner, let visit = renderedVisit, let renderedRow else { return }
                                        removeHistory(HistoryRemovalRequest(owner: owner, visit: visit, revision: renderedRevision,
                                            rows: [renderedRow], all: false))
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                            .frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .accessibilityLabel(AppLanguage.localized("Remove"))
                                    .disabled(removalUnconfirmed)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                            }
                        }
                        InlineBannerAd(placement: .historyList, admitted: {
                            admitsMounted && visibleRows?.isEmpty == false &&
                                !showClearConfirm && clearRequest == nil && !removalUnconfirmed
                        })
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
            }
        }
        .onAppear {
            visible = true
            remount(owner: currentOwner)
        }
        .onDisappear {
            visible = false
            retireVisit()
        }
        .onChange(of: currentOwner) { _, owner in
            // Never reuse an old request across a physical owner replacement.
            retireVisit()
            if visible { remount(owner: owner, resetUnknown: false) }
        }
        .onChange(of: scenePhase) { _, phase in
            retireVisit()
            if visible && phase == .active { remount(owner: currentOwner, resetUnknown: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireVisit()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if visible && visit == nil { remount(owner: currentOwner, resetUnknown: false) }
        }
        .onChange(of: HistoryRemovalSnapshot.capture(history)) { _, observed in
            // Any observed change invalidates the old rendered action or dialog,
            // even if a later snapshot returns to the same visible values.
            revision = UUID()
            retireLookup()
            clearRequest = nil
            showClearConfirm = false
            if let observed { confirmedRemoved.removeAll { !observed.contains($0) } }
        }
        .onChange(of: settings.dictionaryModeActivation) { _, _ in retireLookup() }
        .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in retireLookup() }
        .alert(AppLanguage.localized("Current dictionary match unavailable"), isPresented: $lookupUnavailable) {
            Button(AppLanguage.localized("Close"), role: .cancel) {}
        } message: {
            Text(AppLanguage.localized("Search current dictionary"))
        }
        .alert(AppLanguage.localized("Could not save this change."), isPresented: $saveFailed) {
            Button(AppLanguage.localized("Close"), role: .cancel) {}
        }
        .confirmationDialog(
            AppLanguage.localized("Clear history?"),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(AppLanguage.localized("Clear"), role: .destructive) {
                guard let request = clearRequest else { return }
                clearRequest = nil
                removeHistory(request)
            }
            Button(AppLanguage.localized("Cancel"), role: .cancel) { clearRequest = nil }
        }
    }

    private func retireLookup() {
        lookupTask?.cancel()
        lookupTask = nil
        lookupRequest = nil
        lookupUnavailable = false
    }

    private func retireVisit() {
        retireLookup()
        visit = nil
        revision = UUID()
        clearRequest = nil
        showClearConfirm = false
    }

    private func remount(owner: WordGameMountedOwner?, resetUnknown: Bool = true) {
        guard visible, scenePhase == .active, UIApplication.shared.applicationState == .active else { return }
        // Preserve the last proven owner and unknown-write latch through a
        // transient loss of authority. A genuinely fresh visit or positive
        // physical replacement may re-admit after checking the current store.
        guard let owner else { visit = nil; return }
        let replaced = mountedOwner != owner
        mountedOwner = owner
        openingDestination = false
        if replaced { confirmedRemoved = []; saveFailed = false }
        if resetUnknown || replaced { removalUnconfirmed = false }
        visit = UUID()
        revision = UUID()
    }

    private func requestAuthorityCurrent(_ request: HistoryRemovalRequest) -> Bool {
        admitsMounted && !modelContext.hasChanges && mountedOwner == request.owner && visit == request.visit
    }

    private func requestCurrent(_ request: HistoryRemovalRequest, forRemoval: Bool = true) -> Bool {
        guard requestAuthorityCurrent(request), (!forRemoval || !removalUnconfirmed), revision == request.revision,
              let rows = visibleRows, let actual = HistoryRemovalSnapshot.capture(rows) else { return false }
        return request.all ? actual == request.rows : request.rows.count == 1 && actual.contains(request.rows[0])
    }

    private func lookupCurrent(_ request: HistoryLookupRequest) -> Bool {
        guard lookupRequest == request, !openingDestination, requestCurrent(request.row, forRemoval: false),
              let repository, ObjectIdentifier(repository) == request.repositoryID,
              settings.mode == request.mode, settings.dictionaryModeActivation == request.modeActivation,
              let owner = currentOwner, owner == request.row.owner,
              owner.profileID.utf8.elementsEqual(request.row.owner.profileID.utf8),
              settings.activeProfileId.utf8.elementsEqual(owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(owner) else { return false }
        return true
    }

    private func openCurrentEntry(_ row: HistoryRemovalRequest, repository renderedRepository: DictionaryRepository,
                                  mode: DictionaryMode, activation: UUID) {
        guard lookupRequest == nil, !openingDestination, row.rows.count == 1,
              let snapshot = row.rows.first, let repository, repository === renderedRepository,
              settings.mode == mode, settings.dictionaryModeActivation == activation,
              requestCurrent(row, forRemoval: false),
              settings.admitsMountedProfileAuthority(row.owner) else { return }
        let assertion = HistoryCurrentEntryAssertion(entryID: snapshot.entryID, lang: snapshot.lang,
            headword: snapshot.headword, preview: snapshot.preview)
        guard let fields = assertion.fields(mode: mode) else {
            lookupUnavailable = true
            return
        }
        let request = HistoryLookupRequest(row: row, assertion: assertion,
            repositoryID: ObjectIdentifier(renderedRepository), mode: mode, modeActivation: activation)
        lookupRequest = request
        lookupTask = Task { @MainActor in
            defer {
                if lookupRequest == request {
                    lookupRequest = nil
                    lookupTask = nil
                }
            }
            guard lookupCurrent(request) else { return }
            do {
                let proof = try await renderedRepository.qualifiedFavoriteSnapshot(
                    entryID: assertion.entryID, mode: mode,
                    previewTarget: mode.translationTarget(for: fields.language),
                    displayedLang: fields.language.rawValue, displayedHeadword: fields.headword,
                    displayedPreview: fields.preview)
                guard !Task.isCancelled, lookupCurrent(request) else { return }
                guard assertion.matchesCurrent(proof, mode: mode) else {
                    lookupUnavailable = true
                    return
                }
                openingDestination = true
                if !onOpenVerifiedEntry(.init(id: request.id, entryID: assertion.entryID,
                    owner: row.owner, repositoryID: request.repositoryID, mode: mode, modeActivation: activation)) {
                    openingDestination = false
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, lookupCurrent(request) { lookupUnavailable = true }
            }
        }
    }

    private func removeHistory(_ request: HistoryRemovalRequest) {
        guard requestCurrent(request) else { return }
        let outcome = HistoryOwnedRemovalWriter.remove(request.rows, all: request.all, in: modelContext.container,
            authorize: { requestAuthorityCurrent(request) }, renderedCurrent: { requestCurrent(request) })
        // No optimistic deletion or success UI. An ambiguous save cannot be
        // repeated through this mount; the user can reopen to inspect history.
        if outcome == .unconfirmed { removalUnconfirmed = true }
        guard admitsMounted, mountedOwner == request.owner, visit == request.visit else { return }
        switch outcome {
        case .confirmed:
            let newlyRemoved = request.rows.filter { !confirmedRemoved.contains($0) }
            confirmedRemoved.append(contentsOf: newlyRemoved)
            revision = UUID()
        case .unavailable, .unconfirmed:
            saveFailed = true
        }
    }

    private func toggleFavorite(item: HistoryItem, isSaved: Bool, request: HistoryRemovalRequest) {
        let owner = request.owner
        guard requestCurrent(request, forRemoval: false), item.modelContext === modelContext, !item.isDeleted else { return }
        let id = item.entryId
        do {
            let result = try EntryDetailOwnedWriter.toggleFavorite(
                entryId: id, lang: item.lang, headword: item.headword, preview: item.preview, expectedSaved: isSaved,
                container: modelContext.container,
                authorize: {
                    requestCurrent(request, forRemoval: false)
                }
            )
            switch result {
            case .removed: settings.recordDeletedFavoriteId(id, profileId: owner.profileID)
            case .saved: settings.clearDeletedFavoriteId(id, profileId: owner.profileID)
            }
        } catch {
            saveFailed = true
        }
    }
}
