import SwiftData
import SwiftUI

struct HistoryView: View {
    var body: some View {
        NavigationStack {
            HistoryPane()
                .navigationTitle(AppLanguage.localized("History"))
                .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
        }
    }
}

/// Reusable 200-entry lookup history pane embedded inside Dictionary -> History.
struct HistoryPane: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]
    @Query private var favorites: [FavoriteItem]
    @State private var showClearConfirm = false

    private var favoriteIds: Set<Int64> {
        Set(favorites.map(\.entryId))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !history.isEmpty {
                HStack {
                    Text("\(history.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Button(AppLanguage.localized("Clear")) {
                        showClearConfirm = true
                    }
                    .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            if history.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized("No history yet"),
                    systemImage: "clock",
                    description: Text(AppLanguage.localized("Words you open will appear here."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else {
                ScrollView {
                    AppCard {
                        ForEach(Array(history.enumerated()), id: \.element.entryId) { idx, item in
                            let isSaved = favoriteIds.contains(item.entryId)
                            HStack(spacing: 8) {
                                NavigationLink(value: item.entryId) {
                                    WordRowView(
                                        language: item.language,
                                        headword: item.lookupCount >= 2 ? "\(item.headword) · \(item.lookupCount)×" : item.headword,
                                        pos: nil,
                                        preview: item.preview
                                    )
                                }
                                .buttonStyle(.plain)

                                Button {
                                    toggleFavorite(item: item, isSaved: isSaved)
                                } label: {
                                    Image(systemName: isSaved ? "star.fill" : "star")
                                        .font(.subheadline)
                                        .foregroundStyle(isSaved ? AppTheme.accent : AppTheme.textSecondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)
                                .accessibilityLabel(
                                    isSaved
                                        ? AppLanguage.localized("Remove from saved words")
                                        : AppLanguage.localized("Save word")
                                )

                                Button {
                                    modelContext.delete(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)
                                .accessibilityLabel(AppLanguage.localized("Remove"))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)

                            if idx < history.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
            }
        }
        .confirmationDialog(
            AppLanguage.localized("Clear history?"),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(AppLanguage.localized("Clear"), role: .destructive) {
                for item in history { modelContext.delete(item) }
            }
        }
    }

    private func toggleFavorite(item: HistoryItem, isSaved: Bool) {
        if isSaved {
            let id = item.entryId
            let desc = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
            if let existing = try? modelContext.fetch(desc).first {
                modelContext.delete(existing)
            }
        } else {
            modelContext.insert(FavoriteItem(entryId: item.entryId, lang: item.lang, headword: item.headword, preview: item.preview))
        }
        try? modelContext.save()
    }
}
