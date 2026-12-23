import CoreSpotlight
import SwiftData
import SwiftUI
import UIKit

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
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @State private var showOnboarding = false
    @State private var placementLaunch: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var pendingGrammarPlacement: SettingsStore.PracticeCheckLaunchReceipt?
    private var showPlacementTest: Bool { placementLaunch != nil }
    @State private var defaultTabApplied = false
    @State private var quickLookupQuery: String? = nil
    @State private var quickPractice: WordGameLaunchReceipt?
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
    @State private var privateCallIngress = PrivateCallIngressState()
    @Environment(\.privateCallService) private var privateService

    private var quickLookupBinding: Binding<String?> { $quickLookupQuery }

    private var tabs: some View {
        let renderedPractice = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin)
        let renderedPlacement = settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext,
                                                                           mountedOrigin: savedWordOrigin)
        let privateCopy = PrivateCallIngressCopy.forLanguage(settings.appLanguage)
        return TabView(selection: Binding(get: { selectedTab }, set: { tab in
            if tab != selectedTab {
                privateCallIngress.revokeRoute()
                selectedTab = tab
            }
        })) {
            SearchView(
                deepLinkEntryId: $deepLinkEntryId,
                requestedSegment: $requestedSearchSegment,
                onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true },
                todayDashboard: settings.activeProfile.isChild ? nil : {
                    AnyView(
                        TodayView(
                            onContinuePractice: { count, starter in
                                guard quickPractice == nil, let renderedPractice,
                                      renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
                                privateCallIngress.revokeRoute()
                                quickPractice = renderedPractice.receipt(source: .smartMix, roundSize: count, isStarterRound: starter)
                            },
                            onStartComeback: { ids in
                                guard quickPractice == nil, let renderedPractice, !ids.isEmpty,
                                      renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
                                privateCallIngress.revokeRoute()
                                quickPractice = renderedPractice.receipt(source: .smartMix, roundSize: ids.count, priorityCardIds: ids)
                            },
                            onOpenSearch: {},
                            onOpenListening: { privateCallIngress.revokeRoute(); showListening = true },
                            onOpenReader: { privateCallIngress.revokeRoute(); showReader = true },
                            onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true },
                            onOpenGrammarFsrsReview: { privateCallIngress.revokeRoute(); showGrammarFsrsReview = true },
                            onOpenGrammarUnit: { unitId in
                                guard !settings.activeProfile.isChild else { return }
                                let receipt = renderedPlacement.flatMap {
                                    settings.isCurrentPracticeCheckLaunch($0, owningContext: modelContext, mountedOrigin: savedWordOrigin) ? $0 : nil
                                }
                                privateCallIngress.revokeRoute()
                                requestedGrammarUnit = GrammarUnitSheetTarget(id: unitId, placementReceipt: receipt)
                            },
                            onOpenGradedReader: { privateCallIngress.revokeRoute(); showGradedReader = true },
                            onOpenWritingStudio: { privateCallIngress.revokeRoute(); showWritingStudio = true },
                            onOpenPronunciationLab: { privateCallIngress.revokeRoute(); showPronunciationLab = true },
                            onOpenFluencySprint: { privateCallIngress.revokeRoute(); showFluencySprint = true },
                            onOpenGrammarTopic: { topicId in privateCallIngress.revokeRoute(); requestedGrammarTopic = GrammarTopicSheetTarget(id: topicId) },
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

            LearnView(onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true })
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .learn && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized( "Learn"), systemImage: "graduationcap")
                }
                .tag(AppTab.learn)

            if !settings.activeProfile.isChild {
                NavigationStack {
                    GrammarRoadmapView(onOpenPlacement: {
                        guard placementLaunch == nil, !settings.activeProfile.isChild, let renderedPlacement,
                              settings.isCurrentPracticeCheckLaunch(renderedPlacement, owningContext: modelContext,
                                                                    mountedOrigin: savedWordOrigin) else { return }
                        privateCallIngress.revokeRoute()
                        placementLaunch = renderedPlacement
                    })
                        .navigationTitle(AppLanguage.localized("Grammar"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                HeaderProfileActions(onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true })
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

            WatchHubView(onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true })
                .id(settings.activeProfileId)
                .stickyBannerAd(isActive: selectedTab == .watch && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                .tabItem {
                    Label(AppLanguage.localized("Watch"), systemImage: "play.circle")
                }
                .tag(AppTab.watch)

            if !settings.activeProfile.isChild {
                DuelsHubView(onOpenYou: { privateCallIngress.revokeRoute(); showYouSheet = true }, pendingInviteCode: $pendingDuelInviteCode)
                    .environment(\.privateCallIngressHandoff, privateCallHandoffContext)
                    .id(settings.activeProfileId)
                    .stickyBannerAd(isActive: selectedTab == .duels && !showOnboarding && !showPlacementTest && !settings.adsRemovedEffective)
                    .tabItem {
                        Label(AppLanguage.localized("Duels"), systemImage: "gamecontroller")
                    }
                    .tag(AppTab.duels)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let offer = privateCallIngress.pending,
               privateCallIngress.isPending(offer, observedOwner: privateRouteOwner) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: privateCopy.offer)
                        .font(.caption)
                    HStack {
                        Button {
                            guard privateCallIngress.transfer(offer, observedOwner: privateRouteOwner) else { return }
                            selectedTab = .duels
                        } label: {
                            Text(verbatim: privateCopy.open)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        Button(AppLanguage.localized("Cancel")) { privateCallIngress.close(offer) }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.card)
            } else if let receipt = privateCallIngress.handoff,
                      selectedTab == .duels,
                      privateCallIngress.isCurrent(receipt, observedOwner: privateRouteOwner) {
                // A missing provider never exposes an acceptance action.
                HStack {
                    Text(verbatim: privateService == nil ? privateCopy.unavailable : privateCopy.offer)
                        .font(.caption)
                    Spacer()
                    Button(AppLanguage.localized("Close")) { privateCallIngress.close(receipt) }
                }
                .padding(12)
                .background(AppTheme.card)
            }
        }
    }

    private var observedTabs: some View {
        let registeredPrivateOwner = privateRegisteredOwner
        return tabs
        .onAppear {
            privateCallIngress.appear(privateRegisteredOwner)
            attemptBindColdOffer()
        }
        .onDisappear { privateCallIngress.disappear() }
        .onChange(of: registeredPrivateOwner) { oldOwner, newOwner in
            if oldOwner == nil && privateCallIngress.coldOffer != nil && newOwner?.origin.owner.kind == .adult {
                attemptBindColdOffer()
            } else {
                privateCallIngress.ownerChanged(newOwner)
            }
        }
        .onChange(of: defaultTabApplied) { _, applied in
            if applied { attemptBindColdOffer() }
        }
        .onChange(of: settings.hasCompletedOnboarding) { _, completed in
            if completed { attemptBindColdOffer() }
        }
        .onChange(of: settings.savedWordActivation) { _, _ in
            privateCallIngress.revokeRoute()
        }
        .onChange(of: pendingDuelInviteCode) { _, code in
            if !code.isEmpty { privateCallIngress.revokeRoute() }
        }
        .onChange(of: privateCompetingModal) { _, shown in
            if shown {
                if showOnboarding && privateCallIngress.pending == nil && privateCallIngress.handoff == nil {
                    privateCallIngress.revokeActiveRouteOnly()
                } else {
                    privateCallIngress.revokeRoute()
                }
            } else {
                attemptBindColdOffer()
            }
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .duels { privateCallIngress.revokeRoute() }
        }
        .onChange(of: settings.appLanguage) { _, _ in privateCallIngress.revokeRoute() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            privateCallIngress.revokeRoute()
        }
        .preferredColorScheme(settings.theme.colorScheme)
        .environment(\.locale, settings.appLanguage.locale)
        .id(settings.appLanguage)
    }

    private var profileContent: some View {
        observedTabs
        .task(id: settings.activeProfileId) {
            AmbientNotificationManager.shared.registerCategoryAndDelegate()
            StoreKitManager.shared.startTransactionUpdatesListener(settings: settings)
            await StoreKitManager.shared.recomputeEntitlements(settings: settings)
            guard !Task.isCancelled else { return }
            AdsManager.shared.isChildProfileActive = settings.activeProfile.isChild
            AdsManager.shared.isAdsSuppressed = settings.adsRemovedEffective || settings.plusActive
            AdsManager.shared.installTimestampEpoch = settings.installTimestampEpoch
            // Preserve saved data until a dictionary upgrade can prove sense identity.
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            replayAdultPractice()
            checkOnboarding()
            applyAdaptiveDefaultTab()
            // On first launch the consent form waits until onboarding (and the optional test) is done.
            if !showOnboarding { await AdsManager.shared.start() }
        }
        .task(id: "\(settings.notificationsEnabled)-\(settings.routineAnchor.rawValue)-\(settings.lockScreenPrivate)-\(settings.studyMode.rawValue)-\(repository != nil)") {
            guard let repository else { return }
            await AmbientNotificationManager.shared.scheduleDailyLesson(
                enabled: settings.notificationsEnabled,
                anchor: settings.routineAnchor,
                cadence: settings.notificationCadence,
                lockScreenPrivate: settings.lockScreenPrivate,
                repository: repository,
                studyMode: settings.studyMode
            )
            PushNotificationManager.shared.syncPreferences(
                notificationsOptIn: settings.notificationsEnabled
            )
        }
        .onChange(of: settings.adsRemovedEffective) { _, removed in
            AdsManager.shared.isAdsSuppressed = removed || settings.plusActive
        }
        .onChange(of: scenePhase) { oldPhase, phase in
            if oldPhase == .active && phase != .active { privateCallIngress.revokeRoute() }
            if phase == .active {
                attemptBindColdOffer()
                replayAdultPractice()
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
            Task { await AdsManager.shared.start() }
        }) {
            // Current onboarding finishes into the app; its compatibility bool
            // has no true-producing action. Do not infer a placement opt-in.
            OnboardingView { _ in
                settings.hasCompletedOnboarding = true
                showOnboarding = false
            }
            .environment(settings)
        }
        .fullScreenCover(item: $placementLaunch, onDismiss: {
            Task { await AdsManager.shared.start() }
        }) { receipt in
            PracticeCheckLaunchPresentation(receipt: receipt)
                .id(receipt.id)
                .environment(settings)
        }
    }

    private var linkedContent: some View {
        let renderedPrivateVisit = privateCallIngress.rootVisit
        let renderedPrivateEpoch = privateCallIngress.routeEpoch
        return profileContent
        .task {
            if let top = try? await repository?.spotlightEntries(mode: settings.mode, limit: 250) {
                await SpotlightIndexer.indexEntries(top)
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = SpotlightIndexer.entryId(from: activity) {
                privateCallIngress.revokeRoute()
                selectedTab = .dictionary
                deepLinkEntryId = id
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url, renderedPrivateVisit: renderedPrivateVisit, renderedPrivateEpoch: renderedPrivateEpoch)
        }
        .onReceive(NotificationCenter.default.publisher(for: .zabonomuzDeepLink)) { note in
            if let url = note.object as? URL {
                handleIncomingURL(url, renderedPrivateVisit: renderedPrivateVisit, renderedPrivateEpoch: renderedPrivateEpoch)
            }
        }
    }

    var body: some View {
        linkedContent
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
        .fullScreenCover(item: $quickPractice) { receipt in
            WordGameLaunchPresentation(receipt: receipt)
                .id(receipt.id)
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
        .sheet(item: $requestedGrammarUnit, onDismiss: {
            guard let receipt = pendingGrammarPlacement else { return }
            pendingGrammarPlacement = nil
            guard placementLaunch == nil, !settings.activeProfile.isChild,
                  settings.isCurrentPracticeCheckLaunch(receipt, owningContext: modelContext,
                                                        mountedOrigin: savedWordOrigin) else { return }
            privateCallIngress.revokeRoute()
            placementLaunch = receipt
        }) { unitTarget in
            NavigationStack {
                GrammarRoadmapView(initialUnitId: unitTarget.id) {
                    guard requestedGrammarUnit?.generation == unitTarget.generation, placementLaunch == nil,
                          !settings.activeProfile.isChild, let receipt = unitTarget.placementReceipt,
                          settings.isCurrentPracticeCheckLaunch(receipt, owningContext: modelContext,
                                                                mountedOrigin: savedWordOrigin) else { return }
                    pendingGrammarPlacement = receipt
                    requestedGrammarUnit = nil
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
            FluencySprintView(
                initialCheckpointData: settings.fluencyCheckpointData(for: settings.activeProfileId),
                expectedStoreIncarnation: settings.fluencyStoreIncarnation(for: settings.activeProfileId)
            )
                .environment(settings)
        }
        .sheet(isPresented: $showYouSheet) {
            YouView(onClose: { showYouSheet = false })
                .environment(settings)
        }
    }

    @MainActor
    private var privateRegisteredOwner: PrivateCallIngressOwner? {
        PrivateCallIngressOwner.capture(settings: settings, context: modelContext, mountedOrigin: savedWordOrigin)
    }

    private var privateCompetingModal: Bool {
        showOnboarding || showPlacementTest || pendingGrammarPlacement != nil ||
        showYouSheet || quickLookupQuery != nil || quickPractice != nil ||
        showListening || showReader || showGradedReader || showWritingStudio ||
        showPronunciationLab || showFluencySprint || showGrammarFsrsReview ||
        requestedGrammarUnit != nil || requestedGrammarTopic != nil || requestedMediaId != nil
    }

    @MainActor
    private var privateRouteOwner: PrivateCallIngressOwner? {
        // Cold or not-yet-mounted arrivals are deliberately held; no
        // delayed startup binding to an arbitrary default learner.
        guard defaultTabApplied, settings.hasCompletedOnboarding, !privateCompetingModal,
              scenePhase == .active, UIApplication.shared.applicationState == .active,
              pendingDuelInviteCode.isEmpty else { return nil }
        return privateRegisteredOwner
    }

    @MainActor
    private var privateCallHandoffContext: PrivateCallIngressContext? {
        guard selectedTab == .duels, let receipt = privateCallIngress.handoff,
              privateCallIngress.isCurrent(receipt, observedOwner: privateRouteOwner) else { return nil }
        return .init(handoff: receipt, parentCurrent: {
            selectedTab == .duels && privateCallIngress.isCurrent(receipt, observedOwner: privateRouteOwner)
        })
    }

    @MainActor
    private var canOpenAdultLinkRoute: Bool {
        guard let origin = savedWordOrigin,
              origin.profileID == settings.activeProfileId,
              origin.isCurrent(settings: settings, context: modelContext) else { return false }
        let registered = settings.profiles.filter { $0.id == settings.activeProfileId }
        return registered.count == 1 && registered.first?.isChild == false
    }

    @MainActor
    private func replayAdultPractice() {
        let activation = settings.savedWordActivation
        // SettingsStore also requires a unique adult profile for the journal key.
        settings.replayPendingPracticeReceipts {
            settings.savedWordActivation == activation && settings.activeProfile.kind == .adult
        }
    }

    private func attemptBindColdOffer() {
        privateCallIngress.bindColdOffer(
            defaultTabApplied: defaultTabApplied,
            hasCompletedOnboarding: settings.hasCompletedOnboarding,
            competingModal: privateCompetingModal,
            sceneActive: scenePhase == .active && UIApplication.shared.applicationState == .active,
            observedOwner: pendingDuelInviteCode.isEmpty ? privateRegisteredOwner : nil
        )
    }

    @MainActor
    private func handleIncomingURL(_ url: URL, renderedPrivateVisit: UUID?, renderedPrivateEpoch: UUID) {
        let parsed = StrictAppLinks.parse(url)
        if case .privateCall(let capability)? = parsed {
            let isColdStartup = !defaultTabApplied || !settings.hasCompletedOnboarding ||
                privateRegisteredOwner == nil || renderedPrivateVisit == nil
            if isColdStartup {
                privateCallIngress.captureColdOffer(capability)
            } else {
                privateCallIngress.receive(capability, renderedVisit: renderedPrivateVisit,
                                           renderedEpoch: renderedPrivateEpoch, observedOwner: privateRouteOwner)
            }
            return
        }
        // Even malformed or competing VIEW deliveries retire the prior
        // ephemeral capability; no behavior change for existing valid routes.
        privateCallIngress.revokeRoute()
        guard let route = parsed else { return }
        switch route {
        case .dictionaryEntry(let id):
            selectedTab = .dictionary
            deepLinkEntryId = id
        case .lookup(let query):
            quickLookupQuery = query
        case .grammar(let id):
            guard canOpenAdultLinkRoute else { return }
            selectedTab = .grammar
            if let id { requestedGrammarTopic = GrammarTopicSheetTarget(id: id) }
        case .watch(let id):
            selectedTab = .watch
            if let id { requestedMediaId = MediaSheetTarget(id: id) }
        case .practice:
            // This explicit incoming action may capture the actual current mounted owner.
            guard quickPractice == nil,
                  let origin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
            quickPractice = origin.receipt(source: .smartMix, roundSize: 5)
        case .duelsBoard:
            guard canOpenAdultLinkRoute else { return }
            // Opening the board is not consent to join a match.
            pendingDuelInviteCode = ""
            selectedTab = .duels
        case .duel, .legacyDuel, .privateCall, .referral, .weeklyChallenge, .canonicalWord:
            // Parsed only: reliable web fallback and consent/ownership flows are
            // still required. Never autojoin, attribute, or import on URL open.
            return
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
    let generation = UUID()
    let placementReceipt: SettingsStore.PracticeCheckLaunchReceipt?
}
private struct GrammarTopicSheetTarget: Identifiable {
    let id: String
}
private struct MediaSheetTarget: Identifiable {
    let id: String
}

private final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PushNotificationManager.shared.configure()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushNotificationManager.shared.handleAPNsDeviceToken(deviceToken)
    }
}

@main
struct TajikDictionaryApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings: SettingsStore
    private let repository = try? DictionaryRepository()

    init() {
        let inventory = PreOpenLegacyInventory.scanDefault()
        _settings = State(initialValue: SettingsStore(preOpenInventory: inventory))
    }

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
