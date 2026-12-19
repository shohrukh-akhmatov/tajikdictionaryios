import SwiftUI

/// Everything about "how am I doing": recognition level, stats, vocabulary tiers and achievements.
/// Split out of the Learn screen so that screen stays focused on starting today's practice.
struct LearnProgressView: View {
    let summary: GamificationSummary
    let vocabularyCount: Int

    @Environment(SettingsStore.self) private var settings
    @State private var showPlacementTest = false

    var body: some View {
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
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized( "Progress"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareCardButton(content: .progress(summary), title: AppLanguage.localized( "Share"), style: .pill)
            }
        }
        .fullScreenCover(isPresented: $showPlacementTest) {
            PlacementTestView()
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
                        if badge.unlocked {
                            ShareCardButton(content: .badge(badge, summary: summary), title: AppLanguage.localized( "Share"), style: .compact)
                        }
                    }
                    .padding(12)
                }
                .opacity(badge.unlocked ? 1.0 : 0.6)
            }
        }
    }

    private var textRecognitionHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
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

            Button {
                showPlacementTest = true
            } label: {
                HStack {
                    Image(systemName: "slider.horizontal.3")
                    Text(
                        settings.hasCompletedPlacement
                            ? AppLanguage.localized( "Retake Level Placement Test")
                            : AppLanguage.localized( "Check Your Level (1-min Test)")
                    )
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                }
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBordered)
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
            HStack {
                Text(AppLanguage.localized( "Vocabulary Progress"))
                    .font(.headline)
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                NavigationLink {
                    VocabularyListView()
                } label: {
                    HStack(spacing: 4) {
                        Text("\(AppLanguage.localized( "My Vocabulary")) (\(vocabularyCount))")
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                }
            }

            HStack(spacing: 10) {
                vocabStat(count: summary.encounteredCount, label: AppLanguage.localized( "Seen"), color: .blue)
                vocabStat(count: summary.learningCount, label: AppLanguage.localized( "Learning"), color: .orange)
                vocabStat(count: summary.masteredCount, label: AppLanguage.localized("Known"), color: AppTheme.accent)
            }

            Text(AppLanguage.localized("Counts words at the highest review stage or marked as known."))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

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
