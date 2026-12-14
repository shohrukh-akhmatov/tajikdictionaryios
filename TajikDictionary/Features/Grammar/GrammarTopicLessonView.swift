import SwiftData
import SwiftUI

struct GrammarTopicLessonView: View {
    let topicId: String
    let repository: GrammarRepository
    var initialStep: Int = 0

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext

    @State private var detail: GrammarTopicDetail?
    @State private var stepIndex = 0
    @State private var lookupWord: String?
    @State private var activeSession: GrammarSessionLaunch?

    private let steps = ["1. Discover", "2. Meaning", "3. Form", "4. Notes & Practice"]

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { idx, title in
                                Button {
                                    stepIndex = idx
                                } label: {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(stepIndex == idx ? AppTheme.accent : AppTheme.card, in: Capsule())
                                        .foregroundStyle(stepIndex == idx ? .white : AppTheme.textPrimary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !detail.index.canDo.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Can-Do Goal").font(.caption.weight(.bold))
                                Text(detail.index.canDo).font(.subheadline)
                            }
                            .padding(14)
                        }
                    }

                    switch stepIndex {
                    case 0:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Guided Discovery").font(.headline)
                                Text("Tap any word chip below for instant lookup & save.")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.accent)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Discover"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                    case 1:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Meaning & Use").font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Meaning and Use"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                    case 2:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Form").font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Form"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                        if let sound = detail.sections["Spelling and Sound"], !sound.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Spelling & Sound").font(.headline)
                                    IpaChipRowView(markdown: sound)
                                    GrammarMarkdownSectionView(markdown: sound)
                                }
                                .padding(14)
                            }
                        }
                    default:
                        if let notes = detail.sections["Learner Language Notes"], !notes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Learner Notes (L1 Contrastive)").font(.headline)
                                    GrammarMarkdownSectionView(
                                        markdown: notes,
                                        appLanguageCode: settings.appLanguage.rawValue,
                                        prioritizeL1Notes: true
                                    )
                                }
                                .padding(14)
                            }
                        }
                        if let mistakes = detail.sections["Common Mistakes"], !mistakes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Common Mistakes").font(.headline)
                                    GrammarMarkdownSectionView(markdown: mistakes)
                                }
                                .padding(14)
                            }
                        }
                        if let examples = detail.sections["Examples"], !examples.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Examples").font(.headline)
                                    GrammarMarkdownSectionView(markdown: examples, onWordTap: { lookupWord = $0 })
                                }
                                .padding(14)
                            }
                        }
                        if let kp = detail.sections["Key Points"], !kp.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Key Points").font(.headline)
                                    GrammarMarkdownSectionView(markdown: kp)
                                }
                                .padding(14)
                            }
                        }
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Practice & Mastery Check").font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(Array(detail.practice.enumerated()), id: \.element.id) { idx, ex in
                                        let label = ["P1 Recognition", "P2 Controlled", "P3 Semi-Controlled", "P4 Free Write"][safe: idx] ?? "Practice \(idx + 1)"
                                        Button("\(label) (\(ex.items.count))") {
                                            activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: ex.id)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                            if let test = detail.test {
                                Button("Topic Mastery Test (\(Int(test.passMark * 100))% pass)") {
                                    activeSession = GrammarSessionLaunch(scopeType: "topic_test", targetId: detail.index.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(14)
                    }

                    HStack {
                        if stepIndex > 0 {
                            Button("Previous") { stepIndex -= 1 }
                                .buttonStyle(.bordered)
                        }
                        Spacer()
                        if stepIndex < steps.count - 1 {
                            Button("Next Step") { stepIndex += 1 }
                                .buttonStyle(.borderedProminent)
                        } else if let firstPractice = detail.practice.first {
                            Button("Start P1 Practice") {
                                activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: firstPractice.id)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(16)
            } else {
                ProgressView("Loading lesson…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(detail?.index.title ?? topicId)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: topicId) {
            stepIndex = max(0, min(3, initialStep))
            detail = try? repository.loadTopic(id: topicId)
            recordStage(step: stepIndex)
        }
        .onChange(of: stepIndex) { _, newStep in
            recordStage(step: newStep)
        }
        .sheet(item: Binding(
            get: { lookupWord.map { LookupToken(word: $0) } },
            set: { lookupWord = $0?.word }
        )) { token in
            InlineWordLookupSheet(word: token.word)
        }
        .fullScreenCover(item: $activeSession) { launch in
            GrammarExercisePlayerView(
                repository: repository,
                scopeType: launch.scopeType,
                targetId: launch.targetId
            )
        }
    }

    private func recordStage(step: Int) {
        guard let detail else { return }
        let tid = detail.index.id
        let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
        let existing = (try? modelContext.fetch(descriptor))?.first
        let record = existing ?? GrammarTopicProgressRecord(
            topicId: tid,
            unitId: detail.index.unitId,
            levelId: detail.index.level
        )
        record.lessonStageMask |= (1 << step)
        record.updatedAt = .now
        if existing == nil { modelContext.insert(record) }
        try? modelContext.save()
    }
}

private struct LookupToken: Identifiable {
    let word: String
    var id: String { word }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
