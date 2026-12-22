import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsExternalLinkScope: Equatable {
    let owner: WordGameMountedOwner
    let visit: UUID
    let localeRevision: UUID
}

struct SettingsExternalLinkRequest: Identifiable, Equatable {
    let id: UUID
    let scope: SettingsExternalLinkScope
    let target: SettingsExternalDestination
    let language: AppLanguage
    let url: URL

    func isCurrent(_ current: SettingsExternalLinkScope?, language: AppLanguage) -> Bool {
        current == scope && self.language == language &&
            url.absoluteString == target.url(language: language).absoluteString
    }
}

/// The existing parental challenge authorizes exactly one captured link, never
/// a general permission or a later action for another learner.
struct SettingsExternalLinkGate {
    private(set) var pending: SettingsExternalLinkRequest?
    // Remains occupied until this presentation actually dismisses, even after
    // success or invalidation. A successor cannot begin during old dismissal.
    private(set) var presentedID: UUID?

    static func adultURL(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                         language: AppLanguage) -> URL? {
        guard request.scope.owner.kind == .adult, request.isCurrent(current, language: language) else { return nil }
        return request.url
    }

    static func permitsAdsPrivacy(_ rendered: SettingsExternalLinkScope?, current: SettingsExternalLinkScope?,
                                   sdkChild: Bool, required: Bool) -> Bool {
        guard let rendered, rendered == current, rendered.owner.kind == .adult else { return false }
        return !sdkChild && required
    }

    mutating func beginChild(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                             language: AppLanguage) -> Bool {
        guard pending == nil, presentedID == nil, request.scope.owner.kind == .child,
              request.isCurrent(current, language: language) else { return false }
        pending = request
        presentedID = request.id
        return true
    }

    mutating func consumeChild(_ request: SettingsExternalLinkRequest, current: SettingsExternalLinkScope?,
                               language: AppLanguage) -> URL? {
        guard pending == request else { return nil }
        pending = nil
        guard request.scope.owner.kind == .child, request.isCurrent(current, language: language) else { return nil }
        return request.url
    }

    mutating func retire() { pending = nil }

    mutating func finishDismissal(_ id: UUID) {
        guard presentedID == id else { return }
        if pending?.id == id { pending = nil }
        presentedID = nil
    }
}

