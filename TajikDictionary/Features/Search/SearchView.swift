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

struct SearchView: View {
    private struct PicturedWordReveal {
        let scope: ExplorePicturedWord.Scope
        let origin: SavedWordProfileOrigin?
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(SettingsStore.self) private var settings

    @Binding var deepLinkEntryId: Int64?
    @Binding var requestedSegment: DictionarySegment?
    var onOpenYou: () -> Void = {}
    var todayDashboard: (() -> AnyView)? = nil
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var recent: [HistoryItem]
    @State private var viewModel: SearchViewModel?
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var navigationPath = NavigationPath()
    @State private var supportPayload: SupportEmailPayload?
    @State private var voice = VoiceRecognizer()
    @State private var voiceVisit: UUID?
    @State private var voiceRevision = UUID()
    @State private var voiceNoticeRoute: VoiceSearchRouteReceipt?
    @State private var selectedPosFilter: PartOfSpeech? = nil
    @State private var activeSegment: DictionarySegment = .explore
    @State private var picturedWordReveal: PicturedWordReveal?
    @State private var photoOCRReceipt: PhotoOCRRouteReceipt?
    @State private var photoOCRMount: UUID?

    /// Voice Search is offered only for a currently supported and available local model.
    private var voiceLocale: String? {
        [settings.mode.partner, settings.mode.base]
            .compactMap(\.speechLocaleIdentifier)
            .first { VoiceRecognizer.isLocalRecognitionAvailable($0) }
    }

    private var voiceStopLabel: String {
        switch settings.appLanguage {
        case .english: "Stop voice search"
        case .russian: "Остановить голосовой поиск"
        case .tajik: "Қатъ кардани ҷустуҷӯи овозӣ"
        case .uzbek: "Ovozli qidiruvni to‘xtatish"
        }
    }

    private var voiceUnavailableLabel: String {
        switch settings.appLanguage {
        case .english: "Voice search unavailable. Type instead."
        case .russian: "Голосовой поиск недоступен. Введите слово вручную."
        case .tajik: "Ҷустуҷӯи овозӣ дастрас нест. Калимаро нависед."
        case .uzbek: "Ovozli qidiruv mavjud emas. So‘zni yozib qidiring."
        }
    }

    @MainActor
    private func voiceRoute(locale: String, checkLocalAvailability: Bool = true) -> VoiceSearchRouteReceipt? {
        guard let visit = voiceVisit, scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              navigationPath.isEmpty, supportPayload == nil, photoOCRReceipt == nil,
              !checkLocalAvailability || voiceLocale == locale,
              let origin = PhotoOCRRouteOrigin.capture(settings: settings, context: modelContext,
                                                       mountedOrigin: savedWordOrigin, repository: repository),
              let savedWordOrigin,
              origin.owner.owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              origin.owner.owner.profileID.utf8.elementsEqual(savedWordOrigin.profileID.utf8)
        else { return nil }
        return .init(origin: origin, visit: visit, revision: voiceRevision,
                     appLanguage: settings.appLanguage, segment: activeSegment,
                     locale: locale, queryBytes: Data(query.utf8))
    }

    @MainActor
    private func retireVoiceRoute() {
        voiceRevision = UUID()
        voiceNoticeRoute = nil
        if let attempt = voice.currentAttempt { voice.cancel(attempt) }
    }

    @MainActor
    private func editQuery(_ next: String) {
        retireVoiceRoute()
        query = next
    }

    init(
        deepLinkEntryId: Binding<Int64?> = .constant(nil),
        requestedSegment: Binding<DictionarySegment?> = .constant(nil),
        onOpenYou: @escaping () -> Void = {},
        todayDashboard: (() -> AnyView)? = nil
    ) {
        _deepLinkEntryId = deepLinkEntryId
        _requestedSegment = requestedSegment
        self.onOpenYou = onOpenYou
        self.todayDashboard = todayDashboard
    }

