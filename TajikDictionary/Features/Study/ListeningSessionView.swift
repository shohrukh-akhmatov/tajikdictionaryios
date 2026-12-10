import AVFoundation
import SwiftData
import SwiftUI

struct ListeningSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @State private var cards: [WordCardCandidate] = []
    @State private var isLoading = true
    @State private var currentIndex = 0
    @State private var isPlaying = true
    @State private var slowMode = false
    @State private var showMeaning = false

    private var currentCard: WordCardCandidate? {
        cards.indices.contains(currentIndex) ? cards[currentIndex] : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let card = currentCard {
                    ProgressView(value: Double(currentIndex + 1), total: Double(max(1, cards.count)))
                        .tint(AppTheme.accent)

                    Spacer()

                    AppCard(cornerRadius: 24) {
                        VStack(spacing: 14) {
                            LanguageTag(language: card.language)
                            Text(card.headword)
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(AppTheme.textPrimary)
                                .multilineTextAlignment(.center)
                            if showMeaning {
                                Text(card.preview)
                                    .font(.title3.weight(.medium))
                                    .foregroundStyle(AppTheme.accent)
                                    .multilineTextAlignment(.center)
                            } else {
                                Text("Think for 3 seconds…")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Text("\(currentIndex + 1) / \(cards.count)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(28)
                    }

                    Spacer()

                    Toggle(AppLanguage.localized("Slow 0.65×"), isOn: $slowMode)
                        .toggleStyle(.button)

                    HStack(spacing: 32) {
                        Button {
                            if currentIndex > 0 { currentIndex -= 1 }
                        } label: {
                            Image(systemName: "backward.end.fill").font(.title2)
                        }
                        .disabled(currentIndex == 0)

                        Button {
                            isPlaying.toggle()
                        } label: {
                            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 56))
                                .foregroundStyle(AppTheme.accent)
                        }

                        Button {
                            if currentIndex < cards.count - 1 { currentIndex += 1 }
                        } label: {
                            Image(systemName: "forward.end.fill").font(.title2)
                        }
                        .disabled(currentIndex >= cards.count - 1)
                    }
                } else {
                    ContentUnavailableView(AppLanguage.localized("No words ready"), systemImage: "headphones")
                }
            }
            .padding(24)
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Hands-free Listening"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) {
                        isPlaying = false
                        SpeechSpeaker.shared.stop()
                        dismiss()
                    }
                }
            }
        }
        .task {
            cards = (try? repository.learningCandidates(mode: settings.studyMode, limit: 25)) ?? []
            isLoading = false
        }
        .task(id: "\(currentIndex)_\(isPlaying)_\(slowMode)") {
            guard isPlaying, let card = currentCard else { return }
            showMeaning = false
            let rate: Float = slowMode ? 0.35 : AVSpeechUtteranceDefaultSpeechRate
            if SpeechSpeaker.shared.canSpeak(card.language) {
                SpeechSpeaker.shared.speak(card.headword, language: card.language, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, isPlaying else { return }
            showMeaning = true
            let partnerLang = settings.studyMode.translationTarget(for: card.language)
            if SpeechSpeaker.shared.canSpeak(partnerLang) {
                SpeechSpeaker.shared.speak(card.preview, language: partnerLang, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, isPlaying else { return }
            settings.recordAmbientReview(
                entryId: card.entryId,
                lang: card.language.rawValue,
                headword: card.headword,
                preview: card.preview,
                knewIt: true,
                context: modelContext
            )
            if currentIndex < cards.count - 1 {
                currentIndex += 1
            } else {
                isPlaying = false
            }
        }
        .onDisappear {
            isPlaying = false
            SpeechSpeaker.shared.stop()
        }
    }
}
