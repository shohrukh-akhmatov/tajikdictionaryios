import AVFoundation
import MediaPlayer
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
        .onAppear {
            configureAudioSession()
            registerRemoteCommands()
        }
        .onChange(of: currentIndex) { _, _ in updateNowPlaying() }
        .onChange(of: isPlaying) { _, _ in updateNowPlaying() }
        .onChange(of: showMeaning) { _, _ in updateNowPlaying() }
        .onChange(of: cards.count) { _, _ in updateNowPlaying() }
        .onDisappear {
            isPlaying = false
            SpeechSpeaker.shared.stop()
            unregisterRemoteCommands()
        }
    }

    // MARK: - Lock screen / Bluetooth / headset controls

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    private func updateNowPlaying() {
        guard let card = currentCard else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: card.headword,
            MPMediaItemPropertyArtist: showMeaning ? card.preview : BrandConfig.appDisplayName,
            MPMediaItemPropertyAlbumTitle: "\(BrandConfig.appDisplayName) · Hands-free Listening",
            MPMediaItemPropertyAlbumTrackNumber: currentIndex + 1,
            MPMediaItemPropertyAlbumTrackCount: cards.count,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
    }

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true

        center.playCommand.addTarget { _ in
            Task { @MainActor in isPlaying = true }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in isPlaying = false }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in isPlaying.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in
                if currentIndex < cards.count - 1 { currentIndex += 1 }
            }
            return .success
        }
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in
                if currentIndex > 0 { currentIndex -= 1 }
            }
            return .success
        }
        updateNowPlaying()
    }

    private func unregisterRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
