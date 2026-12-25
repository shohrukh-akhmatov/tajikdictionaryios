import SwiftData
import SwiftUI

/// One frozen progress projection from the originating rendered learner/store.
struct ProgressSummaryReceipt {
    let origin: WordGameLaunchOrigin
    let summary: GamificationSummary
    let vocabularyCount: Int

    static func sameOwner(_ expected: WordGameMountedOwner, _ observed: WordGameMountedOwner) -> Bool {
        expected == observed && expected.profileID.utf8.elementsEqual(observed.profileID.utf8)
    }

    static func matches(_ expected: WordGameLaunchOrigin, _ observed: WordGameLaunchOrigin?) -> Bool {
        guard let observed else { return false }
        return expected.matches(observed) && sameOwner(expected.owner, observed.owner)
    }

    @MainActor
    static func currentOrigin(settings: SettingsStore, context: ModelContext,
                              mountedOrigin: SavedWordProfileOrigin?) -> WordGameLaunchOrigin? {
        guard let mountedOrigin,
              let current = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              mountedOrigin.profileID.utf8.elementsEqual(current.owner.profileID.utf8),
              settings.activeProfileId.utf8.elementsEqual(current.owner.profileID.utf8) else { return nil }
        // Canonically equivalent raw IDs must not be treated as the same learner.
        let registered = settings.profiles.filter { $0.id == settings.activeProfileId }
        guard registered.count == 1, let profile = registered.first,
              profile.id.utf8.elementsEqual(current.owner.profileID.utf8),
              profile.kind == current.owner.kind, profile.createdAtMs == current.owner.createdAtMs else { return nil }
        return current
    }

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?,
                        expectedMountedOwner: WordGameMountedOwner? = nil,
                        summary: () -> GamificationSummary?, vocabularyCount: () -> Int) -> Self? {
        guard let current = currentOrigin(settings: settings, context: context, mountedOrigin: mountedOrigin),
              expectedMountedOwner.map({ sameOwner($0, current.owner) }) ?? true,
              let admittedSummary = summary() else { return nil }
        return .init(origin: current, summary: admittedSummary, vocabularyCount: vocabularyCount())
    }

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext,
                   mountedOrigin: SavedWordProfileOrigin?) -> Bool {
        Self.matches(origin, Self.currentOrigin(settings: settings, context: context, mountedOrigin: mountedOrigin))
    }
}

