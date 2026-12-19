import SwiftUI

/// First-launch 3-page swipeable intro explaining what the app does:
/// offline dictionary → daily word training → progress & favorites.
struct OnboardingView: View {
    /// Called once at the end. `startPlacement` is kept for compatibility (onboarding finishes into the app).
    let onFinish: (_ startPlacement: Bool) -> Void

    @Environment(SettingsStore.self) private var settings
    @State private var step = 0
    @State private var selectedAnchor: RoutineAnchor = .evening

    private let stepCount = 4

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if step > 0 {
                    Button {
                        withAnimation { step -= 1 }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                    }
                    .accessibilityLabel(AppLanguage.localized( "Back"))
                }
                Spacer()
                Button(AppLanguage.localized( "Skip")) { finish(startPlacement: false) }
                    .font(.subheadline.weight(.semibold))
            }
            .tint(AppTheme.accent)
            .frame(minHeight: 44)
            .padding(.horizontal, 20)

            TabView(selection: $step) {
                introSlide(
                    icon: "character.book.closed.fill",
                    title: AppLanguage.localized("Offline Tajik Dictionary"),
                    subtitle: "Тоҷикӣ · Oʻzbekcha · Русский · English",
                    description: AppLanguage.localized("Search 16,000+ words in Tajik, Russian, and English — even without internet, with Latin-to-Cyrillic support."),
                    actionTitle: AppLanguage.localized("Next"),
                    action: { next() }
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
                    action: { next() }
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
                    action: { finish(startPlacement: false) }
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
        .background(AppTheme.background.ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    // MARK: Slides

    private var routineAnchorSlide: some View {
        ScrollView(.vertical) {
            VStack(spacing: 16) {
                Image(systemName: "clock.badge.checkmark.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(AppTheme.accent)
                Text(AppLanguage.localized("When could you spare 1 minute?"))
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    ForEach(DictionaryMode.allCases) { option in
                        let isSelected = settings.mode == option
                        Button {
                            if option.base == .uzbek {
                                settings.appLanguage = .uzbek
                            }
                            settings.mode = option
                            settings.studyMode = option
                        } label: {
                            Text(option.title)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.adaptiveBordered)
                        .tint(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                ForEach(RoutineAnchor.allCases, id: \.self) { anchor in
                    let isSelected = selectedAnchor == anchor
                    Button {
                        selectedAnchor = anchor
                        settings.routineAnchor = anchor
                    } label: {
                        Text(anchorLabel(anchor))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.adaptiveBordered)
                    .tint(isSelected ? AppTheme.accent : AppTheme.textSecondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Button {
                    next()
                } label: {
                    Text(AppLanguage.localized("Next"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
                .tint(AppTheme.accent)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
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

    private func next() {
        withAnimation { step = min(step + 1, stepCount - 1) }
    }

    private func finish(startPlacement: Bool) {
        onFinish(startPlacement)
    }
}