    var body: some View {
        @Bindable var settings = settings
        let renderedOCROrigin = PhotoOCRRouteOrigin.capture(
            settings: settings, context: modelContext, mountedOrigin: savedWordOrigin, repository: repository
        )
        let renderedOCRMount = photoOCRMount
        let renderedVoiceVisit = voiceVisit
        let renderedVoiceLocale = voiceLocale
        let renderedVoiceRoute = renderedVoiceLocale.flatMap { voiceRoute(locale: $0) }
        let renderedVoiceAttempt = voice.currentAttempt
        let renderedVoiceAction = voice.actionEpoch
        NavigationStack(path: $navigationPath) {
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

                        if let attempt = renderedVoiceAttempt {
                            Button {
                                guard voice.currentAttempt == attempt else { return }
                                if let route = renderedVoiceRoute, route.matches(voiceRoute(locale: route.locale)) {
                                    voice.stop(attempt)
                                } else {
                                    voice.cancel(attempt)
                                }
                            } label: {
                                Image(systemName: "stop.circle.fill")
                                    .foregroundStyle(AppTheme.accent)
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(voice.isListening ? voiceStopLabel : AppLanguage.localized("Cancel"))
                        } else if let route = renderedVoiceRoute, !voice.isPermissionDraining {
                            Button {
                                guard voice.currentAttempt == nil, renderedVoiceAction == voice.actionEpoch,
                                      route.matches(voiceRoute(locale: route.locale)) else { return }
                                voiceNoticeRoute = route
                                voice.start(localeIdentifier: route.locale, renderedEpoch: renderedVoiceAction, isCurrent: {
                                    route.matches(voiceRoute(locale: route.locale))
                                }) { spoken in
                                    guard route.matches(voiceRoute(locale: route.locale)) else { return }
                                    editQuery(spoken)
                                }
                            } label: {
                                Image(systemName: "mic.fill")
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(AppLanguage.localized("Voice search"))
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

                    if case .unavailable = voice.state, let notice = voiceNoticeRoute,
                       notice.matches(voiceRoute(locale: notice.locale, checkLocalAvailability: false)) {
                        Text(verbatim: voiceUnavailableLabel)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                    .dismissesKeyboardOnTap()
            }
            .background(AppTheme.background)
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
        }
        .task {
            if viewModel == nil, let repository {
                let vm = SearchViewModel(repository: repository)
                viewModel = vm
                await vm.refreshWordOfTheDay(mode: settings.mode)
            }
            if let entryId = deepLinkEntryId {
                retireVoiceRoute()
                navigationPath.append(entryId)
                deepLinkEntryId = nil
            }
        }
        .onAppear {
            if photoOCRMount == nil { photoOCRMount = UUID() }
            if voiceVisit == nil { voiceVisit = UUID(); voiceRevision = UUID() }
        }
        .onDisappear {
            if renderedVoiceVisit == voiceVisit {
                retireVoiceRoute()
                voiceVisit = nil
            }
            if renderedOCRMount == photoOCRMount {
                photoOCRReceipt = nil
                photoOCRMount = nil
            }
            picturedWordReveal = nil
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: renderedOCROrigin) { _, _ in
            retireVoiceRoute()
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
            activeSegment = seg
            requestedSegment = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireVoiceRoute()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireVoiceRoute() }
        }
        .onChange(of: navigationPath.isEmpty) { _, empty in
            if !empty { retireVoiceRoute() }
        }
        .onChange(of: activeSegment) { _, _ in retireVoiceRoute() }
        .onChange(of: settings.appLanguage) { _, _ in retireVoiceRoute() }
        .onChange(of: query) { _, newValue in
            selectedPosFilter = nil
            triggerSearch(newValue, mode: settings.mode)
        }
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
            picturedWordReveal = nil
            if mode == .immersion { SpeechSpeaker.shared.stop() }
        }
        .onChange(of: savedWordOrigin) { _, _ in
            picturedWordReveal = nil
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: settings.mode) { _, newMode in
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            VStack(spacing: 0) {
                Picker("", selection: Binding(get: { activeSegment }, set: { next in
                    if activeSegment != next {
                        retireVoiceRoute()
                        activeSegment = next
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
                    HistoryPane()
                }
            }
        } else if let suggested = viewModel?.outcome.suggestedMode {
            ContentUnavailableView {
                Label(AppLanguage.localized( "Different language detected"), systemImage: "character.bubble")
            } description: {
                Text("No matches in \(settings.mode.title). Switch to \(suggested.title)?")
            } actions: {
                Button("Switch to \(suggested.title)") {
                    settings.mode = suggested
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
        } else if let outcome = viewModel?.outcome, outcome.results.isEmpty {
            ContentUnavailableView {
                Label(AppLanguage.localized( "No Results for \"\(trimmed)\""), systemImage: "magnifyingglass")
            } description: {
                Text(AppLanguage.localized( "Check the spelling or try a different word."))
            } actions: {
                Button {
                    presentMissingWordSupport(query: trimmed)
                } label: {
                    Label(AppLanguage.localized("Report missing word"), systemImage: "envelope")
                }
                .buttonStyle(.adaptiveBordered)
            }
        } else if let outcome = viewModel?.outcome {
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
                    let presentPos = allowedPos.filter { pos in outcome.results.contains { $0.pos == pos } }
                    let filteredResults = (selectedPosFilter != nil && presentPos.contains(selectedPosFilter!))
                        ? outcome.results.filter { $0.pos == selectedPosFilter }
                        : outcome.results

                    if presentPos.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Button {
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
                                        selectedPosFilter = isSelected ? nil : pos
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

                    AppCard {
                        ForEach(Array(filteredResults.enumerated()), id: \.element.id) { idx, row in
                            NavigationLink(value: row.id) {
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

                            if idx < filteredResults.count - 1 {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                        }
                    }

                    if !outcome.phrases.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: AppLanguage.localized( "Phrases with “\(trimmed)”"))
                            AppCard {
                                ForEach(Array(outcome.phrases.enumerated()), id: \.element.id) { idx, row in
                                    NavigationLink(value: row.id) {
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
                }
                .padding(16)
            }
        }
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let wotd = viewModel?.wordOfTheDay,
                   wotd.mode == settings.mode, wotd.civilDay == SettingsStore.todayEpochDay() {
                    wordOfTheDayCard(wotd)
                }

                if let todayDashboard {
                    todayDashboard()
                }

                if !recent.isEmpty {
                    let items = Array(recent.prefix(5))
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(
                            title: AppLanguage.localized( "Recent searches"),
                            actionTitle: AppLanguage.localized("See all")
                        ) {
                            retireVoiceRoute()
                            activeSegment = .history
                        }

                        AppCard {
                            ForEach(Array(items.enumerated()), id: \.element.entryId) { idx, item in
                                NavigationLink(value: item.entryId) {
                                    HStack {
                                        WordRowView(
                                            language: item.language,
                                            headword: item.headword,
                                            pos: nil,
                                            preview: item.preview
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

                                if idx < items.count - 1 {
                                    Divider()
                                        .padding(.horizontal, 16)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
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
        guard let vm = viewModel else { return }
        vm.query = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            vm.outcome = .empty
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await vm.runSearchNow(mode: mode)
        }
    }

    private func clearHistory() {
        for item in recent {
            modelContext.delete(item)
        }
    }
}
