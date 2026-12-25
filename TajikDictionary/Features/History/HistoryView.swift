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
        var descriptor = FetchDescriptor<HistoryItem>(sortBy: [SortDescriptor(\.viewedAt, order: .reverse)])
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

struct HistoryView: View {
    var body: some View {
        NavigationStack {
            HistoryPane()
                .navigationTitle(AppLanguage.localized("History"))
                .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
        }
    }
}

/// Reusable 200-entry lookup history pane embedded inside Dictionary -> History.
struct HistoryPane: View {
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
    @Query private var history: [HistoryItem]
    @Query private var favorites: [FavoriteItem]
    @State private var showClearConfirm = false

    init() {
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
                    VStack(spacing: 14) {
                        AppCard {
                            ForEach(Array(rows.enumerated()), id: \.element.entryId) { idx, item in
                                let renderedRow = HistoryRemovalSnapshot(item)
                                let favorite = byID[item.entryId]?.first
                                let isSaved = favorite?.lang == item.lang && favorite?.headword == item.headword && favorite?.preview == item.preview
                                HStack(spacing: 8) {
                                    NavigationLink(value: item.entryId) {
                                        WordRowView(
                                            language: item.language,
                                            headword: item.lookupCount >= 2 ? "\(item.headword) · \(item.lookupCount)×" : item.headword,
                                            pos: nil,
                                            preview: item.preview
                                        )
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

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

                                if idx < rows.count - 1 {
                                    Divider().padding(.horizontal, 16)
                                }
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
            clearRequest = nil
            showClearConfirm = false
            if let observed { confirmedRemoved.removeAll { !observed.contains($0) } }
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

    private func retireVisit() {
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
