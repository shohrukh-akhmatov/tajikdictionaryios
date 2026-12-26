import SwiftData
import SwiftUI
import UIKit

/// Only the original mounted parent control can issue a learner route.
struct GradedReaderParentScope: Equatable {
    let owner: WordGameLaunchOrigin?
    let mountedLocalOwner: WordGameLaunchOrigin?
    let visit: UUID
    let repositoryID: ObjectIdentifier?

    init(owner: WordGameLaunchOrigin?, mountedLocalOwner: WordGameLaunchOrigin? = nil,
         visit: UUID, repositoryID: ObjectIdentifier?) {
        self.owner = owner
        self.mountedLocalOwner = mountedLocalOwner ?? owner
        self.visit = visit
        self.repositoryID = repositoryID
    }

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?, repository: DictionaryRepository?,
                        visit: UUID?, eligible: Bool) -> Self? {
        guard eligible, let visit else { return nil }
        let local = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin)
        return .init(owner: registeredOwner(settings: settings, context: context, mountedOrigin: mountedOrigin),
                     mountedLocalOwner: local, visit: visit, repositoryID: repository.map { ObjectIdentifier($0) })
    }

    @MainActor
    static func registeredOwner(settings: SettingsStore, context: ModelContext,
                                mountedOrigin: SavedWordProfileOrigin?) -> WordGameLaunchOrigin? {
        guard let owner = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              settings.admitsMountedProfileAuthority(owner.owner) else { return nil }
        return owner
    }

    func receipt(current: Self?, id: UUID = UUID()) -> GradedReaderLaunchReceipt? {
        guard current == self, let owner, let repositoryID else { return nil }
        return .init(id: id, owner: owner, readerVisit: visit, repositoryID: repositoryID)
    }

    func publicReceipt(current: Self?, id: UUID, parentVisit: UUID? = nil) -> GradedReaderPublicLaunchReceipt? {
        // A known mounted local guest with no qualified registration may read
        // public bundled text and get local feedback. Unknown is not a guest.
        guard current == self, owner == nil, let mountedLocalOwner, let repositoryID else { return nil }
        return .init(id: id, owner: mountedLocalOwner, readerVisit: visit,
                     parentVisit: parentVisit ?? visit, repositoryID: repositoryID)
    }
}

/// This distinct receipt can never be used as the graded lookup/storage receipt.
struct GradedReaderPublicLaunchReceipt: Equatable {
    let id: UUID
    let owner: WordGameLaunchOrigin
    let readerVisit: UUID
    let parentVisit: UUID
    let repositoryID: ObjectIdentifier

    func admits(owner observed: WordGameLaunchOrigin?, repositoryID observedRepository: ObjectIdentifier?) -> Bool {
        owner == observed && repositoryID == observedRepository
    }

    func admitsInitialMount(pending: Self?, presentationID: UUID?, mountedID: UUID?,
                            parentVisit observedVisit: UUID?, owner observedOwner: WordGameLaunchOrigin?,
                            repositoryID observedRepository: ObjectIdentifier?, foreground: Bool,
                            ownCoverPresented: Bool, otherPresentation: Bool) -> Bool {
        pending == self && presentationID == id && mountedID == nil &&
            parentVisit == observedVisit && foreground && ownCoverPresented && !otherPresentation &&
            admits(owner: observedOwner, repositoryID: observedRepository)
    }
}

struct LearnView: View {
    var onOpenYou: () -> Void = {}
    @Environment(\.savedWordProfileOrigin) private var origin

    var body: some View {
        LearnContent(onOpenYou: onOpenYou, origin: origin).id(origin)
    }
}

/// Effective options transitions retire the prior rendered visit immediately,
/// not only when SwiftUI later delivers its onChange callback.
enum LearnOptionsVisitFence {
    static func afterToggle(current: Bool, requested: Bool, visit: UUID?) -> UUID? {
        guard current != requested, visit != nil else { return visit }
        return UUID()
    }
}

/// A topic selection can survive its own placement prompt or Classic push,
/// but never a replacement learner, dictionary repository or study mode.
struct LearnTopicSelection: Equatable {
    let request: StudyClassicTopicRequest
    let topic: String

    func matches(source: GameDeckSource, origin observed: WordGameLaunchOrigin?,
                 repositoryID observedRepository: ObjectIdentifier?) -> Bool {
        guard case .topic(let name) = source, let observed, observed == request.origin else { return false }
        return name.utf8.elementsEqual(topic.utf8) &&
            observed.owner.profileID.utf8.elementsEqual(request.origin.owner.profileID.utf8) &&
            observedRepository == request.repositoryID
    }

    func admitsFresh(source: GameDeckSource, result: StudyClassicTopicResult?,
                     origin: WordGameLaunchOrigin?, repositoryID: ObjectIdentifier?) -> Bool {
        matches(source: source, origin: origin, repositoryID: repositoryID) &&
            result?.request == request && result?.offers(topic) == true
    }
}

private struct LearnContent: View {
    var onOpenYou: () -> Void
    let origin: SavedWordProfileOrigin?
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var gradedScenePhase

