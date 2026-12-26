import SwiftData
import SwiftUI
import UIKit
import Combine

enum DictionarySegment: String, CaseIterable, Identifiable {
    case explore, saved, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .explore: return AppLanguage.localized("Explore")
        case .saved: return AppLanguage.localized("Saved")
        case .history: return AppLanguage.localized("History")
        }
    }
}

struct VoiceSearchRouteReceipt: Equatable {
    let origin: PhotoOCRRouteOrigin
    let visit: UUID
    let revision: UUID
    let appLanguage: AppLanguage
    let segment: DictionarySegment
    let locale: String
    let queryBytes: Data

    func matches(_ observed: Self?) -> Bool {
        guard let observed else { return false }
        return self == observed && origin.owner.owner.profileID.utf8.elementsEqual(observed.origin.owner.owner.profileID.utf8)
    }
}

/// A generic History route, never an ambient HistoryItem or numeric word ID.
struct RecentHistoryRouteScope: Equatable {
    let owner: WordGameMountedOwner
    let repositoryID: ObjectIdentifier
    let dictionaryModeActivation: UUID
}

struct RecentHistoryRouteReceipt: Equatable {
    let id = UUID()
    let scope: RecentHistoryRouteScope

    func matches(currentScope: RecentHistoryRouteScope?, activeReceipt: Self?) -> Bool {
        scope == currentScope && self == activeReceipt
    }
}

struct SearchView: View {
    private struct PicturedWordReveal {
        let scope: ExplorePicturedWord.Scope
        let origin: SavedWordProfileOrigin?
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.inlineAdScope) private var inlineAdScope
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(SettingsStore.self) private var settings

    @Binding var deepLinkEntryId: Int64?
    @Binding var requestedSegment: DictionarySegment?
    var onOpenYou: () -> Void = {}
    var onAdsBrowseEvent: (@MainActor (RootAdsBrowseEvent) -> Void)? = nil
    var todayDashboard: ((Bool) -> AnyView)? = nil
    @State private var viewModel: SearchViewModel?
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var navigationPath = NavigationPath()
    @State private var supportPayload: SupportEmailPayload?
    @State private var selectedPosFilter: PartOfSpeech? = nil
    @State private var phraseVisit = UUID()
    @State private var phraseSelection: SearchPhraseSelection?
    @State private var activeSegment: DictionarySegment = .explore
    @State private var picturedWordReveal: PicturedWordReveal?
    @State private var photoOCRReceipt: PhotoOCRRouteReceipt?
    @State private var photoOCRMount: UUID?
    @State private var adsBrowseVisit: UUID?
    @State private var recentHistoryVisible = false
    @State private var recentHistoryReceipt: RecentHistoryRouteReceipt?

