import CoreSpotlight
import Observation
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
    case read
    case duels
}

/// A link that opens a root cover must be admitted at its original visible root.
enum RootLinkCoverAdmission {
    static func admit(rendered: GlobalQuickLookupRootFrame?,
                      observed: GlobalQuickLookupRootFrame?,
                      routeEpochCurrent: Bool, competingPresentation: Bool) -> GlobalQuickLookupRootFrame? {
        guard routeEpochCurrent, !competingPresentation,
              let rendered, rendered == observed else { return nil }
        return rendered
    }

    /// Explicit route retirement rotates only the generation. It does not permit
    /// a link to acquire a replacement root, owner, repository or scene.
    static func remainsCurrent(_ admitted: GlobalQuickLookupRootFrame,
                               observed: GlobalQuickLookupRootFrame?,
                               competingPresentation: Bool) -> Bool {
        guard !competingPresentation, let observed else { return false }
        return admitted.rootVisit == observed.rootVisit &&
            admitted.route == observed.route && admitted.sceneID == observed.sceneID &&
            admitted.owner == observed.owner && admitted.repositoryID == observed.repositoryID &&
            admitted.mode == observed.mode && admitted.modeActivation == observed.modeActivation
    }
}

/// An exact Search root visit supplies live child-route admission, not a cached Bool.
struct RootAdsBrowseReceipt {
    let visit: UUID
    let owner: WordGameMountedOwner
    let isCurrent: @MainActor () -> Bool
    // Local permission requires an idle mounted route, not a loaded dictionary
    // or a bound advertising SDK authority.
    let isIntroIdle: @MainActor () -> Bool
}

enum RootAdsBrowseEvent {
    case mounted(RootAdsBrowseReceipt)
    case changed(UUID)
    case retired(UUID)
}

/// Root-owned stable mount identity is distinct from eligibility to dispatch
/// a new SDK call. A native consent/interstitial modal may temporarily remove focus.
@MainActor
@Observable
final class RootAdsMount {
    var visible = false
    var presentationReady = false
    var defaultTabApplied = false
    var showOnboarding = false
    var hasPlacementLaunch = false
    @ObservationIgnored var owner: WordGameMountedOwner?
    @ObservationIgnored var authority: AdsManager.AdultAuthority?
    @ObservationIgnored private var dictionaryBrowse: RootAdsBrowseReceipt?

    /// Only the exact mounted visit can relinquish or refresh this route proof.
    @discardableResult
    func applyBrowseEvent(_ event: RootAdsBrowseEvent) -> Bool {
        switch event {
        case .mounted(let receipt):
            dictionaryBrowse = receipt
            return true
        case .changed(let visit):
            return dictionaryBrowse?.visit == visit
        case .retired(let visit):
            guard dictionaryBrowse?.visit == visit else { return false }
            dictionaryBrowse = nil
            return true
        }
    }

    /// Root startup and asynchronous UMP form presentation require an actually
    /// mounted Dictionary browse surface. Existing leaf ads and an explicitly
    /// requested Settings privacy form have their own admission paths.
    func permitsBrowseStartup(expected: WordGameMountedOwner, rootBrowseReady: Bool) -> Bool {
        guard rootBrowseReady, let receipt = dictionaryBrowse,
              owns(expected, observed: receipt.owner) else { return false }
        return receipt.isCurrent()
    }

    // Identity is separate from scene-dependent browse readiness. A permission
    // sheet can temporarily make the same mounted child report not-ready.
    func browseVisit(expected: WordGameMountedOwner) -> UUID? {
        guard let receipt = dictionaryBrowse, owns(expected, observed: receipt.owner) else { return nil }
        return receipt.visit
    }

    func introBrowseVisit(expected: WordGameMountedOwner) -> UUID? {
        guard visible, expected.kind == .adult, let receipt = dictionaryBrowse,
              receipt.owner == expected else { return nil }
        return receipt.visit
    }

    func permitsIntroReminder(expected: WordGameMountedOwner, visit: UUID, rootReady: Bool) -> Bool {
        guard rootReady, introBrowseVisit(expected: expected) == visit,
              let receipt = dictionaryBrowse else { return false }
        return receipt.isIntroIdle()
    }

    func owns(_ expected: WordGameMountedOwner, observed: WordGameMountedOwner?) -> Bool {
        visible && expected.kind == .adult && owner == expected && observed == expected
    }

    /// The cached root presentation flag alone is not an SDK dispatch permit.
    /// An exact live check is supplied by the mounted SwiftUI root.
    func permitsPresentation(liveReady: Bool, connectedSceneCount: Int,
                             foregroundScene: Bool, keyWindowCount: Int) -> Bool {
        visible && presentationReady && liveReady && connectedSceneCount == 1 &&
            foregroundScene && keyWindowCount == 1
    }

    func release() {
        if let authority { AdsManager.shared.releaseAdultAuthority(authority) }
        authority = nil
        owner = nil
        presentationReady = false
    }
}

private struct RootContextualReaderLaunch: Identifiable {
    let id = UUID()
    let owner: WordGameLaunchOrigin
    let mode: DictionaryMode
    let dictionaryActivation: UUID?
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
    @State private var onboardingLaunch: OnboardingLaunchReceipt?
    @State private var placementLaunch: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var pendingGrammarPlacement: SettingsStore.PracticeCheckLaunchReceipt?
    private var showPlacementTest: Bool { placementLaunch != nil }
    @State private var defaultTabApplied = false
    @State private var quickLookupLaunch: GlobalQuickLookupLaunch?
    @State private var quickLookupRootVisit: UUID?
    @State private var quickLookupRouteGeneration = UUID()
    @State private var quickPractice: WordGameLaunchReceipt?
    @State private var showListening = false
    @State private var readerLaunch: RootContextualReaderLaunch?
    private var showReader: Bool { readerLaunch != nil }
    @State private var showGradedReader = false
    @State private var gradedPresentationID: UUID?
    @State private var gradedLaunchReceipt: GradedReaderLaunchReceipt?
    @State private var gradedPublicReceipt: GradedReaderPublicLaunchReceipt?
    @State private var gradedPublicMountedID: UUID?
    @State private var showWritingStudio = false
    @State private var showPronunciationLab = false
    @State private var showFluencySprint = false
    @State private var homeDashboardMountGeneration = UUID()
    @State private var showGrammarFsrsReview = false
    @State private var requestedGrammarUnit: GrammarUnitSheetTarget?
    @State private var requestedGrammarTopic: GrammarTopicSheetTarget?
    @State private var requestedMediaId: MediaSheetTarget?
    @State private var pendingDuelInviteCode = ""
    @State private var privateCallIngress = PrivateCallIngressState()
    @State private var rootAdsMount = RootAdsMount()
    @State private var inlineKeyboardVisible = false
    @State private var reminderRootVisit: UUID?
    @State private var reminderForegroundRevision = UUID()
    @State private var introReminder = IntroReminderPermissionGate()
    @State private var introReminderTask: Task<Void, Never>?
    @State private var introReminderSettleTask: Task<Void, Never>?
    @State private var introReminderBrowseVisit: UUID?
    @State private var introReminderOSRequest: SettingsStore.ReminderPermissionRequest?
    @Environment(\.privateCallService) private var privateService

