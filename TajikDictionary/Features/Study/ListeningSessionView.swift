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

/// An action belongs to one visit, even when the same card is visited again.
struct ListeningQuizSkipVisit {
    enum Destination: Equatable {
        case next(Int)
        case dismiss
    }

    private(set) var receipt = UUID()

    @MainActor
    static func answerBinding(
        ownsAction: @escaping () -> Bool,
        isSubmitted: @escaping () -> Bool,
        read: @escaping () -> String,
        write: @escaping (String) -> Void
    ) -> Binding<String> {
        Binding(
            get: { ownsAction() ? read() : "" },
            set: { value in
                guard ownsAction(), !isSubmitted() else { return }
                write(value)
            }
        )
    }

    mutating func invalidate() {
        receipt = UUID()
    }

    mutating func takeSkip(receipt expected: UUID, index: Int, count: Int, isSubmitted: Bool) -> Destination? {
        guard receipt == expected, !isSubmitted, index >= 0, index < count else { return nil }
        invalidate()
        return index < count - 1 ? .next(index + 1) : .dismiss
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
    @State private var cardIndex = 0
    @State private var isPlaying = true
    @State private var isSessionVisible = false
    @State private var slowMode = false
    @State private var showMeaning = false

    // Quiz mode state
    @State private var quizVisit = ListeningQuizSkipVisit()
    @State private var typedAnswer = ""
    @State private var isSubmitted = false
    @State private var isCorrect = false
    @State private var playbackRate: Float = 1.0
    @State private var showConnectedNote = false
    @State private var useWordTiles = false
    @State private var selectedTileIndices: [Int] = []
    @State private var listeningSessionId = UUID().uuidString

    private var currentIndex: Int {
        get { cardIndex }
        nonmutating set {
            guard newValue != cardIndex else { return }
            quizVisit.invalidate()
            cardIndex = newValue
        }
    }

    private var currentCard: WordCardCandidate? {
        cards.indices.contains(currentIndex) ? cards[currentIndex] : nil
    }

    private struct HandsFreeRequest: Equatable {
        let cardID: Int64
        let index: Int
        let studyMode: DictionaryMode
        let slow: Bool
    }

    private var handsFreeRequest: HandsFreeRequest? {
        guard isSessionVisible, !isLoading, isPlaying, selectedTab == .handsFree,
              let card = currentCard else { return nil }
        return HandsFreeRequest(cardID: card.entryId, index: currentIndex,
                                studyMode: settings.studyMode, slow: slowMode)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Listening Mode", selection: Binding(
                    get: { selectedTab },
                    set: { tab in
                        guard tab != selectedTab else { return }
                        quizVisit.invalidate()
                        selectedTab = tab
                    }
                )) {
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
                        quizVisit.invalidate()
                        isSessionVisible = false
                        isPlaying = false
                        SpeechSpeaker.shared.stop()
                        SentenceAudioPlayer.shared.stop()
                        dismiss()
                    }
                }
            }
        }
        .task {
            let loaded = (try? await repository?.learningCandidates(mode: settings.studyMode, limit: 25)) ?? []
            guard !Task.isCancelled else { return }
            quizVisit.invalidate()
            cards = loaded
            isLoading = false
        }
        .task(id: handsFreeRequest) { [request = handsFreeRequest] in
            guard let request, !Task.isCancelled, handsFreeRequest == request,
                  let card = currentCard else { return }
            SpeechSpeaker.shared.stop()
            SentenceAudioPlayer.shared.stop()
            showMeaning = false
            let rate: Float = request.slow ? 0.35 : AVSpeechUtteranceDefaultSpeechRate

            let partnerLang = request.studyMode.translationTarget(for: card.language)
            if SentenceAudioPlayer.shared.hasAudio(for: card.language, text: card.headword) {
                SentenceAudioPlayer.shared.playSentence(language: card.language, text: card.headword)
            } else if SpeechSpeaker.shared.canSpeak(card.language) {
                SpeechSpeaker.shared.speak(card.headword, language: card.language, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, handsFreeRequest == request else { return }

            showMeaning = true
            if SentenceAudioPlayer.shared.hasAudio(for: partnerLang, text: card.preview) {
                SentenceAudioPlayer.shared.playSentence(language: partnerLang, text: card.preview)
            } else if SpeechSpeaker.shared.canSpeak(partnerLang) {
                SpeechSpeaker.shared.speak(card.preview, language: partnerLang, rate: rate)
            }
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, handsFreeRequest == request else { return }

            if currentIndex < cards.count - 1 {
                currentIndex += 1
            } else {
                isPlaying = false
            }
        }
        .onAppear {
            configureAudioSession()
            registerRemoteCommands()
            isSessionVisible = true
        }
        .onChange(of: currentIndex) { _, _ in
            typedAnswer = ""
            isSubmitted = false
            isCorrect = false
            showConnectedNote = false
            selectedTileIndices = []
            updateNowPlaying()
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing, selectedTab == .handsFree {
                SpeechSpeaker.shared.stop()
                SentenceAudioPlayer.shared.stop()
            }
            updateNowPlaying()
        }
        .onChange(of: showMeaning) { _, _ in updateNowPlaying() }
        .onDisappear {
            quizVisit.invalidate()
            isSessionVisible = false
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
                        .font(.largeTitle.bold())
                        .foregroundStyle(AppTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.65)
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

    private struct QuizAction: Equatable {
        let receipt: UUID
        let profileActivation: UUID
        let mode: DictionaryMode
        let context: ObjectIdentifier
    }

    private var quizAction: QuizAction {
        QuizAction(receipt: quizVisit.receipt, profileActivation: settings.savedWordActivation,
                   mode: settings.studyMode, context: ObjectIdentifier(modelContext))
    }

    private func ownsQuizAction(_ action: QuizAction) -> Bool {
        isSessionVisible && selectedTab == .fillInBlank && quizAction == action
    }

    @ViewBuilder
    private func fillInBlankQuizView(card: WordCardCandidate) -> some View {
        let action = quizAction
        let clozeData = WordGameEngine.clozePromptAndAnswers(for: card, studyMode: settings.studyMode)
        let partnerLang = settings.studyMode.translationTarget(for: card.language)

        VStack(spacing: 20) {
            ProgressView(value: Double(currentIndex + 1), total: Double(max(1, cards.count)))
                .tint(AppTheme.accent)

            Spacer()

            AppCard(cornerRadius: 24) {
                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        Button {
                            guard ownsQuizAction(action) else { return }
                            playCardAudio(card: card, clozeData: clozeData)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(AppTheme.accent.opacity(0.15))
                                    .frame(width: 68, height: 68)
                                Image(systemName: "speaker.wave.3.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }

                        Button {
                            guard ownsQuizAction(action) else { return }
                            playbackRate = playbackRate == 1.0 ? 0.75 : (playbackRate == 0.75 ? 1.15 : 1.0)
                            playCardAudio(card: card, clozeData: clozeData)
                        } label: {
                            Text(String(format: "%.2fx", playbackRate))
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(AppTheme.cardSubtle, in: Capsule())
                        }
                    }

                    if let prompt = clozeData?.0 {
                        Picker("Dictation Mode", selection: $useWordTiles) {
                            Text("Fill Blank").tag(false)
                            Text("Word Tiles").tag(true)
                        }
                        .pickerStyle(.segmented)

                        VStack(spacing: 12) {
                            if useWordTiles {
                                let tokens = prompt.fullSentence.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                                let sortedIndices = tokens.indices.sorted { tokens[$0].lowercased() < tokens[$1].lowercased() }
                                Text(selectedTileIndices.map { tokens[$0] }.joined(separator: " "))
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .padding(8)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))

                                FlowLayout(spacing: 6) {
                                    ForEach(sortedIndices, id: \.self) { idx in
                                        let used = selectedTileIndices.contains(idx)
                                        Button(tokens[idx]) {
                                            guard ownsQuizAction(action), !isSubmitted else { return }
                                            if let pos = selectedTileIndices.firstIndex(of: idx) {
                                                selectedTileIndices.remove(at: pos)
                                            } else {
                                                selectedTileIndices.append(idx)
                                            }
                                            typedAnswer = selectedTileIndices.map { tokens[$0] }.joined(separator: " ")
                                        }
                                        .font(.caption.weight(.semibold))
                                        .buttonStyle(.adaptiveBordered)
                                        .tint(used ? AppTheme.accent : .secondary)
                                    }
                                }
                            } else {
                                FlowLayout(spacing: 4) {
                                    if !prompt.prefix.isEmpty {
                                        Text(prompt.prefix)
                                            .font(.title3.weight(.medium))
                                    }
                                    TextField("____", text: ListeningQuizSkipVisit.answerBinding(
                                        ownsAction: { ownsQuizAction(action) },
                                        isSubmitted: { isSubmitted },
                                        read: { typedAnswer },
                                        write: { typedAnswer = $0 }
                                    ))
                                        .font(.title3.weight(.bold))
                                        .multilineTextAlignment(.center)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(maxWidth: 130)
                                        .disabled(isSubmitted)
                                        .autocorrectionDisabled()
                                        .textInputAutocapitalization(.never)
                                    if !prompt.suffix.isEmpty {
                                        Text(prompt.suffix)
                                            .font(.title3.weight(.medium))
                                    }
                                }

                                SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) { tok in
                                    if ownsQuizAction(action), !isSubmitted { typedAnswer.append(tok) }
                                }
                            }

                            if let translation = prompt.translationTg, !translation.isEmpty {
                                Text(translation)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                        }

                        DisclosureGroup("Why did it sound like that?", isExpanded: $showConnectedNote) {
                            Text("Natural English links words smoothly (consonant-to-vowel linking and unstressed function words like 'a/to/the/of'). Replay at 0.75× to isolate '\(prompt.target)'.")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                                .padding(.top, 4)
                        }
                        .font(.caption.weight(.semibold))
                    } else {
                        Text(card.preview)
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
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
                        Button("I was right") {
                            guard ownsQuizAction(action), isSubmitted, !isCorrect else { return }
                            isCorrect = true
                            recordListeningReview(card: card, knewIt: true)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(isCorrect ? Color.green.opacity(0.12) : Color.red.opacity(0.12))
                .cornerRadius(14)

                Button {
                    guard ownsQuizAction(action), isSubmitted else { return }
                    if currentIndex < cards.count - 1 {
                        currentIndex += 1
                    } else {
                        quizVisit.invalidate()
                        isSessionVisible = false
                        dismiss()
                    }
                } label: {
                    Text(AppLanguage.localized("Next Card"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .tint(isCorrect ? .green : AppTheme.accent)
            } else {
                HStack(spacing: 12) {
                    Button(AppLanguage.localized("Skip")) {
                        skipQuizCard(action)
                    }
                    .buttonStyle(.adaptiveBordered)

                    Button {
                        guard ownsQuizAction(action), !isSubmitted else { return }
                        checkQuizAnswer(card: card, clozeData: clozeData)
                    } label: {
                        Text(AppLanguage.localized("Check Answer"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .tint(AppTheme.accent)
                    .disabled(typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            guard ownsQuizAction(action) else { return }
            playCardAudio(card: card, clozeData: clozeData)
        }
    }

    private func skipQuizCard(_ action: QuizAction) {
        guard ownsQuizAction(action),
              let destination = quizVisit.takeSkip(receipt: action.receipt, index: currentIndex,
                                                   count: cards.count, isSubmitted: isSubmitted) else { return }
        // Revoke old card callbacks before stopping either possible playback route.
        SpeechSpeaker.shared.stop()
        SentenceAudioPlayer.shared.stop()
        typedAnswer = ""
        selectedTileIndices = []
        showConnectedNote = false

        switch destination {
        case let .next(index):
            currentIndex = index
        case .dismiss:
            isSessionVisible = false
            isPlaying = false
            dismiss()
        }
    }

    private func playCardAudio(card: WordCardCandidate, clozeData: (ClozePrompt, [String])?) {
        let targetSentence = clozeData?.0.fullSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToPlay = (targetSentence?.isEmpty == false ? targetSentence! : card.headword)
        let targetLang = (targetSentence?.isEmpty == false) ? settings.studyMode.partner : card.language

        if SentenceAudioPlayer.shared.hasAudio(for: targetLang, text: textToPlay) {
            SentenceAudioPlayer.shared.playSentence(language: targetLang, text: textToPlay, rate: playbackRate)
        } else if SpeechSpeaker.shared.canSpeak(targetLang) {
            let avRate: Float = playbackRate < 0.9 ? 0.38 : (playbackRate > 1.05 ? 0.54 : settings.avSpeechRate)
            SpeechSpeaker.shared.speak(textToPlay, language: targetLang, rate: avRate)
        }
    }

    private func checkQuizAnswer(card: WordCardCandidate, clozeData: (ClozePrompt, [String])?) {
        let userAttempt = typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userAttempt.isEmpty else { return }

        let match: Bool
        if useWordTiles, let full = clozeData?.0.fullSentence {
            match = DiagnosticAnswerGrader.gradeBlank(userAttempt, accepted: [full], typoTolerance: true)
        } else {
            let acceptedList = (clozeData?.1 ?? []) + (clozeData.map { [$0.0.target] } ?? [card.headword])
            match = DiagnosticAnswerGrader.gradeBlank(userAttempt, accepted: acceptedList, typoTolerance: true)
        }
        isCorrect = match
        isSubmitted = true
        recordListeningReview(card: card, knewIt: match)
        if !match {
            settings.recordErrorEvent(
                context: modelContext,
                category: "listening:\(settings.studyMode.partner.rawValue)",
                source: "listening_quiz",
                itemId: "\(card.entryId)",
                sessionId: listeningSessionId,
                expectedText: clozeData?.0.target ?? card.headword,
                actualText: userAttempt
            )
        }
    }

    private func recordListeningReview(card: WordCardCandidate, knewIt: Bool) {
        settings.recordAmbientReview(
            entryId: card.entryId,
            lang: card.language.rawValue,
            headword: card.headword,
            preview: card.preview,
            knewIt: knewIt,
            skill: .listening,
            context: modelContext
        )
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
