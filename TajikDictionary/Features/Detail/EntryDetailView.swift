import SwiftData
import SwiftUI

private struct ExplainSentenceTarget: Identifiable {
    let id = UUID()
    let text: String
}

struct EntryDetailView: View {
    @ScaledMetric(relativeTo: .title) private var textSize34: CGFloat = 34
    let entryId: Int64

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var favorites: [FavoriteItem]
    @Query private var progressItems: [FlashcardProgress]
    @State private var detail: EntryDetail?
    @State private var learnerDetail: LearnerDetail?
    @State private var isLoading = true
    @State private var copied = false
    @State private var showAiSheet = false
    @State private var showSuggestAlert = false
    @State private var suggestedExample = ""
    @State private var exampleSubmitted = false
    @State private var revealedL1 = false
    @State private var sentenceToExplain: ExplainSentenceTarget?

    #if DEBUG
    @Environment(\.savedWordProfileOrigin) private var savedWordProfileOrigin
    @State private var witnessedFavoriteSave: WitnessedFavoriteSave?

    private struct WitnessedFavoriteSave {
        let id = UUID()
        let loaded: DictionaryRepository.WitnessedFavoriteDetail
        let origin: SavedWordProfileOrigin?
        let contextID: ObjectIdentifier
        let mode: DictionaryMode
        let repository: DictionaryRepository
    }
    #endif

