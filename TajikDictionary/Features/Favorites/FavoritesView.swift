import SwiftData
import SwiftUI

struct FavoritesView: View {
    @Environment(\.savedWordProfileOrigin) private var origin

    var body: some View {
        FavoritesContent(origin: origin).id(origin)
    }
}

private struct FavoritesContent: View {
    let origin: SavedWordProfileOrigin?
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @State private var showGame = false
    @State private var savedPresentation: SavedWordPresentation?

    var body: some View {
        NavigationStack {
            Group {
                if favorites.isEmpty {
                    ContentUnavailableView(
                        AppLanguage.localized( "No saved words"),
                        systemImage: "star",
                        description: Text(AppLanguage.localized( "Tap the star on any word to save it here for quick offline review."))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                } else {
                    ScrollView {
                        AppCard {
                            ForEach(Array(favorites.enumerated()), id: \.element.entryId) { idx, item in
                                let snapshot = SavedWordSnapshot(item)
                                let target = StoredWordMutationTarget(
                                    entryID: item.entryId, persistentID: item.persistentModelID,
                                    snapshot: snapshot, origin: origin, contextID: ObjectIdentifier(modelContext)
                                )
                                HStack(spacing: 8) {
                                    Button {
                                        if let presentation = SavedWordPresentation.admit(
                                            snapshot, from: origin, settings: settings, context: modelContext
                                        ) {
                                            savedPresentation = presentation
                                        }
                                    } label: {
                                        WordRowView(
                                            language: item.language,
                                            headword: item.headword,
                                            pos: nil,
                                            preview: item.preview
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        target.removeFavorite(settings: settings, context: modelContext)
                                    } label: {
                                        Image(systemName: "star.fill")
                                            .foregroundStyle(AppTheme.accent)
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .accessibilityLabel(AppLanguage.localized( "Remove"))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)

                                if idx < favorites.count - 1 {
                                    Divider().padding(.horizontal, 16)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .background(AppTheme.background)
                }
            }
            .navigationTitle(AppLanguage.localized( "Saved"))
            .toolbar {
                if !favorites.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            settings.studyMode = settings.mode
                            showGame = true
                        } label: {
                            Label(AppLanguage.localized( "Practice"), systemImage: "play.fill")
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: $showGame) {
                WordGameView(source: .saved)
            }
            .sheet(item: $savedPresentation) { presentation in
                SavedWordSnapshotSheet(presentation: presentation)
            }
        }
    }
}
