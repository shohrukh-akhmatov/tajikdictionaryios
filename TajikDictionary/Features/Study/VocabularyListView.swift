import SwiftData
import SwiftUI

private enum VocabFilter: String, CaseIterable, Identifiable {
    case all
    case due
    case weak
    case learning
    case mastered

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return AppLanguage.localized( "All")
        case .due: return AppLanguage.localized( "Due")
        case .weak: return AppLanguage.localized( "Weak")
        case .learning: return AppLanguage.localized( "Learning")
        case .mastered: return AppLanguage.localized( "Mastered")
        }
    }
}

struct VocabularyListView: View {
    private let qualifiedAdmission: QualifiedSavedPresentationAdmission?

    // Existing unactivated route remains intact. Only an explicit trusted
    // migrated mount may enter the preserved read-only snapshot path.
    init(qualifiedAdmission: QualifiedSavedPresentationAdmission? = nil) {
        self.qualifiedAdmission = qualifiedAdmission
    }

    var body: some View {
        if let qualifiedAdmission {
            QualifiedSavedSnapshotsView(page: .vocabulary, admission: qualifiedAdmission)
        } else {
            LegacyVocabularyListContent()
        }
    }
}

private struct LegacyVocabularyListContent: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FlashcardProgress.nextReviewAt) private var progress: [FlashcardProgress]

    @State private var filter: VocabFilter = .all
    @State private var searchText: String = ""
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var practiceSource: WordGameLaunchReceipt?
    @State private var resolvedById: [Int64: WordCardCandidate] = [:]

    private var now: Date { .now }

    private var filteredItems: [FlashcardProgress] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return progress.filter { item in
            let matchesFilter: Bool
            switch filter {
            case .all:
                matchesFilter = true
            case .due:
                matchesFilter = !item.isKnownSkipped && item.lastReviewedAt != nil && item.nextReviewAt <= now
            case .weak:
                matchesFilter = !item.isKnownSkipped && (item.lapses > 0 || (item.lastReviewedAt != nil && item.masteryStage <= 1) || item.stabilityDays < 2.0)
            case .learning:
                matchesFilter = !item.isKnownSkipped && item.masteryStage < 4
            case .mastered:
                matchesFilter = item.isKnownSkipped || item.masteryStage >= 4
            }
            guard matchesFilter else { return false }
            guard !trimmed.isEmpty else { return true }
            let resolved = resolvedById[item.entryId]
            let hw = (resolved?.headword ?? item.headword).lowercased()
            let pv = ((resolved?.preview.isEmpty == false ? resolved?.preview : nil) ?? item.preview).lowercased()
            return hw.contains(trimmed) || pv.contains(trimmed)
        }
    }

    private var hasWeakWords: Bool {
        progress.contains { !$0.isKnownSkipped && ($0.lapses > 0 || ($0.lastReviewedAt != nil && $0.masteryStage <= 1) || $0.stabilityDays < 2.0) }
    }

    var body: some View {
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VocabFilter.allCases) { f in
                            let selected = filter == f
                            Button {
                                filter = f
                            } label: {
                                Text(f.title)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .foregroundStyle(selected ? .white : AppTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(
                                        selected ? AppTheme.accent : AppTheme.cardSubtle,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized( "No words match"),
                    systemImage: "books.vertical",
                    description: Text(AppLanguage.localized( "Words you study in Word Trainer or Flashcards appear here."))
                )
            } else {
                ForEach(filteredItems) { item in
                    let resolved = resolvedById[item.entryId]
                    let displayHeadword = resolved?.headword ?? item.headword
                    let displayPreview = (resolved?.preview.isEmpty == false ? resolved?.preview : nil) ?? item.preview
                    NavigationLink(value: item.entryId) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayHeadword)
                                    .font(.headline)
                                if !displayPreview.isEmpty {
                                    Text(displayPreview)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.65)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                stageBadge(for: item)
                                Text(dueLabel(for: item))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            queueForPractice(item)
                        } label: {
                            Label(AppLanguage.localized( "Practice"), systemImage: "arrow.counterclockwise")
                        }
                        .tint(.orange)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: Text(AppLanguage.localized( "Filter vocabulary")))
        .scrollDismissesKeyboard(.immediately)
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized( "My Vocabulary"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                StudyLanguageMenu(title: AppLanguage.localized( "My Vocabulary"))
            }
            if hasWeakWords {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLanguage.localized( "Drill Weak")) {
                        guard practiceSource == nil, let renderedOrigin,
                              renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin) else { return }
                        practiceSource = renderedOrigin.receipt(source: .weakWords)
                    }
                }
            }
        }
        .fullScreenCover(item: $practiceSource) { receipt in
            WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
        }
        .task(id: "\(settings.studyMode.rawValue)_\(progress.count)") {
            let ids = progress.map(\.entryId)
            let candidates = (try? await repository?.learningCandidates(forEntryIds: ids, mode: settings.studyMode)) ?? []
            resolvedById = Dictionary(uniqueKeysWithValues: candidates.map { ($0.entryId, $0) })
        }
    }

    @ViewBuilder
    private func stageBadge(for item: FlashcardProgress) -> some View {
        let (title, color): (String, Color) = {
            if item.isKnownSkipped || item.masteryStage >= 4 {
                return (AppLanguage.localized( "Mastered"), .green)
            }
            if item.lapses > 0 && item.masteryStage <= 1 {
                return (AppLanguage.localized( "Weak"), .orange)
            }
            return ("\(AppLanguage.localized( "Stage")) \(item.masteryStage)/4", .blue)
        }()
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func dueLabel(for item: FlashcardProgress) -> String {
        if item.isKnownSkipped { return AppLanguage.localized( "Known") }
        if item.nextReviewAt <= now { return AppLanguage.localized( "Due now") }
        let days = max(1, Int((item.nextReviewAt.timeIntervalSince(now) / WordGameEngine.daySeconds).rounded()))
        return "+\(days)d"
    }

    private func queueForPractice(_ item: FlashcardProgress) {
        item.isKnownSkipped = false
        item.masteryStage = 0
        item.stabilityDays = 0.25
        item.nextReviewAt = .now
        item.lastReviewedAt = item.lastReviewedAt ?? .now
        try? modelContext.save()
    }
}