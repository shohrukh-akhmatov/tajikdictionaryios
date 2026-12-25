import Foundation
import SwiftData
import SwiftUI
import UIKit

/// Public dictionary rows are still scoped to the exact displayed topic,
/// repository and dictionary-direction epoch. An optional owner witnesses
/// the presentation, not authority to write a favorite or learning card.
struct TopicEntriesContext: Equatable {
    let topicBytes: [UInt8]
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    let modeActivation: UUID
    let owner: WordGameMountedOwner?

    static func admitsOwner(_ owner: WordGameMountedOwner, mountedProfileID: String,
                            activeProfileID: String, registryAdmitted: Bool) -> Bool {
        registryAdmitted && mountedProfileID.utf8.elementsEqual(owner.profileID.utf8) &&
            activeProfileID.utf8.elementsEqual(owner.profileID.utf8)
    }

    @MainActor
    static func capture(topicBytes: [UInt8], repository: DictionaryRepository,
                        settings: SettingsStore, context: ModelContext,
                        origin: SavedWordProfileOrigin?) -> Self {
        // Ambiguous private authority must not become a Practice capability.
        // The public dictionary can still show rows with an explicit nil owner.
        let verifiedOwner: WordGameMountedOwner?
        if let origin,
           let captured = WordGameMountedOwner.capture(settings: settings, context: context, origin: origin),
           admitsOwner(captured, mountedProfileID: origin.profileID, activeProfileID: settings.activeProfileId,
                       registryAdmitted: settings.admitsMountedProfileAuthority(captured)) {
            verifiedOwner = captured
        } else {
            verifiedOwner = nil
        }
        return .init(topicBytes: topicBytes, repositoryID: ObjectIdentifier(repository),
                     mode: settings.mode, modeActivation: settings.dictionaryModeActivation, owner: verifiedOwner)
    }
}

struct TopicEntriesReadReceipt: Equatable {
    let context: TopicEntriesContext
    let visit: UUID
    let revision: UUID
}

struct TopicEntriesLoadState {
    enum Status: Equatable { case idle, loading, ready, failed }
    private var receipt: TopicEntriesReadReceipt?
    private var attempt: UUID?
    private var status = Status.idle
    private var rows: [SearchResult] = []

    func status(for expected: TopicEntriesReadReceipt) -> Status {
        receipt == expected ? status : .idle
    }

    func rows(for expected: TopicEntriesReadReceipt) -> [SearchResult]? {
        receipt == expected && status == .ready ? rows : nil
    }

    mutating func begin(_ expected: TopicEntriesReadReceipt, current: TopicEntriesReadReceipt?) -> UUID? {
        guard current == expected, receipt != expected || status == .idle || status == .loading else { return nil }
        // Each actual async load has a new attempt even if a framework task
        // cancellation/reschedule happens with the same visible receipt.
        let fresh = UUID()
        receipt = expected
        attempt = fresh
        status = .loading
        rows = []
        return fresh
    }

    mutating func finish(_ expected: TopicEntriesReadReceipt, attempt completed: UUID,
                         current: TopicEntriesReadReceipt?, result: [SearchResult]?, cancelled: Bool) -> Bool {
        guard !cancelled, attempt == completed, receipt == expected, current == expected,
              status == .loading else { return false }
        attempt = nil
        if let result {
            status = .ready
            rows = result
        } else {
            status = .failed
            rows = []
        }
        return true
    }

    func admits(_ row: SearchResult, expected: TopicEntriesReadReceipt,
                current: TopicEntriesReadReceipt?) -> Bool {
        guard current == expected, row.id > 0, row.language == expected.context.mode.base,
              let rows = rows(for: expected) else { return false }
        let matches = rows.filter { $0.id == row.id }
        guard matches.count == 1, let exact = matches.first else { return false }
        return exact.language == row.language && exact.pos == row.pos &&
            exact.headword.utf8.elementsEqual(row.headword.utf8) &&
            exact.preview.utf8.elementsEqual(row.preview.utf8)
    }

    mutating func retire() {
        receipt = nil
        attempt = nil
        status = .idle
        rows = []
    }
}

/// A synchronous tap from an admitted read; no saved-word identity or
/// cross-package mapping is minted by this navigation handoff.
struct TopicEntrySelection: Identifiable, Hashable {
    let id = UUID()
    let context: TopicEntriesContext
    let entryID: Int64

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func matches(current: TopicEntriesContext?) -> Bool {
        entryID > 0 && context == current
    }
}

@MainActor
private struct TopicEntryDestination: View {
    let selection: TopicEntrySelection
    let routeTopicBytes: [UInt8]
    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin

    private var current: TopicEntriesContext? {
        guard let repository else { return nil }
        return TopicEntriesContext.capture(topicBytes: routeTopicBytes, repository: repository,
            settings: settings, context: modelContext, origin: wordGameOrigin)
    }

    var body: some View {
        // The topic view normally disappears when this route is pushed.
        // Recheck the handed-off context here, not its old visibility flag.
        if selection.matches(current: current) {
            EntryDetailView(entryId: selection.entryID).id(selection.id)
        } else {
            ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                                   systemImage: "exclamationmark.triangle")
        }
    }
}

