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

struct SearchView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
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
    @State private var selectedPosFilter: PartOfSpeech? = nil
    @State private var activeSegment: DictionarySegment = .explore
#if ENABLE_V2_PHOTO_OCR
    // §42.1 Camera/Photo OCR deferred to v2 on both Android and iOS (§44 parity)
    @State private var showPhotoOcr = false
#endif
    #if DEBUG
    @State private var privateLookupTodayFocus: TodayPrivateLookup.Scope?
    #endif

    /// Apple has no Tajik speech model, so voice search is shown only when a supported pair locale is available.
    private var voiceLocale: String? {
        [settings.mode.partner, settings.mode.base]
            .compactMap(\.speechLocaleIdentifier)
            .first { VoiceRecognizer.isLocaleSupported($0) }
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
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                        TextField(
                            settings.mode.title,
                            text: $query
                        )
                        .foregroundStyle(AppTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)

                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(AppLanguage.localized("Clear"))
                        }

                        if let locale = voiceLocale {
                            Button {
                                if voice.isListening {
                                    voice.stop()
                                } else {
                                    Task {
                                        await voice.start(localeIdentifier: locale) { spoken in
                                            query = spoken
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: voice.isListening ? "waveform.circle.fill" : "mic.fill")
                                    .foregroundStyle(voice.isListening ? AppTheme.accent : AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                            .accessibilityLabel(AppLanguage.localized("Voice search"))
                        }

#if ENABLE_V2_PHOTO_OCR
                        Button {
                            showPhotoOcr = true
                        } label: {
                            Image(systemName: "doc.text.viewfinder")
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .buttonStyle(.adaptivePlain)
                        .accessibilityLabel("Photo OCR Lookup")
#endif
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
                        query += letter
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(AppTheme.card)

                Divider()

                #if DEBUG
                if todayDashboard != nil, let match = TodayPrivateLookup.match(query, settings: settings) {
                    Button {
                        guard TodayPrivateLookup.match(query, settings: settings) == match else { return }
                        privateLookupTodayFocus = match
                        activeSegment = .explore
                        query = ""
                    } label: {
                        Text("Test this lesson · Debug").frame(minHeight: 44)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
                #endif

                contentView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                    .dismissesKeyboardOnTap()
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized( "Dictionary"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ModeSwitcher(mode: $settings.mode)
                    HeaderProfileActions(onOpenYou: onOpenYou)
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
                navigationPath.append(entryId)
                deepLinkEntryId = nil
            }
        }
        .onDisappear {
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: deepLinkEntryId) { _, entryId in
            guard let entryId else { return }
            navigationPath.append(entryId)
            deepLinkEntryId = nil
        }
        .onChange(of: requestedSegment) { _, seg in
            guard let seg else { return }
            activeSegment = seg
            requestedSegment = nil
        }
        .onChange(of: query) { _, newValue in
            #if DEBUG
            if !newValue.isEmpty { privateLookupTodayFocus = nil }
            #endif
            selectedPosFilter = nil
            triggerSearch(newValue, mode: settings.mode)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await viewModel?.refreshWordOfTheDay(mode: settings.mode) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel?.refreshWordOfTheDay(mode: settings.mode) }
        }
        .onChange(of: settings.mode) { _, newMode in
            #if DEBUG
            privateLookupTodayFocus = nil
            #endif
            selectedPosFilter = nil
            triggerSearch(query, mode: newMode)
            Task { await viewModel?.refreshWordOfTheDay(mode: newMode) }
        }
        .sheet(item: $supportPayload) { payload in
            SupportFeedbackSheet(payload: payload)
        }
#if ENABLE_V2_PHOTO_OCR
        .sheet(isPresented: $showPhotoOcr) {
            CameraOCRView { entryId in
                navigationPath.append(entryId)
            }
        }
#endif
    }

    @ViewBuilder
    private var contentView: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            VStack(spacing: 0) {
                Picker("", selection: $activeSegment) {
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
        supportPayload = SupportEmailPayload(
            subject: "Missing word: \(query)",
            initialNote: "Please add: \(query) (\(settings.mode.title))",
            diagnostics: diagnostics
        )
    }

    private var homeScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                #if DEBUG
                let showTodayFirst = privateLookupTodayFocus != nil
                    && privateLookupTodayFocus == TodayPrivateLookup.currentScope(settings: settings)
                if showTodayFirst, let todayDashboard { todayDashboard() }
                #endif

                if let wotd = viewModel?.wordOfTheDay {
                    wordOfTheDayCard(wotd)
                }

                #if DEBUG
                if !showTodayFirst, let todayDashboard { todayDashboard() }
                #else
                if let todayDashboard {
                    todayDashboard()
                }
                #endif

                if !recent.isEmpty {
                    let items = Array(recent.prefix(5))
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(
                            title: AppLanguage.localized( "Recent searches"),
                            actionTitle: AppLanguage.localized("See all")
                        ) {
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

    private func wordOfTheDayCard(_ wotd: (entry: Entry, preview: String)) -> some View {
        let canSpeak = SpeechSpeaker.shared.canSpeak(wotd.entry.language) || (!wotd.preview.isEmpty && SpeechSpeaker.shared.canSpeak(settings.mode.partner))

        return AppCard(cornerRadius: 20, borderColor: AppTheme.accent.opacity(0.25)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 24, height: 24)
                            .background(AppTheme.accentSoft, in: Circle())
                        Text(AppLanguage.localized( "Word of the day"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    Spacer()
                    LanguageTag(language: wotd.entry.language)
                }

                HStack(alignment: .center) {
                    NavigationLink(value: wotd.entry.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .center, spacing: 8) {
                                Text(wotd.entry.headword)
                                    .font(.title2.bold())
                                    .foregroundStyle(AppTheme.textPrimary)
                                if let pos = wotd.entry.pos {
                                    PosBadge(label: pos.label)
                                }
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
                    .buttonStyle(.plain)

                    if canSpeak {
                        Button {
                            if SpeechSpeaker.shared.canSpeak(wotd.entry.language) {
                                SpeechSpeaker.shared.speak(wotd.entry.headword, language: wotd.entry.language, rate: settings.avSpeechRate)
                            } else if !wotd.preview.isEmpty {
                                let firstMeaning = wotd.preview.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? wotd.preview
                                SpeechSpeaker.shared.speak(firstMeaning, language: settings.mode.partner, rate: settings.avSpeechRate)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.subheadline.weight(.semibold))
                                if !SpeechSpeaker.shared.canSpeak(wotd.entry.language) {
                                    Text(settings.mode.partner.tag.uppercased())
                                        .font(.caption2.bold())
                                }
                            }
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(AppTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.adaptivePlain)
                        .accessibilityLabel(AppLanguage.localized( "Listen"))
                    }
                }

                if !wotd.preview.isEmpty {
                    Divider()
                    NavigationLink(value: wotd.entry.id) {
                        Text(wotd.preview)
                            .font(.body)
                            .foregroundStyle(AppTheme.textSecondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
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
