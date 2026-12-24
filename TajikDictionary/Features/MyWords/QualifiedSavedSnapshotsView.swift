import Observation
import SwiftData
import SwiftUI

/// Future explicit migration route input. A real registered store adapter must
/// issue this; no existing caller automatically creates or adopts it.
struct QualifiedSavedPresentationAdmission: Equatable {
    let frame: QualifiedFavoriteStoreReadFrame
    let scope: QualifiedFavoriteStoreScope

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext,
                   mountedOrigin: SavedWordProfileOrigin?) -> Bool {
        frame.owner.profileIDBytes == scope.profileIDBytes &&
            frame.owner.profileCreatedAtMs == scope.profileCreatedAtMs &&
            !context.hasChanges &&
            QualifiedFavoriteStoreReadFrame.capture(settings: settings, context: context,
                                                    mountedOrigin: mountedOrigin) == frame
    }

    /// Event-time exact persisted registration check in the already mounted store.
    /// No implicit registration, scope derivation, lazy open or write.
    @MainActor
    func reAdmitRegistration(settings: SettingsStore, context: ModelContext,
                             mountedOrigin: SavedWordProfileOrigin?) -> Bool {
        guard isCurrent(settings: settings, context: context, mountedOrigin: mountedOrigin) else { return false }
        let sibling = ModelContext(context.container)
        sibling.autosaveEnabled = false
        var query = FetchDescriptor<QualifiedFavoriteLearnerRecord>()
        query.fetchLimit = 2
        guard let rows = try? sibling.fetch(query), rows.count == 1, let row = rows.first,
              row.slot == 1, row.profileIDBytes == scope.profileIDBytes,
              row.profileCreatedAtMs == scope.profileCreatedAtMs, row.incarnation == scope.incarnation,
              !sibling.hasChanges else { return false }
        return isCurrent(settings: settings, context: context, mountedOrigin: mountedOrigin)
    }
}

enum QualifiedSavedSnapshotPage: Equatable {
    case favorites, vocabulary

    var title: String {
        AppLanguage.localized(self == .favorites ? "Saved" : "My Vocabulary")
    }
}

/// Legacy inputs deliberately omit all numeric identity. Qualified inputs are
/// not a live dictionary route without the exact new immutable proof.
enum QualifiedSavedLookupSelection {
    case legacy(lang: String, headword: String)
    case qualified(QualifiedFavoriteOperation)

    var lang: Language? {
        switch self {
        case .legacy(let lang, _): return Language(rawValue: lang)
        case .qualified(let operation): return Language(rawValue: operation.snapshot.lang)
        }
    }

    var spelling: String {
        switch self {
        case .legacy(_, let headword): return headword
        case .qualified(let operation): return operation.snapshot.headword
        }
    }

    var actionTitle: String {
        switch self {
        case .legacy: return AppLanguage.localized("Search current dictionary")
        case .qualified: return AppLanguage.localized("Check current dictionary")
        }
    }

    var availableModes: [DictionaryMode] {
        guard let lang, !spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return DictionaryMode.allCases.filter { mode in
            guard mode.languages.contains(lang) else { return false }
            if case .qualified(let operation) = self {
                return operation.kind == .save &&
                    mode.translationTarget(for: lang).rawValue == operation.snapshot.previewTarget
            }
            return true
        }
    }

    func confirms(_ proof: QualifiedFavoriteSnapshotProof?, mode: DictionaryMode) -> Bool {
        guard case .qualified(let operation) = self, operation.kind == .save, let proof,
              availableModes.contains(mode), proof.mode == mode else { return false }
        return proof.identity.packageSha256 == operation.identity.packageSha256 &&
            proof.identity.entryID == operation.identity.entryId &&
            proof.identity.rowFingerprint == operation.identity.rowFingerprint &&
            proof.lang.utf8.elementsEqual(operation.snapshot.lang.utf8) &&
            proof.headword.utf8.elementsEqual(operation.snapshot.headword.utf8) &&
            proof.preview.utf8.elementsEqual(operation.snapshot.preview.utf8) &&
            proof.previewTarget.utf8.elementsEqual(operation.snapshot.previewTarget.utf8)
    }
}

/// One original view visit. A retired view instance never remints authority
/// on a delayed task, return from another screen, or a repeated appearance.
@Observable
final class QualifiedSavedMountedVisit {
    private(set) var token: UUID?
    private var retired = false