struct SettingsView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(SettingsStore.self) private var settings

    @Query private var dailyLogs: [DailyStudyLog]
    @State private var info: DictionaryInfo?
    @State private var exportDocument: FavoritesBackupDocument?
    @State private var isExporting = false
    @State private var backupOwner: WordGameMountedOwner?
    @State private var isImporting = false
    @State private var backupMessage: String?
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var placementLaunch: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var showProfileSwitcher = false
    @State private var showPlusSheet = false
    @State private var supportPayload: SupportEmailPayload?
    @State private var externalMountedOwner: WordGameMountedOwner?
    @State private var externalOwnerCaptured = false
    @State private var externalVisit: UUID?
    @State private var externalLocaleRevision = UUID()
    @State private var externalLinkGate = SettingsExternalLinkGate()
    @State private var parentLinkRequest: SettingsExternalLinkRequest?
    @State private var privacyActionID: UUID?
    @State private var privacyTask: Task<Void, Never>?

    private var currentExternalOwner: WordGameMountedOwner? {
        guard let origin = wordGameOrigin,
              let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin),
              owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              owner.profileID.utf8.elementsEqual(origin.profileID.utf8) else { return nil }
        return owner
    }

    private var externalScope: SettingsExternalLinkScope? {
        guard let owner = externalMountedOwner, owner == currentExternalOwner,
              settings.appLanguage == AppLanguage.current, let visit = externalVisit else { return nil }
        return .init(owner: owner, visit: visit, localeRevision: externalLocaleRevision)
    }

    private func invalidateExternalLocale() {
        externalLocaleRevision = UUID()
        retireExternalPendingActions()
    }

    private var externalLanguageBinding: Binding<AppLanguage> {
        Binding(get: { settings.appLanguage }, set: { proposed in
            guard proposed != settings.appLanguage else { return }
            // The mounted Settings picker invalidates synchronously, including
            // A -> B -> A before a coalesced SwiftUI observation.
            invalidateExternalLocale()
            settings.appLanguage = proposed
        })
    }

    private func retireExternalActions() {
        externalVisit = nil
        retireExternalPendingActions()
    }

    private func retireExternalPendingActions() {
        externalLinkGate.retire()
        parentLinkRequest = nil
        privacyTask?.cancel()
        privacyTask = nil
        privacyActionID = nil
    }

    private func externalLinkButton(_ target: SettingsExternalDestination, title: String, symbol: String,
                                    scope: SettingsExternalLinkScope?) -> some View {
        let renderedLanguage = AppLanguage.current
        let url = target.url(language: renderedLanguage)
        return Button {
            guard let scope, scope == externalScope else { return }
            let request = SettingsExternalLinkRequest(id: UUID(), scope: scope, target: target,
                                                      language: renderedLanguage, url: url)
            let language = AppLanguage.current
            if let approved = SettingsExternalLinkGate.adultURL(request, current: externalScope, language: language) {
                openURL(approved)
            } else if externalLinkGate.beginChild(request, current: externalScope, language: language) {
                parentLinkRequest = request
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(scope == nil)
    }

    private func presentAdsPrivacy(_ rendered: SettingsExternalLinkScope?) {
        guard let rendered, privacyActionID == nil,
              SettingsExternalLinkGate.permitsAdsPrivacy(rendered, current: externalScope,
                  sdkChild: AdsManager.shared.isChildProfileActive,
                  required: AdsManager.shared.isPrivacyOptionsRequired) else { return }
        let action = UUID()
        privacyActionID = action
        privacyTask = Task { @MainActor in
            guard privacyActionID == action else { return }
            defer {
                if privacyActionID == action {
                    privacyActionID = nil
                    privacyTask = nil
                }
            }
            guard !Task.isCancelled,
                  SettingsExternalLinkGate.permitsAdsPrivacy(rendered, current: externalScope,
                      sdkChild: AdsManager.shared.isChildProfileActive,
                      required: AdsManager.shared.isPrivacyOptionsRequired) else { return }
            // The SDK owns its subsequent asynchronous presentation; this
            // admission is not a guarantee of its internal dispatch timing.
            await AdsManager.shared.presentPrivacyOptions()
        }
    }

    var body: some View {
        @Bindable var settings = settings
        let renderedExternalScope = externalScope
        let renderedPlacement = settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext, mountedOrigin: wordGameOrigin)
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
                            Text("Unlimited grammar checks and translations, Writing Studio, tests, and extra profiles").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(settings.studyPlan != .free ? "View" : "Upgrade") {
                            showPlusSheet = true
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                Section(AppLanguage.localized("App language")) {
                    Picker(AppLanguage.localized("App language"), selection: externalLanguageBinding) {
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
                        ForEach(SettingsStore.dailyGoalOptions(current: settings.dailyGoal), id: \.self) { goal in
                            Text("\(goal)").tag(goal)
                        }
                    }
                    .pickerStyle(.menu)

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
                        guard placementLaunch == nil, let renderedPlacement,
                              settings.isCurrentPracticeCheckLaunch(renderedPlacement, owningContext: modelContext,
                                                                    mountedOrigin: wordGameOrigin) else { return }
                        placementLaunch = renderedPlacement
                    } label: {
                        LabeledContent(
                            AppLanguage.localized( "Level Test"),
                            value: settings.placementLevel.map { "\($0.rawValue) · \($0.title)" } ?? AppLanguage.localized( "Not taken")
                        )
                    }
                    .disabled(renderedPlacement == nil)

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
                            Text(AppLanguage.localized("Choose where to save a JSON file. Automatic cloud backup is unavailable."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        guard renderedExternalScope == externalScope, let owner = renderedExternalScope?.owner,
                              owner.kind == .adult, !isImporting, !isExporting else { return }
                        if let data = try? settings.exportAllProfilesData(), currentExternalOwner == owner {
                            backupOwner = owner
                            exportDocument = FavoritesBackupDocument(data: data)
                            isExporting = true
                        } else {
                            backupMessage = AppLanguage.localized("Could not save backup file")
                        }
                    } label: {
                        Label(AppLanguage.localized( "Export profiles as JSON"), systemImage: "square.and.arrow.up")
                    }

                    Button {
                        guard renderedExternalScope == externalScope, let owner = renderedExternalScope?.owner,
                              owner.kind == .adult, !isImporting, !isExporting else { return }
                        // Cloud restore remains strictly gated behind CloudRestoreAdmission;
                        // file picker checks validity only without modifying stored data.
                        let _ = CloudRestoreAdmission.canRestoreFromCloud(
                            plan: settings.studyPlan,
                            profileKind: owner.kind,
                            explicitConsentConfirmed: false,
                            sameOwnerVerified: false,
                            freshReadbackVerified: false
                        )
                        backupOwner = owner
                        isImporting = true
                    } label: {
                        Label(AppLanguage.localized( "Check backup file"), systemImage: "square.and.arrow.down")
                    }

                    if let backupMessage {
                        Text(backupMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                .disabled(externalScope?.owner.kind != .adult)

                Section(AppLanguage.localized( "About")) {
                    LabeledContent(AppLanguage.localized( "App"), value: "\(BrandConfig.appDisplayName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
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
                    externalLinkButton(.website, title: AppLanguage.localized( "Website"),
                                       symbol: "globe", scope: renderedExternalScope)
                    externalLinkButton(.support, title: AppLanguage.localized( "Support"),
                                       symbol: "questionmark.circle", scope: renderedExternalScope)
                    externalLinkButton(.privacyPolicy, title: AppLanguage.localized( "Privacy Policy"),
                                       symbol: "hand.raised.square", scope: renderedExternalScope)
                    externalLinkButton(.termsOfUse, title: AppLanguage.localized( "Terms of Use"),
                                       symbol: "doc.text", scope: renderedExternalScope)
                    Text(AppLanguage.localized("Frequency data: Leipzig Corpora Collection (CC BY 4.0) & OpenSubtitles 2018"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if SettingsExternalLinkGate.permitsAdsPrivacy(renderedExternalScope, current: externalScope,
                        sdkChild: AdsManager.shared.isChildProfileActive,
                        required: AdsManager.shared.isPrivacyOptionsRequired) {
                        Button {
                            presentAdsPrivacy(renderedExternalScope)
                        } label: {
                            Label(AppLanguage.localized( "Privacy settings"), systemImage: "hand.raised")
                        }
                        .disabled(privacyActionID != nil)
                    }
                }
            }
            .navigationTitle(AppLanguage.localized( "Settings"))
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .task {
                info = try? await repository?.info()
            }
            .onAppear {
                if !externalOwnerCaptured {
                    externalOwnerCaptured = true
                    externalMountedOwner = currentExternalOwner
                }
                if externalVisit == nil, externalMountedOwner != nil,
                   externalMountedOwner == currentExternalOwner { externalVisit = UUID() }
            }
            .onChange(of: currentExternalOwner) { _, _ in
                if externalMountedOwner != currentExternalOwner { retireExternalActions() }
            }
            .onChange(of: settings.appLanguage) { _, _ in invalidateExternalLocale() }
            .onDisappear { retireExternalActions() }
            .sheet(item: $parentLinkRequest, onDismiss: {
                // beginChild refuses any successor until this dismissal returns.
                // The held presentation ID belongs only to the dismissed sheet.
                if let dismissedID = externalLinkGate.presentedID {
                    externalLinkGate.finishDismissal(dismissedID)
                }
            }) { request in
                ParentGateSheet {
                    // Consume before opening; cancellation or a stale/double
                    // callback can never remint a new request.
                    if let approved = externalLinkGate.consumeChild(request, current: externalScope,
                                                                    language: AppLanguage.current) {
                        openURL(approved)
                    }
                    if parentLinkRequest?.id == request.id { parentLinkRequest = nil }
                }
                .id(request.id)
            }
            .fullScreenCover(item: $placementLaunch) { receipt in
                PracticeCheckLaunchPresentation(receipt: receipt).id(receipt.id)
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
                defer { exportDocument = nil; backupOwner = nil }
                guard let backupOwner, currentExternalOwner == backupOwner else { return }
                switch result {
                case .success:
                    backupMessage = AppLanguage.localized("JSON file exported")
                case .failure:
                    backupMessage = AppLanguage.localized( "Could not save backup file")
                }
            }
            .fileImporter(
                isPresented: $isImporting,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                guard let owner = backupOwner, currentExternalOwner == owner else { return }
                backupOwner = nil
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { @MainActor in
                    let valid = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let input = try FileHandle(forReadingFrom: url)
                            defer { try? input.close() }
                            var data = Data()
                            let limit = FavoritesBackupImportPreflight.maxBytes
                            while data.count <= limit {
                                guard let part = try input.read(upToCount: min(65536, limit + 1 - data.count)),
                                      !part.isEmpty else { break }
                                data.append(part)
                            }
                            if case .refused = FavoritesBackupImportPreflight.inspect(data) { return false }
                            return true
                        } catch { return false }
                    }.value
                    guard currentExternalOwner == owner else { return }
                    backupMessage = valid
                        ? AppLanguage.localized("Keep the original file. Restore is unavailable until saved words can be matched safely. No data was changed.")
                        : AppLanguage.localized("Could not read backup file")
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

enum SettingsExternalDestination: CaseIterable, Equatable {
    case website, support, privacyPolicy, termsOfUse

    func url(language: AppLanguage) -> URL {
        let isRussian = language != .english
        switch self {
        case .website:
            return URL(string: isRussian
                ? "https://shohrukh-akhmatov.github.io/tajikdictionary/?lang=ru"
                : "https://shohrukh-akhmatov.github.io/tajikdictionary/")!
        case .support:
            return URL(string: isRussian
                ? "https://shohrukh-akhmatov.github.io/support/?lang=ru"
                : "https://shohrukh-akhmatov.github.io/support/")!
        case .privacyPolicy:
            return URL(string: isRussian
                ? "https://shohrukh-akhmatov.github.io/tajikdictionary/ru/privacy.html"
                : "https://shohrukh-akhmatov.github.io/tajikdictionary/en/privacy.html")!
        case .termsOfUse:
            return URL(string: isRussian
                ? "https://shohrukh-akhmatov.github.io/tajikdictionary/ru/terms.html"
                : "https://shohrukh-akhmatov.github.io/tajikdictionary/en/terms.html")!
        }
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