    @MainActor
    private var adsBrowseOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin)
    }

    @MainActor
    private var dictionaryHomeCurrent: Bool {
        repository != nil && scenePhase == .active && introReminderIdle
    }

    // Notification permission is local and needs no repository, ad SDK or
    // child scene-phase readiness. The root separately verifies foreground.
    @MainActor
    private var introReminderIdle: Bool {
        navigationPath.isEmpty &&
            supportPayload == nil && photoOCRReceipt == nil && deepLinkEntryId == nil &&
            requestedSegment == nil && activeSegment == .explore &&
            SearchFrameReceipt.permitsQuery(query) && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    private var adsBrowseReady: Bool { dictionaryHomeCurrent }

    @MainActor
    private func publishAdsBrowseVisit(_ visit: UUID) {
        guard let owner = adsBrowseOwner, owner.kind == .adult, adsBrowseVisit == visit else {
            onAdsBrowseEvent?(.retired(visit))
            return
        }
        onAdsBrowseEvent?(.mounted(.init(visit: visit, owner: owner, isCurrent: {
            adsBrowseVisit == visit && adsBrowseOwner == owner && adsBrowseReady
        }, isIntroIdle: {
            adsBrowseVisit == visit && adsBrowseOwner == owner && introReminderIdle
        })))
    }

    @MainActor
    private var recentHistoryScope: RecentHistoryRouteScope? {
        guard recentHistoryVisible, dictionaryHomeCurrent, UIApplication.shared.applicationState == .active,
              let repository, let savedWordOrigin,
              let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
              savedWordOrigin.profileID.utf8.elementsEqual(owner.profileID.utf8),
              settings.activeProfileId.utf8.elementsEqual(owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(owner) else { return nil }
        return .init(owner: owner, repositoryID: ObjectIdentifier(repository),
                     dictionaryModeActivation: settings.dictionaryModeActivation)
    }

    @MainActor
    private func reconcileRecentHistoryRoute() {
        guard let scope = recentHistoryScope else {
            recentHistoryReceipt = nil
            return
        }
        if recentHistoryReceipt?.scope != scope {
            recentHistoryReceipt = .init(scope: scope)
        }
    }

    @MainActor
    private func openRecentHistory(_ expected: RecentHistoryRouteReceipt) {
        guard expected.matches(currentScope: recentHistoryScope, activeReceipt: recentHistoryReceipt) else { return }
        recentHistoryReceipt = nil
        retireVoiceRoute()
        activeSegment = .history
    }

    @MainActor
    private func retireVoiceRoute() {}

    @MainActor
    private func retirePhraseDisclosure() {
        phraseSelection = nil
        phraseVisit = UUID()
    }

    @MainActor
    private func editQuery(_ next: String) {
        if SearchFrameReceipt.permitsQuery(query), SearchFrameReceipt.permitsQuery(next),
           query.utf8.elementsEqual(next.utf8) { return }
        recentHistoryReceipt = nil
        query = next
        selectedPosFilter = nil
        triggerSearch(next, mode: settings.mode)
        reconcileRecentHistoryRoute()
    }

    init(
        deepLinkEntryId: Binding<Int64?> = .constant(nil),
        requestedSegment: Binding<DictionarySegment?> = .constant(nil),
        onOpenYou: @escaping () -> Void = {},
        onAdsBrowseEvent: (@MainActor (RootAdsBrowseEvent) -> Void)? = nil,
        todayDashboard: ((Bool) -> AnyView)? = nil
    ) {
        _deepLinkEntryId = deepLinkEntryId
        _requestedSegment = requestedSegment
        self.onOpenYou = onOpenYou
        self.onAdsBrowseEvent = onAdsBrowseEvent
        self.todayDashboard = todayDashboard
    }

    var body: some View {
        let renderedOCROrigin = PhotoOCRRouteOrigin.capture(
            settings: settings, context: modelContext, mountedOrigin: savedWordOrigin, repository: repository
        )
        let renderedOCRMount = photoOCRMount
        let navigation = searchNavigation(renderedOCROrigin: renderedOCROrigin, renderedOCRMount: renderedOCRMount)
        let mounted = observeMountAndRoutes(navigation, renderedOCROrigin: renderedOCROrigin, renderedOCRMount: renderedOCRMount)
        let foreground = observeForegroundAndDisclosure(mounted)
        return observeLearningAndSheets(foreground)
    }

    // Keep independent type-checking boundaries for the large SwiftUI view.
    // Modifier order and every mounted receipt/visit check remain unchanged.
    private func searchNavigation(renderedOCROrigin: PhotoOCRRouteOrigin?, renderedOCRMount: UUID?) -> some View {
        @Bindable var settings = settings
        return NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                        TextField(
                            settings.mode.title,
                            text: Binding(get: { query }, set: { editQuery($0) })
                        )
                        .foregroundStyle(AppTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)

                        if !query.isEmpty {
                            Button {
                                editQuery("")
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(AppLanguage.localized("Clear"))
                        }

                        Button {
                            guard photoOCRReceipt == nil, let renderedOCRMount, renderedOCRMount == photoOCRMount,
                                  let renderedOCROrigin,
                                  renderedOCROrigin.isCurrent(settings: settings, context: modelContext,
                                                              mountedOrigin: savedWordOrigin, repository: repository) else { return }
                            retireVoiceRoute()
                            photoOCRReceipt = .init(origin: renderedOCROrigin, parentMount: renderedOCRMount)
                        } label: {
                            Image(systemName: "doc.text.viewfinder")
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .buttonStyle(.adaptivePlain)
                        .disabled(renderedOCROrigin == nil || renderedOCRMount == nil || photoOCRReceipt != nil)
                        .accessibilityLabel("Photo OCR Lookup")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 46)
                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(
                                query.isEmpty ? AppTheme.border.opacity(0.8) : AppTheme.accent.opacity(0.45),
                                lineWidth: 1
                            )
                    )

                    SpecialCharKeyboardBar(
                        targetLanguage: settings.mode.languages.contains(.tajik)
                            ? .tajik
                            : (settings.mode.languages.contains(.uzbek) ? .uzbek : .russian)
                    ) { letter in
                        editQuery(query + letter)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(AppTheme.card)

                Divider()

                contentView
                    .environment(\.inlineAdScope, inlineAdScope?.restricting {
                        navigationPath.isEmpty && supportPayload == nil && photoOCRReceipt == nil
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                    .dismissesKeyboardOnTap()
            }
            .background(AppTheme.background)
            // This is the actual root page, not the outer NavigationStack.
            .onAppear {
                if adsBrowseVisit == nil {
                    let visit = UUID()
                    adsBrowseVisit = visit
                    publishAdsBrowseVisit(visit)
                }
            }
            .onDisappear {
                if let visit = adsBrowseVisit {
                    adsBrowseVisit = nil
                    onAdsBrowseEvent?(.retired(visit))
                }
            }
            .onChange(of: adsBrowseOwner) { _, _ in
                if let visit = adsBrowseVisit { publishAdsBrowseVisit(visit) }
            }
            .onChange(of: adsBrowseReady) { _, _ in
                if let visit = adsBrowseVisit { onAdsBrowseEvent?(.changed(visit)) }
            }
            .onChange(of: introReminderIdle) { _, _ in
                if let visit = adsBrowseVisit { onAdsBrowseEvent?(.changed(visit)) }
            }
            .navigationTitle(AppLanguage.localized( "Dictionary"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ModeSwitcher(mode: $settings.mode)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: { retireVoiceRoute(); onOpenYou() })
                }
            }
            .navigationDestination(for: Int64.self) { entryId in
                EntryDetailView(entryId: entryId)
            }
            .navigationDestination(for: HistoryVerifiedDestination.self) {
                HistoryVerifiedEntryView(destination: $0)
            }
        }
    }

    private func observeMountAndRoutes<Content: View>(
        _ content: Content, renderedOCROrigin: PhotoOCRRouteOrigin?, renderedOCRMount: UUID?
    ) -> some View {
        content
        .task {
            if viewModel == nil, let repository {
                let vm = SearchViewModel(repository: repository)
                viewModel = vm
                triggerSearch(query, mode: settings.mode)
                await vm.refreshWordOfTheDay(mode: settings.mode)
            }
            if let entryId = deepLinkEntryId {
                retireVoiceRoute()
                navigationPath.append(entryId)
                deepLinkEntryId = nil
            }
        }
        .onAppear {
            retirePhraseDisclosure()
            if photoOCRMount == nil { photoOCRMount = UUID() }
        }
        .onDisappear {
            retirePhraseDisclosure()
            if renderedOCRMount == photoOCRMount {
                photoOCRReceipt = nil
                photoOCRMount = nil
            }
            picturedWordReveal = nil
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in
            retirePhraseDisclosure()
            searchTask?.cancel()
            guard let repository else { viewModel = nil; return }
            if viewModel?.isRepository(repository) != true {
                let next = SearchViewModel(repository: repository)
                viewModel = next
                triggerSearch(query, mode: settings.mode)
                Task { await next.refreshWordOfTheDay(mode: settings.mode) }
            }
        }
        .onChange(of: renderedOCROrigin) { _, _ in
            retireVoiceRoute()
            retirePhraseDisclosure()
            if let receipt = photoOCRReceipt, !receipt.matches(observedOrigin: PhotoOCRRouteOrigin.capture(
                settings: settings, context: modelContext, mountedOrigin: savedWordOrigin, repository: repository
            ), activeReceipt: photoOCRReceipt, currentMount: photoOCRMount) {
                photoOCRReceipt = nil
            }
        }
        .onChange(of: deepLinkEntryId) { _, entryId in
            guard let entryId else { return }
            retireVoiceRoute()
            navigationPath.append(entryId)
            deepLinkEntryId = nil
        }
        .onChange(of: requestedSegment) { _, seg in
            guard let seg else { return }
            retireVoiceRoute()
            recentHistoryReceipt = nil
            activeSegment = seg
            requestedSegment = nil
            reconcileRecentHistoryRoute()
        }
    }

    private func observeForegroundAndDisclosure<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireVoiceRoute()
            retirePhraseDisclosure()
        }
        .onChange(of: scenePhase) { _, phase in
            retirePhraseDisclosure()
            if phase != .active { retireVoiceRoute() }
        }
        .onChange(of: navigationPath.isEmpty) { _, empty in
            retirePhraseDisclosure()
            if !empty { retireVoiceRoute() }
        }
        .onChange(of: activeSegment) { _, _ in retireVoiceRoute(); retirePhraseDisclosure() }
        .onChange(of: settings.appLanguage) { _, _ in retireVoiceRoute(); retirePhraseDisclosure() }
        .onChange(of: supportPayload != nil) { _, _ in retirePhraseDisclosure() }
        .onChange(of: photoOCRReceipt != nil) { _, _ in retirePhraseDisclosure() }
    }

    private func observeLearningAndSheets<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await viewModel?.refreshWordOfTheDay(mode: settings.mode) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel?.refreshWordOfTheDay(mode: settings.mode) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await viewModel?.refreshWordOfTheDay(mode: settings.mode) }
        }
        .onChange(of: viewModel?.wordOfTheDay?.scope) { _, _ in
            picturedWordReveal = nil
        }
        .onChange(of: settings.immersionMode) { _, mode in
            retirePhraseDisclosure()
            picturedWordReveal = nil
            if mode == .immersion { SpeechSpeaker.shared.stop() }
        }
        .onChange(of: savedWordOrigin) { _, _ in
            retirePhraseDisclosure()
            picturedWordReveal = nil
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: settings.dictionaryModeActivation) { _, _ in
            let newMode = settings.mode
            retireVoiceRoute()
            picturedWordReveal = nil
            if settings.immersionMode == .immersion { SpeechSpeaker.shared.stop() }
            selectedPosFilter = nil
            triggerSearch(query, mode: newMode)
            Task { await viewModel?.refreshWordOfTheDay(mode: newMode) }
        }
        .sheet(item: $supportPayload) { payload in
            SupportFeedbackSheet(payload: payload)
        }
        .sheet(item: $photoOCRReceipt) { receipt in
            if receipt.matches(observedOrigin: PhotoOCRRouteOrigin.capture(
                settings: settings, context: modelContext, mountedOrigin: savedWordOrigin, repository: repository
            ), activeReceipt: photoOCRReceipt, currentMount: photoOCRMount) {
                CameraOCRView(receipt: receipt, activeReceipt: $photoOCRReceipt, activeParentMount: $photoOCRMount) { entryId in
                    guard entryId > 0, receipt.matches(observedOrigin: PhotoOCRRouteOrigin.capture(
                        settings: settings, context: modelContext, mountedOrigin: savedWordOrigin, repository: repository
                    ), activeReceipt: photoOCRReceipt, currentMount: photoOCRMount) else { return }
                    retireVoiceRoute()
                    photoOCRReceipt = nil
                    navigationPath.append(entryId)
                }
                .id(receipt.id)
            }
        }
    }

    @ViewBuilder
    private var contentView: some View {
        let admissible = SearchFrameReceipt.permitsQuery(query)
        let trimmed = admissible ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let frame = admissible && viewModel?.isRepository(repository) == true
            ? viewModel?.currentFrame(query: query, mode: settings.mode, modeActivation: settings.dictionaryModeActivation) : nil
        if !admissible {
            ContentUnavailableView(AppLanguage.localized("Please check a shorter passage."),
                                   systemImage: "magnifyingglass")
        } else if trimmed.isEmpty {
            VStack(spacing: 0) {
                Picker("", selection: Binding(get: { activeSegment }, set: { next in
                    if activeSegment != next {
                        retireVoiceRoute()
                        recentHistoryReceipt = nil
                        activeSegment = next
                        reconcileRecentHistoryRoute()
                    }
                })) {
                    ForEach(DictionarySegment.allCases) { seg in
                        Text(seg.title).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppTheme.card)

                switch activeSegment {
                case .explore:
                    homeScrollView
                case .saved:
                    SavedWordsPane(embeddedInSearch: true)
                        .id(savedWordOrigin)
                case .history:
                    HistoryPane(onOpenVerifiedEntry: { destination in
                        guard activeSegment == .history, navigationPath.isEmpty, scenePhase == .active,
                              SearchFrameReceipt.permitsQuery(query) && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              supportPayload == nil, photoOCRReceipt == nil, deepLinkEntryId == nil,
                              requestedSegment == nil else { return false }
                        navigationPath.append(destination)
                        return true
                    })
                }
            }
        } else if let frame, let suggested = frame.outcome.suggestedMode {
            ContentUnavailableView {
                Label(AppLanguage.localized( "Different language detected"), systemImage: "character.bubble")
            } description: {
                Text("No matches in \(settings.mode.title). Switch to \(suggested.title)?")
            } actions: {
                Button("Switch to \(suggested.title)") {
                    guard admitsSearchFrame(frame.receipt) else { return }
                    settings.mode = suggested
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
        } else if let frame, frame.outcome.results.isEmpty && frame.outcome.phraseHits.isEmpty {
            ContentUnavailableView {
                Label(AppLanguage.localized( "No Results for \"\(trimmed)\""), systemImage: "magnifyingglass")
            } description: {
                Text(AppLanguage.localized( "Check the spelling or try a different word."))
            } actions: {
                Button {
                    guard admitsSearchFrame(frame.receipt) else { return }
                    presentMissingWordSupport(query: trimmed)
                } label: {
                    Label(AppLanguage.localized("Report missing word"), systemImage: "envelope")
                }
                .buttonStyle(.adaptiveBordered)
            }
        } else if let frame {
            let outcome = frame.outcome
            ScrollView {
                VStack(spacing: 12) {
                    if outcome.matchType != .direct {
                        VStack(alignment: .leading, spacing: 8) {
                            Group {
                                switch outcome.matchType {
                                case .stem:
                                    Text("Showing base forms for “\(trimmed)”")
                                case .words:
                                    Text(AppLanguage.localized( "Phrase not found — showing each word separately"))
                                case .fuzzy, .direct:
                                    Text(AppLanguage.localized( "Showing closest spelling matches"))
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.onAccentSoft)

                            if outcome.matchType == .words {
                                Button {
                                    guard admitsSearchFrame(frame.receipt) else { return }
                                    presentMissingWordSupport(query: trimmed)
                                } label: {
                                    Label(AppLanguage.localized("Report missing word"), systemImage: "envelope")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(AppTheme.accent)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppTheme.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    let allowedPos: [PartOfSpeech] = [.noun, .verb, .adjective, .adverb, .phrase]
                    let presentPos = allowedPos.filter { pos in
                        outcome.results.contains { $0.pos == pos } ||
                            (pos == .phrase && !outcome.phraseHits.isEmpty)
                    }
                    let currentFilter = selectedPosFilter.flatMap { presentPos.contains($0) ? $0 : nil }
                    let filteredResults = currentFilter.map { pos in outcome.results.filter { $0.pos == pos } }
                        ?? outcome.results
                    let showPhraseHits = currentFilter == nil || currentFilter == .phrase

                    if presentPos.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Button {
                                    guard admitsSearchFrame(frame.receipt) else { return }
                                    if selectedPosFilter != nil { retirePhraseDisclosure() }
                                    selectedPosFilter = nil
                                } label: {
                                    Text(AppLanguage.localized("All"))
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            selectedPosFilter == nil ? AppTheme.accent : AppTheme.cardSubtle,
                                            in: Capsule()
                                        )
                                        .foregroundStyle(selectedPosFilter == nil ? Color.white : AppTheme.textPrimary)
                                }
                                .buttonStyle(.adaptivePlain)

                                ForEach(presentPos, id: \.self) { pos in
                                    let isSelected = selectedPosFilter == pos
                                    Button {
                                        guard admitsSearchFrame(frame.receipt) else { return }
                                        retirePhraseDisclosure()
                                        selectedPosFilter = selectedPosFilter == pos ? nil : pos
                                    } label: {
                                        Text(pos.label)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(
                                                isSelected ? AppTheme.accent : AppTheme.cardSubtle,
                                                in: Capsule()
                                            )
                                            .foregroundStyle(isSelected ? Color.white : AppTheme.textPrimary)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    }

                    if showPhraseHits && !outcome.phraseHits.isEmpty {
                        phraseHitsSection(frame)
                    }
                    if !filteredResults.isEmpty {
                    AppCard {
                        ForEach(Array(filteredResults.enumerated()), id: \.element.id) { idx, row in
                            Button {
                                guard admitsSearchFrame(frame.receipt) else { return }
                                navigationPath.append(row.id)
                            } label: {
                                HStack {
                                    WordRowView(
                                        language: row.language,
                                        headword: row.id == outcome.inflectedVerbID
                                            ? "\(trimmed.lowercased()) → \(TextNormalizer.searchKey(row.headword))"
                                            : row.headword,
                                        pos: row.pos,
                                        preview: row.preview
                                    )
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

                            if idx < filteredResults.count - 1 {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                        }
                    }

                    }

                    if !outcome.phrases.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: AppLanguage.localized( "Phrases with “\(trimmed)”"))
                            AppCard {
                                ForEach(Array(outcome.phrases.enumerated()), id: \.element.id) { idx, row in
                                    Button {
                                        guard admitsSearchFrame(frame.receipt) else { return }
                                        navigationPath.append(row.id)
                                    } label: {
                                        HStack {
                                            WordRowView(
                                                language: row.language,
                                                headword: row.headword,
                                                pos: row.pos,
                                                preview: row.preview
                                            )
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

                                    if idx < outcome.phrases.count - 1 {
                                        Divider()
                                            .padding(.horizontal, 16)
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                    }

                    InlineBannerAd(placement: .searchResults, admitted: {
                        admitsSearchFrame(frame.receipt) && frame.outcome.suggestedMode == nil &&
                            (!frame.outcome.results.isEmpty || !frame.outcome.phraseHits.isEmpty)
                    })
                }
                .padding(16)
            }
        } else if let failure = viewModel?.failedReceipt,
                  failure == viewModel?.request,
                  failure.matches(query: query, mode: settings.mode, modeActivation: settings.dictionaryModeActivation) {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppTheme.textSecondary)
                    .accessibilityHidden(true)
                Button(AppLanguage.localized("Try again")) {
                    guard failure == viewModel?.failedReceipt,
                          failure == viewModel?.request,
                          failure.matches(query: query, mode: settings.mode, modeActivation: settings.dictionaryModeActivation) else { return }
                    triggerSearch(query, mode: settings.mode)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private func phraseHitsSection(_ frame: CompletedSearchFrame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: AppLanguage.localized("Phrases with “\(query)”"))
            AppCard {
                ForEach(Array(frame.outcome.phraseHits.enumerated()), id: \.element.phraseId) { index, hit in
                    let action = SearchPhraseSelection(visit: phraseVisit, receipt: frame.receipt, hit: hit)
                    let expanded = phraseSelection == action && admitsSearchFrame(frame.receipt)
                    VStack(alignment: .leading, spacing: 8) {
                            Button {
                                guard admitsSearchFrame(frame.receipt),
                                      action.admits(frame: viewModel?.currentFrame(query: query, mode: settings.mode,
                                          modeActivation: settings.dictionaryModeActivation), currentVisit: phraseVisit)
                                else { return }
                                phraseSelection = phraseSelection == action ? nil : action
                            } label: {
                                HStack {
                                    Text(hit.phrase)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer(minLength: 8)
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if expanded {
                                Text(hit.definitionEn)
                                    .font(.body)
                                    .foregroundStyle(AppTheme.textPrimary)
                            }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    if index < frame.outcome.phraseHits.count - 1 {
                        Divider().padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private func admitsSearchFrame(_ receipt: SearchFrameReceipt) -> Bool {
        scenePhase == .active && navigationPath.isEmpty && supportPayload == nil &&
            photoOCRReceipt == nil && viewModel?.isRepository(repository) == true &&
            viewModel?.admits(receipt, query: query, mode: settings.mode,
                              modeActivation: settings.dictionaryModeActivation) == true
    }

    private func presentMissingWordSupport(query: String) {
        let diagnostics = SupportDiagnostics.buildSummary(extraContext: [
            ("Dictionary mode", settings.mode.title),
        ])
        retireVoiceRoute()
        supportPayload = SupportEmailPayload(
            subject: "Missing word: \(query)",
            initialNote: "Please add: \(query) (\(settings.mode.title))",
            diagnostics: diagnostics
        )
    }

    private var homeScrollView: some View {
        let renderedHistory = recentHistoryReceipt.flatMap {
            $0.matches(currentScope: recentHistoryScope, activeReceipt: recentHistoryReceipt) ? $0 : nil
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                let picturedWord = (viewModel?.wordOfTheDay).flatMap { word in
                    word.mode == settings.mode && word.civilDay == SettingsStore.todayEpochDay() ? word : nil
                }
                if let wotd = picturedWord {
                    wordOfTheDayCard(wotd)
                    InlineBannerAd(placement: .dictionaryHomeWord, admitted: {
                        SearchFrameReceipt.permitsQuery(query) && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                            activeSegment == .explore && viewModel?.wordOfTheDay?.scope == wotd.scope
                    })
                }

                if let todayDashboard {
                    todayDashboard(picturedWord != nil)
                        .environment(\.inlineAdScope, inlineAdScope?.restricting {
                            navigationPath.isEmpty && supportPayload == nil && photoOCRReceipt == nil &&
                                SearchFrameReceipt.permitsQuery(query) && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                                activeSegment == .explore
                        })
                }

                // HistoryPane already owns and validates the learner's history.
                // Don't hydrate or display a second ambient SwiftData query here.
                if let renderedHistory {
                    AppCard {
                        Button {
                            openRecentHistory(renderedHistory)
                        } label: {
                            HStack(spacing: 10) {
                                Label(AppLanguage.localized("Recent searches"), systemImage: "clock")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Spacer()
                                Text(AppLanguage.localized("See all"))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.accent)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .onAppear {
            recentHistoryVisible = true
            reconcileRecentHistoryRoute()
        }
        .onDisappear {
            recentHistoryVisible = false
            recentHistoryReceipt = nil
        }
        .onChange(of: recentHistoryScope) { _, _ in reconcileRecentHistoryRoute() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            recentHistoryReceipt = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reconcileRecentHistoryRoute()
        }
    }

    private func picturedWordShowsMeaning(_ wotd: ExplorePicturedWord) -> Bool {
        let revealed = picturedWordReveal.map {
            $0.scope == wotd.scope && $0.origin == savedWordOrigin
        } ?? false
        return ExplorePicturedWord.allowsMeaning(
            immersion: settings.immersionMode, language: wotd.previewLanguage, revealed: revealed
        )
    }

    private func wordOfTheDayCard(_ wotd: ExplorePicturedWord) -> some View {
        let canSpeakWord = SpeechSpeaker.shared.canSpeak(wotd.entry.language)
        let showMeaning = picturedWordShowsMeaning(wotd)
        let canSpeakMeaning = showMeaning && !wotd.preview.isEmpty && SpeechSpeaker.shared.canSpeak(wotd.previewLanguage)

        return AppCard(cornerRadius: 20, borderColor: AppTheme.accent.opacity(0.25)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 24, height: 24)
                            .background(AppTheme.accentSoft, in: Circle())
                            .accessibilityHidden(true)
                        Text(AppLanguage.localized("Word of the day"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    Spacer()
                    LanguageTag(language: wotd.entry.language)
                }

                NavigationLink(value: wotd.entry.id) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(uiImage: wotd.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 216, maxHeight: 216)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(wotd.entry.headword)
                                    .font(.title2.bold())
                                    .foregroundStyle(AppTheme.textPrimary)
                                if let pos = wotd.entry.pos { PosBadge(label: pos.label) }
                            }
                            if wotd.entry.language == .tajik {
                                let latin = TajikTransliterator.toLatin(wotd.entry.headword)
                                if !latin.isEmpty {
                                    Text("/\(latin)/")
                                        .font(.subheadline.italic())
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !wotd.preview.isEmpty {
                    if showMeaning {
                        Text(wotd.preview)
                            .font(.body)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        Button(AppLanguage.localized("Show meaning")) {
                            guard viewModel?.wordOfTheDay?.scope == wotd.scope,
                                  wotd.mode == settings.mode,
                                  wotd.civilDay == SettingsStore.todayEpochDay() else { return }
                            picturedWordReveal = PicturedWordReveal(scope: wotd.scope, origin: savedWordOrigin)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                if canSpeakWord || canSpeakMeaning {
                    Button {
                        guard viewModel?.wordOfTheDay?.scope == wotd.scope,
                              wotd.mode == settings.mode,
                              wotd.civilDay == SettingsStore.todayEpochDay() else { return }
                        if SpeechSpeaker.shared.canSpeak(wotd.entry.language) {
                            SpeechSpeaker.shared.speak(wotd.entry.headword, language: wotd.entry.language, rate: settings.avSpeechRate)
                        } else if picturedWordShowsMeaning(wotd), !wotd.preview.isEmpty {
                            let firstMeaning = wotd.preview.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? wotd.preview
                            SpeechSpeaker.shared.speak(firstMeaning, language: wotd.previewLanguage, rate: settings.avSpeechRate)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.subheadline.weight(.semibold))
                            if !canSpeakWord {
                                Text(wotd.previewLanguage.tag.uppercased())
                                    .font(.caption2.bold())
                            }
                        }
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(AppTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.adaptivePlain)
                    .accessibilityLabel(AppLanguage.localized("Listen"))
                }
            }
            .padding(18)
        }
    }

    private func triggerSearch(_ text: String, mode: DictionaryMode) {
        searchTask?.cancel()
        retirePhraseDisclosure()
        guard let vm = viewModel else { return }
        let receipt = vm.beginSearch(query: text, mode: mode, modeActivation: settings.dictionaryModeActivation)
        guard SearchFrameReceipt.permitsQuery(text),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await vm.runSearchNow(receipt)
        }
    }

}
