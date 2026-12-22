import SwiftData
import SwiftUI

struct TopicEntriesView: View {
    let topic: String

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @State private var entries: [SearchResult] = []
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @State private var activeGame: WordGameLaunchReceipt?

    var body: some View {
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        let renderedMode = settings.mode
        ScrollView {
            if !entries.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { idx, row in
                        let isFirst = idx == 0
                        let isLast = idx == entries.count - 1
                        let topRadius: CGFloat = isFirst ? 18 : 0
                        let bottomRadius: CGFloat = isLast ? 18 : 0
                        let rowShape = UnevenRoundedRectangle(
                            topLeadingRadius: topRadius,
                            bottomLeadingRadius: bottomRadius,
                            bottomTrailingRadius: bottomRadius,
                            topTrailingRadius: topRadius,
                            style: .continuous
                        )
                        VStack(alignment: .leading, spacing: 0) {
                            NavigationLink(value: row.id) {
                                HStack {
                                    WordRowView(
                                        language: row.language,
                                        headword: row.headword,
                                        pos: row.pos,
                                        preview: row.preview
                                    )
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if !isLast {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                        .background(AppTheme.card, in: rowShape)
                    }
                }
                .padding(16)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(TopicLocalization.displayName(for: topic))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        guard activeGame == nil, let renderedOrigin,
                              let selected = renderedOrigin.selectingDictionaryMode(renderedMode, settings: settings,
                                                                                  context: modelContext, origin: wordGameOrigin) else { return }
                        activeGame = selected.receipt(source: .topic(topic))
                    } label: {
                        Label(AppLanguage.localized( "Practice"), systemImage: "play.fill")
                    }
                }
            }
        }
        .fullScreenCover(item: $activeGame) { receipt in
            WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
        }
        .task(id: settings.mode) {
            entries = (try? await repository?.entries(inTopic: topic, mode: settings.mode)) ?? []
        }
    }
}