/// Everything about "how am I doing": recognition level, stats, vocabulary tiers and achievements.
/// Split out of the Learn screen so that screen stays focused on starting today's practice.
struct LearnProgressView: View {
    let receipt: ProgressSummaryReceipt

    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.modelContext) private var modelContext
    @State private var placementIntent: SettingsStore.PracticeCheckLaunchReceipt?
    @State private var mountedOwner: WordGameMountedOwner?
    @State private var didCaptureOrigin = false
    @State private var admittedReceipt: ProgressSummaryReceipt?

    // These values are only rendered after the exact original receipt is admitted.
    private var summary: GamificationSummary { (admittedReceipt ?? receipt).summary }
    private var vocabularyCount: Int { (admittedReceipt ?? receipt).vocabularyCount }

    private var canDisplaySummary: Bool {
        guard let admittedReceipt, let mountedOwner,
              ProgressSummaryReceipt.sameOwner(admittedReceipt.origin.owner, mountedOwner) else { return false }
        return admittedReceipt.isCurrent(settings: settings, context: modelContext, mountedOrigin: origin)
    }

    private var renderedPlacementIntent: SettingsStore.PracticeCheckLaunchReceipt? {
        guard canDisplaySummary else { return nil }
        return settings.capturePracticeCheckLaunchReceipt(owningContext: modelContext, mountedOrigin: origin)
    }

    var body: some View {
        Group {
            if canDisplaySummary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        AppCard {
                            textRecognitionHeroCard
                                .padding(16)
                        }

                        AppCard {
                            studyAnalyticsCard
                                .padding(16)
                        }

                        AppCard {
                            vocabularyProgressCard
                                .padding(16)
                        }

                        SectionHeader(title: AppLanguage.localized( "Achievements"))
                        achievementsGrid
                    }
                    .padding(16)
                }
            } else {
                Button(AppLanguage.localized("Close")) { dismiss() }
                    .buttonStyle(.adaptiveBordered)
                    .padding()
            }
        }
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized( "Progress"))
        .navigationBarTitleDisplayMode(.inline)
        // Progress and badge sharing remain withheld until the system share
        // dispatch itself can re-admit this receipt (including Child Mode).
        .fullScreenCover(item: $placementIntent) { intent in
            if canDisplaySummary && placementIntent?.id == intent.id {
                PracticeCheckLaunchPresentation(receipt: intent).id(intent.id)
            } else {
                Button(AppLanguage.localized("Close")) {
                    if placementIntent?.id == intent.id { placementIntent = nil }
                }
                .buttonStyle(.adaptiveBordered)
                .padding()
            }
        }
        .onAppear {
            guard !didCaptureOrigin else { return }
            didCaptureOrigin = true
            if receipt.isCurrent(settings: settings, context: modelContext, mountedOrigin: origin) {
                mountedOwner = receipt.origin.owner
                admittedReceipt = receipt
            }
        }
        .onChange(of: canDisplaySummary) { _, allowed in
            if !allowed { placementIntent = nil }
        }
    }

    private var achievementsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            ForEach(summary.badges) { badge in
                AppCard(cornerRadius: 16) {
                    HStack(spacing: 10) {
                        Image(systemName: badge.systemImage)
                            .font(.subheadline)
                            .foregroundStyle(badge.unlocked ? AppTheme.accent : AppTheme.textSecondary)
                            .frame(width: 34, height: 34)
                            .background(
                                badge.unlocked ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                in: Circle()
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(badge.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(badge.unlocked ? AppTheme.textPrimary : AppTheme.textSecondary)
                            Text(badge.subtitle)
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                }
                .opacity(badge.unlocked ? 1.0 : 0.6)
            }
        }
    }

    private var textRecognitionHeroCard: some View {
        let intent = renderedPlacementIntent
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(AppTheme.cardSubtle, lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: min(1.0, summary.textRecognitionPercent / 100.0))
                        .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.6), value: summary.textRecognitionPercent)
                    VStack(spacing: 0) {
                        Text(String(format: "%.0f%%", summary.textRecognitionPercent))
                            .font(.title3.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(AppTheme.textPrimary)
                        Text("Estimate")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                .frame(width: 82, height: 82)

                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLanguage.localized( "Everyday Tajik recognized"))
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Vocabulary practice estimate")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                    Text("\(summary.estimatedKnownWords) / \(summary.totalLexiconCount) \(AppLanguage.localized( "words"))")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }

            if let intent {
                Button {
                    guard canDisplaySummary, placementIntent == nil,
                          settings.isCurrentPracticeCheckLaunch(intent, owningContext: modelContext, mountedOrigin: origin) else { return }
                    placementIntent = intent
                } label: {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(AppLanguage.localized("English")) · \(AppLanguage.localized("Practice"))")
                            if settings.hasCompletedPlacement {
                                Text(AppLanguage.localized("Retake"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.adaptiveBordered)
            }
        }
    }

    private var studyAnalyticsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AppLanguage.localized( "Study Analytics"))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                analyticsTile(
                    value: "\(summary.estimatedKnownWords)",
                    label: AppLanguage.localized("Estimated words known"),
                    icon: "text.book.closed.fill",
                    color: AppTheme.accent
                )
                analyticsTile(
                    value: StudyDurationFormatter.format(seconds: summary.totalStudySeconds),
                    label: AppLanguage.localized( "Time studied"),
                    icon: "clock.fill",
                    color: .purple
                )
                analyticsTile(
                    value: "\(summary.activeDaysCount)",
                    label: AppLanguage.localized( "Active days"),
                    icon: "calendar",
                    color: .orange
                )
                analyticsTile(
                    value: summary.totalReviews == 0 ? "—" : "\(summary.overallAccuracyPercent)%",
                    label: "\(summary.totalReviews) \(AppLanguage.localized( "reviews"))",
                    icon: "target",
                    color: AppTheme.accent
                )
            }

            sevenDayChart
        }
    }

    private var vocabularyProgressCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let admittedReceipt {
                NavigationLink {
                    ProgressVocabularyPresentation(receipt: admittedReceipt)
                } label: {
                    HStack {
                        Text(AppLanguage.localized( "Vocabulary Progress"))
                            .font(.headline)
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                        HStack(spacing: 4) {
                            Text("\(AppLanguage.localized( "My Vocabulary")) (\(vocabularyCount))")
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.adaptivePlain)
            } else {
                Text(AppLanguage.localized( "Vocabulary Progress"))
                    .font(.headline)
                    .foregroundStyle(AppTheme.textPrimary)
            }

            HStack(spacing: 10) {
                vocabStat(count: summary.encounteredCount, label: AppLanguage.localized( "Seen"), color: .blue)
                vocabStat(count: summary.learningCount, label: AppLanguage.localized( "Learning"), color: .orange)
                vocabStat(count: summary.masteredCount, label: AppLanguage.localized( "Mastered"), color: AppTheme.accent)
            }

            ForEach(summary.tierBreakdown) { tier in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tier.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                        Text("\(tier.knownCount) / \(tier.totalCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    ProgressView(
                        value: Double(tier.knownCount),
                        total: Double(max(1, tier.totalCount))
                    )
                    .tint(AppTheme.accent)
                }
            }
        }
    }

    private var sevenDayChart: some View {
        let maxCount = max(summary.dailyGoal, summary.recent7Days.map(\.wordsReviewed).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text(AppLanguage.localized( "Last 7 days"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(summary.recent7Days) { day in
                    let fraction = max(0.08, Double(day.wordsReviewed) / Double(max(1, maxCount)))
                    VStack(spacing: 4) {
                        Text("\(day.wordsReviewed)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                            .opacity(day.wordsReviewed > 0 ? 1 : 0)
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                day.metGoal
                                    ? AppTheme.accent
                                    : (day.wordsReviewed > 0 ? AppTheme.accent.opacity(0.55) : AppTheme.cardSubtle)
                            )
                            .frame(width: 22, height: 54 * fraction)
                        Text(day.shortLabel)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 88, alignment: .bottom)
        }
    }

    private func analyticsTile(value: String, label: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func vocabStat(count: Int, label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text("\(count)")
                .font(.title3.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A retained local vocabulary link still cannot open a successor learner's store.
private struct ProgressVocabularyPresentation: View {
    let receipt: ProgressSummaryReceipt
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.modelContext) private var context

    var body: some View {
        if receipt.isCurrent(settings: settings, context: context, mountedOrigin: origin) {
            VocabularyListView()
        } else {
            Button(AppLanguage.localized("Close")) { dismiss() }
                .buttonStyle(.adaptiveBordered)
                .padding()
        }
    }
}
