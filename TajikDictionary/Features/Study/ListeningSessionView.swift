import AVFoundation
import MediaPlayer
import SwiftData
import SwiftUI

enum ListeningModeTab: Int, CaseIterable, Identifiable {
    case handsFree = 0
    case fillInBlank = 1

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .handsFree: return AppLanguage.localized("Hands-free")
        case .fillInBlank: return AppLanguage.localized("Fill in Blank")
        }
    }
}

struct ListeningSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @State private var selectedTab: ListeningModeTab = .handsFree
    @State private var cards: [WordCardCandidate] = []
    @State private var isLoading = true
    @State private var currentIndex = 0
    @State private var isPlaying = true
    @State private var slowMode = false
    @State private var showMeaning = false

    // Quiz mode state
    @State private var typedAnswer = ""
    @State private var isSubmitted = false
    @State private var isCorrect = false

    private var currentCard: WordCardCandidate? {
        cards.indices.contains(currentIndex) ? cards[currentIndex] : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Listening Mode", selection: $selectedTab) {
                    ForEach(ListeningModeTab.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedTab) { _, newValue in
                    if newValue == .fillInBlank {
                        isPlaying = false
                        SentenceAudioPlayer.shared.stop()
                    }
                }

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let card = currentCard {
                    if selectedTab == .fillInBlank {
                        fillInBlankQuizView(card: card)
                    } else {
                        handsFreeListeningView(card: card)
                    }
                } else {
                    ContentUnavailableView(AppLanguage.localized("No words ready"), systemImage: "headphones")
                }
            }
            .padding(24)
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Listening Practice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Done")) {
                        isPlaying = false
                        SpeechSpeaker.shared.stop()
                        SentenceAudioPlayer.shared.stop()
                        dismiss()
                    }
                }
            }
        }
        .task {
            cards = (try? repository.learningCandidates(mode: settings.studyMode, limit: 25)) ?? []
            isLoading = false
        }
        .task(id: "\(currentIndex)_\(isPlaying)_\(slowMode)_\(selectedTab)") {
            guard selectedTab == .handsFree, isPlaying, let card = currentCard else { return }
            showMeaning = false
            let rate: Float = slowMode ? 0.35 : AVSpeechUtteranceDefaultSpeechRate

            let partnerLang = settings.studyMode.translationTarget(for: card.language)
            if SentenceAudioPlayer.shared.hasAudio(for: card.language, text: card.headword) {
                SentenceAudioPlayer.shared.playSentence(language: card.language, text: card.headword)
            } else if SpeechSpeaker.shared.canSpeak(card.language) {
                SpeechSpeaker.shared.speak(card.headword, language: card.language, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, isPlaying, selectedTab == .handsFree else { return }

            showMeaning = true
            if SentenceAudioPlayer.shared.hasAudio(for: partnerLang, text: card.preview) {
                SentenceAudioPlayer.shared.playSentence(language: partnerLang, text: card.preview)
            } else if SpeechSpeaker.shared.canSpeak(partnerLang) {
                SpeechSpeaker.shared.speak(card.preview, language: partnerLang, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, isPlaying, selectedTab == .handsFree else { return }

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
        .onChange(of: currentIndex) { _, _ in
            typedAnswer = ""
            isSubmitted = false
            isCorrect = false
            updateNowPlaying()
        }
        .onChange(of: isPlaying) { _, _ in updateNowPlaying() }
        .onChange(of: showMeaning) { _, _ in updateNowPlaying() }
        .onDisappear {
            isPlaying = false
            SpeechSpeaker.shared.stop()
            SentenceAudioPlayer.shared.stop()
            unregisterRemoteCommands()
        }
    }

    // MARK: - Hands Free View

    @ViewBuilder
    private func handsFreeListeningView(card: WordCardCandidate) -> some View {
        VStack(spacing: 24) {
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
        }
    }

    // MARK: - Fill In Blank Quiz View

    @ViewBuilder
    private func fillInBlankQuizView(card: WordCardCandidate) -> some View {
        let clozeData = WordGameEngine.clozePromptAndAnswers(for: card, studyMode: settings.studyMode)
        let partnerLang = settings.studyMode.translationTarget(for: card.language)

        VStack(spacing: 20) {
            ProgressView(value: Double(currentIndex + 1), total: Double(max(1, cards.count)))
                .tint(AppTheme.accent)

            Spacer()

            AppCard(cornerRadius: 24) {
                VStack(spacing: 18) {
                    Button {
                        playCardAudio(card: card, clozeData: clozeData, partnerLang: partnerLang)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(AppTheme.accent.opacity(0.15))
                                .frame(width: 72, height: 72)
                            Image(systemName: "speaker.wave.3.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }

                    if let prompt = clozeData?.0 {
                        VStack(spacing: 12) {
                            HStack(spacing: 4) {
                                if !prompt.prefix.isEmpty {
                                    Text(prompt.prefix)
                                        .font(.title3.weight(.medium))
                                }
                                TextField("____", text: $typedAnswer)
                                    .font(.title3.weight(.bold))
                                    .multilineTextAlignment(.center)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 130)
                                    .disabled(isSubmitted)
                                if !prompt.suffix.isEmpty {
                                    Text(prompt.suffix)
                                        .font(.title3.weight(.medium))
                                }
                            }
                            if let translation = prompt.translationTg, !translation.isEmpty {
                                Text(translation)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    } else {
                        Text(card.preview)
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }

            Spacer()

            if isSubmitted {
                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(isCorrect ? .green : .red)
                        Text(isCorrect ? AppLanguage.localized("Correct!") : AppLanguage.localized("Incorrect"))
                            .font(.headline)
                            .foregroundStyle(isCorrect ? .green : .red)
                    }
                    if !isCorrect, let target = clozeData?.0.target {
                        Text("\(AppLanguage.localized("Answer")): \(target)")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(isCorrect ? Color.green.opacity(0.12) : Color.red.opacity(0.12))
                .cornerRadius(14)

                Button {
                    if currentIndex < cards.count - 1 {
                        currentIndex += 1
                    } else {
                        dismiss()
                    }
                } label: {
                    Text(AppLanguage.localized("Next Card"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(isCorrect ? .green : AppTheme.accent)
            } else {
                Button {
                    checkQuizAnswer(card: card, clozeData: clozeData)
                } label: {
                    Text(AppLanguage.localized("Check Answer"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            playCardAudio(card: card, clozeData: clozeData, partnerLang: partnerLang)
        }
    }

    private func playCardAudio(card: WordCardCandidate, clozeData: (WordGameEngine.ClozePrompt, [String])?, partnerLang: Language) {
        let textToPlay = clozeData?.0.translationTg ?? card.preview
        if SentenceAudioPlayer.shared.hasAudio(for: partnerLang, text: textToPlay) {
            SentenceAudioPlayer.shared.playSentence(language: partnerLang, text: textToPlay)
        } else if SpeechSpeaker.shared.canSpeak(partnerLang) {
            SpeechSpeaker.shared.speak(textToPlay, language: partnerLang)
        }
    }

    private func checkQuizAnswer(card: WordCardCandidate, clozeData: (WordGameEngine.ClozePrompt, [String])?) {
        let userAttempt = typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !userAttempt.isEmpty else { return }

        let acceptedList = (clozeData?.1 ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let targetAnswer = clozeData?.0.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        let match = acceptedList.contains(userAttempt) || (!targetAnswer.isEmpty && userAttempt == targetAnswer)
        isCorrect = match
        isSubmitted = true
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