    private var tabs: some View {
        let renderedPractice = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin)
        let renderedDictionaryMode = settings.mode
        let renderedDictionaryActivation = settings.dictionaryModeActivation
        let renderedPlacement = settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext,
                                                                           mountedOrigin: savedWordOrigin)
        let privateCopy = PrivateCallIngressCopy.forLanguage(settings.appLanguage)
        let renderedGradedScope = rootGradedParentScope
        return TabView(selection: Binding(get: { selectedTab }, set: { tab in
            if tab != selectedTab {
                revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                selectedTab = tab
            }
        })) {
            SearchView(
                deepLinkEntryId: $deepLinkEntryId,
                requestedSegment: $requestedSearchSegment,
                onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true },
                onAdsBrowseEvent: { event in
                    if rootAdsMount.applyBrowseEvent(event) {
                        bindIntroReminderAfterDismissal()
                        observeIntroReminderBrowse()
                        finishGrantedIntroReminderIfCurrent()
                        reconcileRootAds()
                    }
                },
                todayDashboard: settings.activeProfile.isChild ? nil : { placedWordBanner in
                    AnyView(
                        TodayView(
                            onContinuePractice: { count, starter in
                                guard quickPractice == nil, !privateCompetingModal, selectedTab == .dictionary,
                                      let renderedPractice, renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin) else { return false }
                                revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                                quickPractice = renderedPractice.receipt(source: .smartMix, roundSize: count, isStarterRound: starter)
                                return true
                            },
                            onStartComeback: { ids in
                                guard quickPractice == nil, !privateCompetingModal, selectedTab == .dictionary,
                                      let renderedPractice, !ids.isEmpty,
                                      renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
                                revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                                quickPractice = renderedPractice.receipt(source: .smartMix, roundSize: ids.count, priorityCardIds: ids)
                            },
                            onOpenSearch: {},
                            onOpenListening: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showListening = true },
                            onOpenReader: {
                                guard selectedTab == .dictionary, !privateCompetingModal,
                                      let renderedPractice,
                                      renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin),
                                      settings.mode == renderedDictionaryMode,
                                      settings.dictionaryModeActivation == renderedDictionaryActivation else { return }
                                revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                                readerLaunch = RootContextualReaderLaunch(owner: renderedPractice,
                                    mode: ReaderPairSelection.initial(surface: .dictionary,
                                        dictionaryMode: renderedDictionaryMode, studyMode: renderedPractice.mode),
                                    dictionaryActivation: renderedDictionaryActivation)
                            },
                            onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true },
                            onOpenGrammarFsrsReview: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showGrammarFsrsReview = true },
                            onOpenGrammarUnit: { unitId in
                                guard !settings.activeProfile.isChild else { return }
                                let receipt = renderedPlacement.flatMap {
                                    settings.isCurrentPracticeCheckLaunch($0, owningContext: modelContext, mountedOrigin: savedWordOrigin) ? $0 : nil
                                }
                                revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                                requestedGrammarUnit = GrammarUnitSheetTarget(id: unitId, placementReceipt: receipt)
                            },
                            onOpenGradedReader: { openRootGradedReader(renderedGradedScope) },
                            onOpenWritingStudio: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showWritingStudio = true },
                            onOpenPronunciationLab: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showPronunciationLab = true },
                            onOpenFluencySprint: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showFluencySprint = true },
                            onStartPlacement: renderedPlacement.map { receipt in
                                {
                                    guard selectedTab == .dictionary, !privateCompetingModal,
                                          !settings.activeProfile.isChild, !settings.hasCompletedPlacement,
                                          settings.isCurrentPracticeCheckLaunch(receipt, owningContext: modelContext,
                                                                                mountedOrigin: savedWordOrigin) else { return false }
                                    revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                                    placementLaunch = receipt
                                    rootAdsMount.hasPlacementLaunch = true
                                    return true
                                }
                            },
                            onRetryHomeMount: {
                                guard selectedTab == .dictionary, !privateCompetingModal,
                                      scenePhase == .active, UIApplication.shared.applicationState == .active,
                                      !settings.activeProfile.isChild, let renderedPractice,
                                      renderedPractice.isCurrent(settings: settings, context: modelContext,
                                                                 origin: savedWordOrigin) else { return false }
                                homeDashboardMountGeneration = UUID()
                                return true
                            },
                            onOpenGrammarTopic: { topicId in revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); requestedGrammarTopic = GrammarTopicSheetTarget(id: topicId) },
                            embeddedInDictionary: true,
                            dictionaryWordBannerFallback: !placedWordBanner
                        )
                        .id(homeDashboardMountGeneration)
                    )
                }
            )
                .id(settings.activeProfileId)
                .environment(\.inlineAdScope, inlineScope(for: .dictionary))
                .tabItem {
                    Label(AppLanguage.localized( "Dictionary"), systemImage: "character.book.closed")
                }
                .tag(AppTab.dictionary)

            LearnView(onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true })
                .id(settings.activeProfileId)
                .environment(\.inlineAdScope, inlineScope(for: .learn))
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
                        revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                        placementLaunch = renderedPlacement
                        rootAdsMount.hasPlacementLaunch = true
                    })
                        .navigationTitle(AppLanguage.localized("Grammar"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                HeaderProfileActions(onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true })
                            }
                        }
                }
                .id(settings.activeProfileId)
                .environment(\.inlineAdScope, inlineScope(for: .grammar))
                .tabItem {
                    Label(AppLanguage.localized("Grammar"), systemImage: "text.book.closed")
                }
                .tag(AppTab.grammar)
            }

            ReadLibraryView(
                readerAvailable: renderedPractice != nil,
                gradedReaderAvailable: renderedGradedScope?.repositoryID != nil,
                onOpenReader: {
                    guard selectedTab == .read, !privateCompetingModal,
                          let renderedPractice,
                          renderedPractice.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin)
                    else { return }
                    revokeQuickLookupRoute(); privateCallIngress.revokeRoute()
                    readerLaunch = RootContextualReaderLaunch(owner: renderedPractice,
                        mode: ReaderPairSelection.initial(surface: .study,
                            dictionaryMode: renderedDictionaryMode, studyMode: renderedPractice.mode),
                        dictionaryActivation: nil)
                },
                onOpenGradedReader: { openRootGradedReader(renderedGradedScope) },
                onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true }
            )
                .id(settings.activeProfileId)
                .environment(\.inlineAdScope, inlineScope(for: .read))
                .tabItem {
                    Label(AppLanguage.localized("Read"), systemImage: "books.vertical")
                }
                .tag(AppTab.read)

            if !settings.activeProfile.isChild {
                DuelsHubView(
                    onOpenYou: { revokeQuickLookupRoute(); privateCallIngress.revokeRoute(); showYouSheet = true },
                    pendingInviteCode: $pendingDuelInviteCode,
                    rankedQueueService: FirebaseRankedQueueProvider.shared
                )
                    .environment(\.duelMatchEventProvider, FirebaseDuelMatchEventProviderFactory.make())
                    .environment(\.privateCallIngressHandoff, privateCallHandoffContext)
                    .id(settings.activeProfileId)
                    .environment(\.inlineAdScope, inlineScope(for: .duels))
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
                            revokeQuickLookupRoute()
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
        .safeAreaInset(edge: .top) {
            if settings.onboardingRecoveryRequired {
                Text(AppLanguage.localized("Setup could not be confirmed. Dictionary remains available."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(AppTheme.card)
            }
        }
        .onAppear {
            rootAdsMount.visible = true
            if reminderRootVisit == nil { reminderRootVisit = UUID() }
            checkOnboarding()
            reconcileRootAds()
            bindIntroReminderAfterDismissal()
        }
        .onDisappear {
            rootAdsMount.visible = false
            // The presenting browse can disappear under its own intro cover.
            // Preserve only the unbound completion witness until dismissal/
            // remount, never a previously admitted root visit.
            if !introReminder.awaitingOwnCoverReturn { retireIntroReminder() }
            rootAdsMount.release()
            if let visit = reminderRootVisit {
                reminderRootVisit = nil
                AmbientNotificationManager.shared.revokeLessonImmediately(rootVisit: visit)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            inlineKeyboardVisible = true
            retireIntroReminder()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            inlineKeyboardVisible = false
        }
        .onChange(of: rootAdsOwner) { _, _ in
            retireIntroReminderIfOwnerChanged()
            reconcileRootAds()
        }
        .onChange(of: settings.reminderPreferenceRevision) { _, _ in retireIntroReminderIfOwnerChanged() }
        .onChange(of: settings.appLanguage) { _, _ in retireIntroReminderIfOwnerChanged() }
        .onChange(of: selectedTab) { _, _ in retireIntroReminder() }
        .onChange(of: privateCompetingModal) { _, shown in
            if shown && privateCompetingModal &&
                !(showOnboarding && introReminder.phase == .awaitingDismissal) { retireIntroReminder() }
        }
        .onChange(of: pendingDuelInviteCode) { _, code in
            if !code.isEmpty { retireIntroReminder() }
        }
        .onChange(of: privateCallIngress.pending) { _, offer in
            if offer != nil { retireIntroReminder() }
        }
        .onChange(of: privateCallIngress.handoff) { _, offer in
            if offer != nil { retireIntroReminder() }
        }
        .onChange(of: deepLinkEntryId) { _, entry in
            if entry != nil { retireIntroReminder() }
        }
        .onChange(of: requestedSearchSegment) { _, segment in
            if segment != nil { retireIntroReminder() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if !introReminder.survivesTransientInactive { retireIntroReminder() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            retireIntroReminder()
        }
        .onChange(of: rootAdsPresentationReady) { _, _ in reconcileRootAds() }
        .onChange(of: rootAdsStartupReady) { _, _ in reconcileRootAds() }
        .onChange(of: AdsManager.shared.consentDrainGeneration) { _, _ in reconcileRootAds() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reminderForegroundRevision = UUID()
            bindIntroReminderAfterDismissal()
            finishGrantedIntroReminderIfCurrent()
            checkOnboarding()
            reconcileRootAds()
        }
        .onChange(of: settings.savedWordActivation) { _, _ in checkOnboarding() }
        .task(id: settings.activeProfileId) {
            AmbientNotificationManager.shared.registerCategoryAndDelegate()
            StoreKitManager.shared.startTransactionUpdatesListener(settings: settings)
            await StoreKitManager.shared.recomputeEntitlements(settings: settings)
            guard !Task.isCancelled else { return }
            AdsManager.shared.isAdsSuppressed = settings.adsRemovedEffective || settings.plusActive
            // Preserve saved data until a dictionary upgrade can prove sense identity.
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            replayAdultPractice()
            checkOnboarding()
            applyAdaptiveDefaultTab()
            reconcileRootAds()
            bindIntroReminderAfterDismissal()
        }
        .task(id: reminderTaskKey) { [key = reminderTaskKey] in
            // No guard on repository: OFF, unknown owner or missing data
            // must cancel previously accepted neutral requests.
            await AmbientNotificationManager.shared.scheduleDailyLesson(
                key: key,
                stillCurrent: {
                    !Task.isCancelled && reminderTaskKey == key &&
                        (!key.foreground || AmbientReminderForeground.isCurrent(sceneActive: scenePhase == .active))
                },
                onAuthorizationUnavailable: {
                    guard !Task.isCancelled, reminderTaskKey == key else { return }
                    settings.disableReminderForUnavailablePermission(expected: key.authority.preferences)
                }
            )
            guard !Task.isCancelled, reminderTaskKey == key else { return }
            PushNotificationManager.shared.syncPreferences(
                notificationsOptIn: settings.notificationsEnabled
            )
        }
        .onChange(of: settings.adsRemovedEffective) { _, _ in reconcileRootAds() }
        .onChange(of: settings.plusActive) { _, _ in reconcileRootAds() }
        .onChange(of: scenePhase) { oldPhase, phase in
            if oldPhase == .active && phase != .active { privateCallIngress.revokeRoute() }
            if phase == .background || (phase != .active && !introReminder.survivesTransientInactive) {
                retireIntroReminder()
            }
            if phase == .active {
                bindIntroReminderAfterDismissal()
                finishGrantedIntroReminderIfCurrent()
                checkOnboarding()
                attemptBindColdOffer()
                replayAdultPractice()
                Task { await StoreKitManager.shared.recomputeEntitlements(settings: settings) }
            }
            reconcileRootAds()
        }
        .onChange(of: settings.activeProfile.kind) { _, newKind in
            reconcileRootAds()
            if newKind == .child && (selectedTab == .grammar || selectedTab == .duels) {
                selectedTab = .learn
            }
        }
        .fullScreenCover(isPresented: $showOnboarding, onDismiss: {
            dismissIntroReminderCover()
            reconcileRootAds()
        }) {
            // Completion is acknowledged by the original mounted setup
            // after its synchronous setters and persisted marker readback.
            // Never infer placement opt-in.
            if let receipt = onboardingLaunch {
                OnboardingView(launch: receipt, onFinish: {
                    guard showOnboarding, onboardingLaunch == receipt, onboardingOwnerCurrent(receipt),
                          settings.hasCompletedOnboarding, settings.onboardingPersistenceMarker == .completed
                    else { return false }
                    armIntroReminder(after: receipt)
                    onboardingLaunch = nil
                    showOnboarding = false
                    rootAdsMount.showOnboarding = false
                    return true
                }, onRetry: {
                    guard showOnboarding, onboardingLaunch == receipt, onboardingOwnerCurrent(receipt),
                          settings.onboardingPersistenceMarker == .pending else { return }
                    // Explicit retry only: preserve any previously written
                    // choices as the fresh local baseline, not a completed setup.
                    settings.hasCompletedOnboarding = false
                    guard settings.onboardingPersistenceMarker == .pending, onboardingOwnerCurrent(receipt) else { return }
                    guard let renewed = OnboardingLaunchReceipt.capture(
                        settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
                    onboardingLaunch = renewed
                })
                .id(receipt.id)
                .environment(settings)
            } else {
                ContentUnavailableView(AppLanguage.localized("Could not save this change."),
                                       systemImage: "exclamationmark.circle")
                    .interactiveDismissDisabled()
            }
        }
        .fullScreenCover(item: $placementLaunch, onDismiss: {
            reconcileRootAds()
        }) { receipt in
            PracticeCheckLaunchPresentation(receipt: receipt)
                .id(receipt.id)
                .environment(settings)
        }
    }

    /// Reads only the exact existing registry and mounted ModelContext; never
    /// opens a replacement container or treats the fallback profile as consent.
    @MainActor
    static func captureRootAdsOwner(settings: SettingsStore, context: ModelContext,
                                    origin: SavedWordProfileOrigin?) -> WordGameMountedOwner? {
        guard let owner = WordGameMountedOwner.capture(settings: settings, context: context, origin: origin),
              settings.admitsMountedProfileAuthority(owner, adultOnly: true) else { return nil }
        return owner
    }

    @MainActor
    private var introReminderForeground: Bool {
        AmbientReminderForeground.isCurrent(sceneActive: scenePhase == .active)
    }

    @MainActor
    private var introReminderBaseRouteCurrent: Bool {
        rootAdsMount.visible && settings.onboardingReleaseReady &&
            selectedTab == .dictionary && !privateCompetingModal && !inlineKeyboardVisible &&
            privateCallIngress.pending == nil && privateCallIngress.handoff == nil &&
            pendingDuelInviteCode.isEmpty && deepLinkEntryId == nil && requestedSearchSegment == nil
    }

    @MainActor
    private var introReminderRouteCurrent: Bool {
        guard introReminderBaseRouteCurrent, let owner = rootAdsOwner,
              let expected = introReminderBrowseVisit,
              rootAdsMount.introBrowseVisit(expected: owner) == expected else { return false }
        return rootAdsMount.permitsIntroReminder(expected: owner, visit: expected, rootReady: true)
    }

    @MainActor
    private func armIntroReminder(after intro: OnboardingLaunchReceipt) {
        guard settings.mayOfferIntroReminderPermission,
              settings.reminderPermissionGate.outstanding == nil,
              scenePhase == .active, UIApplication.shared.applicationState == .active,
              let owner = rootAdsOwner, owner == intro.owner,
              owner.profileID.utf8.elementsEqual(intro.owner.profileID.utf8) else { return }
        let completion = IntroReminderPermissionGate.Completion(id: intro.id, owner: owner,
            preferenceRevision: settings.reminderPreferenceRevision, language: settings.appLanguage)
        introReminder.arm(completion)
        guard introReminder.completion == completion else { return }
        #if DEBUG
        print("[IntroReminder] armed")
        #endif
        // Bound the own-cover/dismissal/remount settle period. No prompt is
        // reissued if SwiftUI never returns a usable foreground root.
        introReminderSettleTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            if introReminder.completion == completion, introReminder.awaitingOwnCoverReturn {
                retireIntroReminder()
            }
        }
    }

    @MainActor
    private func introReminderCompletionCurrent(_ completion: IntroReminderPermissionGate.Completion) -> Bool {
        guard introReminder.completion == completion, settings.appLanguage == completion.language,
              settings.reminderPreferenceRevision == completion.preferenceRevision,
              settings.mayOfferIntroReminderPermission,
              settings.onboardingPersistenceMarker == .completed,
              let owner = rootAdsOwner, owner == completion.owner,
              owner.profileID.utf8.elementsEqual(completion.owner.profileID.utf8) else { return false }
        return true
    }

    @MainActor
    private func introReminderOwnerCurrent(_ receipt: IntroReminderPermissionGate.Receipt) -> Bool {
        introReminder.receipt == receipt && introReminderCompletionCurrent(receipt.completion) &&
            rootAdsMount.visible && reminderRootVisit == receipt.visit
    }

    @MainActor
    private func retireIntroReminderIfOwnerChanged() {
        guard let completion = introReminder.completion else { return }
        if !introReminderCompletionCurrent(completion) { retireIntroReminder(); return }
        if let receipt = introReminder.receipt, !introReminderOwnerCurrent(receipt) { retireIntroReminder() }
    }

    @MainActor
    private func retireIntroReminder() {
        guard introReminder.completion != nil else { return }
        let phase = introReminder.phase
        #if DEBUG
        print("[IntroReminder] retired phase: \(String(describing: phase))")
        #endif
        let request = introReminderOSRequest
        introReminder.retire()
        introReminderTask?.cancel()
        introReminderTask = nil
        introReminderSettleTask?.cancel()
        introReminderSettleTask = nil
        introReminderBrowseVisit = nil
        introReminderOSRequest = nil
        if let request {
            if settings.reminderPermissionGate.authorizedRequest == request { settings.retireReminderPermission() }
            // A completed grant may be waiting for the system sheet to leave.
            // In-flight requests drain their own ID in the asynchronous task.
            if phase == .granted {
                settings.finishReminderPermission(request, current: nil, foreground: false, granted: false)
            }
        }
        reconcileRootAds()
    }

    @MainActor
    private func dismissIntroReminderCover() {
        guard let completion = introReminder.completion, !showOnboarding,
              introReminder.dismiss(completion) else { return }
        bindIntroReminderAfterDismissal()
    }

    @MainActor
    private func bindIntroReminderAfterDismissal() {
        guard let completion = introReminder.completion, introReminder.phase == .awaitingMount else { return }
        guard introReminderCompletionCurrent(completion) else { retireIntroReminder(); return }
        guard introReminderBaseRouteCurrent, introReminderForeground,
              let owner = rootAdsOwner,
              let visit = rootAdsMount.introBrowseVisit(expected: owner) else { return }
        // A present but non-idle child denotes actual navigation, not a slow
        // repository/ad SDK. Never wait for the user to return to an old route.
        guard rootAdsMount.permitsIntroReminder(expected: owner, visit: visit, rootReady: true) else {
            retireIntroReminder()
            return
        }
        guard let receipt = introReminder.bind(completion, visit: reminderRootVisit, foreground: true) else { return }
        introReminderBrowseVisit = visit
        #if DEBUG
        print("[IntroReminder] idle root bound")
        #endif
        introReminderSettleTask?.cancel()
        introReminderSettleTask = nil
        beginIntroReminderDelay(receipt)
    }

    @MainActor
    private func observeIntroReminderBrowse() {
        guard let receipt = introReminder.receipt, introReminderOwnerCurrent(receipt),
              let owner = rootAdsOwner else { return }
        let visit = rootAdsMount.introBrowseVisit(expected: owner)
        if let expected = introReminderBrowseVisit, visit != expected {
            // Actual replacement/retirement of the child route is not the
            // permission sheet's transient scene-inactive readiness.
            retireIntroReminder()
            return
        }
        // Idle route proof no longer depends on transient scene activity.
        // A real navigation change retires every phase, including OS return.
        if introReminderBrowseVisit != nil, !introReminderRouteCurrent {
            retireIntroReminder()
        }
    }

    @MainActor
    private func beginIntroReminderDelay(_ receipt: IntroReminderPermissionGate.Receipt) {
        guard introReminder.matches(receipt, phase: .waiting) else { return }
        introReminderTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, introReminder.matches(receipt, phase: .waiting) else { return }
            observeIntroReminderBrowse()
            guard introReminderOwnerCurrent(receipt), introReminderForeground, introReminderRouteCurrent,
                  introReminder.transition(receipt, from: .waiting, to: .checking),
                  let request = settings.beginReminderPermission(rendered: receipt.scope,
                      current: receipt.scope, foreground: true) else {
                retireIntroReminder()
                return
            }
            introReminderOSRequest = request
            // A stuck OS status read may not withhold competing SDKs forever.
            introReminderSettleTask = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if introReminder.matches(receipt, phase: .checking) { retireIntroReminder() }
            }
            let granted = await AmbientNotificationManager.shared.requestLessonAuthorizationAfterIntro(
                stillCurrent: {
                    !Task.isCancelled && introReminder.matches(receipt, phase: .checking) &&
                        introReminderOwnerCurrent(receipt) && introReminderRouteCurrent && introReminderForeground &&
                        settings.permitsReminderPermission(request, current: receipt.scope, foreground: true)
                }, willPrompt: {
                    guard introReminder.transition(receipt, from: .checking, to: .prompting) else { return false }
                    introReminderSettleTask?.cancel()
                    introReminderSettleTask = nil
                    return true
                }, didReturnPrompt: {
                    guard introReminder.matches(receipt, phase: .prompting),
                          introReminderOwnerCurrent(receipt) else { return false }
                    // The user may take as long as needed to answer the OS
                    // prompt. Only the post-dialog status read has a deadline.
                    introReminderSettleTask = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                        if introReminder.matches(receipt, phase: .prompting) { retireIntroReminder() }
                    }
                    return true
                })
            guard !Task.isCancelled, introReminderOwnerCurrent(receipt),
                  granted, introReminder.transition(receipt, from: .prompting, to: .granted) else {
                // Prior authorization, cancellation, denial or failure cannot
                // become an opt-in; the exact latch must still drain.
                if settings.reminderPermissionGate.authorizedRequest == request { settings.retireReminderPermission() }
                settings.finishReminderPermission(request, current: nil, foreground: false, granted: false)
                if introReminder.receipt == receipt { retireIntroReminder() }
                return
            }
            introReminderTask = nil
            introReminderSettleTask?.cancel()
            introReminderSettleTask = nil
            // A successful OS grant and Root foreground notification can
            // precede the child's scene-phase update; allow only this same
            // exact root/browse visit to settle, once, for a short interval.
            introReminderSettleTask = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if introReminder.matches(receipt, phase: .granted) { retireIntroReminder() }
            }
            finishGrantedIntroReminderIfCurrent()
        }
    }

    @MainActor
    private func finishGrantedIntroReminderIfCurrent() {
        guard let receipt = introReminder.receipt, introReminder.matches(receipt, phase: .granted),
              let request = introReminderOSRequest else { return }
        guard introReminderOwnerCurrent(receipt), introReminderBaseRouteCurrent,
              let expected = introReminderBrowseVisit, let owner = rootAdsOwner,
              rootAdsMount.introBrowseVisit(expected: owner) == expected else { retireIntroReminder(); return }
        // A child browse callback can lag the active foreground notification.
        // Retain the exact grant only until that same browse visit becomes
        // ready; a competing route or background event retires it instead.
        guard introReminderForeground, introReminderRouteCurrent else { return }
        guard settings.permitsReminderPermission(request, current: receipt.scope, foreground: true)
        else { retireIntroReminder(); return }
        introReminder.retire()
        introReminderSettleTask?.cancel()
        introReminderSettleTask = nil
        introReminderBrowseVisit = nil
        introReminderOSRequest = nil
        settings.finishReminderPermission(request, current: receipt.scope, foreground: true, granted: true)
        reconcileRootAds()
    }

    @MainActor
    private var reminderTaskKey: AmbientReminderTaskKey {
        let owner: WordGameMountedOwner? = {
            guard let origin = savedWordOrigin,
                  let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin),
                  settings.admitsMountedProfileAuthority(owner) else { return nil }
            return owner
        }()
        return .init(
            authority: .init(preferences: settings.reminderPreferences, owner: owner,
                             repository: repository.map { ObjectIdentifier($0) },
                             rootVisit: reminderRootVisit, language: settings.appLanguage),
            foreground: AmbientReminderForeground.isCurrent(sceneActive: scenePhase == .active),
            foregroundRevision: reminderForegroundRevision
        )
    }

    @MainActor
    private var rootAdsOwner: WordGameMountedOwner? {
        Self.captureRootAdsOwner(settings: settings, context: modelContext, origin: savedWordOrigin)
    }

    // This route scope controls banners, independent of the root-owned SDK
    // consent authority. Active tab is checked live (not a captured Boolean).
    @MainActor
    private var inlineBaseReady: Bool {
        rootAdsMount.visible && defaultTabApplied && settings.onboardingReleaseReady && introReminder.completion == nil &&
            !inlineKeyboardVisible && scenePhase == .active && UIApplication.shared.applicationState == .active &&
            privateCallIngress.pending == nil && privateCallIngress.handoff == nil &&
            pendingDuelInviteCode.isEmpty
    }

    @MainActor
    private func inlineScope(for tab: AppTab) -> InlineAdScope {
        let placements: Set<BannerPlacement>
        switch tab {
        case .dictionary: placements = [.dictionaryHomeWord, .dictionaryHomeWeeklyGoal,
            .wordDetailCard, .wordDetailExamples, .searchResults, .historyList, .savedList]
        case .learn: placements = [.learnProgress]
        case .grammar: placements = [.grammarLibrary, .grammarLessonEnd]
        case .read: placements = [.readLibrary]
        case .duels: placements = [.duelsLobby]
        }
        let ready = inlineBaseReady && selectedTab == tab && !privateCompetingModal
        return InlineAdScope(placements: placements, readySnapshot: ready, current: {
            inlineBaseReady && selectedTab == tab && !privateCompetingModal
        })
    }

    @MainActor
    private var inlineGrammarCoverReady: Bool {
        inlineBaseReady && !showOnboarding && !showPlacementTest && pendingGrammarPlacement == nil &&
            !showYouSheet && quickPractice == nil && quickLookupLaunch == nil &&
            !showListening && !showReader && !showGradedReader && !showWritingStudio &&
            !showPronunciationLab && !showFluencySprint && !showGrammarFsrsReview && requestedMediaId == nil
    }

    private var rootAdsPresentationReady: Bool {
        defaultTabApplied && settings.onboardingReleaseReady && introReminder.completion == nil &&
        !showOnboarding && !showPlacementTest && scenePhase == .active
    }

    @MainActor
    private var rootAdsStartupReady: Bool {
        guard let expected = rootAdsMount.owner else { return false }
        let rootBrowseReady = inlineBaseReady && selectedTab == .dictionary &&
            !privateCompetingModal && deepLinkEntryId == nil && requestedSearchSegment == nil
        return rootAdsMount.permitsBrowseStartup(expected: expected, rootBrowseReady: rootBrowseReady)
    }

    /// A live check, separate from the root's settled captured presentation.
    /// In a multi-scene ambiguity do not choose a different scene's presenter.
    @MainActor
    private static func rootAdsForeground(_ mount: RootAdsMount, liveReady: Bool) -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // Count all connected window scenes, even background ones. Otherwise
        // an older background root could adopt another scene's sole active window.
        guard scenes.count == 1, let scene = scenes.first else { return false }
        return mount.permitsPresentation(liveReady: liveReady, connectedSceneCount: scenes.count,
            foregroundScene: scene.activationState == .foregroundActive,
            keyWindowCount: scene.windows.filter(\.isKeyWindow).count)
    }

    @MainActor
    private func reconcileRootAds() {
        let mount = rootAdsMount
        let manager = AdsManager.shared
        mount.defaultTabApplied = defaultTabApplied
        mount.showOnboarding = showOnboarding
        mount.hasPlacementLaunch = placementLaunch != nil
        guard mount.visible else { mount.release(); return }
        guard let expected = rootAdsOwner else {
            mount.release()
            // No authority is bound for unknown or child. Set the global
            // child guard only for an actually registered mounted child, not
            // a fallback profile or a disappearing older root.
            if let child = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
               child.kind == .child,
               let registry = QualifiedStorePathAdmission.registeredIdentities(settings.qualifiedStoreRegistrationObservation()),
               registry.active.id.utf8.elementsEqual(child.profileID.utf8),
               registry.active.role == child.kind.rawValue,
               registry.active.createdAtMs == child.createdAtMs {
                manager.isChildProfileActive = true
            }
            return
        }

        if mount.owner != expected || mount.authority == nil {
            mount.release()
            mount.owner = expected
            let capturedSettings = settings
            let capturedContext = modelContext
            let capturedOrigin = savedWordOrigin
            let stable: @MainActor () -> Bool = { [weak mount] in
                guard let mount else { return false }
                let current = Self.captureRootAdsOwner(settings: capturedSettings, context: capturedContext,
                                                        origin: capturedOrigin)
                return mount.owns(expected, observed: current)
            }
            // Re-read live reference-type mount flags synchronously at every
            // dispatch (avoiding stale value-copied @State reads in closures
            // called from child view bodies).
            let livePresentationReady: @MainActor () -> Bool = { [weak mount] in
                guard let mount else { return false }
                return mount.defaultTabApplied && capturedSettings.onboardingReleaseReady &&
                    !mount.showOnboarding && !mount.hasPlacementLaunch
            }
            let authority = AdsManager.AdultAuthority(stillCurrent: stable, mayDispatch: { [weak mount] in
                guard let mount, stable() else { return false }
                return Self.rootAdsForeground(mount, liveReady: livePresentationReady())
            }, mayStart: { [weak mount] in
                guard let mount, stable() else { return false }
                return Self.rootAdsForeground(mount, liveReady: rootAdsStartupReady)
            })
            guard stable() else { mount.release(); return }
            manager.isChildProfileActive = false
            manager.bindAdultAuthority(authority)
            mount.authority = authority
        }
        mount.presentationReady = rootAdsPresentationReady
        manager.isAdsSuppressed = settings.adsRemovedEffective || settings.plusActive
        guard let authority = mount.authority, manager.admitsInitialAdStartup(authority) else { return }
        // Existing manager serializes exact UMP operations and actual SDK-leg
        // state. Only foreground/owner/modal/browse/drain events retry.
        Task { @MainActor [weak mount] in
            guard mount?.authority === authority, manager.admitsInitialAdStartup(authority) else { return }
            await manager.start(authority: authority)
        }
    }

    private var linkedContent: some View {
        let renderedPrivateVisit = privateCallIngress.rootVisit
        let renderedPrivateEpoch = privateCallIngress.routeEpoch
        let renderedLookupRoot = currentQuickLookupRootFrame
        let lookupOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin)
        return profileContent
        .onAppear {
            if quickLookupRootVisit == nil {
                quickLookupRootVisit = UUID()
                quickLookupRouteGeneration = UUID()
            }
        }
        .onDisappear {
            retireUnmountedPublicGraded()
            quickLookupRootVisit = nil
            revokeQuickLookupRoute()
        }
        .onChange(of: lookupOwner) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: settings.dictionaryModeActivation) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: selectedTab) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: quickLookupOtherModal) { _, _ in revokeQuickLookupRoute() }
        .onChange(of: gradedOtherPresentation) { _, _ in retireUnmountedPublicGraded() }
        .onChange(of: pendingDuelInviteCode) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: scenePhase) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onChange(of: settings.appLanguage) { _, _ in revokeQuickLookupRoute() }
        .onChange(of: settings.onboardingReleaseReady) { _, _ in retireUnmountedPublicGraded(); revokeQuickLookupRoute() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireUnmountedPublicGraded()
            revokeQuickLookupRoute()
        }
        .task {
            if let top = try? await repository?.spotlightEntries(mode: settings.mode, limit: 250) {
                await SpotlightIndexer.indexEntries(top)
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = SpotlightIndexer.entryId(from: activity) {
                revokeQuickLookupRoute()
                privateCallIngress.revokeRoute()
                selectedTab = .dictionary
                deepLinkEntryId = id
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url, renderedPrivateVisit: renderedPrivateVisit, renderedPrivateEpoch: renderedPrivateEpoch,
                                  renderedLookupRoot: renderedLookupRoot)
        }
        .onReceive(NotificationCenter.default.publisher(for: .zabonomuzDeepLink)) { note in
            if let url = note.object as? URL {
                handleIncomingURL(url, renderedPrivateVisit: renderedPrivateVisit, renderedPrivateEpoch: renderedPrivateEpoch,
                                  renderedLookupRoot: renderedLookupRoot)
            }
        }
    }

    var body: some View {
        linkedContent
        .sheet(item: Binding<GlobalQuickLookupLaunch?>(
            get: { quickLookupLaunch },
            set: { if $0 == nil, quickLookupLaunch != nil { revokeQuickLookupRoute() } }
        )) { launch in
            if quickLookupParentCurrent(launch) {
                // Existing dictionary destination accepts only a raw numeric ID.
                // The admitted preview is read-only; no unqualified route transfer.
                QuickLookupSheetView(query: launch.query, globalLaunch: launch,
                    globalParentCurrent: { quickLookupParentCurrent(launch) }) { _ in }
                    .id(launch.id)
                    .environment(settings)
            } else {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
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
            rootAdsMount.hasPlacementLaunch = true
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
            .environment(\.inlineAdScope, InlineAdScope(
                placements: [.grammarLibrary, .grammarLessonEnd],
                readySnapshot: inlineGrammarCoverReady && requestedGrammarUnit?.generation == unitTarget.generation &&
                    requestedGrammarTopic == nil,
                current: {
                    inlineGrammarCoverReady && requestedGrammarUnit?.generation == unitTarget.generation &&
                        requestedGrammarTopic == nil
                }
            ))
        }
        .fullScreenCover(item: $requestedGrammarTopic) { topicTarget in
            NavigationStack {
                GrammarTopicLessonView(topicId: topicTarget.id, repository: GrammarRepository())
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLanguage.localized("Close")) {
                                requestedGrammarTopic = nil
                            }
                        }
                    }
            }
            .environment(settings)
            .environment(\.inlineAdScope, InlineAdScope(
                placements: [.grammarLessonEnd],
                readySnapshot: inlineGrammarCoverReady && requestedGrammarTopic?.generation == topicTarget.generation &&
                    requestedGrammarUnit == nil,
                current: {
                    inlineGrammarCoverReady && requestedGrammarTopic?.generation == topicTarget.generation &&
                        requestedGrammarUnit == nil
                }
            ))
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
        .fullScreenCover(item: $readerLaunch) { launch in
            if readerLaunch?.id == launch.id,
               launch.owner.isCurrent(settings: settings, context: modelContext, origin: savedWordOrigin),
               launch.dictionaryActivation == nil ||
                    (launch.mode == settings.mode && launch.dictionaryActivation == settings.dictionaryModeActivation) {
                ReaderView(initialMode: launch.mode, initialLaunchOwner: launch.owner,
                           initialDictionaryActivation: launch.dictionaryActivation).id(launch.id)
                    .environment(settings)
            } else {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                Button(AppLanguage.localized("Close")) { readerLaunch = nil }
            }
        }
        .fullScreenCover(isPresented: $showGradedReader, onDismiss: {
            gradedLaunchReceipt = nil
            gradedPublicReceipt = nil
            gradedPublicMountedID = nil
            gradedPresentationID = nil
        }) {
            if let receipt = gradedLaunchReceipt, receipt.id == gradedPresentationID,
               receipt.admits(owner: GradedReaderParentScope.registeredOwner(settings: settings, context: modelContext, mountedOrigin: savedWordOrigin),
                              repositoryID: repository.map { ObjectIdentifier($0) }) {
                GradedReaderView(launchReceipt: receipt).id(receipt.id).environment(settings)
            } else if let receipt = gradedPublicReceipt, receipt.id == gradedPresentationID,
                      receipt.admits(owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
                                    repositoryID: repository.map { ObjectIdentifier($0) }) {
                GradedReaderView(publicLaunchReceipt: receipt,
                                 publicMountAdmission: { admitPublicGradedMount(receipt) }).id(receipt.id).environment(settings)
            } else {
                ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                Button(AppLanguage.localized("Close")) { showGradedReader = false }
            }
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

    @MainActor
    private var rootGradedParentScope: GradedReaderParentScope? {
        guard quickLookupRootVisit != nil else { return nil }
        // Reuse the Root visit and generation already rotated by modal/tab,
        // owner, foreground and repository changes. The child cannot mint its own.
        return GradedReaderParentScope.capture(settings: settings, context: modelContext, mountedOrigin: savedWordOrigin,
            repository: repository, visit: quickLookupRouteGeneration,
            eligible: (selectedTab == .dictionary || selectedTab == .read) && rootAdsMount.visible && settings.onboardingReleaseReady &&
                !settings.activeProfile.isChild && scenePhase == .active && UIApplication.shared.applicationState == .active &&
                pendingDuelInviteCode.isEmpty && !privateCompetingModal && gradedPresentationID == nil)
    }

    @MainActor
    private func retireUnmountedPublicGraded() {
        if let receipt = gradedPublicReceipt, gradedPublicMountedID != receipt.id {
            gradedPublicReceipt = nil
        }
    }

    @MainActor
    private func admitPublicGradedMount(_ receipt: GradedReaderPublicLaunchReceipt) -> Bool {
        guard receipt.admitsInitialMount(pending: gradedPublicReceipt, presentationID: gradedPresentationID,
              mountedID: gradedPublicMountedID, parentVisit: quickLookupRootVisit,
              owner: WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
              repositoryID: repository.map { ObjectIdentifier($0) },
              foreground: scenePhase == .active && UIApplication.shared.applicationState == .active,
              ownCoverPresented: showGradedReader,
              otherPresentation: gradedOtherPresentation || (selectedTab != .dictionary && selectedTab != .read) ||
                  !rootAdsMount.visible || !settings.onboardingReleaseReady ||
                  settings.activeProfile.isChild || !pendingDuelInviteCode.isEmpty) else { return false }
        gradedPublicMountedID = receipt.id
        return true
    }

    @MainActor
    private func openRootGradedReader(_ rendered: GradedReaderParentScope?) {
        let current = rootGradedParentScope
        guard let rendered, rendered == current, gradedPresentationID == nil,
              let parentVisit = quickLookupRootVisit else { return }
        let id = UUID()
        gradedLaunchReceipt = rendered.receipt(current: current, id: id)
        gradedPublicReceipt = rendered.publicReceipt(current: current, id: id, parentVisit: parentVisit)
        gradedPresentationID = id
        revokeQuickLookupRoute()
        privateCallIngress.revokeRoute()
        showGradedReader = true
    }

    private var gradedOtherPresentation: Bool {
        quickLookupLaunch != nil || gradedOtherModal
    }

    private var quickLookupOtherModal: Bool { showGradedReader || gradedOtherModal }

    private var gradedOtherModal: Bool {
        showOnboarding || showPlacementTest || pendingGrammarPlacement != nil ||
        showYouSheet || quickPractice != nil ||
        showListening || showReader || showWritingStudio ||
        showPronunciationLab || showFluencySprint || showGrammarFsrsReview ||
        requestedGrammarUnit != nil || requestedGrammarTopic != nil || requestedMediaId != nil
    }

    private var privateCompetingModal: Bool {
        quickLookupLaunch != nil || quickLookupOtherModal
    }

    @MainActor
    private var currentQuickLookupRootFrame: GlobalQuickLookupRootFrame? {
        guard let rootVisit = quickLookupRootVisit, rootAdsMount.visible,
              defaultTabApplied, settings.onboardingReleaseReady, !quickLookupOtherModal,
              pendingDuelInviteCode.isEmpty, scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              let owner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
              let repository else { return nil }
        // Do not adopt a different scene's sole active window or infer a cold
        // default owner. The original observed scene is part of the receipt.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard scenes.count == 1, let scene = scenes.first, scene.activationState == .foregroundActive,
              scene.windows.filter(\.isKeyWindow).count == 1 else { return nil }
        return .init(rootVisit: rootVisit, routeGeneration: quickLookupRouteGeneration,
            route: String(describing: selectedTab), sceneID: ObjectIdentifier(scene), owner: owner,
            repositoryID: ObjectIdentifier(repository), mode: settings.mode,
            modeActivation: settings.dictionaryModeActivation)
    }

    @MainActor
    private func quickLookupParentCurrent(_ launch: GlobalQuickLookupLaunch) -> Bool {
        launch.matches(quickLookupLaunch, observed: currentQuickLookupRootFrame)
    }

    @MainActor
    private func revokeQuickLookupRoute() {
        quickLookupLaunch = nil
        quickLookupRouteGeneration = UUID()
    }

    @MainActor
    private var privateRouteOwner: PrivateCallIngressOwner? {
        // Cold or not-yet-mounted arrivals are deliberately held; no
        // delayed startup binding to an arbitrary default learner.
        guard defaultTabApplied, settings.onboardingReleaseReady, !privateCompetingModal,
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
            hasCompletedOnboarding: settings.onboardingReleaseReady,
            competingModal: privateCompetingModal,
            sceneActive: scenePhase == .active && UIApplication.shared.applicationState == .active,
            observedOwner: pendingDuelInviteCode.isEmpty ? privateRegisteredOwner : nil
        )
    }

    @MainActor
    private func handleIncomingURL(_ url: URL, renderedPrivateVisit: UUID?, renderedPrivateEpoch: UUID,
                                   renderedLookupRoot: GlobalQuickLookupRootFrame?) {
        let parsed = StrictAppLinks.parse(url)
        if case .lookup(let query)? = parsed {
            // The existing private route epoch also notices root interactions
            // before an old rendered ingress callback can run. Verify it before
            // the normal competing-link revocation below.
            let admitted: GlobalQuickLookupLaunch?
            if quickLookupLaunch == nil, renderedPrivateVisit == privateCallIngress.rootVisit,
               renderedPrivateEpoch == privateCallIngress.routeEpoch {
                admitted = GlobalQuickLookupLaunch.admit(query: query, rendered: renderedLookupRoot,
                    observed: currentQuickLookupRootFrame)
            } else { admitted = nil }
            privateCallIngress.revokeRoute()
            if let admitted { quickLookupLaunch = admitted }
            else { revokeQuickLookupRoute() }
            // Cold/unregistered/stale ingress is discarded, not saved for the
            // next owner or displayed as an unbound query.
            return
        }
        if case .privateCall(let capability)? = parsed {
            let isColdStartup = !defaultTabApplied || !settings.onboardingReleaseReady ||
                privateRegisteredOwner == nil || renderedPrivateVisit == nil
            if isColdStartup {
                privateCallIngress.captureColdOffer(capability)
            } else {
                privateCallIngress.receive(capability, renderedVisit: renderedPrivateVisit,
                                           renderedEpoch: renderedPrivateEpoch, observedOwner: privateRouteOwner)
            }
            // Preserve the existing private-call admission above, which saw
            // the actual competing lookup state, then retire the lookup.
            revokeQuickLookupRoute()
            return
        }
        // A second cover must not race the dismissal of an already-presented
        // sheet. Retire the prior route even on rejection, but do not queue or
        // bind the rejected link to a later root or learner.
        let opensCover: Bool
        switch parsed {
        case .some(.practice): opensCover = true
        case .some(.grammar(let id)): opensCover = id != nil
        default: opensCover = false
        }
        let admittedCoverRoot = opensCover ? RootLinkCoverAdmission.admit(
            rendered: renderedLookupRoot, observed: currentQuickLookupRootFrame,
            routeEpochCurrent: renderedPrivateVisit == privateCallIngress.rootVisit &&
                renderedPrivateEpoch == privateCallIngress.routeEpoch,
            competingPresentation: privateCompetingModal
        ) : nil

        revokeQuickLookupRoute()
        // Even malformed or competing VIEW deliveries retire the prior
        // ephemeral capability; no behavior change for existing valid routes.
        privateCallIngress.revokeRoute()
        guard let route = parsed else { return }
        func coverRootIsCurrent(_ admitted: GlobalQuickLookupRootFrame) -> Bool {
            RootLinkCoverAdmission.remainsCurrent(admitted, observed: currentQuickLookupRootFrame,
                                                  competingPresentation: privateCompetingModal)
        }
        switch route {
        case .dictionaryEntry(let id):
            selectedTab = .dictionary
            deepLinkEntryId = id
        case .lookup:
            return // handled only by the original warm-root admission above
        case .grammar(let id):
            guard canOpenAdultLinkRoute else { return }
            if let id {
                guard let admittedCoverRoot, coverRootIsCurrent(admittedCoverRoot) else { return }
                selectedTab = .grammar
                requestedGrammarTopic = GrammarTopicSheetTarget(id: id)
            } else {
                selectedTab = .grammar
            }
        case .watch:
            // Retain the link parser/content for the future video release, but
            // never open the unfinished Watch library or its player from a link.
            return
        case .practice:
            guard let admittedCoverRoot, coverRootIsCurrent(admittedCoverRoot),
                  let origin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: savedWordOrigin),
                  origin.owner == admittedCoverRoot.owner else { return }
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
        rootAdsMount.defaultTabApplied = true
        if settings.activeProfile.isChild {
            selectedTab = .learn
        } else {
            selectedTab = .dictionary
        }
    }

    @MainActor
    private func onboardingOwnerCurrent(_ receipt: OnboardingLaunchReceipt) -> Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active &&
            receipt.matchesOwner(settings: settings, context: modelContext, origin: savedWordOrigin)
    }

    /// Legacy usage is a one-time fallback only while the marker is absent.
    /// Once pending was written, interrupted setup must never bypass itself.
    @MainActor
    private func checkOnboarding() {
        guard !settings.hasCompletedOnboarding, !settings.onboardingRecoveryRequired,
              scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              let initial = OnboardingLaunchReceipt.capture(
                settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
        if showOnboarding, let previous = onboardingLaunch, previous.owner == initial.owner { return }
        if settings.allowsLegacyOnboardingDiscovery {
            // No swallowed fetch failure may be mistaken for positive legacy evidence.
            let counts = [try? modelContext.fetchCount(FetchDescriptor<HistoryItem>()),
                          try? modelContext.fetchCount(FetchDescriptor<FavoriteItem>()),
                          try? modelContext.fetchCount(FetchDescriptor<FlashcardProgress>())]
            if counts.contains(where: { ($0 ?? 0) > 0 }), onboardingOwnerCurrent(initial) {
                settings.hasCompletedOnboarding = true
                if settings.onboardingPersistenceMarker == .completed && onboardingOwnerCurrent(initial) { return }
                // A failed legacy acknowledgement cannot enable the next route.
                settings.hasCompletedOnboarding = false
            }
        }
        guard onboardingOwnerCurrent(initial) else { return }
        // Explicitly persist pending before opening the first-run cover.
        settings.hasCompletedOnboarding = false
        guard settings.onboardingPersistenceMarker == .pending, onboardingOwnerCurrent(initial),
              let launch = OnboardingLaunchReceipt.capture(
                settings: settings, context: modelContext, origin: savedWordOrigin) else { return }
        onboardingLaunch = launch
        showOnboarding = true
        rootAdsMount.showOnboarding = true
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
    let generation = UUID()
}
private struct MediaSheetTarget: Identifiable {
    let id: String
}

private final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        FirebaseAppBootstrap.configureIfNeeded()
        PushNotificationManager.shared.configure()
        Task { _ = await SupabaseSyncClient.shared.fetchRemoteConfigCached() }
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
                    Text(AppLanguage.localized("App Data Missing or Corrupted"))
                        .font(.title2.bold())
                    Text(AppLanguage.localized("The dictionary database or user profile could not be loaded. Please reinstall the app if this persists."))
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
    }
}
