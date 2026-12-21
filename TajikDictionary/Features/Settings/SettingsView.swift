import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query private var flashcards: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]
    @State private var info: DictionaryInfo?
    @State private var exportDocument: FavoritesBackupDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var backupMessage: String?
    @State private var showPlacementTest = false
    @State private var showProfileSwitcher = false
    @State private var showPlusSheet = false
    @State private var supportPayload: SupportEmailPayload?

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Immersion Mode") {
                    Picker("L1 Support Level", selection: $settings.immersionMode) {
                        ForEach(ImmersionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }

                Section("Offline Audio & Study Packs") {
                    let enWordClips = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: false).count
                    let enSentenceClips = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true).count
                    HStack {
                        VStack(alignment: .leading) {
                            Text("English Offline Audio Pack").font(.body.weight(.medium))
                            Text("\(enWordClips) bundled audio clips (\(enSentenceClips) sentence clips)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: enWordClips > 0 ? "checkmark.circle.fill" : "speaker.wave.2.circle")
                            .foregroundStyle(enWordClips > 0 ? .green : .secondary)
                    }
                    HStack {
                        VStack(alignment: .leading) {
                            Text("A0–C2 Grammar & CEFR Packs").font(.body.weight(.medium))
                            Text("233 grammar topics & offline sentence drills").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }

                Section("Subscriptions & Support") {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(settings.studyPlan == .free ? "Jahon plans" : settings.studyPlan.title).font(.body.weight(.medium))
                            Text("Online backup, unlimited grammar checks and translations, and extra profiles").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(settings.studyPlan != .free ? "View" : "Upgrade") {
                            showPlusSheet = true
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                Section(AppLanguage.localized("App language")) {
                    Picker(AppLanguage.localized("App language"), selection: $settings.appLanguage) {
                        ForEach(AppLanguage.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(AppLanguage.localized( "Appearance")) {
                    Picker(AppLanguage.localized( "Theme"), selection: $settings.theme) {
                        ForEach(ThemeSetting.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker(AppLanguage.localized( "Word size"), selection: $settings.fontScale) {
                        ForEach(FontScaleSetting.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(AppLanguage.localized( "Pronunciation")) {
                    Toggle(AppLanguage.localized( "Slow speech (0.75×)"), isOn: $settings.slowSpeech)
                }

                Section(AppLanguage.localized( "Learning")) {
                    Button {
                        showProfileSwitcher = true
                    } label: {
                        HStack(spacing: 12) {
                            ProfileAvatarCircle(
                                avatar: settings.activeProfile.avatar,
                                colorHex: settings.activeProfile.colorHex,
                                size: 34,
                                fontSize: 17
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(settings.activeProfile.localizedDisplayName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(AppLanguage.localized( "\(min(settings.profiles.count, settings.studyPlan.profileLimit)) / \(settings.studyPlan.profileLimit) profiles"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if settings.studyPlan == .pro && settings.profiles.count >= 2 {
                        Toggle(AppLanguage.localized( "Ask “Who's learning?” on Learn tab"), isOn: $settings.askWhoIsLearning)
                    }

                    Picker(AppLanguage.localized( "Daily word goal"), selection: $settings.dailyGoal) {
                        ForEach([5, 10, 15, 20], id: \.self) { goal in
                            Text("\(goal)").tag(goal)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker(AppLanguage.localized("Weekly goal (days/week)"), selection: $settings.weeklyGoalDays) {
                        ForEach([2, 3, 5, 7], id: \.self) { days in
                            Text("\(days)").tag(days)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(AppLanguage.localized("Auto-learn every lookup"), isOn: $settings.autoLearnAllLookups)
                    Toggle(AppLanguage.localized("Daily 1-card reminder"), isOn: $settings.notificationsEnabled)
                    if settings.notificationsEnabled {
                        Picker(AppLanguage.localized("When works best for 1 minute?"), selection: $settings.routineAnchor) {
                            ForEach(RoutineAnchor.allCases, id: \.self) { anchor in
                                Text(anchor.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).tag(anchor)
                            }
                        }
                        Toggle(AppLanguage.localized("Hide meaning on lock screen"), isOn: $settings.lockScreenPrivate)
                    }

                    Button {
                        showPlacementTest = true
                    } label: {
                        LabeledContent(
                            AppLanguage.localized( "Level Test"),
                            value: settings.placementLevel.map { "\($0.rawValue) · \($0.title)" } ?? AppLanguage.localized( "Not taken")
                        )
                    }

                    NavigationLink {
                        StudyView()
                    } label: {
                        Label(AppLanguage.localized( "Flashcards"), systemImage: "graduationcap")
                    }
                    NavigationLink {
                        GrammarGuideView()
                    } label: {
                        Label(AppLanguage.localized( "Tajik Alphabet & Grammar"), systemImage: "text.book.closed")
                    }
                }

                Section(AppLanguage.localized( "Backup & Transfer")) {
                    HStack(spacing: 12) {
                        Image(systemName: "icloud.and.arrow.up")
                            .foregroundStyle(AppTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLanguage.localized( "Local backup"))
                                .font(.subheadline.weight(.semibold))
                            Text("Export your profiles as a file. Online backup is available with Plus.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        if let data = try? settings.exportAllProfilesData() {
                            exportDocument = FavoritesBackupDocument(data: data)
                            isExporting = true
                        }
                    } label: {
                        Label(AppLanguage.localized( "Export all profiles (iCloud Drive / JSON)"), systemImage: "square.and.arrow.up")
                    }

                    Button {
                        isImporting = true
                    } label: {
                        Label(AppLanguage.localized( "Restore profiles from backup (JSON)"), systemImage: "square.and.arrow.down")
                    }

                    if let backupMessage {
                        Text(backupMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(AppLanguage.localized( "About")) {
                    LabeledContent(AppLanguage.localized( "App"), value: "\(BrandConfig.appDisplayName) 0.3.0")
                    LabeledContent(AppLanguage.localized( "Dictionary version"), value: info?.dataVersion ?? "…")
                    if let formatted = DictionaryStatsFormatter.formatLines(from: info?.stats) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppLanguage.localized( "Offline word counts"))
                            Text(formatted.languagesLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let extrasLine = formatted.extrasLine {
                                Text(extrasLine)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        let diagnostics = SupportDiagnostics.buildSummary(extraContext: [
                            ("App language", settings.appLanguage.rawValue),
                            ("Dictionary mode", settings.mode.title),
                            ("Kid mode", settings.activeProfile.isChild ? "true" : "false"),
                            ("Ads enabled", AdConfig.isEnabled ? "true" : "false"),
                        ])
                        supportPayload = SupportEmailPayload(
                            subject: "\(BrandConfig.appDisplayName) Feedback",
                            initialNote: "",
                            diagnostics: diagnostics
                        )
                    } label: {
                        Label(AppLanguage.localized("Report a mistake / Suggest a word"), systemImage: "envelope")
                    }
                    Link(destination: AppWebLinks.website) {
                        Label(AppLanguage.localized( "Website"), systemImage: "globe")
                    }
                    Link(destination: AppWebLinks.support) {
                        Label(AppLanguage.localized( "Support"), systemImage: "questionmark.circle")
                    }
                    Link(destination: AppWebLinks.privacyPolicy) {
                        Label(AppLanguage.localized( "Privacy Policy"), systemImage: "hand.raised.square")
                    }
                    Link(destination: AppWebLinks.termsOfUse) {
                        Label(AppLanguage.localized( "Terms of Use"), systemImage: "doc.text")
                    }
                    Text(AppLanguage.localized("Frequency data: Leipzig Corpora Collection (CC BY 4.0) & OpenSubtitles 2018"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if AdsManager.shared.isPrivacyOptionsRequired {
                        Button {
                            Task { await AdsManager.shared.presentPrivacyOptions() }
                        } label: {
                            Label(AppLanguage.localized( "Privacy settings"), systemImage: "hand.raised")
                        }
                    }
                }
            }
            .navigationTitle(AppLanguage.localized( "Settings"))
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .task {
                info = try? await repository?.info()
            }
            .fullScreenCover(isPresented: $showPlacementTest) {
                PlacementTestView()
            }
            .sheet(isPresented: $showProfileSwitcher) {
                ProfileSwitcherSheet()
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "zabonomuz-profiles"
            ) { result in
                switch result {
                case .success:
                    backupMessage = AppLanguage.localized( "Exported \(favorites.count + flashcards.count) saved words")
                case .failure:
                    backupMessage = AppLanguage.localized( "Could not save backup file")
                }
            }
            .fileImporter(
                isPresented: $isImporting,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    guard let repository else { return }
                    Task { @MainActor in
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let data = try Data(contentsOf: url)
                            let importedCount = try await settings.importProfilesBackup(from: data) { id, lang, word, preview in
                                try await repository.backupEntryID(id, lang, word, preview)
                            }
                            backupMessage = AppLanguage.localized( "Imported \(importedCount) saved words")
                        } catch SettingsStore.ProfileImportError.needsPro {
                            backupMessage = AppLanguage.localized("Restoring additional profiles requires Jahon Pro.")
                        } catch {
                            backupMessage = AppLanguage.localized( "Could not read backup file")
                        }
                    }
                case .failure:
                    backupMessage = AppLanguage.localized( "Could not read backup file")
                }
            }
            .sheet(item: $supportPayload) { payload in
                SupportFeedbackSheet(payload: payload)
            }
            .sheet(isPresented: $showPlusSheet) {
                PlusPaywallSheetView()
            }
        }
    }
}

struct FormattedDictionaryStats: Equatable {
    let languagesLine: String
    let extrasLine: String?
}

private enum AppWebLinks {
    private static var isRussian: Bool {
        AppLanguage.current != .english
    }

    static var website: URL {
        URL(string: isRussian
            ? "https://shohrukh-akhmatov.github.io/tajikdictionary/?lang=ru"
            : "https://shohrukh-akhmatov.github.io/tajikdictionary/")!
    }

    static var support: URL {
        URL(string: isRussian
            ? "https://shohrukh-akhmatov.github.io/support/?lang=ru"
            : "https://shohrukh-akhmatov.github.io/support/")!
    }

    static var privacyPolicy: URL {
        URL(string: isRussian
            ? "https://shohrukh-akhmatov.github.io/tajikdictionary/ru/privacy.html"
            : "https://shohrukh-akhmatov.github.io/tajikdictionary/en/privacy.html")!
    }

    static var termsOfUse: URL {
        URL(string: isRussian
            ? "https://shohrukh-akhmatov.github.io/tajikdictionary/ru/terms.html"
            : "https://shohrukh-akhmatov.github.io/tajikdictionary/en/terms.html")!
    }
}

enum DictionaryStatsFormatter {
    private static func formatCount(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    static func formatLines(from rawStats: String?) -> FormattedDictionaryStats? {
        guard let rawStats,
              let data = rawStats.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        func intValue(_ key: String) -> Int? {
            if let num = dict[key] as? NSNumber { return num.intValue }
            if let str = dict[key] as? String { return Int(str) }
            return nil
        }

        var langParts: [String] = []
        if let tg = intValue("tg"), tg > 0 {
            langParts.append("\(Language.tajik.title): \(formatCount(tg))")
        }
        if let ru = intValue("ru"), ru > 0 {
            langParts.append("\(Language.russian.title): \(formatCount(ru))")
        }
        if let en = intValue("en"), en > 0 {
            langParts.append("\(Language.english.title): \(formatCount(en))")
        }
        guard !langParts.isEmpty else { return nil }

        var extraParts: [String] = []
        if let tr = intValue("translations"), tr > 0 {
            extraParts.append("\(AppLanguage.localized( "Translations")): \(formatCount(tr))")
        }
        if let cloze = intValue("cloze_cards"), cloze > 0 {
            extraParts.append("\(AppLanguage.localized( "Practice sentences")): \(formatCount(cloze))")
        } else if let examples = intValue("examples"), examples > 0 {
            extraParts.append("\(AppLanguage.localized( "Practice sentences")): \(formatCount(examples))")
        }

        return FormattedDictionaryStats(
            languagesLine: langParts.joined(separator: " · "),
            extrasLine: extraParts.isEmpty ? nil : extraParts.joined(separator: " · ")
        )
    }
}