    init(entryId: Int64) {
        self.entryId = entryId
        _favorites = Query(filter: #Predicate<FavoriteItem> { $0.entryId == entryId })
        _progressItems = Query(filter: #Predicate<FlashcardProgress> { $0.entryId == entryId })
    }

    private var isFavorite: Bool { !favorites.isEmpty }
    private var cardProgress: FlashcardProgress? { progressItems.first }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else if let detail {
                detailScrollView(detail)
            } else {
                ContentUnavailableView(AppLanguage.localized( "Word not found"), systemImage: "book.closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            }
        }
        // The tab's pinned banner switches to the word-detail ad unit while this screen is shown.
        .onAppear { AdsManager.shared.entryScreensVisible += 1 }
        .onDisappear {
            AdsManager.shared.entryScreensVisible = max(0, AdsManager.shared.entryScreensVisible - 1)
            SpeechSpeaker.shared.stop()
            #if DEBUG
            witnessedFavoriteSave = nil
            #endif
        }
        .navigationTitle(detail?.entry.headword ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let detail {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: favoriteAction(for: detail)) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .foregroundStyle(isFavorite ? AppTheme.accent : AppTheme.textSecondary)
                    }
                    .accessibilityLabel(AppLanguage.localized( "Favorite"))
                }
            }
        }
        .task(id: entryId) {
            isLoading = true
            revealedL1 = false
            #if DEBUG
            witnessedFavoriteSave = nil
            if let repository, repository.requiresWitnessedFavoriteSave {
                let origin = savedWordProfileOrigin
                let contextID = ObjectIdentifier(modelContext)
                let mode = settings.mode
                let loaded = try? await repository.witnessedDetailForSaving(id: entryId, mode: mode)
                let learner = try? await repository.fetchLearnerDetail(entryId: entryId, baseLang: mode.base)
                guard !Task.isCancelled else { return }
                detail = loaded?.detail
                learnerDetail = learner
                if let loaded {
                    witnessedFavoriteSave = WitnessedFavoriteSave(
                        loaded: loaded, origin: origin, contextID: contextID, mode: mode, repository: repository
                    )
                }
                isLoading = false
                return
            }
            #endif
            let loaded = try? await repository?.detail(id: entryId, mode: settings.mode)
            let learner = try? await repository?.fetchLearnerDetail(entryId: entryId, baseLang: settings.mode.base)
            detail = loaded
            learnerDetail = learner
            isLoading = false
            if let loaded {
                recordHistory(loaded)
            }
        }
        .sheet(isPresented: $showAiSheet) {
            if let detail {
                AiExplainSheet(detail: detail, preferredLanguage: settings.mode.translationTarget(for: detail.entry.language))
            }
        }
        .sheet(item: $sentenceToExplain) { target in
            SentenceExplainerSheet(sentenceText: target.text) {
                sentenceToExplain = nil
            }
        }
        .alert(AppLanguage.localized("Suggest an example"), isPresented: $showSuggestAlert) {
            TextField(AppLanguage.localized("Write a short natural sentence using this word"), text: $suggestedExample)
            Button(AppLanguage.localized("Submit")) {
                guard let detail, !suggestedExample.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                let sentence = suggestedExample.trimmingCharacters(in: .whitespaces)
                suggestedExample = ""
                exampleSubmitted = true
                Task {
                    _ = await SupabaseSyncClient.shared.submitContentFeedback(
                        installId: settings.installId,
                        entryId: detail.entry.id,
                        headword: detail.entry.headword,
                        feedbackType: "example_suggestion",
                        payload: ["sentence": sentence]
                    )
                }
            }
            Button(AppLanguage.localized("Cancel"), role: .cancel) { }
        }
        .safeAreaInset(edge: .bottom) {
            if let detail {
                VStack(spacing: 0) {
                    Divider()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                        Button {
                            if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                                SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                            }
                        } label: {
                            Label(AppLanguage.localized("Listen"), systemImage: "speaker.wave.2.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(!SpeechSpeaker.shared.canSpeak(detail.entry.language))

                        Button(action: favoriteAction(for: detail)) {
                            Label(AppLanguage.localized("Save"), systemImage: isFavorite ? "star.fill" : "star")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button {
                            queueForPractice(detail)
                        } label: {
                            Label(AppLanguage.localized("Study"), systemImage: "graduationcap")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)

                        ShareLink(item: shareText(for: detail)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                                .padding(8)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(AppLanguage.localized("Share"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                }
            }
        }
    }

    private struct LanguageSenseGroup: Identifiable {
        var id: String { language.rawValue }
        let language: Language
        let translations: [Translation]
    }

    @ViewBuilder
    private func detailScrollView(_ detail: EntryDetail) -> some View {
        let preferred = settings.mode.translationTarget(for: detail.entry.language)
        let excludedLanguage: Language? = switch detail.entry.language {
        case .tajik: .uzbek
        case .uzbek: .tajik
        default: nil
        }
        let allTranslations = detail.translations.values
            .flatMap { $0 }
            .filter { excludedLanguage == nil || $0.language != excludedLanguage }
        let groupedByLang = Dictionary(grouping: allTranslations, by: \.language)
        let sortedLangs = groupedByLang.keys.sorted { lhs, rhs in
            if lhs == preferred, rhs != preferred { return true }
            if rhs == preferred, lhs != preferred { return false }
            return lhs.rawValue < rhs.rawValue
        }
        let languageGroups: [LanguageSenseGroup] = sortedLangs.map { lang in
            LanguageSenseGroup(language: lang, translations: (groupedByLang[lang] ?? []).sorted(by: { $0.position < $1.position }))
        }

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Hero Word Card
                AppCard(cornerRadius: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            LanguageTag(language: detail.entry.language)
                            if let pos = detail.entry.pos {
                                PosBadge(label: pos.label)
                            }
                            if let cefr = detail.entry.cefrLevel, !cefr.isEmpty {
                                PosBadge(label: cefr)
                            }
                            if let tag = detail.entry.examTag, !tag.isEmpty {
                                PosBadge(label: Self.examBadgeLabel(tag))
                            }
                            if let topic = detail.entry.topic {
                                NavigationLink {
                                    TopicEntriesView(topic: topic)
                                } label: {
                                    Text(TopicLocalization.displayName(for: topic))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(detail.entry.stressedHeadword ?? detail.entry.headword)
                            .font(.system(size: textSize34 * settings.fontScale.multiplier, weight: .bold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .textSelection(.enabled)

                        if let ipa = detail.entry.ipa, !ipa.isEmpty {
                            Text(ipa)
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                                .textSelection(.enabled)
                        }

                        if detail.entry.language == .tajik {
                            let latin = TajikTransliterator.toLatin(detail.entry.headword)
                            if !latin.isEmpty {
                                Text("/\(latin)/")
                                    .font(.headline.italic())
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }

                        FlowLayout(spacing: 8) {
                            if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                                Button {
                                    SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                                } label: {
                                    Label(AppLanguage.localized( "Listen"), systemImage: "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.adaptivePlain)

                                Button {
                                    SpeechSpeaker.shared.speakSlow(detail.entry.headword, language: detail.entry.language)
                                } label: {
                                    Label(AppLanguage.localized("Slow 0.65×"), systemImage: "tortoise.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.adaptivePlain)
                            }

                            Button {
                                showAiSheet = true
                            } label: {
                                Label(AppLanguage.localized("Explain with AI"), systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.adaptivePlain)

                            Button {
                                UIPasteboard.general.string = shareText(for: detail)
                                copied = true
                            } label: {
                                Label(
                                    copied ? AppLanguage.localized( "Copied") : AppLanguage.localized( "Copy"),
                                    systemImage: copied ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.adaptivePlain)
                        }

                        if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                            Text(AppLanguage.localized("Synthetic speech"))
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .padding(18)
                }

                // Homographs / Other parts of speech (e.g. соҳибӣ n. vs adj.)
                if !detail.homographs.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Other meanings & parts of speech"))
                    AppCard(backgroundColor: AppTheme.cardSubtle) {
                        ForEach(Array(detail.homographs.enumerated()), id: \.element.id) { idx, item in
                            NavigationLink(value: item.id) {
                                HStack(spacing: 10) {
                                    if let pos = item.pos {
                                        PosBadge(label: pos.label)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.headword)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        if !item.preview.isEmpty {
                                            Text(item.preview)
                                                .font(.subheadline)
                                                .foregroundStyle(AppTheme.textSecondary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.65)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(.plain)

                            if idx < detail.homographs.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                }

                // Schema v5 Learner Senses (graded EN definition + L1 gloss + aligned example)
                if let learnerDetail, !learnerDetail.senses.isEmpty {
                    SectionHeader(title: AppLanguage.localized("Learner Senses"))
                    AppCard {
                        ForEach(Array(learnerDetail.senses.enumerated()), id: \.element.id) { idx, sense in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("\(sense.order)")
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.accentSoft, in: Capsule())
                                    if let pat = sense.grammarPattern, !pat.isEmpty {
                                        PosBadge(label: pat)
                                    }
                                    if let cefr = sense.cefrLevel, !cefr.isEmpty {
                                        PosBadge(label: cefr)
                                    }
                                }
                                if let defEn = sense.defEn, !defEn.isEmpty {
                                    Text(defEn)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.textPrimary)
                                }
                                if revealedL1 || settings.immersionMode == .support {
                                    let gloss = sense.glosses[settings.mode.base.rawValue]?.gloss
                                        ?? sense.glosses[preferred.rawValue]?.gloss
                                        ?? sense.glosses.values.first?.gloss
                                    if let gloss, !gloss.isEmpty {
                                        Text(gloss)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }
                                if let ex = sense.examples.first?.enText, !ex.isEmpty {
                                    HStack(spacing: 8) {
                                        Text("\"\(ex)\"")
                                            .font(.subheadline.italic())
                                            .foregroundStyle(AppTheme.textSecondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if SpeechSpeaker.shared.canSpeak(.english) {
                                            Button {
                                                SpeechSpeaker.shared.speak(ex, language: .english, rate: settings.avSpeechRate)
                                            } label: {
                                                Image(systemName: "speaker.wave.2.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.accent)
                                            }
                                            .buttonStyle(.adaptivePlain)
                                        }
                                    }
                                }
                            }
                            .padding(14)

                            if idx < learnerDetail.senses.count - 1 {
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                }

                // Language-Grouped Translations
                if !languageGroups.isEmpty {
                    AppCard {
                        ForEach(Array(languageGroups.enumerated()), id: \.element.id) { groupIdx, group in
                            VStack(alignment: .leading, spacing: 0) {
                                if languageGroups.count > 1 {
                                    HStack(spacing: 8) {
                                        LanguageTag(language: group.language)
                                        Text(group.language.displayName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                        Spacer()
                                        if settings.immersionMode != .support && !revealedL1 {
                                            Button("Tap to reveal L1") {
                                                revealedL1 = true
                                            }
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.cardSubtle.opacity(0.7))
                                }

                                let shouldBlurL1 = !revealedL1 && (
                                    settings.immersionMode == .immersion ||
                                    (settings.immersionMode == .bridge && groupIdx > 0)
                                )

                                ForEach(Array(group.translations.enumerated()), id: \.element.id) { idx, tr in
                                    let blurThisRow = shouldBlurL1 && !(settings.immersionMode == .bridge && idx == 0 && groupIdx == 0)
                                    HStack(spacing: 12) {
                                        NavigationLink(value: tr.entryId) {
                                            HStack(spacing: 12) {
                                                LanguageTag(language: tr.language)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(tr.headword)
                                                            .font(.body.weight(.medium))
                                                            .foregroundStyle(AppTheme.textPrimary)
                                                            .blur(radius: blurThisRow ? 6 : 0)
                                                        if let pos = tr.pos {
                                                            PosBadge(label: pos.label)
                                                        }
                                                    }
                                                    .contentShape(Rectangle())
                                                    .onTapGesture {
                                                        if blurThisRow { revealedL1 = true }
                                                    }
                                                    if tr.language == .tajik {
                                                        let latin = TajikTransliterator.toLatin(tr.headword)
                                                        if !latin.isEmpty {
                                                            Text("/\(latin)/")
                                                                .font(.caption.italic())
                                                                .foregroundStyle(AppTheme.accent)
                                                        }
                                                    }
                                                    if let note = tr.note {
                                                        Text("(\(note))")
                                                            .font(.caption)
                                                            .foregroundStyle(AppTheme.textSecondary)
                                                    }
                                                }
                                                Spacer(minLength: 0)
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        if SpeechSpeaker.shared.canSpeak(tr.language) {
                                            Button {
                                                SpeechSpeaker.shared.speak(tr.headword, language: tr.language, rate: settings.avSpeechRate)
                                            } label: {
                                                Image(systemName: "speaker.wave.2.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.accent)
                                                    .frame(width: 30, height: 30)
                                            }
                                            .buttonStyle(.adaptivePlain)
                                            .accessibilityLabel(AppLanguage.localized( "Listen"))
                                        }

                                        NavigationLink(value: tr.entryId) {
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)

                                    if idx < group.translations.count - 1 {
                                        Divider().padding(.horizontal, 16)
                                    }
                                }
                            }

                            if groupIdx < languageGroups.count - 1 {
                                Divider()
                            }
                        }
                    }
                    if settings.immersionMode != .support && !revealedL1 {
                        Button {
                            revealedL1 = true
                        } label: {
                            Label("Immersion Mode Active — Tap to Reveal L1", systemImage: "eye")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                // Examples
                if !detail.examples.isEmpty {
                    let leadWithUzbek = detail.entry.language == .uzbek || settings.mode.base == .uzbek
                    SectionHeader(title: AppLanguage.localized( "Examples"))
                    ForEach(detail.examples) { ex in
                        let useUzbekLead = leadWithUzbek && !(ex.uz ?? "").isEmpty
                        let leadText = useUzbekLead ? (ex.uz ?? ex.tg) : ex.tg
                        let leadLang: Language = useUzbekLead ? .uzbek : .tajik
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(leadText)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        if leadLang == .tajik {
                                            let exLatin = TajikTransliterator.toLatin(leadText)
                                            if !exLatin.isEmpty {
                                                Text("/\(exLatin)/")
                                                    .font(.caption.italic())
                                                    .foregroundStyle(AppTheme.accent)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if SpeechSpeaker.shared.canSpeak(leadLang) {
                                        Button {
                                            SpeechSpeaker.shared.speak(leadText, language: leadLang, rate: settings.avSpeechRate)
                                        } label: {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        .buttonStyle(.adaptivePlain)
                                    }
                                }

                                if let ru = ex.ru {
                                    exampleLine(language: .russian, text: ru)
                                }
                                if let en = ex.en {
                                    exampleLine(language: .english, text: en)
                                }
                                if !useUzbekLead, detail.entry.language != .tajik, leadWithUzbek, let uz = ex.uz {
                                    exampleLine(language: .uzbek, text: uz)
                                }

                                let explainTarget = (ex.en?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                                    ? (ex.en ?? leadText)
                                    : leadText
                                Button {
                                    sentenceToExplain = ExplainSentenceTarget(text: explainTarget)
                                } label: {
                                    Label("Break down sentence", systemImage: "text.magnifyingglass")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .buttonStyle(.adaptivePlain)
                                .padding(.top, 2)
                            }
                            .padding(16)
                        }
                    }
                } else {
                    Button {
                        showSuggestAlert = true
                    } label: {
                        Label(
                            exampleSubmitted ? AppLanguage.localized("Accepted! Sent for dictionary review.") : AppLanguage.localized("Suggest an example"),
                            systemImage: "square.and.pencil"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(exampleSubmitted)
                }

                // Common phrases
                if !detail.phrases.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Common phrases"))
                    AppCard {
                        ForEach(Array(detail.phrases.enumerated()), id: \.element.id) { idx, item in
                            NavigationLink(value: item.id) {
                                HStack {
                                    WordRowView(
                                        language: item.language,
                                        headword: item.headword,
                                        pos: item.pos,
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

                            if idx < detail.phrases.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                }

                // Synonyms
                if !detail.synonyms.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Synonyms"))
                    FlowLayout(spacing: 8) {
                        ForEach(detail.synonyms) { item in
                            relatedChip(item)
                        }
                    }
                }

                // Related words
                if !detail.relatedWords.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Related words"))
                    FlowLayout(spacing: 8) {
                        ForEach(detail.relatedWords) { item in
                            relatedChip(item)
                        }
                    }
                }

                // Schema v5 Lexical Enrichment (when available)
                if let learnerDetail {
                    if !learnerDetail.warnings.isEmpty {
                        SectionHeader(title: "Usage & L1 Warnings")
                        ForEach(learnerDetail.warnings) { w in
                            AppCard(backgroundColor: Color.orange.opacity(0.08)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(w.title).font(.subheadline.weight(.bold)).foregroundStyle(.orange)
                                    Text(w.explanation).font(.caption).foregroundStyle(AppTheme.textPrimary)
                                }
                                .padding(14)
                            }
                        }
                    }

                    if !learnerDetail.collocations.isEmpty {
                        SectionHeader(title: "Common Collocations")
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(learnerDetail.collocations.prefix(6)) { col in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(col.phrase).font(.subheadline.weight(.semibold))
                                        if let ex = col.exampleEn, !ex.isEmpty {
                                            Text(ex).font(.caption).foregroundStyle(AppTheme.textSecondary)
                                        }
                                    }
                                    Divider()
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !learnerDetail.phrasalExpressions.isEmpty {
                        SectionHeader(title: "Phrasal Verbs & Idioms")
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(learnerDetail.phrasalExpressions.prefix(6)) { phr in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(phr.phrase).font(.subheadline.weight(.semibold))
                                        if let defEn = phr.defEn, !defEn.isEmpty {
                                            Text(defEn).font(.caption).foregroundStyle(AppTheme.textSecondary)
                                        }
                                    }
                                    Divider()
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !learnerDetail.wordFamily.isEmpty {
                        SectionHeader(title: "Word Family")
                        FlowLayout(spacing: 8) {
                            ForEach(learnerDetail.wordFamily) { link in
                                if let targetId = link.entryId, targetId != detail.entry.id {
                                    NavigationLink(value: targetId) {
                                        PosBadge(label: "\(link.headword) (\(link.pos))")
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    PosBadge(label: "\(link.headword) (\(link.pos))")
                                }
                            }
                        }
                    }
                }

                // Integrated Word Trainer Learning Card
                if [Language.tajik, .uzbek, .russian].contains(detail.entry.language) {
                    let isMastered = cardProgress?.isKnownSkipped == true || (cardProgress?.masteryStage ?? 0) >= 4
                    let stage = isMastered ? 4 : min(4, max(0, cardProgress?.masteryStage ?? 0))

                    AppCard(borderColor: AppTheme.accent.opacity(0.25)) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                HStack(spacing: 8) {
                                    Image(systemName: "graduationcap.fill")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.accentSoft, in: Circle())
                                    Text(AppLanguage.localized( "Word Trainer"))
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.textPrimary)
                                }
                                Spacer()
                                Text(learningStatusLabel(for: cardProgress))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isMastered ? AppTheme.onAccentSoft : AppTheme.textSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(isMastered ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                            }

                            HStack(spacing: 6) {
                                ForEach(1...4, id: \.self) { step in
                                    Capsule()
                                        .fill(step <= stage ? AppTheme.accent : AppTheme.cardSubtle)
                                        .frame(height: 6)
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    queueForPractice(detail)
                                } label: {
                                    Label(
                                        cardProgress == nil
                                            ? AppLanguage.localized( "Add to Learning Queue")
                                            : AppLanguage.localized( "Practice Again"),
                                        systemImage: "plus.circle"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)

                                if !isMastered {
                                    Button {
                                        markKnown(detail)
                                    } label: {
                                        Label(AppLanguage.localized( "Mark as Known"), systemImage: "checkmark.circle")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.background)
    }

    @ViewBuilder
    private func exampleLine(language: Language, text: String) -> some View {
        HStack(spacing: 8) {
            LanguageTag(language: language)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if SpeechSpeaker.shared.canSpeak(language) {
                Button {
                    SpeechSpeaker.shared.speak(text, language: language, rate: settings.avSpeechRate)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.adaptivePlain)
            }
        }
    }

    private func relatedChip(_ item: SearchResult) -> some View {
        NavigationLink(value: item.id) {
            HStack(spacing: 6) {
                Text(item.headword)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.textPrimary)
                if let pos = item.pos {
                    Text(pos.label)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.border.opacity(0.7), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func previewString(for detail: EntryDetail, mode: DictionaryMode? = nil) -> String {
        let activeMode = mode ?? settings.mode
        let target = activeMode.translationTarget(for: detail.entry.language)
        return (detail.translations[target] ?? [])
            .prefix(4)
            .map(\.headword)
            .joined(separator: ", ")
    }

    @MainActor
    private func favoriteAction(for detail: EntryDetail) -> () -> Void {
        #if DEBUG
        if repository?.requiresWitnessedFavoriteSave == true {
            let captured = witnessedFavoriteSave
            return {
                guard !isLoading, let captured, witnessedFavoriteSave?.id == captured.id,
                      repository === captured.repository,
                      detail.entry.id == captured.loaded.detail.entry.id, settings.mode == captured.mode else { return }
                let entry = captured.loaded.detail.entry
                let item = FavoriteItem(
                    entryId: entry.id, lang: entry.language.rawValue, headword: entry.headword,
                    preview: previewString(for: captured.loaded.detail, mode: captured.mode)
                )
                item.savedPracticeSourceReceipt = captured.loaded.sourceReceipt
                _ = WitnessedFavoriteWriter.insertFresh(
                    item, origin: captured.origin, capturedContextID: captured.contextID,
                    settings: settings, context: modelContext
                )
            }
        }
        return {
            guard repository?.requiresWitnessedFavoriteSave != true else { return }
            toggleFavorite(detail)
        }
        #else
        return { toggleFavorite(detail) }
        #endif
    }

    private func toggleFavorite(_ detail: EntryDetail) {
        if let existing = favorites.first {
            let deletedId = existing.entryId
            modelContext.delete(existing)
            settings.recordDeletedFavoriteId(deletedId)
        } else {
            let item = FavoriteItem(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: previewString(for: detail)
            )
            modelContext.insert(item)
            settings.clearDeletedFavoriteId(detail.entry.id)
        }
    }

    @State private var recordedEntryID: Int64?

    private func recordHistory(_ detail: EntryDetail) {
        guard recordedEntryID != detail.entry.id else { return }
        recordedEntryID = detail.entry.id
        let id = detail.entry.id
        let descriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.entryId == id })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.viewedAt = .now
            existing.preview = previewString(for: detail)
            existing.lookupCount += 1
        } else {
            modelContext.insert(HistoryItem(
                entryId: id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: previewString(for: detail)
            ))
        }

        let allDesc = FetchDescriptor<HistoryItem>(sortBy: [SortDescriptor(\.viewedAt, order: .reverse)])
        if let all = try? modelContext.fetch(allDesc), all.count > HistoryItem.maxItems {
            for extra in all.dropFirst(HistoryItem.maxItems) {
                modelContext.delete(extra)
            }
        }
    }

    private func shareText(for detail: EntryDetail) -> String {
        var lines = ["\(detail.entry.headword) [\(detail.entry.language.tag)]"]
        for (lang, list) in detail.translations.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            lines.append("\(lang.tag): \(list.map(\.headword).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    private func learningStatusLabel(for item: FlashcardProgress?) -> String {
        guard let item else { return AppLanguage.localized( "Not studied yet") }
        if item.isKnownSkipped || item.masteryStage >= 4 {
            return AppLanguage.localized( "Mastered / Known")
        }
        return "\(AppLanguage.localized( "Learning")) · \(AppLanguage.localized( "Stage")) \(item.masteryStage)/4"
    }

    private static func examBadgeLabel(_ tag: String) -> String {
        switch tag {
        case "ielts": return "IELTS"
        case "toefl": return "TOEFL"
        case "torfl_patent": return "TORFL"
        default: return tag.uppercased()
        }
    }

    private func queueForPractice(_ detail: EntryDetail) {
        let now = Date.now
        let studyPreview = previewString(for: detail, mode: settings.studyMode)
        let preview = studyPreview.isEmpty ? previewString(for: detail) : studyPreview
        if let existing = cardProgress {
            existing.revokeSavedPracticeTargetReceiptForUnwitnessedMutation()
            existing.isKnownSkipped = false
            existing.masteryStage = 0
            existing.stabilityDays = 0.25
            existing.nextReviewAt = now
            existing.lastReviewedAt = existing.lastReviewedAt ?? now
            existing.preview = preview
        } else {
            modelContext.insert(FlashcardProgress(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                repetitions: 0,
                intervalDays: 0,
                easeFactor: 2.5,
                nextReviewAt: now,
                masteryStage: 0,
                stabilityDays: 0.25,
                lapses: 0,
                lastReviewedAt: now,
                isKnownSkipped: false
            ))
        }
        try? modelContext.save()
    }

    private func markKnown(_ detail: EntryDetail) {
        let now = Date.now
        let future = now.addingTimeInterval(180 * WordGameEngine.daySeconds)
        let studyPreview = previewString(for: detail, mode: settings.studyMode)
        let preview = studyPreview.isEmpty ? previewString(for: detail) : studyPreview
        if let existing = cardProgress {
            existing.revokeSavedPracticeTargetReceiptForUnwitnessedMutation()
            existing.isKnownSkipped = true
            existing.masteryStage = 4
            existing.stabilityDays = 180
            existing.nextReviewAt = future
            existing.lastReviewedAt = now
            existing.preview = preview
        } else {
            modelContext.insert(FlashcardProgress(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                repetitions: 1,
                intervalDays: 180,
                easeFactor: 2.5,
                nextReviewAt: future,
                masteryStage: 4,
                stabilityDays: 180,
                lapses: 0,
                lastReviewedAt: now,
                isKnownSkipped: true
            ))
        }
        try? modelContext.save()
    }
}

#if DEBUG
@MainActor
enum WitnessedFavoriteWriter {
    static func insertFresh(
        _ item: FavoriteItem, origin: SavedWordProfileOrigin?, capturedContextID: ObjectIdentifier,
        settings: SettingsStore, context: ModelContext
    ) -> Bool {
        guard let origin,
              context === context.container.mainContext,
              ObjectIdentifier(context) == capturedContextID,
              origin.isCurrent(settings: settings, context: context),
              item.savedPracticeSourceReceipt?.isEmpty == false,
              !context.hasChanges else { return false }

        let id = item.entryId
        var request = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
        request.fetchLimit = 1
        guard let existing = try? context.fetch(request), existing.isEmpty,
              origin.isCurrent(settings: settings, context: context),
              !context.hasChanges else { return false }

        // In-process MainActor path only. The clean context makes rollback local
        // to this insertion; SwiftData uniqueness is not a cross-writer lock.
        context.insert(item)
        do {
            try context.save()
        } catch {
            context.rollback()
            return false
        }

        guard origin.isCurrent(settings: settings, context: context) else { return false }
        settings.clearDeletedFavoriteId(id, profileId: origin.profileID)
        return true
    }
}
#endif
