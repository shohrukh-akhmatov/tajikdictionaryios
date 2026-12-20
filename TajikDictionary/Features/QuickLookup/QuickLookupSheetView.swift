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

    @State private var readerSummary: String?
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

                        let summary = readerSummary ?? detail.translations.values.flatMap { $0 }.map(\.headword).prefix(4).joined(separator: ", ")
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
                            .disabled(saved)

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
            if let readerMode {
                guard isLoading else { return }
                let result = try? await repository?.readingTranslation(query, mode: readerMode)
                guard !Task.isCancelled else { return }
                if let (loaded, summary) = result {
                    blocked = !settings.consume(.translations)
                    readerSummary = summary
                    detail = loaded
                    let id = loaded.entry.id
                    let request = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
                    saved = (try? modelContext.fetch(request).first) != nil
                }
                isLoading = false
                return
            }
            isLoading = true
            saved = false
            let mode = settings.mode
            let outcome = try? await repository?.search(query: query, mode: mode, limit: 5)
            guard !Task.isCancelled else { return }
            if let first = outcome?.results.first {
                let id = first.id
                let loaded = try? await repository?.detail(id: id, mode: mode)
                guard !Task.isCancelled else { return }
                detail = loaded
                let request = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
                saved = (try? modelContext.fetch(request).first) != nil
            } else {
                detail = nil
            }
            isLoading = false
        }
    }

    private func saveAndLearn(detail: EntryDetail, preview: String) {
        let id = detail.entry.id
        let favDesc = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
        if (try? modelContext.fetch(favDesc).first) == nil {
            modelContext.insert(FavoriteItem(entryId: id, lang: detail.entry.language.rawValue, headword: detail.entry.headword, preview: preview))
            settings.clearDeletedFavoriteId(id)
        }
        let cardDesc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        if (try? modelContext.fetch(cardDesc).first) == nil {
            modelContext.insert(FlashcardProgress(entryId: id, lang: detail.entry.language.rawValue, headword: detail.entry.headword, preview: preview))
        }
        try? modelContext.save()
        saved = true
    }
}
