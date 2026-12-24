import SwiftData
import SwiftUI

struct FavoritesView: View {
    @Environment(\.savedWordProfileOrigin) private var origin
    private let qualifiedAdmission: QualifiedSavedPresentationAdmission?

    // No existing production caller passes a qualified admission. The future
    // migrated mount must provide one explicitly after all release gates.
    init(qualifiedAdmission: QualifiedSavedPresentationAdmission? = nil) {
        self.qualifiedAdmission = qualifiedAdmission
    }

    var body: some View {
        if let qualifiedAdmission {
            NavigationStack {
                QualifiedSavedSnapshotsView(page: .favorites, admission: qualifiedAdmission)
            }
        } else {
            FavoritesContent(origin: origin).id(origin)
        }
    }
}

private struct FavoritesContent: View {
    let origin: SavedWordProfileOrigin?
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @State private var activeGame: WordGameLaunchReceipt?
    @State private var savedPresentation: SavedWordPresentation?

    var body: some View {
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: origin)
        let renderedMode = settings.mode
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
                                        .padding(.leading, 16)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        target.removeFavorite(settings: settings, context: modelContext)
                                    } label: {
                                        Image(systemName: "star.fill")
                                            .foregroundStyle(AppTheme.accent)
                                            .frame(width: 32, height: 32)
                                            .padding(.trailing, 16)
                                            .padding(.vertical, 8)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .accessibilityLabel(AppLanguage.localized( "Remove"))
                                }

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
                            guard activeGame == nil, let renderedOrigin,
                                  let selected = renderedOrigin.selectingDictionaryMode(renderedMode, settings: settings,
                                                                                      context: modelContext, origin: origin) else { return }
                            activeGame = selected.receipt(source: .saved)
                        } label: {
                            Label(AppLanguage.localized( "Practice"), systemImage: "play.fill")
                        }
                    }
                }
            }
            .fullScreenCover(item: $activeGame) { receipt in
                WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
            }
            .sheet(item: $savedPresentation) { presentation in
                SavedWordSnapshotSheet(presentation: presentation)
            }
        }
    }
}