    func begin() -> UUID? {
        guard !retired, token == nil else { return nil }
        let value = UUID()
        token = value
        return value
    }

    func allows(_ expected: UUID) -> Bool {
        !retired && token == expected
    }

    func retire() {
        retired = true
        token = nil
    }
}

private struct QualifiedSavedLookupPresentation: Identifiable {
    let id = UUID()
    let admission: QualifiedSavedPresentationAdmission
    let parentVisit: QualifiedSavedMountedVisit
    let parentToken: UUID
    let selection: QualifiedSavedLookupSelection
}

/// One shared conditional preserved snapshot presentation for the two existing
/// destinations. There are no old numeric links, practice, delete or save controls.
struct QualifiedSavedSnapshotsView: View {
    let page: QualifiedSavedSnapshotPage
    let admission: QualifiedSavedPresentationAdmission
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var origin
    @State private var firstAdmission: QualifiedSavedPresentationAdmission?
    @State private var visit = QualifiedSavedMountedVisit()
    @State private var attempted = false
    @State private var snapshot: QualifiedFavoriteStoreReadSnapshot?
    @State private var snapshotGeneration = UUID()
    @State private var query = ""
    @State private var lookup: QualifiedSavedLookupPresentation?

    private var current: Bool {
        visit.token != nil && firstAdmission == admission && admission.isCurrent(settings: settings, context: context,
                                                           mountedOrigin: origin)
    }

