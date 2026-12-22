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
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin
    @State private var saveFailed = false
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]
    @Query private var favorites: [FavoriteItem]
    @State private var showClearConfirm = false

    var body: some View {
        let renderedOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin)
        let byID = Dictionary(grouping: favorites, by: \.entryId)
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
                            let favorite = byID[item.entryId]?.first
                            let isSaved = favorite?.lang == item.lang && favorite?.headword == item.headword && favorite?.preview == item.preview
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
                                    toggleFavorite(item: item, isSaved: isSaved, owner: renderedOwner)
                                } label: {
                                    Image(systemName: isSaved ? "star.fill" : "star")
                                        .font(.subheadline)
                                        .foregroundStyle(isSaved ? AppTheme.accent : AppTheme.textSecondary)
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.adaptivePlain)
                                .accessibilityLabel(isSaved ? AppLanguage.localized("Remove from saved words") : AppLanguage.localized("Save word"))
                                .accessibilityValue(item.headword)

                                Button {
                                    modelContext.delete(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .frame(width: 32, height: 32)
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
        .alert(AppLanguage.localized("Could not save this change."), isPresented: $saveFailed) {
            Button(AppLanguage.localized("Close"), role: .cancel) {}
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

    private func toggleFavorite(item: HistoryItem, isSaved: Bool, owner: WordGameMountedOwner?) {
        guard let owner, item.modelContext === modelContext, !item.isDeleted else { return }
        let id = item.entryId
        do {
            let result = try EntryDetailOwnedWriter.toggleFavorite(
                entryId: id, lang: item.lang, headword: item.headword, preview: item.preview, expectedSaved: isSaved,
                container: modelContext.container,
                authorize: {
                    !modelContext.hasChanges &&
                    WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin) == owner
                }
            )
            switch result {
            case .removed: settings.recordDeletedFavoriteId(id, profileId: owner.profileID)
            case .saved: settings.clearDeletedFavoriteId(id, profileId: owner.profileID)
            }
        } catch {
            saveFailed = true
        }
    }
}