    @Query private var progress: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]

    @State private var learnTopicRevision = UUID()
    @State private var learnTopicResult: StudyClassicTopicResult?
    @State private var selectedTopicProof: LearnTopicSelection?
    @State private var lexiconStats: LexiconStats = .fallback
    @State private var selectedSource: GameDeckSource = .smartMix
    @State private var activeGame: WordGameLaunchReceipt?
    @State private var preferredRoundSize: Int? = nil
    @State private var placementLaunch: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var showTrainingPlacementPrompt = false
    @State private var pendingTrainingLaunch: TrainingPlacementPrompt?
    @State private var showLearningOptions = false
    @State private var classicStudyLaunch: StudyClassicLaunchReceipt?
    @State private var classicStudyMountedID: UUID?
    @State private var classicSourceRevision = UUID()
    @State private var skippedPlacementSessionID: UUID?
    @State private var showProfileSwitcher = false
    @State private var showAddProfileSheet = false
    @State private var addProfileLaunch: ProfileEditorLaunch?
    @State private var whoIsLearningChecked = false
    @State private var showListening = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var gradedReaderParentVisit: UUID?
    @State private var gradedPresentationID: UUID?
    @State private var gradedLaunchReceipt: GradedReaderLaunchReceipt?
    @State private var gradedPublicReceipt: GradedReaderPublicLaunchReceipt?
    @State private var gradedPublicMountedID: UUID?
    @State private var showSentenceCheck = false
    @State private var showWritingStudio = false
    @State private var showPronunciationLab = false
    @State private var showFluencySprint = false
    @State private var sprinterPresentationRevision = UUID()
    @State private var sprinterFeedback: SprinterActionFeedback?

    private struct SprinterPresentation: Equatable {
        let frame: SettingsStore.SprinterPlanFrame
        let visit: UUID
        let revision: UUID
    }

    private struct SprinterActionFeedback {
        let origin: WordGameLaunchOrigin
        let accessActivation: UUID
        let visit: UUID
        let outcome: SettingsStore.SprinterPlanWriteOutcome
    }
    private struct PendingAdultAction: Identifiable {
        let id = UUID()
        let action: () -> Void
    }

    @State private var pendingAdultAction: PendingAdultAction?
    private var showParentGate: Bool { pendingAdultAction != nil }

    private func runGuarded(_ action: @escaping () -> Void) {
        guard let renderedOwner = currentLaunchOrigin else { return }
        retireLearnTopicSelection()
        if settings.activeProfile.isChild {
            guard pendingAdultAction == nil else { return }
            pendingAdultAction = PendingAdultAction {
                guard renderedOwner.isCurrent(settings: settings, context: modelContext, origin: origin) else { return }
                action()
            }
        } else {
            action()
        }
    }

    private var currentLaunchOrigin: WordGameLaunchOrigin? {
        WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: origin)
    }

    private var originIsCurrent: Bool { currentLaunchOrigin != nil }

    private var competingModalPresentation: Bool {
        showProfileSwitcher || showAddProfileSheet || showParentGate || activeGame != nil ||
            placementLaunch != nil || showTrainingPlacementPrompt || showListening || showReader ||
            showSentenceCheck || showWritingStudio || showPronunciationLab || showFluencySprint
    }

    private var gradedOtherPresentation: Bool {
        competingModalPresentation || classicStudyLaunch != nil
    }

    private var classicOtherPresentation: Bool {
        competingModalPresentation || gradedPresentationID != nil || showGradedReader
    }

    private var classicForeground: Bool {
        gradedScenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var classicCurrentOrigin: WordGameLaunchOrigin? {
        StudyClassicMountAdmission.capture(settings: settings, context: modelContext, origin: origin)
    }

    private var renderedClassicStudyReceipt: StudyClassicLaunchReceipt? {
        guard showLearningOptions, classicForeground, classicStudyLaunch == nil, !classicOtherPresentation,
              selectedTopicSourceCurrent, let parentVisit = gradedReaderParentVisit, let current = classicCurrentOrigin,
              let repository else { return nil }
        return .init(origin: current, repositoryID: ObjectIdentifier(repository), parentVisit: parentVisit,
                     sourceRevision: classicSourceRevision, source: selectedSource)
    }

    private func openClassicStudy(_ receipt: StudyClassicLaunchReceipt?) {
        guard classicStudyLaunch == nil, selectedTopicSourceCurrent, let receipt,
              receipt.admitsTap(parentVisit: gradedReaderParentVisit, sourceRevision: classicSourceRevision,
                                source: selectedSource, origin: classicCurrentOrigin,
                                repositoryID: repository.map { ObjectIdentifier($0) }, foreground: classicForeground,
                                optionsVisible: showLearningOptions, otherPresentation: classicOtherPresentation) else { return }
        classicStudyMountedID = nil
        classicStudyLaunch = receipt
    }

    private func admitClassicStudyMount(_ receipt: StudyClassicLaunchReceipt) -> Bool {
        // A NavigationStack push normally makes the parent disappear. Check
        // the pending one-time receipt and current authority, not parent visibility.
        guard frozenTopicSourceCurrent,
              receipt.admitsInitialMount(pending: classicStudyLaunch, mountedID: classicStudyMountedID,
                                        sourceRevision: classicSourceRevision, source: selectedSource,
                                        origin: classicCurrentOrigin,
                                        repositoryID: repository.map { ObjectIdentifier($0) },
                                        foreground: classicForeground, optionsVisible: showLearningOptions,
                                        otherPresentation: classicOtherPresentation) else { return false }
        classicStudyMountedID = receipt.id
        return true
    }

    private func setLearningOptionsVisible(_ visible: Bool) {
        guard showLearningOptions != visible else { return }
        // Leaving or reopening Advanced never revives its former topic choice.
        retireLearnTopicSelection()
        gradedReaderParentVisit = LearnOptionsVisitFence.afterToggle(current: showLearningOptions,
            requested: visible, visit: gradedReaderParentVisit)
        showLearningOptions = visible
    }

    private func retireUnmountedClassicStudy() {
        guard let pending = classicStudyLaunch, classicStudyMountedID != pending.id else { return }
        classicStudyLaunch = nil
    }

    private func selectTrainingSource(_ source: GameDeckSource) {
        switch source {
        case .topic: break // Topic caller already captured the exact offered row.
        default: selectedTopicProof = nil
        }
        if !StudyClassicLaunchReceipt.sameSource(selectedSource, source) {
            // Retire even an away-and-back selection before another render.
            classicSourceRevision = UUID()
            retireUnmountedClassicStudy()
        }
        selectedSource = source
    }

    // A fresh action must use the exact topic list published for this
    // foreground options visit. Only an already admitted, specific child
    // presentation may use the frozen selection after its parent disappears.
    private var selectedTopicSourceCurrent: Bool {
        guard case .topic = selectedSource else { return true }
        guard frozenTopicSourceCurrent, let proof = selectedTopicProof else { return false }
        return proof.admitsFresh(source: selectedSource, result: currentLearnTopicResult,
                                 origin: classicCurrentOrigin, repositoryID: repository.map { ObjectIdentifier($0) })
    }

    private var frozenTopicSourceCurrent: Bool {
        guard case .topic = selectedSource else { return true }
        guard showLearningOptions, classicForeground else { return false }
        return selectedTopicProof?.matches(source: selectedSource, origin: classicCurrentOrigin,
                                           repositoryID: repository.map { ObjectIdentifier($0) }) == true
    }

    private var foreignTopicPresentation: Bool {
        showProfileSwitcher || showAddProfileSheet || showParentGate || activeGame != nil ||
            placementLaunch != nil || showListening || showReader || showSentenceCheck ||
            showWritingStudio || showPronunciationLab || showFluencySprint ||
            gradedPresentationID != nil || showGradedReader
    }

    private var ownsAdmittedTopicPresentation: Bool {
        guard case .topic = selectedSource, frozenTopicSourceCurrent, !foreignTopicPresentation else { return false }
        if let classic = classicStudyLaunch {
            return !classicOtherPresentation && classic.sourceRevision == classicSourceRevision &&
                StudyClassicLaunchReceipt.sameSource(classic.source, selectedSource) &&
                classic.matchesMount(origin: classicCurrentOrigin, repositoryID: repository.map { ObjectIdentifier($0) })
        }
        if let prompt = pendingTrainingLaunch, let proof = prompt.topicProof {
            return proof == selectedTopicProof &&
                proof.matches(source: prompt.training.source, origin: classicCurrentOrigin,
                              repositoryID: repository.map { ObjectIdentifier($0) })
        }
        return false
    }

    private func retireLearnTopicSelection() {
        learnTopicRevision = UUID()
        learnTopicResult = nil
        if let prompt = pendingTrainingLaunch, case .topic = prompt.training.source {
            pendingTrainingLaunch = nil
            showTrainingPlacementPrompt = false
        }
        if case .topic = selectedSource {
            selectTrainingSource(.smartMix)
        } else {
            selectedTopicProof = nil
        }
    }

    private var currentLearnTopicRequest: StudyClassicTopicRequest? {
        guard showLearningOptions, classicForeground, !gradedCompetingPresentation,
              let visit = gradedReaderParentVisit, let current = classicCurrentOrigin, let repository else { return nil }
        return .init(revision: learnTopicRevision, visit: visit, origin: current,
                     repositoryID: ObjectIdentifier(repository))
    }

    private func admitsLearnTopicRequest(_ request: StudyClassicTopicRequest) -> Bool {
        guard let current = currentLearnTopicRequest else { return false }
        return request.matches(revision: current.revision, visit: current.visit, origin: current.origin,
                               repositoryID: current.repositoryID)
    }

    private var currentLearnTopicResult: StudyClassicTopicResult? {
        guard let learnTopicResult, admitsLearnTopicRequest(learnTopicResult.request) else { return nil }
        return learnTopicResult
    }

    private func retryLearnTopics(_ request: StudyClassicTopicRequest) {
        guard case .failed(let current)? = currentLearnTopicResult, current == request else { return }
        learnTopicRevision = UUID()
        learnTopicResult = nil
    }

    private func reloadLearnTopics(_ request: StudyClassicTopicRequest?) async {
        guard !Task.isCancelled, let request, admitsLearnTopicRequest(request), let repository else { return }
        do {
            let rows = try await repository.topics(mode: request.origin.mode)
            guard !Task.isCancelled, admitsLearnTopicRequest(request) else { return }
            learnTopicResult = StudyClassicTopicResult.validated(request, rows: rows)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, admitsLearnTopicRequest(request) else { return }
            learnTopicResult = .failed(request)
        }
    }

    private var gradedCompetingPresentation: Bool {
        gradedOtherPresentation || gradedPresentationID != nil || showGradedReader
    }

    private var gradedParentScope: GradedReaderParentScope? {
        GradedReaderParentScope.capture(settings: settings, context: modelContext, mountedOrigin: origin,
            repository: repository, visit: gradedReaderParentVisit,
            eligible: showLearningOptions && gradedScenePhase == .active && UIApplication.shared.applicationState == .active &&
                !gradedCompetingPresentation)
    }

    private func retireUnmountedPublicGraded() {
        if let receipt = gradedPublicReceipt, gradedPublicMountedID != receipt.id {
            gradedPublicReceipt = nil
        }
    }

    private func admitPublicGradedMount(_ receipt: GradedReaderPublicLaunchReceipt) -> Bool {
        guard receipt.admitsInitialMount(pending: gradedPublicReceipt, presentationID: gradedPresentationID,
              mountedID: gradedPublicMountedID, parentVisit: gradedReaderParentVisit,
              owner: currentLaunchOrigin, repositoryID: repository.map { ObjectIdentifier($0) },
              foreground: gradedScenePhase == .active && UIApplication.shared.applicationState == .active,
              ownCoverPresented: showGradedReader,
              otherPresentation: gradedOtherPresentation || !showLearningOptions) else { return false }
        gradedPublicMountedID = receipt.id
        return true
    }

    private func openGradedReader(_ rendered: GradedReaderParentScope?) {
        let current = gradedParentScope
        guard let rendered, rendered == current, gradedPresentationID == nil else { return }
        retireLearnTopicSelection()
        let id = UUID()
        gradedLaunchReceipt = rendered.receipt(current: current, id: id)
        gradedPublicReceipt = rendered.publicReceipt(current: current, id: id)
        gradedPresentationID = id
        showGradedReader = true
    }

    private func showWhoIsLearningIfNeeded() -> Bool {
        guard originIsCurrent, !whoIsLearningChecked, settings.profiles.count >= 2 else { return false }
        whoIsLearningChecked = true
        let elapsed = Date().timeIntervalSince1970 - settings.lastProfileSwitchEpoch
        if settings.studyPlan == .pro && settings.askWhoIsLearning &&
            elapsed > LearnerProfile.whoIsLearningCooldownSeconds {
            retireLearnTopicSelection()
            showProfileSwitcher = true
            return true
        }
        return false
    }

    private struct TrainingPlacementPrompt: Equatable {
        let training: WordGameLaunchReceipt
        let placement: SettingsStore.PracticeCheckLaunchReceipt
        let topicProof: LearnTopicSelection?
    }

    private var renderedPlacementReceipt: SettingsStore.PracticeCheckLaunchReceipt? {
        settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext, mountedOrigin: origin)
    }

    private var renderedTrainingReceipt: WordGameLaunchReceipt? {
        guard selectedTopicSourceCurrent else { return nil }
        return currentLaunchOrigin?.receipt(source: selectedSource, roundSize: activeRoundSize, isStarterRound: completedRounds == 0)
    }

    private func trainingReceiptMatchesCurrentSource(_ receipt: WordGameLaunchReceipt) -> Bool {
        StudyClassicLaunchReceipt.sameSource(receipt.source, selectedSource) && receipt.roundSize == activeRoundSize
            && receipt.isStarterRound == (completedRounds == 0)
            && receipt.isCurrent(settings: settings, context: modelContext, mountedOrigin: origin)
    }

    private func currentTrainingReceipt(_ receipt: WordGameLaunchReceipt) -> Bool {
        selectedTopicSourceCurrent && trainingReceiptMatchesCurrentSource(receipt)
    }

    private func shouldOfferPlacement(_ receipt: WordGameLaunchReceipt) -> Bool {
        receipt.origin.mode.supportsEnglishPractice && settings.placementLevel == nil
            && receipt.isStarterRound && skippedPlacementSessionID != receipt.origin.practiceSessionID
    }

    private func startTraining(_ receipt: WordGameLaunchReceipt?, offerPlacement: Bool,
                               placementReceipt: SettingsStore.PracticeCheckLaunchReceipt?) {
        guard activeGame == nil, placementLaunch == nil, !showTrainingPlacementPrompt,
              let receipt, currentTrainingReceipt(receipt), !showProfileSwitcher,
              offerPlacement == shouldOfferPlacement(receipt) else { return }
        if showWhoIsLearningIfNeeded() { return }
        if offerPlacement {
            guard let placementReceipt,
                  settings.isCurrentPracticeCheckLaunch(placementReceipt, owningContext: modelContext,
                                                        mountedOrigin: origin) else { return }
            pendingTrainingLaunch = TrainingPlacementPrompt(training: receipt, placement: placementReceipt,
                                                            topicProof: selectedTopicProof)
            showTrainingPlacementPrompt = true
        } else {
            // The exact WordGame receipt is already admitted; the parent
            // must not retain its old topic selection for a later launch.
            retireLearnTopicSelection()
            activeGame = receipt
        }
    }

    private func currentTrainingPrompt(_ prompt: TrainingPlacementPrompt) -> Bool {
        guard activeGame == nil, placementLaunch == nil, pendingTrainingLaunch == prompt,
              trainingReceiptMatchesCurrentSource(prompt.training), prompt.training.origin.mode.supportsEnglishPractice,
              settings.isCurrentPracticeCheckLaunch(prompt.placement, owningContext: modelContext, mountedOrigin: origin),
              settings.placementLevel == nil, !showProfileSwitcher else { return false }
        guard case .topic = prompt.training.source else { return true }
        guard frozenTopicSourceCurrent, !foreignTopicPresentation, let proof = prompt.topicProof,
              proof == selectedTopicProof else { return false }
        return proof.matches(source: prompt.training.source, origin: classicCurrentOrigin,
                             repositoryID: repository.map { ObjectIdentifier($0) })
    }

    private var weakWordsCount: Int {
        progress.filter {
            !$0.isKnownSkipped && ($0.lapses > 0 || ($0.lastReviewedAt != nil && $0.masteryStage <= 1) || $0.stabilityDays < 2.0)
        }.count
    }

    private var summary: GamificationSummary? {
        WordGameEngine.computeSummary(
            progress: progress.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
    }

    @ViewBuilder
    private var learningOptions: some View {
        let renderedGradedScope = gradedParentScope
        if originIsCurrent {
            Group {
                VStack(alignment: .leading, spacing: 16) {
                    AppCard {
                        streakAndLevelCard.padding(16)
                    }

                    if settings.plusActive {
                        examPacksCard
                    } else {
                        StudyUpgrade("Unlock exam packs and timed study plans for IELTS, TOEFL and TORFL.")
                    }

                    AppCard {
                        VStack(spacing: 0) {
                            Button {
                                retireLearnTopicSelection()
                                showListening = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "headphones")
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.accentSoft, in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppLanguage.localized("Listening Practice"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                openGradedReader(renderedGradedScope)
                            } label: {
                                labRow(
                                    icon: "books.vertical",
                                    color: .blue,
                                    title: AppLanguage.localized("Graded Readers (i+1)"),
                                    subtitle: AppLanguage.localized("Stories matched to your known words")
                                )
                            }
                            .buttonStyle(.adaptivePlain)
                            .disabled(renderedGradedScope == nil)

                            Divider().padding(.horizontal, 14)

                            Button {
                                retireLearnTopicSelection()
                                showSentenceCheck = true
                            } label: {
                                labRow(icon: "text.badge.checkmark", color: .teal,
                                       title: AppLanguage.localized("English grammar check"),
                                       subtitle: settings.plusActive ? AppLanguage.localized("Unlimited offline checks") : AppLanguage.localized("3 free sentences per day"))
                            }
                            .buttonStyle(.adaptivePlain)
                            Divider().padding(.horizontal, 14)

                            Button {
                                retireLearnTopicSelection()
                                showWritingStudio = true
                            } label: {
                                labRow(
                                    icon: "square.and.pencil",
                                    color: .purple,
                                    title: AppLanguage.localized("Writing Studio"),
                                    subtitle: settings.plusActive ? AppLanguage.localized("Unlimited offline writing feedback") :
                                        AppLanguage.localized("10 free writing feedback checks per day")
                                )
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                retireLearnTopicSelection()
                                showPronunciationLab = true
                            } label: {
                                labRow(
                                    icon: "waveform",
                                    color: .teal,
                                    title: AppLanguage.localized("Pronunciation Lab"),
                                    subtitle: AppLanguage.localized("Minimal pairs, ear trainer & 4s shadowing")
                                )
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                retireLearnTopicSelection()
                                showFluencySprint = true
                            } label: {
                                labRow(
                                    icon: "hare.fill",
                                    color: .green,
                                    title: AppLanguage.localized("45s Fluency Sprint"),
                                    subtitle: AppLanguage.localized("Timed speed recall on learned vocabulary")
                                )
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                retireLearnTopicSelection()
                                showReader = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "book")
                                        .foregroundStyle(AppTheme.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.secondary.opacity(0.14), in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppLanguage.localized("Contextual Reader"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        ReaderAllowanceLabel()
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }

                    if settings.studyPlan == .pro, let summary {
                        let renderedAdd = settings.captureProfileEditor(nil)
                        let renderedSwitches = Dictionary(uniqueKeysWithValues: settings.profiles.compactMap { profile in
                            settings.captureProfileSwitch(profile).map { (profile.id, $0) }
                        })
                        FamilyLearnersCard(
                            profiles: settings.profiles,
                            activeProfile: settings.activeProfile,
                            activeSummary: summary,
                            statsByProfile: settings.profileStats,
                            onSelectProfile: { targetId in
                                guard addProfileLaunch == nil, pendingAdultAction == nil,
                                      let request = renderedSwitches[targetId], settings.isCurrentProfileSwitch(request)
                                else { return }
                                retireLearnTopicSelection()
                                if request.needsParent {
                                    guard pendingAdultAction == nil else { return }
                                    pendingAdultAction = PendingAdultAction {
                                        _ = settings.switchProfileFromSheet(request, parentConfirmed: true)
                                    }
                                } else {
                                    _ = settings.switchProfileFromSheet(request)
                                }
                            },
                            onOpenSwitcher: {
                                runGuarded { showProfileSwitcher = true }
                            },
                            onAddProfile: {
                                guard addProfileLaunch == nil, pendingAdultAction == nil,
                                      let original = renderedAdd, settings.isCurrentProfileEditor(original) else { return }
                                retireLearnTopicSelection()
                                addProfileLaunch = ProfileEditorLaunch(receipt: original)
                                showAddProfileSheet = true
                            }
                        )
                    }

                    if settings.studyMode.supportsEnglishPractice && !settings.hasCompletedPlacement {
                        placementPromptCard
                    }

                    progressLinkCard
                }
            }
        }
    }

    var body: some View {
        let renderedLearnTopicRequest = currentLearnTopicRequest
        return NavigationStack {
            ScrollView {
                if originIsCurrent {
                    VStack(alignment: .leading, spacing: 16) {
                        wordTrainerCard
                        if showLearningOptions {
                            learningOptions
                        } else {
                            landingProgressLink
                            if hasRenderableProgressSummary {
                                InlineBannerAd(placement: .learnProgress, admitted: {
                                    !showLearningOptions && originIsCurrent &&
                                        hasRenderableProgressSummary && !gradedCompetingPresentation
                                })
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .id(showLearningOptions)
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized(showLearningOptions ? "Study" : "Learn"))
            .toolbar {
                if showLearningOptions {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            selectTrainingSource(.smartMix)
                            setLearningOptionsVisible(false)
                        } label: {
                            Label(AppLanguage.localized("Back"), systemImage: "chevron.left")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !showLearningOptions {
                        Button {
                            setLearningOptionsVisible(true)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(AppLanguage.localized("Study"))
                    }
                    ProfileHeaderChip(
                        activeProfile: settings.activeProfile,
                        profileCount: min(settings.studyPlan.profileLimit, settings.profiles.count)
                    ) {
                        runGuarded { showProfileSwitcher = true }
                    }
                    HeaderProfileActions(onOpenYou: {
                        retireLearnTopicSelection()
                        onOpenYou()
                    })
                }
            }
            .onAppear {
                if !ownsAdmittedTopicPresentation { retireLearnTopicSelection() }
                if gradedReaderParentVisit == nil { gradedReaderParentVisit = UUID() }
            }
            .onDisappear {
                // A normal Classic push can make its parent disappear before
                // the admitted child mounts; keep only that pending receipt.
                if !ownsAdmittedTopicPresentation { retireLearnTopicSelection() }
                retireUnmountedPublicGraded()
                gradedReaderParentVisit = nil
            }
            .onChange(of: showLearningOptions) { _, _ in
                retireUnmountedClassicStudy()
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .onChange(of: gradedOtherPresentation) { _, _ in
                // Preserve only an already admitted placement prompt/Classic
                // route. A foreign presentation retires topic selection.
                if !ownsAdmittedTopicPresentation { retireLearnTopicSelection() }
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .onChange(of: classicOtherPresentation) { _, otherPresented in
                if otherPresented { retireUnmountedClassicStudy() }
            }
            .onChange(of: currentLaunchOrigin) { _, _ in
                retireLearnTopicSelection()
                retireUnmountedClassicStudy()
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in
                retireLearnTopicSelection()
                retireUnmountedClassicStudy()
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .onChange(of: gradedScenePhase) { _, phase in
                if phase != .active {
                    retireLearnTopicSelection()
                    retireUnmountedClassicStudy()
                }
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retireLearnTopicSelection()
                retireUnmountedClassicStudy()
                retireUnmountedPublicGraded()
                if gradedReaderParentVisit != nil { gradedReaderParentVisit = UUID() }
            }
            .task(id: settings.practiceSessionID) {
                _ = showWhoIsLearningIfNeeded()
                guard let captured = currentLaunchOrigin else { return }
                let loadedStats = (try? await repository?.lexiconStats()) ?? .fallback
                guard !Task.isCancelled, captured.isCurrent(settings: settings, context: modelContext, origin: origin) else { return }
                lexiconStats = loadedStats
                syncActiveProfileStats()
            }
            .task(id: renderedLearnTopicRequest) {
                await reloadLearnTopics(renderedLearnTopicRequest)
            }
            .onChange(of: settings.practiceSessionID) { _, _ in
                if let receipt = pendingTrainingLaunch, !currentTrainingPrompt(receipt) {
                    showTrainingPlacementPrompt = false
                    pendingTrainingLaunch = nil
                }
                if skippedPlacementSessionID != settings.practiceSessionID {
                    skippedPlacementSessionID = nil
                }
                selectTrainingSource(.smartMix)
            }
            .onChange(of: summary?.totalXp) { _, _ in syncActiveProfileStats() }
            .onChange(of: summary?.todayReviewed) { _, _ in syncActiveProfileStats() }
            .sheet(isPresented: $showProfileSwitcher) {
                ProfileSwitcherSheet()
            }
            .sheet(isPresented: $showAddProfileSheet, onDismiss: { addProfileLaunch = nil }) {
                if let launch = addProfileLaunch {
                    ProfileEditorSheet(launch: launch).id(launch.id)
                }
            }
            .sheet(item: $pendingAdultAction) { request in
                ParentGateSheet {
                    guard pendingAdultAction?.id == request.id else { return }
                    pendingAdultAction = nil
                    request.action()
                }
                .id(request.id)
            }
            .fullScreenCover(item: $activeGame) { receipt in
                WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .fullScreenCover(item: $placementLaunch) { receipt in
                PracticeCheckLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .fullScreenCover(isPresented: $showListening) {
                ListeningSessionView()
            }
            .fullScreenCover(isPresented: $showReader) {
                ReaderView()
            }
            .fullScreenCover(isPresented: $showGradedReader, onDismiss: {
                gradedLaunchReceipt = nil
                gradedPublicReceipt = nil
                gradedPublicMountedID = nil
                gradedPresentationID = nil
            }) {
                if let receipt = gradedLaunchReceipt, receipt.id == gradedPresentationID,
                   receipt.admits(owner: GradedReaderParentScope.registeredOwner(settings: settings, context: modelContext, mountedOrigin: origin),
                                  repositoryID: repository.map { ObjectIdentifier($0) }) {
                    GradedReaderView(launchReceipt: receipt).id(receipt.id)
                } else if let receipt = gradedPublicReceipt, receipt.id == gradedPresentationID,
                          receipt.admits(owner: currentLaunchOrigin, repositoryID: repository.map { ObjectIdentifier($0) }) {
                    GradedReaderView(publicLaunchReceipt: receipt,
                                     publicMountAdmission: { admitPublicGradedMount(receipt) }).id(receipt.id)
                } else {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                    Button(AppLanguage.localized("Close")) { showGradedReader = false }
                }
            }
            .sheet(isPresented: $showSentenceCheck) {
                NavigationStack {
                    ScrollViewReader { proxy in
                        ScrollView {
                            SentenceCheckView()
                                .padding()
                                .id("sentence-check-anchor")
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .scrollAnchorOnKeyboard(proxy: proxy, id: "sentence-check-anchor",
                            scope: "sentence-check", isActive: showSentenceCheck,
                            stillCurrent: { showSentenceCheck })
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showSentenceCheck = false }
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: $showWritingStudio) {
                WritingStudioView()
            }
            .fullScreenCover(isPresented: $showPronunciationLab) {
                PronunciationLabView()
            }
            .fullScreenCover(isPresented: $showFluencySprint) {
                FluencySprintView(
                    initialCheckpointData: settings.fluencyCheckpointData(for: settings.activeProfileId),
                    expectedStoreIncarnation: settings.fluencyStoreIncarnation(for: settings.activeProfileId)
                )
            }
            .alert(AppLanguage.localized("Check my level"), isPresented: $showTrainingPlacementPrompt,
                   presenting: pendingTrainingLaunch) { prompt in
                Button(AppLanguage.localized("Check my level")) {
                    guard currentTrainingPrompt(prompt) else { return }
                    pendingTrainingLaunch = nil
                    retireLearnTopicSelection()
                    placementLaunch = prompt.placement
                }
                Button(AppLanguage.localized("Start from the beginning")) {
                    guard currentTrainingPrompt(prompt) else { return }
                    pendingTrainingLaunch = nil
                    retireLearnTopicSelection()
                    skippedPlacementSessionID = prompt.training.origin.practiceSessionID
                    activeGame = prompt.training
                }
                Button(AppLanguage.localized("Cancel"), role: .cancel) {
                    if pendingTrainingLaunch == prompt {
                        pendingTrainingLaunch = nil
                        retireLearnTopicSelection()
                    }
                }
            } message: { _ in
                EmptyView()
            }
            .navigationDestination(for: Int64.self) { entryId in
                EntryDetailView(entryId: entryId)
            }
            .navigationDestination(item: $classicStudyLaunch) { receipt in
                StudyView(launchReceipt: receipt, admitInitialMount: { admitClassicStudyMount(receipt) })
                    .id(receipt.id)
            }
            .onChange(of: classicStudyLaunch?.id) { _, newID in
                if newID == nil {
                    classicStudyMountedID = nil
                    retireLearnTopicSelection()
                }
            }
        }
    }

    private var compactLanguagePicker: some View {
        let menuOrigin = currentLaunchOrigin
        return VStack(alignment: .leading, spacing: 8) {
            Text(AppLanguage.localized("Learning language"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Menu {
                Picker(AppLanguage.localized("Learning language"),
                       selection: Binding(get: { settings.studyMode }, set: { mode in
                    guard let menuOrigin,
                          menuOrigin.isCurrent(settings: settings, context: modelContext, origin: origin),
                          mode != menuOrigin.mode else { return }
                    showTrainingPlacementPrompt = false
                    pendingTrainingLaunch = nil
                    skippedPlacementSessionID = nil
                    selectTrainingSource(.smartMix)
                    settings.studyMode = mode
                })) {
                    ForEach(DictionaryMode.allCases) { mode in
                        Text(verbatim: "\(mode.base.displayName) ⇄ \(mode.partner.displayName)")
                            .tag(mode)
                    }
                }
            } label: {
                HStack {
                    Text(verbatim: "\(settings.studyMode.base.displayName) ⇄ \(settings.studyMode.partner.displayName)")
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down")
                }
                .foregroundStyle(AppTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel(Text(verbatim: "\(AppLanguage.localized("Learning language")): \(settings.studyMode.base.displayName) ⇄ \(settings.studyMode.partner.displayName)"))
            .disabled(menuOrigin == nil)
        }
    }

    private var isComebackMode: Bool {
        ZeroWillpowerEngine.buildComebackPlan(
            cards: progress.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot)
        ) != nil
    }

    private var cappedDueCount: Int {
        // Due cards are independent of ambiguous lifetime activity logs.
        let now = Date.now
        let dueCount = progress.filter {
            !$0.isKnownSkipped && $0.lastReviewedAt != nil && $0.nextReviewAt <= now
        }.count
        return ZeroWillpowerEngine.cappedDueCount(
            rawDueCount: dueCount, dailyGoal: settings.dailyGoal, isComebackMode: isComebackMode
        )
    }

    private var shouldShowPost50RestCue: Bool {
        summary.map { ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: $0.todayReviewed) } == true
    }

    // Profile-local app states only. Duplicate IDs are not additional words;
    // known flags take precedence over mastered/app-learned cards. This is not CEFR proficiency.
    private var recordedWordCounts: HonestLearnerCounts {
        ZeroWillpowerEngine.honestLearnerCounts(
            rows: progress.map {
                HonestLearnerWordRow(
                    entryId: $0.entryId,
                    lang: $0.lang,
                    headword: $0.headword,
                    isSuspended: $0.isSuspended || $0.vocabState == VocabState.suspended.rawValue,
                    isKnownSkipped: $0.isKnownSkipped,
                    masteryStage: $0.masteryStage,
                    repetitions: $0.repetitions,
                    lastReviewedAt: $0.lastReviewedAt
                )
            }
        )
    }

    private var hasRenderableProgressSummary: Bool {
        ProgressSummaryReceipt.currentOrigin(settings: settings, context: modelContext, mountedOrigin: origin) != nil &&
            summary != nil
    }

    private var renderedProgressReceipt: ProgressSummaryReceipt? {
        // LearnContent's fixed mounted origin is its view identity (LearnView.id(origin)).
        ProgressSummaryReceipt.capture(settings: settings, context: modelContext, mountedOrigin: origin,
                                       summary: { summary }, vocabularyCount: { progress.count },
                                        vocabularyEvidence: { YouPracticeEvidence.compute(cards: progress) })
    }

    // A real activity count, not an inferred proficiency percentage.
    @ViewBuilder
    private var landingProgressLink: some View {
        if let receipt = renderedProgressReceipt {
            let counts = recordedWordCounts
            let progressSummary = receipt.summary
            NavigationLink {
                LearnProgressView(receipt: receipt)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "chart.bar.fill")
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized("Progress & achievements"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    HStack {
                        Label(AppLanguage.localized("Known"), systemImage: "checkmark.circle")
                        Spacer()
                        Text("\(counts.known)").monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    HStack {
                        Label(AppLanguage.localized("Mastered"), systemImage: "star.circle")
                        Spacer()
                        Text("\(counts.mastered)").monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    HStack {
                        Label(AppLanguage.localized("App-learned"), systemImage: "book.circle")
                        Spacer()
                        Text("\(counts.appLearned)").monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    if progressSummary.dailyGoal > 0 && progressSummary.todayReviewed >= 0 {
                        HStack {
                            Text(AppLanguage.localized("Today's goal"))
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            Text("\(progressSummary.todayReviewed) / \(progressSummary.dailyGoal)")
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                        .font(.caption)
                        ProgressView(value: Double(min(progressSummary.todayReviewed, progressSummary.dailyGoal)),
                                     total: Double(progressSummary.dailyGoal))
                            .tint(AppTheme.accent)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
        } else if originIsCurrent {
            Text(AppLanguage.localized("Saved data unavailable"))
                .font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
    }

    private func labRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func syncActiveProfileStats() {
        guard originIsCurrent, let s = summary else { return }
        let latestKey = dailyLogs.filter { $0.wordsReviewed > 0 }.map(\.dateKey).max()
        settings.updateProfileStats(
            ProfileStatsSnapshot(
                profileId: settings.activeProfile.id,
                currentStreakDays: s.currentStreakDays,
                longestStreakDays: s.longestStreakDays,
                totalXp: s.totalXp,
                masteredCount: s.masteredCount,
                knownWordsCount: s.estimatedKnownWords,
                todayReviewed: s.todayReviewed,
                dailyGoal: s.dailyGoal,
                cefrCode: s.cefrLevel.rawValue,
                lastActiveDateKey: latestKey
            )
        )
    }

    private var completedRounds: Int? {
        WordGameEngine.checkedCompletedRounds(logs: dailyLogs.map(\.snapshot))
    }

    private var mayChooseRoundSize: Bool {
        completedRounds.map { $0 >= 3 } == true
    }

    private var activeRoundSize: Int {
        WordGameEngine.recommendedRoundSize(
            completedRounds: completedRounds,
            profileKind: settings.activeProfile.kind,
            preferredSize: (!settings.activeProfile.isChild && mayChooseRoundSize) ? preferredRoundSize : nil
        )
    }

    private var trainerStartTitle: String {
        if let completedRounds, WordGameEngine.isStarterWarmUp(completedRounds: completedRounds) {
            switch completedRounds {
            case ...0: return AppLanguage.localized( "Start \(activeRoundSize)-Card Quick Warm-Up")
            case 1: return AppLanguage.localized( "Start \(activeRoundSize)-Card Warm-Up")
            default: return AppLanguage.localized( "Start \(activeRoundSize)-Card Practice")
            }
        }
        return AppLanguage.localized( "Start \(activeRoundSize)-Word Round")
    }

    private var wordTrainerCard: some View {
        let receipt = renderedTrainingReceipt
        let classicReceipt = renderedClassicStudyReceipt
        let placementReceipt = renderedPlacementReceipt
        let offerPlacement = receipt.map { shouldOfferPlacement($0) } ?? false
        return AppCard(cornerRadius: 20, borderColor: AppTheme.accent.opacity(0.25)) {
            VStack(alignment: .leading, spacing: 14) {
                if shouldShowPost50RestCue {
                    HStack(spacing: 8) {
                        Image(systemName: "moon.zzz.fill")
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized("50 items today. Sleep helps memory. Rest or keep practising."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.accentSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                }

                if showLearningOptions {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLanguage.localized( "Word Trainer"))
                                .font(.title3.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                            Text(
                                cappedDueCount > 0
                                    ? "\(cappedDueCount) \(AppLanguage.localized( "words due for periodic review"))"
                                    : AppLanguage.localized( "Complete sentences · Type the missing word")
                            )
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        if cappedDueCount > 0 {
                            Text("\(cappedDueCount)")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.orange, in: Capsule())
                        }
                    }

                    compactLanguagePicker

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            deckChip(title: AppLanguage.localized( "Smart Mix"), source: .smartMix)
                            if cappedDueCount > 0 {
                                deckChip(title: "\(AppLanguage.localized( "Due Reviews")) (\(cappedDueCount))", source: .dueReviews)
                            }
                            if weakWordsCount > 0 {
                                deckChip(title: "\(AppLanguage.localized( "Weak Words")) (\(weakWordsCount))", source: .weakWords)
                            }
                            if !favorites.isEmpty {
                                deckChip(title: AppLanguage.localized( "Saved"), source: .saved)
                            }
                            if let result = currentLearnTopicResult {
                                switch result {
                                case .loaded(let request, let topics):
                                    ForEach(topics) { item in
                                        deckChip(title: TopicLocalization.displayName(for: item.topic),
                                                 source: .topic(item.topic), topicRequest: request)
                                    }
                                case .failed(let request):
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(AppLanguage.localized("Could not load practice topics."))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                        Button(AppLanguage.localized("Retry")) { retryLearnTopics(request) }
                                            .buttonStyle(.adaptiveBordered)
                                    }
                                }
                            } else if currentLearnTopicRequest != nil {
                                ProgressView().accessibilityLabel(AppLanguage.localized("Topics"))
                            }
                        }
                    }

                    if !settings.activeProfile.isChild && mayChooseRoundSize {
                        HStack(spacing: 8) {
                            Text(AppLanguage.localized( "Session"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            ForEach([5, 10, 15], id: \.self) { size in
                                let selected = activeRoundSize == size
                                Button {
                                    guard let receipt, receipt.isCurrent(settings: settings, context: modelContext, mountedOrigin: origin) else { return }
                                    pendingTrainingLaunch = nil
                                    showTrainingPlacementPrompt = false
                                    preferredRoundSize = size
                                } label: {
                                    Text("\(size)")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(selected ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            selected ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                    }

                } else {
                    compactLanguagePicker
                }

                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        startTraining(receipt, offerPlacement: offerPlacement, placementReceipt: placementReceipt)
                    } label: {
                        Label(trainerStartTitle, systemImage: "play.fill")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .disabled(receipt == nil)
                }

                if showLearningOptions {
                    Button {
                        openClassicStudy(classicReceipt)
                    } label: {
                        Label(AppLanguage.localized( "Classic Flip Flashcards"), systemImage: "rectangle.stack")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(classicReceipt == nil)
                }
            }
            .padding(18)
        }
    }

    /// Shown until the user has taken the placement test once; afterwards it lives on the Progress screen.
    private var placementPromptCard: some View {
        let receipt = renderedTrainingReceipt
        let placementReceipt = renderedPlacementReceipt
        return Button {
            guard activeGame == nil, placementLaunch == nil, let receipt, let placementReceipt,
                  currentTrainingReceipt(receipt), receipt.origin.mode.supportsEnglishPractice,
                  settings.isCurrentPracticeCheckLaunch(placementReceipt, owningContext: modelContext, mountedOrigin: origin),
                  !settings.hasCompletedPlacement, !showProfileSwitcher else { return }
            retireLearnTopicSelection()
            placementLaunch = placementReceipt
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.headline)
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(AppTheme.accentSoft, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLanguage.localized("Check my level"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                 }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.adaptivePlain)
    }

    /// One row summarizing progress; tapping opens recorded practice and achievements.
    @ViewBuilder
    private var progressLinkCard: some View {
        if let receipt = renderedProgressReceipt {
            let counts = recordedWordCounts
            NavigationLink {
                LearnProgressView(receipt: receipt)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chart.bar.fill")
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(AppTheme.accentSoft, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLanguage.localized( "Progress & achievements"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Text(verbatim: "\(counts.known) \(AppLanguage.localized("Known")) · \(counts.mastered) \(AppLanguage.localized("Mastered")) · \(counts.appLearned) \(AppLanguage.localized("App-learned"))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        } else if originIsCurrent {
            Text(AppLanguage.localized("Saved data unavailable"))
                .font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    private var streakAndLevelCard: some View {
        if let summary {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    HStack(spacing: 10) {
                        Image(systemName: "flame.fill")
                            .font(.title3)
                            .foregroundStyle(summary.currentStreakDays > 0 ? .orange : AppTheme.textSecondary)
                            .frame(width: 40, height: 40)
                            .background(
                                (summary.currentStreakDays > 0 ? Color.orange.opacity(0.14) : AppTheme.cardSubtle),
                                in: Circle()
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(summary.currentStreakDays) \(AppLanguage.localized( "day streak"))")
                                .font(.headline)
                                .foregroundStyle(AppTheme.textPrimary)
                            Text("\(AppLanguage.localized( "Best")): \(summary.longestStreakDays)d")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    Spacer()
                    if !settings.activeProfile.isChild {
                        ShareCardButton(content: .progress(summary), title: AppLanguage.localized( "Share"), style: .pill)
                            .padding(.trailing, 4)
                    }
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Lv. \(summary.level) · \(summary.levelTitle)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                        Text("\(summary.totalXp) XP")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(AppLanguage.localized( "Today's goal"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text("\(summary.todayReviewed) / \(summary.dailyGoal)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(summary.todayReviewed >= summary.dailyGoal ? AppTheme.accent : AppTheme.textSecondary)
                    }
                    ProgressView(
                        value: Double(min(summary.todayReviewed, summary.dailyGoal)),
                        total: Double(max(1, summary.dailyGoal))
                    )
                    .tint(AppTheme.accent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(AppLanguage.localized( "Level progress"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text("\(summary.xpInCurrentLevel) / \(summary.xpForNextLevel) XP")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    ProgressView(
                        value: Double(summary.xpInCurrentLevel),
                        total: Double(summary.xpForNextLevel)
                    )
                    .tint(AppTheme.accent)
                }
            }
        } else {
            Text(AppLanguage.localized("Saved data unavailable"))
                .font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
    }

    private static let examPacks: [(exam: SettingsStore.SprinterExam, days: Int)] = [
        (.ielts, 14),
        (.toefl, 21),
        (.torflPatent, 14),
    ]

    private func admitsExamPresentation(origin rendered: WordGameLaunchOrigin?,
                                         visit renderedVisit: UUID?, accessActivation: UUID) -> Bool {
        guard showLearningOptions, classicForeground, !gradedCompetingPresentation,
              let rendered, let renderedVisit,
              gradedReaderParentVisit == renderedVisit,
              settings.plusActive, settings.writingAccessActivation == accessActivation,
              settings.admitsMountedProfileAuthority(rendered.owner),
              rendered.isCurrent(settings: settings, context: modelContext, origin: origin)
        else { return false }
        return true
    }

    private var currentSprinterPresentation: SprinterPresentation? {
        guard let rendered = currentLaunchOrigin, let visit = gradedReaderParentVisit,
              admitsExamPresentation(origin: rendered, visit: visit,
                                     accessActivation: settings.writingAccessActivation),
              let frame = settings.captureSprinterPlan(origin: rendered, context: modelContext, mountedOrigin: origin)
        else { return nil }
        return .init(frame: frame, visit: visit, revision: sprinterPresentationRevision)
    }

    private func commitSprinterPlan(_ duration: Int?, rendered: SprinterPresentation?) {
        guard let rendered, currentSprinterPresentation == rendered else { return }
        let outcome = settings.writeSprinterPlan(expected: rendered.frame, context: modelContext,
                                                 mountedOrigin: origin, duration: duration)
        sprinterPresentationRevision = UUID()
        sprinterFeedback = .init(origin: rendered.frame.origin, accessActivation: rendered.frame.accessActivation,
                                 visit: rendered.visit, outcome: outcome)
    }

    private var examPacksCard: some View {
        let renderedOrigin = currentLaunchOrigin
        let renderedVisit = gradedReaderParentVisit
        let renderedAccess = settings.writingAccessActivation
        let renderedSize = activeRoundSize
        let renderedStarter = completedRounds == 0
        let renderedSprinter = currentSprinterPresentation
        let plan = renderedSprinter?.frame.preimage.plan
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(AppLanguage.localized("Exam Packs & Sprinter"))
                            .font(.headline)
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                        if plan != nil {
                            Button(AppLanguage.localized("Clear")) {
                                commitSprinterPlan(nil, rendered: renderedSprinter)
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    Text(AppLanguage.localized("Curated high-frequency decks for IELTS, TOEFL & Russian TORFL / Work-Patent."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.examPacks, id: \.exam) { pack in
                            let label = pack.exam.label
                            let duration = AppLanguage.localized("\(pack.days)-day Sprint")
                            Button {
                                guard activeGame == nil, let renderedOrigin,
                                      admitsExamPresentation(origin: renderedOrigin, visit: renderedVisit,
                                                             accessActivation: renderedAccess),
                                      renderedSize == activeRoundSize, renderedStarter == (completedRounds == 0) else { return }
                                retireLearnTopicSelection()
                                activeGame = renderedOrigin.receipt(source: .examPack(tag: pack.exam.rawValue, label: label),
                                                                    roundSize: renderedSize, isStarterRound: renderedStarter)
                            } label: {
                                Text(verbatim: "\(label) · \(duration)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }
                if let plan, let daysLeft = plan.daysLeft(today: SettingsStore.todayEpochDay()) {
                    let exam = plan.exam.label
                    let detail = daysLeft == 0
                        ? AppLanguage.localized("Intensive practice (\(exam)): deadline passed (0 days left). Clear to set a new plan.")
                        : AppLanguage.localized("Sprinter active (\(exam)): ~\(SettingsStore.sprinterDailyPace(daysLeft: daysLeft)) cards/day · \(daysLeft) days to exam")
                    Text(verbatim: detail)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.onAccentSoft)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if renderedSprinter != nil, plan == nil {
                    HStack(spacing: 8) {
                        ForEach([14, 30], id: \.self) { days in
                            Button {
                                commitSprinterPlan(days, rendered: renderedSprinter)
                            } label: {
                                Text(verbatim: AppLanguage.localized("\(days)-day Sprint"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(AppTheme.cardSubtle, in: Capsule())
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                } else {
                    Text(AppLanguage.localized("Intensive practice plan unavailable. Reopen Learn to try again."))
                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                }
                if let feedback = sprinterFeedback,
                   feedback.origin == renderedOrigin,
                   feedback.visit == renderedVisit,
                   feedback.accessActivation == renderedAccess {
                    switch feedback.outcome {
                    case .confirmed: EmptyView()
                    case .unavailable:
                        if renderedSprinter != nil {
                            Text(AppLanguage.localized("Intensive practice plan unavailable. Reopen Learn to try again."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        }
                    case .unconfirmed:
                        Text(AppLanguage.localized("Could not confirm the plan. Check it before retrying."))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private func deckChip(title: String, source: GameDeckSource,
                          topicRequest: StudyClassicTopicRequest? = nil) -> some View {
        let active = StudyClassicLaunchReceipt.sameSource(selectedSource, source)
        let renderedOrigin = currentLaunchOrigin
        return Button {
            guard let renderedOrigin,
                  renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: origin) else { return }
            if case .topic(let topic) = source {
                guard let topicRequest, let result = currentLearnTopicResult,
                      result.request == topicRequest, result.offers(topic) else { return }
                selectedTopicProof = .init(request: topicRequest, topic: topic)
            }
            pendingTrainingLaunch = nil
            showTrainingPlacementPrompt = false
            selectTrainingSource(source)
        } label: {
            Text(active ? "✓ \(title)" : title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    active ? AppTheme.accentSoft : AppTheme.cardSubtle,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.adaptivePlain)
    }

}

extension GameDeckSource: Identifiable {
    var id: String {
        switch self {
        case .smartMix: return "smart_mix"
        case .dueReviews: return "due_reviews"
        case .weakWords: return "weak_words"
        case .saved: return "saved"
        case .topic(let t): return "topic_\(t)"
        case .examPack(let tag, _): return "exam_\(tag)"
        }
    }
}
