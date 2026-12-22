import SwiftData
import SwiftUI

struct QuickLookupSheetView: View {
    let query: String
    var readerMode: DictionaryMode? = nil
    let onOpenFullEntry: (Int64) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var origin

    @State private var owner: WordGameMountedOwner?
    @State private var saveError: EntryDetailWriteError?
    private var currentOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin)
    }

    @State private var summary = ""
    @State private var loadedQuery: String?
    @State private var blocked = false
    @State private var isLoading = true
    @State private var detail: EntryDetail?
    @State private var saved = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if blocked && !settings.plusActive {
                        StudyUpgrade("You’ve used today’s 20 translations. Read on for free or unlock unlimited taps.")
                    } else if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let detail {
                        HStack {
                            LanguageTag(language: detail.entry.language)
                            Text(detail.entry.stressedHeadword ?? detail.entry.headword)
                                .font(.title2.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                            Spacer()
                            if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                                Button {
                                    SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                                } label: {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .accessibilityLabel(AppLanguage.localized("Listen"))
                            }
                        }

                        Text(summary)
                            .font(.headline)
                            .foregroundStyle(AppTheme.textSecondary)

                        if readerMode != nil { ReaderAllowanceLabel() }
                        if let ex = detail.examples.first {
                            let exLine = [ex.tg, ex.en, ex.ru, ex.uz].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
                            Text(exLine)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }

                        VStack(spacing: 10) {
                            Button {
                                saveAndLearn(detail: detail, preview: summary)
                            } label: {
                                Label(
                                    saved ? AppLanguage.localized("Saved") : AppLanguage.localized("Save & Learn"),
                                    systemImage: "bookmark.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(saved || owner == nil || owner != currentOwner || saveError == .saveUnconfirmed)
                            if let saveError {
                                Text(saveError == .saveUnconfirmed
                                     ? AppLanguage.localized("Could not confirm saved change. Please reopen this word.")
                                     : AppLanguage.localized("Could not save this change."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.error)
                            }

                            if readerMode == nil {
                                Button {
                                    dismiss()
                                    onOpenFullEntry(detail.entry.id)
                                } label: {
                                    Label(AppLanguage.localized("Open full entry"), systemImage: "arrow.up.right.square")
                                }
                                .buttonStyle(.adaptiveBordered)
                            }
                        }
                    } else {
                        ContentUnavailableView(AppLanguage.localized("Word not found"), systemImage: "magnifyingglass")
                    }
                }
                .padding(20)
            }
            .background(AppTheme.background)
            .navigationTitle(query)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: query) {
            guard isLoading || loadedQuery != query else { return }
            let captured = currentOwner
            owner = captured
            saved = false
            saveError = nil
            detail = nil
            isLoading = true
            blocked = false
            let mode = readerMode ?? settings.mode
            if let readerMode {
                let result = try? await repository?.readingTranslation(query, mode: readerMode)
                guard !Task.isCancelled, captured == currentOwner else { return }
                if let (loaded, translation) = result {
                    blocked = !settings.consume(.translations)
                    summary = translation
                    detail = loaded
                }
            } else {
                let outcome = try? await repository?.search(query: query, mode: mode, limit: 5)
                guard !Task.isCancelled, captured == currentOwner else { return }
                if let first = outcome?.results.first {
                    let loaded = try? await repository?.detail(id: first.id, mode: mode)
                    guard !Task.isCancelled, captured == currentOwner else { return }
                    summary = first.preview
                    detail = loaded
                }
            }
            if let detail {
                let id = detail.entry.id
                let favorite = try? modelContext.fetch(FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })).first
                let card = try? modelContext.fetch(FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })).first
                saved = favorite?.lang == detail.entry.language.rawValue && favorite?.headword == detail.entry.headword &&
                    favorite?.preview == summary && card?.lang == favorite?.lang &&
                    card?.headword == favorite?.headword && card?.preview == summary
            }
            loadedQuery = query
            isLoading = false
        }
        .onChange(of: currentOwner) { _, observed in
            if owner != observed { dismiss() }
        }
    }

    private func saveAndLearn(detail: EntryDetail, preview: String) {
        guard let owner, owner == currentOwner, !saved, saveError != .saveUnconfirmed else { return }
        let id = detail.entry.id
        do {
            _ = try EntryDetailOwnedWriter.queueForPractice(
                entryId: id, lang: detail.entry.language.rawValue, headword: detail.entry.headword,
                preview: preview, saveFavorite: true, container: modelContext.container,
                authorize: { owner == currentOwner && self.detail?.entry.id == id && !modelContext.hasChanges }
            )
            settings.clearDeletedFavoriteId(id, profileId: owner.profileID)
            saved = true
            saveError = nil
        } catch {
            saveError = (error as? EntryDetailWriteError) ?? .notAttempted
        }
    }
}