@MainActor
struct TopicEntriesView: View {
    let topic: String

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var readState = TopicEntriesLoadState()
    @State private var visible = false
    @State private var visit: UUID?
    @State private var revision = UUID()
    @State private var selectedEntry: TopicEntrySelection?
    @State private var activeGame: WordGameLaunchReceipt?

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var context: TopicEntriesContext? {
        guard let repository else { return nil }
        return TopicEntriesContext.capture(topicBytes: Array(topic.utf8), repository: repository,
            settings: settings, context: modelContext, origin: wordGameOrigin)
    }

    private var currentRead: TopicEntriesReadReceipt? {
        guard visible, foreground, let visit, let context else { return nil }
        return .init(context: context, visit: visit, revision: revision)
    }

    private func resume() {
        guard visible, foreground, visit == nil else { return }
        visit = UUID()
        revision = UUID()
    }

    private func retire() {
        visit = nil
        revision = UUID()
        readState.retire()
    }

    private func retry(_ receipt: TopicEntriesReadReceipt) {
        guard currentRead == receipt, readState.status(for: receipt) == .failed else { return }
        revision = UUID()
        readState.retire()
    }

    var body: some View {
        let receipt = currentRead
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        ScrollView {
            if let receipt {
                switch readState.status(for: receipt) {
                case .idle, .loading:
                    ProgressView().frame(maxWidth: .infinity).padding(24)
                case .failed:
                    VStack(spacing: 12) {
                        ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                                               systemImage: "exclamationmark.triangle")
                        Button(AppLanguage.localized("Try again")) { retry(receipt) }
                            .buttonStyle(.adaptiveBordered)
                    }
                    .padding()
                case .ready:
                    if let entries = readState.rows(for: receipt), !entries.isEmpty {
                        topicRows(entries, receipt: receipt)
                    } else {
                        ContentUnavailableView(AppLanguage.localized("Word not found"), systemImage: "magnifyingglass")
                    }
                }
            } else if repository == nil {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."),
                                       systemImage: "exclamationmark.triangle")
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(24)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(TopicLocalization.displayName(for: topic))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let receipt, let entries = readState.rows(for: receipt), !entries.isEmpty,
               let verifiedOwner = receipt.context.owner, let renderedOrigin, renderedOrigin.owner == verifiedOwner {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        guard activeGame == nil, selectedEntry == nil, currentRead == receipt,
                              readState.rows(for: receipt)?.isEmpty == false,
                              renderedOrigin.owner == verifiedOwner, receipt.context.owner == verifiedOwner,
                              let selected = renderedOrigin.selectingDictionaryMode(receipt.context.mode,
                                  settings: settings, context: modelContext, origin: wordGameOrigin) else { return }
                        activeGame = selected.receipt(source: .topic(topic))
                    } label: {
                        Label(AppLanguage.localized("Practice"), systemImage: "play.fill")
                    }
                }
            }
        }
        .navigationDestination(item: $selectedEntry) { selection in
            TopicEntryDestination(selection: selection, routeTopicBytes: Array(topic.utf8))
        }
        .fullScreenCover(item: $activeGame) { receipt in
            WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
        }
        .onAppear {
            visible = true
            resume()
        }
        .onDisappear {
            visible = false
            retire()
        }
        .onChange(of: context) { _, _ in
            // Repository/topic/owner changes can return to the same values.
            // Retire their old observed revision before admitting another read.
            if visible {
                revision = UUID()
                readState.retire()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resume() } else { retire() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retire()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            resume()
        }
        .task(id: receipt) {
            guard let receipt else {
                if currentRead == nil { readState.retire() }
                return
            }
            guard let repository, !Task.isCancelled,
                  ObjectIdentifier(repository) == receipt.context.repositoryID,
                  let attempt = readState.begin(receipt, current: currentRead) else { return }
            do {
                let rows = try await repository.entries(inTopic: String(decoding: receipt.context.topicBytes, as: UTF8.self),
                                                        mode: receipt.context.mode)
                _ = readState.finish(receipt, attempt: attempt, current: currentRead, result: rows, cancelled: Task.isCancelled)
            } catch {
                _ = readState.finish(receipt, attempt: attempt, current: currentRead, result: nil, cancelled: Task.isCancelled)
            }
        }
    }

    private func topicRows(_ entries: [SearchResult], receipt: TopicEntriesReadReceipt) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, row in
                let isFirst = idx == 0
                let isLast = idx == entries.count - 1
                let topRadius: CGFloat = isFirst ? 18 : 0
                let bottomRadius: CGFloat = isLast ? 18 : 0
                let rowShape = UnevenRoundedRectangle(
                    topLeadingRadius: topRadius,
                    bottomLeadingRadius: bottomRadius,
                    bottomTrailingRadius: bottomRadius,
                    topTrailingRadius: topRadius,
                    style: .continuous
                )
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        guard selectedEntry == nil, activeGame == nil,
                              readState.admits(row, expected: receipt, current: currentRead) else { return }
                        selectedEntry = .init(context: receipt.context, entryID: row.id)
                    } label: {
                        HStack {
                            WordRowView(language: row.language, headword: row.headword,
                                        pos: row.pos, preview: row.preview)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !isLast {
                        Divider().padding(.horizontal, 16)
                    }
                }
                .background(AppTheme.card, in: rowShape)
            }
        }
        .padding(16)
    }
}
