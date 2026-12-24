import SwiftData
import SwiftUI
import UIKit

/// The exact original mounted learner and setup values are frozen by Root
/// before presentation. A later cover cannot borrow another profile's store.
struct OnboardingLaunchReceipt: Equatable {
    let id: UUID
    let owner: WordGameMountedOwner
    let mode: DictionaryMode
    let studyMode: DictionaryMode
    let appLanguage: AppLanguage
    let anchor: RoutineAnchor
    let modeActivation: UUID
    let studySession: UUID

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        origin: SavedWordProfileOrigin?) -> Self? {
        guard !context.hasChanges,
              let owner = WordGameMountedOwner.capture(settings: settings, context: context, origin: origin)
        else { return nil }
        return .init(id: UUID(), owner: owner, mode: settings.mode, studyMode: settings.studyMode,
                     appLanguage: settings.appLanguage, anchor: settings.routineAnchor,
                     modeActivation: settings.dictionaryModeActivation, studySession: settings.practiceSessionID)
    }

    @MainActor
    func matchesOwner(settings: SettingsStore, context: ModelContext, origin: SavedWordProfileOrigin?) -> Bool {
        !context.hasChanges && WordGameMountedOwner.capture(settings: settings, context: context, origin: origin) == owner
    }

    @MainActor
    func matchesInitialSettings(_ settings: SettingsStore) -> Bool {
        let profiles = settings.profiles.filter { $0.id == owner.profileID }
        return owner.settingsID == ObjectIdentifier(settings) && profiles.count == 1 &&
            profiles.first?.createdAtMs == owner.createdAtMs && profiles.first?.kind == owner.kind &&
            settings.activeProfileId == owner.profileID && settings.savedWordActivation == owner.activation &&
            settings.mode == mode && settings.studyMode == studyMode && settings.appLanguage == appLanguage &&
            settings.routineAnchor == anchor && settings.dictionaryModeActivation == modeActivation &&
            settings.practiceSessionID == studySession && !settings.hasCompletedOnboarding &&
            settings.onboardingPersistenceMarker == .pending
    }
}

/// Each explicit choice is independent and local until Get Started or Skip.
/// Unselected settings remain unchanged, including the interface language.
struct OnboardingSetupDraft: Equatable {
    var mode: DictionaryMode? = nil
    var anchor: RoutineAnchor? = nil
    var language: AppLanguage? = nil
}

@MainActor
enum OnboardingFinish {
    /// Existing synchronous setters only, exact original owner between each,
    /// explicit completion marker last, and readback from the same defaults.
    /// This is not an atomic crash-durable multi-key transaction.
    static func apply(_ draft: OnboardingSetupDraft, skip _: Bool,
                      receipt: OnboardingLaunchReceipt, settings: SettingsStore,
                      authorize: () -> Bool) -> Bool {
        guard authorize(), receipt.matchesInitialSettings(settings) else { return false }
        // Skip ends the questionnaire with the choices the learner
        // actually selected, never fills unselected preferences.
        let selected = draft
        if let mode = selected.mode {
            settings.mode = mode
            guard authorize(), settings.mode == mode else { return false }
            settings.studyMode = mode
            guard authorize(), settings.studyMode == mode else { return false }
        }
        if let anchor = selected.anchor {
            settings.routineAnchor = anchor
            guard authorize(), settings.routineAnchor == anchor else { return false }
        }
        // Interface locale is its own explicit choice. Learning direction
        // does not select it, and a missing choice preserves the current one.
        if let language = selected.language {
            settings.appLanguage = language
            guard authorize(), settings.appLanguage == language else { return false }
        }
        guard authorize(), settings.onboardingSetupPersisted(profileID: receipt.owner.profileID,
                mode: selected.mode, studyMode: selected.mode, language: selected.language, anchor: selected.anchor),
              !settings.hasCompletedOnboarding, settings.onboardingPersistenceMarker == .pending
        else { return false }
        settings.hasCompletedOnboarding = true
        return authorize() && settings.hasCompletedOnboarding &&
            settings.onboardingPersistenceMarker == .completed &&
            settings.onboardingSetupPersisted(profileID: receipt.owner.profileID,
                mode: selected.mode, studyMode: selected.mode, language: selected.language, anchor: selected.anchor)
    }
}

