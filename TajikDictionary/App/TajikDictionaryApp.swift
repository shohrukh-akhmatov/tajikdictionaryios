import CoreSpotlight
import SwiftData
import SwiftUI

private struct DictionaryRepositoryKey: EnvironmentKey {
    static let defaultValue: DictionaryRepository? = {
        try? DictionaryRepository()
    }()
}

extension EnvironmentValues {
    var dictionaryRepository: DictionaryRepository? {
        get { self[DictionaryRepositoryKey.self] }
        set { self[DictionaryRepositoryKey.self] = newValue }
    }
}

private enum AppTab: Hashable {
    case dictionary
    case learn
    case grammar
    case watch
    case duels
}

struct RootView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .dictionary
    @State private var deepLinkEntryId: Int64?
    @State private var requestedSearchSegment: DictionarySegment? = nil
    @State private var showYouSheet = false
    @Environment(\.modelContext) private var modelContext
    @State private var showOnboarding = false
    @State private var placementAfterOnboarding = false
    @State private var showPlacementTest = false
    @State private var defaultTabApplied = false
    @State private var quickLookupQuery: String? = nil
    @State private var showQuickPractice = false
    @State private var practiceSize = 5
    @State private var starterPractice = false
    @State private var comebackCardIds: [Int64] = []
    @State private var showReferralFromLink = false
    @State private var showListening = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var showWritingStudio = false
    @State private var showPronunciationLab = false
    @State private var showFluencySprint = false
    @State private var showGrammarFsrsReview = false
    @State private var requestedGrammarUnit: GrammarUnitSheetTarget?
    @State private var requestedGrammarTopic: GrammarTopicSheetTarget?
    @State private var requestedMediaId: MediaSheetTarget?
    @State private var pendingDuelInviteCode = ""

    private var quickLookupBinding: Binding<String?> { $quickLookupQuery }

    var body: some View {
        TabView(selection: $selectedTab) {
            SearchView(
                deepLinkEntryId: $deepLinkEntryId,
                requestedSegment: $requestedSearchSegment,
                onOpenYou: { showYouSheet = true },
                todayDashboard: settings.activeProfile.isChild ? nil : {
                    AnyView(
                        TodayView(
                            onContinuePractice: { count, starter in
                                practiceSize = count
                                starterPractice = starter
                                comebackCardIds = []
                                showQuickPractice = true
                            },
                            onStartComeback: { ids in
                                comebackCardIds = ids
                                showQuickPractice = true
                            },
                            onOpenSearch: {},
                            onOpenListening: { showListening = true },
                            onOpenReader: { showReader = true },
                            onOpenYou: { showYouSheet = true },
                            onOpenGrammarFsrsReview: { showGrammarFsrsReview = true },
                            onOpenGrammarUnit: { unitId in requestedGrammarUnit = GrammarUnitSheetTarget(id: unitId) },
                            onOpenGradedReader: { showGradedReader = true },
                            onOpenWritingStudio: { showWritingStudio = true },
                            onOpenPronunciationLab: { showPronunciationLab = true },
                            onOpenFluencySprint: { showFluencySprint = true },
                            onOpenGrammarTopic: { topicId in requestedGrammarTopic = GrammarTopicSheetTarget(id: topicId) },
                            embeddedInDictionary: true
                        )
                    )
                }
            )
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .dictionary && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized( "Dictionary"), systemImage: "character.book.closed")
                }
                .tag(AppTab.dictionary)

            LearnView(onOpenYou: { showYouSheet = true })
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .learn && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized( "Learn"), systemImage: "graduationcap")
                }
                .tag(AppTab.learn)

            if !settings.activeProfile.isChild {
                NavigationStack {
                    GrammarRoadmapView(onOpenPlacement: { showPlacementTest = true })
                        .navigationTitle(AppLanguage.localized("Grammar"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                HeaderProfileActions(onOpenYou: { showYouSheet = true })
                            }
                        }
                }
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .grammar && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized("Grammar"), systemImage: "text.book.closed")
                }
                .tag(AppTab.grammar)
            }

            WatchHubView(onOpenYou: { showYouSheet = true })
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .watch && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized("Watch"), systemImage: "play.circle")
                }
                .tag(AppTab.watch)

            if !settings.activeProfile.isChild {
                DuelsHubView(onOpenYou: { showYouSheet = true }, pendingInviteCode: $pendingDuelInviteCode)
                    .id(settings.activeProfileId)
                    .stickyBannerAd(isActive: selectedTab == .duels && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                    .tabItem {
                        Label(AppLanguage.localized("Duels"), systemImage: "gamecontroller")
                    }
                    .tag(AppTab.duels)
            }
        }
        .preferredColorScheme(settings.theme.colorScheme)
        .environment(\.locale, settings.appLanguage.locale)
        .id(settings.appLanguage)
        .task(id: settings.activeProfileId) {
            AmbientNotificationManager.shared.registerCategoryAndDelegate()
            StoreKitManager.shared.startTransactionUpdatesListener(settings: settings)
            await StoreKitManager.shared.recomputeEntitlements(settings: settings)
            AdsManager.shared.isChildProfileActive = settings.activeProfile.isChild
            AdsManager.shared.isAdsSuppressed = settings.adsRemovedEffective || settings.plusActive
            AdsManager.shared.installTimestampEpoch = settings.installTimestampEpoch
            // Preserve saved data until a dictionary upgrade can prove sense identity.
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            checkOnboarding()
            applyAdaptiveDefaultTab()
            _ = await SupabaseSyncClient.shared.fetchRemoteConfigCached(settings: settings)
            // On first launch the consent form waits until onboarding (and the optional test) is done.
            if !showOnboarding { await AdsManager.shared.start() }
        }
        .task(id: "\(settings.notificationsEnabled)-\(settings.routineAnchor.rawValue)-\(settings.lockScreenPrivate)-\(settings.studyMode.rawValue)-\(repository != nil)") {
            await AmbientNotificationManager.shared.scheduleDailyLesson(
                enabled: settings.notificationsEnabled,
                anchor: settings.routineAnchor,
                cadence: settings.notificationCadence,
                lockScreenPrivate: settings.lockScreenPrivate,
                repository: repository,
                studyMode: settings.studyMode
            )
        }
        .onChange(of: settings.adsRemovedEffective) { _, removed in
            AdsManager.shared.isAdsSuppressed = removed || settings.plusActive
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await StoreKitManager.shared.recomputeEntitlements(settings: settings) }
            }
        }
        .onChange(of: settings.activeProfile.kind) { _, newKind in
            AdsManager.shared.isChildProfileActive = (newKind == .child)
            if newKind == .child && (selectedTab == .grammar || selectedTab == .duels) {
                selectedTab = .learn
            }
        }
        .fullScreenCover(isPresented: $showOnboarding, onDismiss: {
            // Present the test only after the onboarding cover is gone; two covers can't animate at once.
            if placementAfterOnboarding {
                placementAfterOnboarding = false
                selectedTab = .learn
                showPlacementTest = true
            } else {
                Task { await AdsManager.shared.start() }
            }
        }) {
            OnboardingView { startPlacement in
                settings.hasCompletedOnboarding = true
                placementAfterOnboarding = startPlacement
                showOnboarding = false
            }
            .environment(settings)
        }
        .fullScreenCover(isPresented: $showPlacementTest, onDismiss: {
            Task { await AdsManager.shared.start() }
        }) {
            PlacementTestView()
                .environment(settings)
        }
        .task {
            if let top = try? await repository?.spotlightEntries(mode: settings.mode, limit: 250) {
                await SpotlightIndexer.indexEntries(top)
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = SpotlightIndexer.entryId(from: activity) {
                selectedTab = .dictionary
                deepLinkEntryId = id
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .zabonomuzDeepLink)) { note in
            if let url = note.object as? URL { handleIncomingURL(url) }
        }
        .sheet(isPresented: Binding(
            get: { quickLookupQuery != nil },
            set: { if !$0 { quickLookupQuery = nil } }
        )) {
            if let q = quickLookupQuery {
                QuickLookupSheetView(query: q) { entryId in
                    selectedTab = .dictionary
                    deepLinkEntryId = entryId
                }
                .environment(settings)
            }
        }
        .fullScreenCover(isPresented: $showQuickPractice, onDismiss: { comebackCardIds = []; practiceSize = 5; starterPractice = false }) {
            WordGameView(
                source: .smartMix,
                roundSize: comebackCardIds.isEmpty ? practiceSize : comebackCardIds.count,
                    isStarterRound: starterPractice,
                priorityCardIds: comebackCardIds
            )
            .environment(settings)
        }
        .fullScreenCover(isPresented: $showGrammarFsrsReview) {
            GrammarExercisePlayerView(
                repository: GrammarRepository(),
                scopeType: "fsrs_review",
                targetId: "interleaved"
            )
            .environment(settings)
        }
        .sheet(item: $requestedGrammarUnit) { unitTarget in
            NavigationStack {
                GrammarRoadmapView(initialUnitId: unitTarget.id) {
                    requestedGrammarUnit = nil
                    showPlacementTest = true
                }
            }
            .environment(settings)
        }
        .fullScreenCover(item: $requestedGrammarTopic) { topicTarget in
            NavigationStack {
                GrammarTopicLessonView(topicId: topicTarget.id, repository: GrammarRepository())
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") {
                                requestedGrammarTopic = nil
                            }
                        }
                    }
            }
            .environment(settings)
        }
        .fullScreenCover(item: $requestedMediaId) { mediaTarget in
            NavigationStack {
                MediaLessonPlayerView(lessonId: mediaTarget.id) {
                    requestedMediaId = nil
                }
            }
            .environment(settings)
        }
        .sheet(isPresented: $showReferralFromLink) {
            ReferralSheetView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showListening) {
            ListeningSessionView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showReader) {
            ReaderView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showGradedReader) {
            GradedReaderView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showWritingStudio) {
            WritingStudioView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showPronunciationLab) {
            PronunciationLabView()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $showFluencySprint) {
            FluencySprintView()
                .environment(settings)
        }
        .sheet(isPresented: $showYouSheet) {
            YouView(onClose: { showYouSheet = false })
                .environment(settings)
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if let id = SpotlightIndexer.entryId(from: url) {
            selectedTab = .dictionary
            deepLinkEntryId = id
            return
        }
        if url.host == "grammar" || url.pathComponents.contains("grammar") {
            guard !settings.activeProfile.isChild else { return }
            selectedTab = .grammar
            if let id = url.pathComponents.last, id != "grammar", !id.isEmpty {
                requestedGrammarTopic = GrammarTopicSheetTarget(id: id)
            }
            return
        }
        if url.host == "watch" || url.pathComponents.contains("watch") {
            selectedTab = .watch
            if let id = url.pathComponents.last, id != "watch", !id.isEmpty {
                requestedMediaId = MediaSheetTarget(id: id)
            }
            return
        }
        if url.host == "duel" {
            let code = url.pathComponents.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !code.isEmpty, !settings.activeProfile.isChild {
                pendingDuelInviteCode = code.uppercased()
                selectedTab = .duels
                return
            }
        }
        if url.host == "practice" {
            comebackCardIds = []
            showQuickPractice = true
            return
        }
        if url.host == "c" {
            let code = url.pathComponents.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !code.isEmpty {
                let upper = code.uppercased()
                settings.referredByCode = upper
                let inst = settings.installId
                Task { await SupabaseSyncClient.shared.trackReferralEvent(code: upper, actorInstallId: inst, eventType: "pending_install") }
                showReferralFromLink = true
                return
            }
        }
        if url.host == "lookup",
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let q = comps.queryItems?.first(where: { $0.name == "q" })?.value,
           !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            quickLookupQuery = q
        }
    }

    private func applyAdaptiveDefaultTab() {
        guard !defaultTabApplied else { return }
        defaultTabApplied = true
        if settings.activeProfile.isChild {
            selectedTab = .learn
        } else {
            selectedTab = .dictionary
        }
    }

    /// Shows onboarding on a true first launch. Users who already have saved words, history or study
    /// progress (from before onboarding existed) are marked done silently.
    private func checkOnboarding() {
        guard !settings.hasCompletedOnboarding else { return }
        let hasData = ((try? modelContext.fetchCount(FetchDescriptor<HistoryItem>())) ?? 0) > 0
            || ((try? modelContext.fetchCount(FetchDescriptor<FavoriteItem>())) ?? 0) > 0
            || ((try? modelContext.fetchCount(FetchDescriptor<FlashcardProgress>())) ?? 0) > 0
        if hasData {
            settings.hasCompletedOnboarding = true
        } else {
            showOnboarding = true
        }
    }

    /// Re-links saved Favorites, History, and Flashcards by `(lang, headword)` whenever `dictionary.sqlite`
    /// `data_version` changes so user records survive dictionary rebuilds without colliding on `@Attribute(.unique) entryId`.
    @MainActor
    private func relinkUserDataIfNeeded() async {
        guard let repository,
              let info = try? await repository.info(),
              !info.dataVersion.isEmpty else { return }
        let defaultsKey = "relinked_data_version_\(settings.activeProfile.id)"
        if UserDefaults.standard.string(forKey: defaultsKey) == info.dataVersion {
            return
        }

        var didChange = false
        var allResolved = true

        if let favorites = try? modelContext.fetch(FetchDescriptor<FavoriteItem>()) {
            var byId = Dictionary(uniqueKeysWithValues: favorites.map { ($0.entryId, $0) })
            for item in favorites {
                if let current = try? await repository.entry(id: item.entryId),
                   current.language.rawValue == item.lang,
                   current.headword.caseInsensitiveCompare(item.headword) == .orderedSame {
                    continue
                }
                guard let newId = try? await repository.resolveEntryId(lang: item.lang, headword: item.headword, preview: item.preview) else {
                    allResolved = false
                    continue
                }
                let newHeadword = (try? await repository.entry(id: newId))?.headword ?? item.headword
                if newId != item.entryId {
                    let oldId = item.entryId
                    if let existing = byId[newId], existing !== item {
                        if item.addedAt < existing.addedAt { existing.addedAt = item.addedAt }
                        existing.headword = newHeadword
                        modelContext.delete(item)
                        byId.removeValue(forKey: oldId)
                    } else {
                        byId.removeValue(forKey: oldId)
                        item.entryId = newId
                        item.headword = newHeadword
                        byId[newId] = item
                    }
                    didChange = true
                } else if item.headword != newHeadword {
                    item.headword = newHeadword
                    didChange = true
                }
            }
        }

        if let historyItems = try? modelContext.fetch(FetchDescriptor<HistoryItem>()) {
            var byId = Dictionary(uniqueKeysWithValues: historyItems.map { ($0.entryId, $0) })
            for item in historyItems {
                if let current = try? await repository.entry(id: item.entryId),
                   current.language.rawValue == item.lang,
                   current.headword.caseInsensitiveCompare(item.headword) == .orderedSame {
                    continue
                }
                guard let newId = try? await repository.resolveEntryId(lang: item.lang, headword: item.headword, preview: item.preview) else {
                    allResolved = false
                    continue
                }
                let newHeadword = (try? await repository.entry(id: newId))?.headword ?? item.headword
                if newId != item.entryId {
                    let oldId = item.entryId
                    if let existing = byId[newId], existing !== item {
                        if item.viewedAt > existing.viewedAt { existing.viewedAt = item.viewedAt }
                        existing.headword = newHeadword
                        modelContext.delete(item)
                        byId.removeValue(forKey: oldId)
                    } else {
                        byId.removeValue(forKey: oldId)
                        item.entryId = newId
                        item.headword = newHeadword
                        byId[newId] = item
                    }
                    didChange = true
                } else if item.headword != newHeadword {
                    item.headword = newHeadword
                    didChange = true
                }
            }
        }

        if let cards = try? modelContext.fetch(FetchDescriptor<FlashcardProgress>()) {
            var byId = Dictionary(uniqueKeysWithValues: cards.map { ($0.entryId, $0) })
            for card in cards {
                if let current = try? await repository.entry(id: card.entryId),
                   current.language.rawValue == card.lang,
                   current.headword.caseInsensitiveCompare(card.headword) == .orderedSame {
                    continue
                }
                guard let newId = try? await repository.resolveEntryId(lang: card.lang, headword: card.headword, preview: card.preview) else {
                    allResolved = false
                    continue
                }
                let newHeadword = (try? await repository.entry(id: newId))?.headword ?? card.headword
                if newId != card.entryId {
                    let oldId = card.entryId
                    if let existing = byId[newId], existing !== card {
                        existing.headword = newHeadword
                        existing.repetitions = max(existing.repetitions, card.repetitions)
                        existing.intervalDays = max(existing.intervalDays, card.intervalDays)
                        existing.masteryStage = max(existing.masteryStage, card.masteryStage)
                        existing.stabilityDays = max(existing.stabilityDays, card.stabilityDays)
                        existing.lapses = max(existing.lapses, card.lapses)
                        existing.isKnownSkipped = existing.isKnownSkipped || card.isKnownSkipped
                        modelContext.delete(card)
                        byId.removeValue(forKey: oldId)
                    } else {
                        byId.removeValue(forKey: oldId)
                        card.entryId = newId
                        card.headword = newHeadword
                        byId[newId] = card
                    }
                    didChange = true
                } else if card.headword != newHeadword {
                    card.headword = newHeadword
                    didChange = true
                }
            }
        }

        if didChange {
            try? modelContext.save()
        }
        if allResolved {
            UserDefaults.standard.set(info.dataVersion, forKey: defaultsKey)
        }
    }
}

private struct GrammarUnitSheetTarget: Identifiable {
    let id: String
}
private struct GrammarTopicSheetTarget: Identifiable {
    let id: String
}
private struct MediaSheetTarget: Identifiable {
    let id: String
}

@main
struct TajikDictionaryApp: App {
    @State private var settings = SettingsStore()
    private let repository = try? DictionaryRepository()

    var body: some Scene {
        WindowGroup {
            let profileID = settings.activeProfile.id
            if let repository, let container = try? settings.modelContainer(for: profileID) {
                let origin = SavedWordProfileOrigin(
                    profileID: profileID,
                    activation: settings.savedWordActivation,
                    containerID: ObjectIdentifier(container)
                )
                RootView()
                    .environment(settings)
                    .environment(\.dictionaryRepository, repository)
                    .environment(\.locale, settings.appLanguage.locale)
                    .environment(\.savedWordProfileOrigin, origin)
                    .modelContainer(container)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.red)
                    Text("App Data Missing or Corrupted")
                        .font(.title2.bold())
                    Text("The dictionary database or user profile could not be loaded. Please reinstall the app if this persists.")
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
    }
}
