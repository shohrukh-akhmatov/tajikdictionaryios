import AVFoundation
import Combine
import Foundation
import MediaPlayer
import Observation
import SwiftData
import SwiftUI
import UIKit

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
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase

    @State private var visit = ListeningVisitFence()
    @State private var audio = ListeningOwnedAudio()
    @State private var remote = ListeningRemoteControls()

    @State private var selectedTab: ListeningModeTab = .handsFree
    @State private var cards: [WordCardCandidate] = []
    @State private var isLoading = true
    @State private var currentIndex = 0
    // Review intent is separate from a confirmed active native clip.
    @State private var isPlaying = true
    @State private var audioStatus: ListeningClipFence.Stage = .idle
    @State private var quizAudioCompletedProof: ListeningPromptEvidence?
    @State private var thinkingTask: Task<Void, Never>?
    @State private var loadFailed = false
    @State private var slowMode = false
    @State private var showMeaning = false

    // Quiz mode state
    @State private var inputGeneration = UUID()
    @State private var typedAnswer = ""
    @State private var isSubmitted = false
    @State private var isCorrect = false
    @State private var playbackRate: Float = 1.0
    @State private var showConnectedNote = false
    @State private var useWordTiles = false
    @State private var selectedTileIndices: [Int] = []
    @State private var gradedLocally = false

    private var observedIdentity: ListeningVisitIdentity? {
        guard let repository, let mountedOrigin,
              let origin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              mountedOrigin.profileID.utf8.elementsEqual(origin.owner.profileID.utf8),
              settings.activeProfileId.utf8.elementsEqual(origin.owner.profileID.utf8) else { return nil }
        return .init(origin: origin, repositoryID: ObjectIdentifier(repository))
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var currentStep: ListeningVisitFence.Step? { visit.step }

    private func allows(_ step: ListeningVisitFence.Step?) -> Bool {
        visit.allows(step, observed: observedIdentity, foreground: foreground)
    }

    private var currentCard: WordCardCandidate? {
        guard allows(currentStep), cards.indices.contains(currentIndex) else { return nil }
        return cards[currentIndex]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                let renderedStep = currentStep
                Picker("Listening Mode", selection: Binding(
                    get: { selectedTab },
                    set: { next in
                        guard !isLoading, allows(renderedStep), next != selectedTab else { return }
                        stopCurrentAudio()
                        visit.advance()
                        selectedTab = next
                        if next == .fillInBlank { isPlaying = false }
                        resetQuiz()
                        updateNowPlaying()
                    }
                )) {
                    ForEach(ListeningModeTab.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isLoading || !allows(renderedStep))

                if !allows(renderedStep) {
                    ContentUnavailableView(AppLanguage.localized("Saved data unavailable"), systemImage: "headphones")
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if loadFailed {
                    ContentUnavailableView(AppLanguage.localized("Could not load this practice round"), systemImage: "headphones")
                } else if let card = currentCard {
                    if selectedTab == .fillInBlank {
                        if settings.plusActive {
                            fillInBlankQuizView(card: card)
                        } else {
                            StudyUpgrade("Unlock dictation and word tiles. Hands-free listening stays free.")
                        }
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
                        retireVisit()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            guard visit.step == nil else { return }
            guard let step = visit.begin(observed: observedIdentity, foreground: foreground) else {
                isLoading = false
                return
            }
            isLoading = true
            registerRemoteCommands(for: step.visitID)
        }
        .task(id: visit.step?.visitID) { [renderedStep = currentStep] in
            guard let step = renderedStep, allows(step), let repository else { return }
            do {
                let loaded = try await repository.learningCandidates(mode: step.identity.origin.mode, limit: 25)
                guard !Task.isCancelled, allows(step) else { return }
                cards = loaded
                loadFailed = false
            } catch {
                guard !Task.isCancelled, allows(step) else { return }
                cards = []
                loadFailed = true
            }
            isLoading = false
            visit.advance()
            updateNowPlaying()
        }
        .task(id: visit.step?.generation) { [renderedStep = currentStep] in
            guard !isLoading, let step = renderedStep, allows(step), let card = currentCard else { return }
            if selectedTab == .fillInBlank {
                guard settings.plusActive else { return }
                let clozeData = WordGameEngine.clozePromptAndAnswers(for: card, studyMode: step.identity.origin.mode)
                playCardAudio(card: card, clozeData: clozeData, step: step)
                return
            }
            guard isPlaying else { return }
            startHandsFree(card: card, step: step)
        }
        .onChange(of: observedIdentity) { _, _ in
            if !allows(currentStep) { retireVisit() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireVisit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireVisit()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            guard allows(currentStep), audioStatus == .playing || audioStatus == .preparing else { return }
            stopCurrentAudio()
            isPlaying = false
            audioStatus = .unavailable
            updateNowPlaying()
        }
        .onChange(of: settings.plusActive) { _, _ in
            guard selectedTab == .fillInBlank, allows(currentStep) else { return }
            stopCurrentAudio()
            visit.advance()
            resetQuiz()
        }
        .onDisappear { retireVisit() }
    }

    private func retireVisit() {
        guard visit.retire() else { return }
        isPlaying = false
        stopCurrentAudio()
        remote.retire()
        cards = []
        isLoading = false
        currentIndex = 0
        showMeaning = false
        resetQuiz()
    }

    private func resetQuiz() {
        inputGeneration = UUID()
        typedAnswer = ""
        isSubmitted = false
        isCorrect = false
        gradedLocally = false
        quizAudioCompletedProof = nil
        showConnectedNote = false
        selectedTileIndices = []
    }

    private func changeIndex(to index: Int, step: ListeningVisitFence.Step?) {
        guard allows(step), cards.indices.contains(index), index != currentIndex else { return }
        stopCurrentAudio()
        visit.advance()
        currentIndex = index
        showMeaning = false
        resetQuiz()
        updateNowPlaying()
    }

    private func setPlaying(_ playing: Bool, step: ListeningVisitFence.Step?) {
        guard allows(step), selectedTab == .handsFree, playing != isPlaying else { return }
        stopCurrentAudio()
        visit.advance()
        isPlaying = playing
        updateNowPlaying()
    }

    // MARK: - Hands Free View

    @ViewBuilder
    private func handsFreeListeningView(card: WordCardCandidate) -> some View {
        let step = currentStep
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
                    }
                    if audioStatus == .unavailable || audioStatus == .preparing || !showMeaning {
                        Text(audioStatus == .unavailable
                             ? AppLanguage.localized("Listening audio unavailable")
                             : audioStatus == .preparing
                               ? AppLanguage.localized("Preparing listening audio…")
                               : audioStatus == .playing
                                 ? AppLanguage.localized("Listen")
                                 : audioStatus == .completed
                                   ? AppLanguage.localized("Think for 3 seconds…")
                                   : AppLanguage.localized("Resume review"))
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

            Toggle(AppLanguage.localized("Slow 0.65×"), isOn: Binding(
                get: { slowMode },
                set: { value in
                    guard allows(step), value != slowMode else { return }
                    stopCurrentAudio()
                    visit.advance()
                    slowMode = value
                    updateNowPlaying()
                }
            ))
                .toggleStyle(.button)

            HStack(spacing: 32) {
                Button {
                    changeIndex(to: currentIndex - 1, step: step)
                } label: {
                    Image(systemName: "backward.end.fill").font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(AppLanguage.localized("Previous card")))
                .disabled(currentIndex == 0)

                Button {
                    setPlaying(!isPlaying, step: step)
                } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(AppTheme.accent)
                }
                .accessibilityLabel(Text(AppLanguage.localized(isPlaying ? "Pause review" : "Resume review")))

                Button {
                    changeIndex(to: currentIndex + 1, step: step)
                } label: {
                    Image(systemName: "forward.end.fill").font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(AppLanguage.localized("Next card")))
                .disabled(currentIndex >= cards.count - 1)
            }
        }
    }

    // MARK: - Fill In Blank Quiz View

    @ViewBuilder
    private func fillInBlankQuizView(card: WordCardCandidate) -> some View {
        let step = currentStep
        let clozeData = step.map { $0.identity.origin.mode }.flatMap {
            WordGameEngine.clozePromptAndAnswers(for: card, studyMode: $0)
        }
        let renderedPrompt = promptEvidence(card: card, clozeData: clozeData, step: step)
        let renderedInput = renderedPrompt.map {
            ListeningInputStamp(generation: inputGeneration, usesTiles: useWordTiles, prompt: $0)
        }
        let renderedDraft = renderedInput.map {
            ListeningQuizDraft(input: $0, answer: Array(typedAnswer.utf8), tileIndices: selectedTileIndices)
        }

        VStack(spacing: 20) {
            ProgressView(value: Double(currentIndex + 1), total: Double(max(1, cards.count)))
                .tint(AppTheme.accent)

            Spacer()

            AppCard(cornerRadius: 24) {
                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        Button {
                            playCardAudio(card: card, clozeData: clozeData, step: step)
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
                        .accessibilityLabel(Text(AppLanguage.localized("Play audio")))

                        Button {
                            guard allows(step) else { return }
                            playbackRate = playbackRate == 1.0 ? 0.75 : (playbackRate == 0.75 ? 1.15 : 1.0)
                            playCardAudio(card: card, clozeData: clozeData, step: step)
                        } label: {
                            Text(String(format: "%.2fx", playbackRate))
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(AppTheme.cardSubtle, in: Capsule())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(AppLanguage.localized("Change playback speed")))
                        .accessibilityValue(Text(verbatim: String(format: "%.2fx", playbackRate)))
                    }

                    if audioStatus == .unavailable {
                        Text(AppLanguage.localized("Listening audio unavailable"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else if audioStatus == .preparing {
                        Text(AppLanguage.localized("Preparing listening audio…"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    if let prompt = clozeData?.0 {
                        Picker("Dictation Mode", selection: Binding(
                            get: { useWordTiles },
                            set: { next in
                                guard allowsInput(renderedInput), next != useWordTiles else { return }
                                inputGeneration = UUID()
                                useWordTiles = next
                                typedAnswer = ""
                                selectedTileIndices = []
                            }
                        )) {
                            Text("Fill Blank").tag(false)
                            Text("Word Tiles").tag(true)
                        }
                        .pickerStyle(.segmented)

                        VStack(spacing: 12) {
                            if useWordTiles {
                                let tokens = prompt.fullSentence.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                                let sortedIndices = tokens.indices.sorted { tokens[$0].lowercased() < tokens[$1].lowercased() }
                                Text(selectedTileIndices.compactMap { tokens.indices.contains($0) ? tokens[$0] : nil }.joined(separator: " "))
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .padding(8)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))

                                FlowLayout(spacing: 6) {
                                    ForEach(sortedIndices, id: \.self) { idx in
                                        let used = selectedTileIndices.contains(idx)
                                        Button(tokens[idx]) {
                                            guard allowsInput(renderedInput), renderedInput?.usesTiles == true,
                                                  tokens.indices.contains(idx),
                                                  selectedTileIndices.allSatisfy({ tokens.indices.contains($0) }) else { return }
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
                                    TextField("____", text: Binding(
                                        get: { typedAnswer },
                                        set: { value in
                                            guard allowsInput(renderedInput), renderedInput?.usesTiles == false else { return }
                                            typedAnswer = value
                                        }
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

                                SpecialCharKeyboardBar(targetLanguage: step?.identity.origin.mode.partner ?? settings.studyMode.partner) { tok in
                                    if allowsInput(renderedInput), renderedInput?.usesTiles == false { typedAnswer.append(tok) }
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
                    if gradedLocally {
                        HStack {
                            Image(systemName: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(isCorrect ? .green : .red)
                            Text(isCorrect ? AppLanguage.localized("Correct!") : AppLanguage.localized("Incorrect"))
                                .font(.headline)
                                .foregroundStyle(isCorrect ? .green : .red)
                        }
                        Text(AppLanguage.localized("Local listening feedback. No progress saved."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    if !isCorrect, let target = clozeData?.0.target {
                        Text("\(AppLanguage.localized("Answer")): \(target)")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(gradedLocally ? (isCorrect ? Color.green.opacity(0.12) : Color.red.opacity(0.12)) : AppTheme.cardSubtle)
                .cornerRadius(14)

                Button {
                    guard allows(step) else { return }
                    if currentIndex < cards.count - 1 {
                        changeIndex(to: currentIndex + 1, step: step)
                    } else {
                        retireVisit()
                        dismiss()
                    }
                } label: {
                    Text(AppLanguage.localized("Next Card"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .tint(gradedLocally && isCorrect ? .green : AppTheme.accent)
            } else {
                HStack(spacing: 12) {
                    Button("Skip") {
                        guard allowsInput(renderedInput) else { return }
                        inputGeneration = UUID()
                        stopCurrentAudio()
                        isCorrect = false
                        gradedLocally = false
                        isSubmitted = true
                    }
                    .buttonStyle(.adaptiveBordered)

                    Button {
                        checkQuizAnswer(card: card, clozeData: clozeData, step: step, draft: renderedDraft)
                    } label: {
                        Text(AppLanguage.localized("Check Answer"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .tint(AppTheme.accent)
                    .disabled(quizAudioCompletedProof == nil || quizAudioCompletedProof != promptEvidence(card: card, clozeData: clozeData, step: step) || typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }

    }

    private func stopCurrentAudio() {
        thinkingTask?.cancel()
        thinkingTask = nil
        audio.stop()
        audioStatus = .idle
        quizAudioCompletedProof = nil
    }

    private func startHandsFree(card: WordCardCandidate, step: ListeningVisitFence.Step) {
        guard allows(step), isPlaying, selectedTab == .handsFree else { return }
        stopCurrentAudio()
        showMeaning = false
        let speechRate: Float = slowMode ? 0.35 : AVSpeechUtteranceDefaultSpeechRate
        let bundledRate: Float = slowMode ? 0.65 : 1.0
        let partner = step.identity.origin.mode.translationTarget(for: card.language)
        let authorized: @MainActor () -> Bool = {
            allows(step) && isPlaying && selectedTab == .handsFree
        }
        audio.play(text: card.headword, language: card.language, speechRate: speechRate,
                   bundledRate: bundledRate, authorized: authorized) { state in
            guard authorized() else { return }
            audioStatus = state
            updateNowPlaying()
            if state == .unavailable {
                isPlaying = false
                updateNowPlaying()
            } else if state == .completed {
                // This recall pause begins only after native completion.
                thinkingTask = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    guard !Task.isCancelled, authorized(), audioStatus == .completed else { return }
                    showMeaning = true
                    audio.play(text: card.preview, language: partner, speechRate: speechRate,
                               bundledRate: bundledRate, authorized: authorized) { state in
                        guard authorized() else { return }
                        audioStatus = state
                        updateNowPlaying()
                        if state == .unavailable {
                            isPlaying = false
                            updateNowPlaying()
                        } else if state == .completed {
                            if currentIndex < cards.count - 1 {
                                changeIndex(to: currentIndex + 1, step: step)
                            } else {
                                setPlaying(false, step: step)
                            }
                        }
                    }
                }
            }
        }
    }

    private func promptEvidence(card: WordCardCandidate, clozeData: (ClozePrompt, [String])?,
                                step: ListeningVisitFence.Step?) -> ListeningPromptEvidence? {
        guard let step else { return nil }
        let sentence = clozeData?.0.fullSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = sentence.flatMap { $0.isEmpty ? nil : $0 } ?? card.headword
        let language = sentence?.isEmpty == false ? step.identity.origin.mode.partner : card.language
        return .init(step: step, entryID: card.entryId, language: language,
                     prompt: Array(text.utf8), target: Array((clozeData?.0.target ?? card.headword).utf8),
                     answers: (clozeData?.1 ?? []).map { Array($0.utf8) })
    }

    private func playCardAudio(card: WordCardCandidate, clozeData: (ClozePrompt, [String])?,
                               step: ListeningVisitFence.Step?) {
        guard let step, allows(step), selectedTab == .fillInBlank, settings.plusActive,
              let proof = promptEvidence(card: card, clozeData: clozeData, step: step) else { return }
        stopCurrentAudio()
        let sentence = clozeData?.0.fullSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToPlay = sentence.flatMap { $0.isEmpty ? nil : $0 } ?? card.headword
        let targetLang = sentence?.isEmpty == false ? step.identity.origin.mode.partner : card.language
        let avRate: Float = playbackRate < 0.9 ? 0.38 : (playbackRate > 1.05 ? 0.54 : settings.avSpeechRate)
        let authorized: @MainActor () -> Bool = {
            allows(step) && selectedTab == .fillInBlank && settings.plusActive
        }
        audio.play(text: textToPlay, language: targetLang, speechRate: avRate,
                   bundledRate: playbackRate, authorized: authorized) { state in
            guard authorized() else { return }
            audioStatus = state
            quizAudioCompletedProof = state == .completed ? proof : nil
        }
    }

    private func allowsInput(_ rendered: ListeningInputStamp?) -> Bool {
        guard let rendered, allows(rendered.prompt.step), selectedTab == .fillInBlank,
              settings.plusActive, !isSubmitted, let card = currentCard else { return false }
        let clozeData = WordGameEngine.clozePromptAndAnswers(for: card, studyMode: rendered.prompt.step.identity.origin.mode)
        guard let currentPrompt = promptEvidence(card: card, clozeData: clozeData, step: currentStep) else { return false }
        return rendered.matches(generation: inputGeneration, usesTiles: useWordTiles, prompt: currentPrompt)
    }

    private func checkQuizAnswer(card: WordCardCandidate, clozeData: (ClozePrompt, [String])?,
                                 step: ListeningVisitFence.Step?, draft: ListeningQuizDraft?) {
        guard let step, let draft, allowsInput(draft.input),
              let proof = promptEvidence(card: card, clozeData: clozeData, step: step),
              draft.input.prompt == proof, quizAudioCompletedProof == proof, audioStatus == .completed,
              draft.matches(answer: typedAnswer, tileIndices: selectedTileIndices) else { return }
        let userAttempt = String(decoding: draft.answer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userAttempt.isEmpty else { return }
        if draft.input.usesTiles {
            guard let full = clozeData?.0.fullSentence else { return }
            let tokens = full.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard draft.tileIndices.allSatisfy({ tokens.indices.contains($0) }),
                  Set(draft.tileIndices).count == draft.tileIndices.count,
                  draft.answer == Array(draft.tileIndices.map { tokens[$0] }.joined(separator: " ").utf8) else { return }
            isCorrect = DiagnosticAnswerGrader.gradeBlank(userAttempt, accepted: [full], typoTolerance: true)
        } else {
            let accepted = (clozeData?.1 ?? []) + (clozeData.map { [$0.0.target] } ?? [card.headword])
            isCorrect = DiagnosticAnswerGrader.gradeBlank(userAttempt, accepted: accepted, typoTolerance: true)
        }
        // Local feedback only. The legacy ambient writer resolves a mutable
        // numeric ID and swallows save errors, so it cannot prove a durable
        // grade for this mounted learner. Do not write progress or error logs
        // until a qualified, acknowledged listening writer exists.
        inputGeneration = UUID()
        gradedLocally = true
        isSubmitted = true
    }

    // MARK: - Lock screen / Bluetooth / headset controls

    private func updateNowPlaying() {
        guard let step = currentStep, allows(step), currentCard != nil,
              selectedTab == .handsFree else {
            remote.clearMetadata()
            return
        }
        remote.publish(visitID: step.visitID, generation: step.generation, playing: audioStatus == .playing)
    }

    private func registerRemoteCommands(for visitID: UUID) {
        remote.install(visitID: visitID) { command, generation in
            guard let step = currentStep, step.visitID == visitID, step.generation == generation,
                  allows(step), selectedTab == .handsFree, currentCard != nil else { return }
            switch command {
            case .play: setPlaying(true, step: step)
            case .pause: setPlaying(false, step: step)
            case .toggle: setPlaying(!isPlaying, step: step)
            case .next: changeIndex(to: currentIndex + 1, step: step)
            case .previous: changeIndex(to: currentIndex - 1, step: step)
            }
        }
    }
}

/// The exact registered learner, store, study-mode generation and repository.
struct ListeningVisitIdentity: Equatable {
    let origin: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.repositoryID == rhs.repositoryID && lhs.origin == rhs.origin
            && lhs.origin.owner.profileID.utf8.elementsEqual(rhs.origin.owner.profileID.utf8)
    }
}

/// One mounted Listening presentation. Retired instances never bind again,
/// including the same learner after A -> B -> A or scene reactivation.
@MainActor
@Observable
final class ListeningVisitFence {
    struct Step: Equatable {
        let visitID: UUID
        let generation: UUID
        let identity: ListeningVisitIdentity
    }

    private(set) var step: Step?
    private var closed = false

    func begin(observed: ListeningVisitIdentity?, foreground: Bool) -> Step? {
        guard !closed, step == nil, foreground, let observed else { return nil }
        let admitted = Step(visitID: UUID(), generation: UUID(), identity: observed)
        step = admitted
        return admitted
    }

    func allows(_ candidate: Step?, observed: ListeningVisitIdentity?, foreground: Bool) -> Bool {
        guard !closed, foreground, let candidate, let step, let observed else { return false }
        return candidate == step && step.identity == observed
    }

    func advance() {
        guard !closed, let step else { return }
        self.step = Step(visitID: step.visitID, generation: UUID(), identity: step.identity)
    }

    @discardableResult
    func retire() -> Bool {
        guard !closed else { return false }
        closed = true
        step = nil
        return true
    }
}

/// Exact prompt bytes and answer set, not just a recycled card or visit ID.
struct ListeningPromptEvidence: Equatable {
    let step: ListeningVisitFence.Step
    let entryID: Int64
    let language: Language
    let prompt: [UInt8]
    let target: [UInt8]
    let answers: [[UInt8]]
}

/// Input controls are tied to the exact rendered mode and current prompt,
/// independently of the audio receipt (the same sentence can use either UI).
struct ListeningInputStamp: Equatable {
    let generation: UUID
    let usesTiles: Bool
    let prompt: ListeningPromptEvidence

    func matches(generation: UUID, usesTiles: Bool, prompt: ListeningPromptEvidence) -> Bool {
        self.generation == generation && self.usesTiles == usesTiles && self.prompt == prompt
    }
}

struct ListeningQuizDraft: Equatable {
    let input: ListeningInputStamp
    let answer: [UInt8]
    let tileIndices: [Int]

    func matches(answer: String, tileIndices: [Int]) -> Bool {
        self.answer == Array(answer.utf8) && self.tileIndices == tileIndices
    }
}

/// Exact operation state; only an observed start followed by the same
/// clip's successful completion can produce a local completion receipt.
struct ListeningClipFence {
    enum Stage: Equatable { case idle, preparing, playing, completed, unavailable }
    private(set) var token: UUID?
    private(set) var stage: Stage = .idle
    private var source: UUID?

    mutating func begin() -> UUID {
        let next = UUID()
        token = next
        source = nil
        stage = .preparing
        return next
    }

    func active(_ candidate: UUID) -> Bool {
        token == candidate && (stage == .preparing || stage == .playing)
    }

    mutating func bindSource(_ candidate: UUID) -> UUID? {
        guard active(candidate), stage == .preparing else { return nil }
        let next = UUID()
        source = next
        return next
    }

    func acceptsSource(_ candidate: UUID, source: UUID) -> Bool {
        active(candidate) && self.source == source
    }

    mutating func started(_ candidate: UUID) -> Bool {
        guard active(candidate), stage == .preparing else { return false }
        stage = .playing
        return true
    }

    mutating func finished(_ candidate: UUID, successfully: Bool) -> Stage? {
        guard active(candidate) else { return nil }
        stage = successfully && stage == .playing ? .completed : .unavailable
        return stage
    }

    mutating func invalidate() {
        token = nil
        source = nil
        stage = .idle
    }
}

/// Route-private players and exact native object receipts. No fixed-delay
/// advancement, no shared-speaker teardown, no external voice fallback.
nonisolated private final class ListeningNativeCallback: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    enum Event: Sendable { case started, completed, failed }
    let token: UUID
    let source: UUID
    private let report: @Sendable (UUID, UUID, Event) -> Void

    init(token: UUID, source: UUID, report: @escaping @Sendable (UUID, UUID, Event) -> Void) {
        self.token = token
        self.source = source
        self.report = report
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        report(token, source, flag ? .completed : .failed)
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        report(token, source, .failed)
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        report(token, source, .started)
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(token, source, .completed)
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(token, source, .failed)
    }
}

@MainActor
private final class ListeningOwnedAudio {
    private var synthesizer: AVSpeechSynthesizer?
    private var player: AVAudioPlayer?
    private var nativeDelegate: ListeningNativeCallback?
    private var fence = ListeningClipFence()
    private var watchdog: Task<Void, Never>?
    private var authorized: (@MainActor () -> Bool)?
    private var update: (@MainActor (ListeningClipFence.Stage) -> Void)?

    func stop() {
        fence.invalidate() // invalidate before stop can invoke a delegate
        releaseCurrent()
    }

    private func releaseCurrent() {
        watchdog?.cancel()
        watchdog = nil
        authorized = nil
        update = nil
        let old = player
        player = nil
        old?.delegate = nil
        old?.stop()
        let oldSpeech = synthesizer
        synthesizer = nil
        oldSpeech?.delegate = nil
        if oldSpeech?.isSpeaking == true { oldSpeech?.stopSpeaking(at: .immediate) }
        nativeDelegate = nil
    }

    private func admitted(_ token: UUID) -> Bool {
        fence.active(token) && authorized?() == true
    }

    private func markStarted(_ token: UUID) {
        guard admitted(token), fence.started(token) else { return }
        update?(.playing)
    }

    private func finish(_ token: UUID, successfully: Bool) {
        guard fence.active(token) else { return }
        guard admitted(token) else { stop(); return }
        guard let state = fence.finished(token, successfully: successfully) else { return }
        // Release first: a synchronous successor must not be stopped by
        // cleanup of this completed exact clip.
        let report = update
        releaseCurrent()
        report?(state)
    }

    private func bindNative(_ token: UUID) -> ListeningNativeCallback? {
        guard let source = fence.bindSource(token) else { return nil }
        let bridge = ListeningNativeCallback(token: token, source: source) { [weak self] token, source, event in
            Task { @MainActor [weak self] in
                guard let self, self.fence.acceptsSource(token, source: source) else { return }
                switch event {
                case .started:
                    if self.admitted(token) { self.markStarted(token) } else { self.stop() }
                case .completed: self.finish(token, successfully: true)
                case .failed: self.finish(token, successfully: false)
                }
            }
        }
        nativeDelegate = bridge
        return bridge
    }

    func play(text: String, language: Language, speechRate: Float, bundledRate: Float,
              authorized: @escaping @MainActor () -> Bool,
              update: @escaping @MainActor (ListeningClipFence.Stage) -> Void) {
        guard authorized() else { return }
        stop()
        let token = fence.begin()
        self.authorized = authorized
        self.update = update
        update(.preparing)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard admitted(token), !trimmed.isEmpty else { finish(token, successfully: false); return }
        let asset = PrebundledAudioCatalog.shared.audioAsset(for: language, text: trimmed)
        let url = asset.flatMap { Self.assetURL($0) }
        let voice = Self.localVoice(language)
        guard url != nil || voice != nil else { finish(token, successfully: false); return }

        // Only a failure deadline, never a success timer.
        watchdog = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(token, successfully: false)
        }
        AudioSessionCoordinator.shared.activate(
            category: .playback,
            mode: .spokenAudio,
            options: [.mixWithOthers, .duckOthers]
        ) { [weak self] error in
            guard let self, self.fence.active(token) else { return }
            guard self.admitted(token), error == nil else {
                self.finish(token, successfully: false)
                return
            }
            if let url, let prepared = try? AVAudioPlayer(contentsOf: url), let bridge = self.bindNative(token) {
                prepared.enableRate = true
                prepared.rate = max(0.5, min(2.0, bundledRate))
                prepared.delegate = bridge
                self.player = prepared
                if prepared.prepareToPlay(), self.admitted(token), prepared.play(), prepared.isPlaying {
                    self.markStarted(token)
                    return
                }
                prepared.delegate = nil
                prepared.stop()
                self.player = nil
            }
            guard let voice, self.admitted(token), let bridge = self.bindNative(token) else {
                self.finish(token, successfully: false); return
            }
            let synthesizer = AVSpeechSynthesizer()
            synthesizer.delegate = bridge
            self.synthesizer = synthesizer
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = voice
            utterance.rate = speechRate
            // Only this per-native-source delegate didStart acknowledges.
            synthesizer.speak(utterance)
        }
    }

    private static func assetURL(_ asset: String) -> URL? {
        let clean = asset.hasPrefix("audio/") ? String(asset.dropFirst(6)) : asset
        let path = clean as NSString
        let dir = path.deletingLastPathComponent
        let name = (path.lastPathComponent as NSString).deletingPathExtension
        let ext = path.pathExtension.isEmpty ? "mp3" : path.pathExtension
        let subdir = dir.isEmpty ? "audio" : "audio/\(dir)"
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdir)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "audio")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }

    private static func localVoice(_ language: Language) -> AVSpeechSynthesisVoice? {
        let identifier: String
        switch language {
        case .english: identifier = "en-us"
        case .russian: identifier = "ru-ru"
        case .tajik: identifier = "tg-tj"
        case .uzbek: identifier = "uz-uz"
        }
        return AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.replacingOccurrences(of: "_", with: "-").lowercased() == identifier
                && $0.quality == .default && $0.voiceTraits.isEmpty
        }.min { $0.identifier < $1.identifier }
    }
}

/// Remote queue admission is narrow and thread safe. The queued MainActor
/// action must still check the exact live visit, scene, owner and current tab.
final class ListeningRemoteCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var visitID: UUID?
    private var currentGeneration: UUID?

    func install(_ id: UUID, generation: UUID) {
        lock.lock()
        defer { lock.unlock() }
        visitID = id
        currentGeneration = generation
    }

    func generation(for id: UUID) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        return visitID == id ? currentGeneration : nil
    }

    func owns(_ id: UUID, generation: UUID) -> Bool {
        self.generation(for: id) == generation
    }

    func retire(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if visitID == id {
            visitID = nil
            currentGeneration = nil
        }
    }
}

enum ListeningNeutralNowPlaying {
    static func payload(marker: String, title: String, brand: String, playing: Bool) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: brand,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyExternalContentIdentifier: marker,
        ]
    }
}

@MainActor
private final class ListeningRemoteControls {
    enum Command: Sendable { case play, pause, toggle, next, previous }

    private var visitID: UUID?
    private var handles: [(MPRemoteCommand, Any)] = []
    private var handler: (@MainActor (Command, UUID) -> Void)?
    private let callbackGate = ListeningRemoteCallbackGate()

    private func marker(_ id: UUID) -> String { "jahon.listening.\(id.uuidString)" }

    func install(visitID: UUID, handler: @escaping @MainActor (Command, UUID) -> Void) {
        retire()
        self.visitID = visitID
        self.handler = handler
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, Command)] = [
            (center.playCommand, .play), (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .toggle), (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous),
        ]
        let gate = callbackGate
        for (remote, command) in commands {
            remote.isEnabled = true
            let handle = remote.addTarget { [weak self] _ in
                guard let generation = gate.generation(for: visitID) else { return .commandFailed }
                Task { @MainActor [weak self] in
                    guard gate.owns(visitID, generation: generation), let self, self.visitID == visitID else { return }
                    self.handler?(command, generation)
                }
                return .success
            }
            handles.append((remote, handle))
        }
    }

    func publish(visitID: UUID, generation: UUID, playing: Bool) {
        guard self.visitID == visitID else { return }
        callbackGate.install(visitID, generation: generation)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = ListeningNeutralNowPlaying.payload(
            marker: marker(visitID), title: AppLanguage.localized("Listening Practice"),
            brand: BrandConfig.appDisplayName, playing: playing
        )
    }

    func clearMetadata() {
        guard let visitID else { return }
        callbackGate.retire(visitID)
        let center = MPNowPlayingInfoCenter.default()
        if center.nowPlayingInfo?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String == marker(visitID) {
            center.nowPlayingInfo = nil
        }
    }

    func retire() {
        guard let visitID else { return }
        callbackGate.retire(visitID)
        for (remote, handle) in handles { remote.removeTarget(handle) }
        handles.removeAll()
        clearMetadata()
        handler = nil
        self.visitID = nil
    }
}