/// First-launch four slides; draft choices are local until explicit finish.
@MainActor
struct OnboardingView: View {
    let launch: OnboardingLaunchReceipt
    let onFinish: () -> Bool
    let onRetry: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var step = 0
    @State private var draft = OnboardingSetupDraft()
    @State private var visit: UUID?
    @State private var visible = false
    @State private var finishing = false
    @State private var failed = false
    @State private var completedACK = false

    private let stepCount = 4

    var body: some View {
        let renderedVisit = visit
        let renderedStep = step
        VStack(spacing: 0) {
            if failed || (visible && !setupCurrent(renderedVisit)) {
                VStack(spacing: 16) {
                    Text(AppLanguage.localized("Could not save this change."))
                        .multilineTextAlignment(.center)
                    Button(AppLanguage.localized("Retry")) {
                        guard physicalCurrent(renderedVisit), !finishing else { return }
                        if completedACK {
                            if !onFinish() { failed = true }
                        } else {
                            onRetry()
                        }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(!physicalCurrent(renderedVisit) || finishing ||
                        (!completedACK && settings.onboardingPersistenceMarker != .pending))
                }
                .padding(24)
            } else {
            HStack {
                if step > 0 {
                    Button {
                        guard setupCurrent(renderedVisit), step == renderedStep, !finishing else { return }
                        withAnimation { step -= 1 }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                    }
                    .accessibilityLabel(AppLanguage.localized( "Back"))
                }
                Spacer()
                Button(AppLanguage.localized( "Skip")) { finish(skip: true, visit: renderedVisit, step: renderedStep) }
                    .font(.subheadline.weight(.semibold))
            }
            .tint(AppTheme.accent)
            .frame(minHeight: 44)
            .padding(.horizontal, 20)

            TabView(selection: Binding(get: { step }, set: { value in
                guard setupCurrent(renderedVisit), !finishing, (0..<stepCount).contains(value) else { return }
                step = value
            })) {
                introSlide(
                    icon: "character.book.closed.fill",
                    title: AppLanguage.localized("Offline Tajik Dictionary"),
                    subtitle: "Тоҷикӣ · Oʻzbekcha · Русский · English",
                    description: AppLanguage.localized("Search 16,000+ words in Tajik, Russian, and English — even without internet, with Latin-to-Cyrillic support."),
                    actionTitle: AppLanguage.localized("Next"),
                    action: { next(visit: renderedVisit, step: renderedStep) }
                )
                .frame(maxWidth: 520, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .tag(0)

                routineAnchorSlide
                    .frame(maxWidth: 520, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .tag(1)

                introSlide(
                    icon: "gamecontroller.fill",
                    title: AppLanguage.localized("Daily Word Training"),
                    subtitle: nil,
                    description: AppLanguage.localized("Learn new words with quick daily rounds, audio pronunciation, and smart flashcards."),
                    actionTitle: AppLanguage.localized("Next"),
                    action: { next(visit: renderedVisit, step: renderedStep) }
                )
                .frame(maxWidth: 520, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .tag(2)

                introSlide(
                    icon: "star.fill",
                    title: AppLanguage.localized("Save & Track Progress"),
                    subtitle: nil,
                    description: AppLanguage.localized("Bookmark favorites, review search history, build daily streaks, and share word cards."),
                    actionTitle: AppLanguage.localized("Get started"),
                    action: { finish(skip: false, visit: renderedVisit, step: renderedStep) }
                )
                .frame(maxWidth: 520, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut, value: step)

            pageDots
                .padding(.bottom, 16)
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .interactiveDismissDisabled()
        .onAppear {
            visible = true
            visit = UUID()
        }
        .onChange(of: scenePhase) { _, phase in
            visit = phase == .active && visible ? UUID() : nil
        }
        .onDisappear {
            visible = false
            visit = nil
        }
    }

    // MARK: Slides

    private var routineAnchorSlide: some View {
        let renderedVisit = visit
        return VStack(spacing: 12) {
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "clock.badge.checkmark.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(AppTheme.accent)
                    Text(AppLanguage.localized("App language"))
                        .font(.headline)
                    FlowLayout(spacing: 8) {
                        ForEach(AppLanguage.allCases) { option in
                            let isSelected = (draft.language ?? launch.appLanguage) == option
                            Button(option.displayName) {
                                guard setupCurrent(renderedVisit), step == 1, !finishing else { return }
                                draft.language = option
                            }
                            .buttonStyle(.adaptiveBordered)
                            .tint(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    Text(AppLanguage.localized("Choose your language pair"))
                        .font(.headline)
                    FlowLayout(spacing: 8) {
                        ForEach(DictionaryMode.allCases) { option in
                            let isSelected = (draft.mode ?? launch.mode) == option
                            Button(option.title) {
                                guard setupCurrent(renderedVisit), step == 1, !finishing else { return }
                                draft.mode = option
                            }
                            .buttonStyle(.adaptiveBordered)
                            .tint(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    Text(AppLanguage.localized("When could you spare 1 minute?"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    ForEach(RoutineAnchor.allCases, id: \.self) { anchor in
                        let isSelected = (draft.anchor ?? launch.anchor) == anchor
                        Button {
                            guard setupCurrent(renderedVisit), step == 1, !finishing else { return }
                            draft.anchor = anchor
                        } label: {
                            Text(anchorLabel(anchor))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .tint(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 8)
            }
            primaryButton(AppLanguage.localized("Next")) { next(visit: renderedVisit, step: 1) }
        }
    }

    private func anchorLabel(_ anchor: RoutineAnchor) -> String {
        switch anchor {
        case .morningTea: return AppLanguage.localized("After morning tea")
        case .commute: return AppLanguage.localized("On the commute")
        case .lunch: return AppLanguage.localized("Lunch break")
        case .evening: return AppLanguage.localized("Before sleep")
        }
    }

    private func introSlide(
        icon: String,
        title: String,
        subtitle: String?,
        description: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 64))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 120, height: 120)
                .background(AppTheme.accentSoft, in: Circle())
            VStack(spacing: 8) {
                Text(title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent)
                }
            }
            Text(description)
                .font(.body)
                .foregroundStyle(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
            Spacer()
            primaryButton(actionTitle, action: action)
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.adaptiveBorderedProminent)
        .controlSize(.large)
        .tint(AppTheme.accent)
        .padding(.bottom, 8)
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<stepCount, id: \.self) { index in
                Capsule()
                    .fill(index == step ? AppTheme.accent : AppTheme.cardSubtle)
                    .frame(width: index == step ? 20 : 8, height: 8)
            }
        }
        .animation(.easeInOut, value: step)
        .accessibilityHidden(true)
    }

    private func physicalCurrent(_ expectedVisit: UUID?) -> Bool {
        guard let expectedVisit, expectedVisit == visit, visible, scenePhase == .active,
              UIApplication.shared.applicationState == .active else { return false }
        return launch.matchesOwner(settings: settings, context: modelContext, origin: mountedOrigin)
    }

    private func setupCurrent(_ expectedVisit: UUID?) -> Bool {
        physicalCurrent(expectedVisit) && launch.matchesInitialSettings(settings)
    }

    private func next(visit expectedVisit: UUID?, step expectedStep: Int) {
        guard setupCurrent(expectedVisit), step == expectedStep, !finishing else { return }
        withAnimation { step = min(step + 1, stepCount - 1) }
    }

    private func finish(skip: Bool, visit expectedVisit: UUID?, step expectedStep: Int) {
        guard setupCurrent(expectedVisit), step == expectedStep, skip || step == stepCount - 1,
              !finishing, !failed else { return }
        finishing = true
        // No awaits; the exact owner and foreground visit are checked before,
        // between and after each synchronous setup setter.
        if OnboardingFinish.apply(draft, skip: skip, receipt: launch, settings: settings,
                                  authorize: { physicalCurrent(expectedVisit) }),
           physicalCurrent(expectedVisit) {
            completedACK = true
            if !onFinish() { failed = true; finishing = false }
        } else {
            failed = true
            finishing = false
        }
    }
}