    var body: some View {
        ZStack {
            if current, let snapshot {
                List {
                    if snapshot.hasUnresolvedInbox {
                        Text(AppLanguage.localized("Unresolved backup data is retained."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if page == .favorites {
                        let favorites = snapshot.legacyFavorites.filter { matchesQuery(headword: $0.headword, preview: $0.preview) }
                        let qualified = snapshot.qualifiedSavedTips.filter { matchesQuery(headword: $0.snapshot.headword, preview: $0.snapshot.preview) }
                        if !favorites.isEmpty {
                            Section(AppLanguage.localized("Unresolved saved entries")) {
                                ForEach(Array(favorites.enumerated()), id: \.offset) { _, row in
                                    storedRow(lang: row.lang, headword: row.headword, preview: row.preview,
                                              selection: .legacy(lang: row.lang, headword: row.headword))
                                }
                            }
                        }
                        if !qualified.isEmpty {
                            Section(AppLanguage.localized("Saved with dictionary identity")) {
                                ForEach(qualified, id: \.operationId) { op in
                                    storedRow(lang: op.snapshot.lang, headword: op.snapshot.headword,
                                              preview: op.snapshot.preview, selection: .qualified(op))
                                }
                            }
                        }
                        if favorites.isEmpty && qualified.isEmpty && !snapshot.hasUnresolvedInbox {
                            Text(AppLanguage.localized(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?
                                "No saved words" : "No words match"))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        let cards = snapshot.legacyCards.filter { matchesQuery(headword: $0.headword, preview: $0.preview) }
                        Section(AppLanguage.localized("Stored vocabulary — unresolved")) {
                            if cards.isEmpty && !snapshot.hasUnresolvedInbox {
                                Text(AppLanguage.localized("No words match"))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(Array(cards.enumerated()), id: \.offset) { _, row in
                                VStack(alignment: .leading, spacing: 6) {
                                    storedRow(lang: row.lang, headword: row.headword, preview: row.preview,
                                              selection: .legacy(lang: row.lang, headword: row.headword))
                                    // Original recorded state only, not newly proved mastery.
                                    Text(AppLanguage.localized("Stored progress"))
                                        .font(.caption.weight(.semibold))
                                    Text(verbatim: "\(AppLanguage.localized("Stage")) \(row.masteryStage) · \(row.repetitions) \(AppLanguage.localized("reviews"))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: row.vocabState)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if row.isSuspended {
                                        Text(AppLanguage.localized("Paused"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .searchable(text: $query, prompt: Text(AppLanguage.localized("Filter vocabulary")))
            } else if !attempted {
                ProgressView()
            } else {
                VStack(spacing: 12) {
                    Label(AppLanguage.localized("Saved data unavailable"), systemImage: "exclamationmark.triangle")
                    if current {
                        Button(AppLanguage.localized("Retry")) { readSnapshot() }
                            .buttonStyle(.adaptiveBordered)
                    }
                }
                .padding()
            }
        }
        .background(AppTheme.background)
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard visit.begin() != nil else { return }
            firstAdmission = admission
            readSnapshot()
        }
        .onDisappear { retireVisit() }
        .onChange(of: current) { _, allowed in
            if !allowed { retireVisit() }
        }
        .sheet(item: $lookup) { request in
            if current, request.parentVisit === visit, visit.allows(request.parentToken),
               request.admission == admission, lookup?.id == request.id {
                QualifiedSavedLookupSheet(request: request).id(request.id)
            } else {
                VStack(spacing: 12) {
                    Text(AppLanguage.localized("Saved data unavailable"))
                    Button(AppLanguage.localized("Close")) { lookup = nil }
                        .buttonStyle(.adaptiveBordered)
                }
                .padding()
            }
        }
    }

    private func retireVisit() {
        // The native sheet normally leaves its presenting view mounted. If
        // a platform retires the parent, close rather than remint its scope.
        visit.retire()
        attempted = true
        snapshotGeneration = UUID()
        snapshot = nil
        lookup = nil
    }

    private func readSnapshot() {
        attempted = true
        snapshotGeneration = UUID()
        snapshot = nil
        guard current else { return }
        snapshot = QualifiedFavoriteStoreReader.readMounted(settings: settings, context: context,
            mountedOrigin: origin, expectedFrame: admission.frame, scope: admission.scope)
    }

    private func matchesQuery(headword: String, preview: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || headword.localizedCaseInsensitiveContains(term) ||
            preview.localizedCaseInsensitiveContains(term)
    }

    private func storedRow(lang: String, headword: String, preview: String,
                           selection: QualifiedSavedLookupSelection) -> some View {
        let renderedGeneration = snapshotGeneration
        let renderedVisit = visit.token
        let canLookup = !selection.availableModes.isEmpty
        let label = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: lang)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: headword).font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            if !preview.isEmpty {
                Text(verbatim: preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(AppLanguage.localized("No saved meaning"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if canLookup {
                HStack(spacing: 6) {
                    Text(selection.actionTitle)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())

        return Group {
            if canLookup {
                Button {
                    guard current, let renderedVisit, visit.allows(renderedVisit),
                          snapshot != nil, snapshotGeneration == renderedGeneration, lookup == nil,
                          admission.reAdmitRegistration(settings: settings, context: context,
                                                        mountedOrigin: origin) else { return }
                    lookup = .init(admission: admission, parentVisit: visit, parentToken: renderedVisit, selection: selection)
                } label: {
                    label
                }
                .buttonStyle(.adaptivePlain)
            } else {
                label
            }
        }
    }
}

private struct QualifiedSavedLookupSheet: View {
    let request: QualifiedSavedLookupPresentation
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.dismiss) private var dismiss
    @State private var mode: DictionaryMode
    @State private var visit = QualifiedSavedMountedVisit()
    @State private var activeGeneration = UUID()
    @State private var requestRevision = UUID()
    @State private var settled: ResultProjection?
    @State private var loading = false

    private struct VisitTask: Hashable {
        let visit: UUID?
        let revision: UUID
        let mode: DictionaryMode
    }

    private struct ResultProjection {
        let repositoryID: ObjectIdentifier
        let mode: DictionaryMode
        let results: [SearchResult]
        let qualifiedVerified: Bool
    }

    init(request: QualifiedSavedLookupPresentation) {
        self.request = request
        let modes = request.selection.availableModes
        let preferred = request.admission.frame.owner.dictionaryMode
        _mode = State(initialValue: modes.contains(preferred) ? preferred : (modes.first ?? preferred))
    }

    private var current: Bool {
        visit.token != nil && request.parentVisit.allows(request.parentToken) &&
            request.admission.isCurrent(settings: settings, context: context, mountedOrigin: origin)
    }

    var body: some View {
        let renderedVisit = visit.token
        let renderedMode = mode
        let renderedRevision = requestRevision
        NavigationStack {
            ZStack {
                if current {
                    List {
                        Text(verbatim: request.selection.spelling).font(.headline)
                        if request.selection.availableModes.count > 1 {
                            Picker(AppLanguage.localized("Language"), selection: Binding(
                                get: { mode }, set: { selected in
                                    guard current, let renderedVisit, visit.allows(renderedVisit),
                                          requestRevision == renderedRevision,
                                          request.selection.availableModes.contains(selected), selected != mode else { return }
                                    activeGeneration = UUID()
                                    requestRevision = UUID()
                                    settled = nil
                                    loading = false
                                    mode = selected
                                })) {
                                ForEach(request.selection.availableModes) { pair in
                                    Text(pair.title).tag(pair)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        if loading {
                            ProgressView()
                        } else if let settled, let repository,
                                  settled.repositoryID == ObjectIdentifier(repository), settled.mode == mode {
                            switch request.selection {
                            case .legacy:
                                if settled.results.isEmpty {
                                    Text(AppLanguage.localized("No words match"))
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(Array(settled.results.enumerated()), id: \.offset) { _, result in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: result.language.rawValue).font(.caption)
                                        Text(verbatim: result.headword).font(.headline)
                                        Text(verbatim: result.preview).foregroundStyle(.secondary)
                                    }
                                }
                            case .qualified:
                                Text(AppLanguage.localized(settled.qualifiedVerified ?
                                    "Current dictionary match verified" : "Current dictionary match unavailable"))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(AppLanguage.localized("Current dictionary match unavailable"))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(AppLanguage.localized("Saved data unavailable"))
                }
            }
            .navigationTitle(request.selection.actionTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) {
                        retireVisit()
                        dismiss()
                    }
                }
            }
            .onAppear { _ = visit.begin() }
            .task(id: VisitTask(visit: renderedVisit, revision: renderedRevision, mode: renderedMode)) {
                guard let renderedVisit else { return }
                await search(selectedMode: renderedMode, renderedVisit: renderedVisit,
                             renderedRevision: renderedRevision)
            }
            .onDisappear { retireVisit() }
            .onChange(of: current) { _, allowed in
                if !allowed { retireVisit() }
            }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in
                // A replaced repository requires a new explicit sheet visit.
                retireVisit()
            }
        }
    }

    private func retireVisit() {
        visit.retire()
        activeGeneration = UUID()
        requestRevision = UUID()
        settled = nil
        loading = false
    }

    @MainActor
    private func search(selectedMode: DictionaryMode, renderedVisit: UUID, renderedRevision: UUID) async {
        guard !Task.isCancelled, current, visit.allows(renderedVisit), requestRevision == renderedRevision,
              mode == selectedMode,
              request.selection.availableModes.contains(selectedMode),
              request.admission.reAdmitRegistration(settings: settings, context: context, mountedOrigin: origin),
              let repository, let lang = request.selection.lang else { return }
        let repositoryID = ObjectIdentifier(repository)
        let generation = UUID()
        activeGeneration = generation
        loading = true
        settled = nil
        func eligible() -> Bool {
            current && visit.allows(renderedVisit) && !Task.isCancelled &&
                activeGeneration == generation && requestRevision == renderedRevision && mode == selectedMode &&
                self.repository.map { ObjectIdentifier($0) } == repositoryID
        }
        defer { if eligible() { loading = false } }
        do {
            switch request.selection {
            case .legacy(_, let headword):
                // This is a fresh query, not a lookup by stored numeric ID.
                let outcome = try await repository.search(query: headword, mode: selectedMode)
                guard eligible(),
                      request.admission.reAdmitRegistration(settings: settings, context: context,
                                                            mountedOrigin: origin) else { return }
                settled = .init(repositoryID: repositoryID, mode: selectedMode,
                                results: outcome.results.filter { $0.language == lang }, qualifiedVerified: false)
            case .qualified(let op):
                guard let target = Language(rawValue: op.snapshot.previewTarget) else { return }
                let proof = try await repository.qualifiedFavoriteSnapshot(
                    entryID: op.identity.entryId, mode: selectedMode, previewTarget: target,
                    displayedLang: op.snapshot.lang, displayedHeadword: op.snapshot.headword,
                    displayedPreview: op.snapshot.preview)
                guard eligible(),
                      request.admission.reAdmitRegistration(settings: settings, context: context,
                                                            mountedOrigin: origin) else { return }
                settled = .init(repositoryID: repositoryID, mode: selectedMode, results: [],
                                qualifiedVerified: request.selection.confirms(proof, mode: selectedMode))
            }
        } catch {
            guard eligible() else { return }
            settled = nil
        }
    }
}
