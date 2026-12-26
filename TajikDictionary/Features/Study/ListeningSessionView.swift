import AVFoundation
import Combine
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

enum ListeningModeTab: Int, CaseIterable, Identifiable {
    case manual = 0
    case fillInBlank = 1

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .manual: return AppLanguage.localized("Listen")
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
    @State private var recovery = ListeningRouteRecoveryFence()
    @State private var applicationActive = false
    @State private var audio = ListeningOwnedAudio()
    @State private var selectedTab: ListeningModeTab

    init(initialMode: ListeningModeTab = .manual) {
        _selectedTab = State(initialValue: initialMode)
    }
    @State private var cards: [WordCardCandidate] = []
    @State private var isLoading = true
    @State private var currentIndex = 0
    @State private var audioStatus: ListeningClipFence.Stage = .idle
    @State private var quizAudioCompletedProof: ListeningPromptEvidence?
    @State private var loadFailed = false
    @State private var slowMode = false

    // Quiz mode state
    @State private var inputGeneration = UUID()
    @State private var keyboardFocusPulse: UUID?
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
              settings.activeProfileId.utf8.elementsEqual(origin.owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(origin.owner) else { return nil }
        return .init(origin: origin, repositoryID: ObjectIdentifier(repository))
    }

    private var foreground: Bool {
        scenePhase == .active && applicationActive && UIApplication.shared.applicationState == .active
    }

    private var currentStep: ListeningVisitFence.Step? { visit.step }

    private func allows(_ step: ListeningVisitFence.Step?) -> Bool {
        recovery.admits(observedIdentity) &&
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
                Picker(AppLanguage.localized("Listening Mode"), selection: Binding(
                    get: { selectedTab },
                    set: { next in
                        guard !isLoading, !loadFailed, !cards.isEmpty,
                              allows(renderedStep), next != selectedTab,
                              next == .manual || settings.plusActive || StudyPlanOfferPolicy.offersEnabled else { return }
                        stopCurrentAudio()
                        visit.advance()
                        selectedTab = next
                        resetQuiz()
                    }
                )) {
                    ForEach(ListeningModeTab.allCases.filter { $0 == .manual || $0 == selectedTab || settings.plusActive || StudyPlanOfferPolicy.offersEnabled }) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isLoading || loadFailed || cards.isEmpty || !allows(renderedStep))

                if !allows(renderedStep) {
                    unavailableListening(AppLanguage.localized("Saved data unavailable"))
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if loadFailed {
                    unavailableListening(AppLanguage.localized("Could not load this practice round"))
                } else if let card = currentCard {
                    if selectedTab == .fillInBlank {
                        if settings.plusActive {
                            fillInBlankQuizView(card: card)
                        } else {
                            StudyUpgrade("Unlock sentence dictation and listening drills.")
                        }
                    } else {
                        manualListeningView(card: card)
                    }
                } else {
                    unavailableListening(AppLanguage.localized("No words ready"))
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
            applicationActive = UIApplication.shared.applicationState == .active
            guard !recovery.hasMounted else { return }
            guard recovery.mount(observedIdentity) else { isLoading = false; return }
            guard visit.begin(observed: observedIdentity, foreground: foreground) != nil else {
                isLoading = false
                recovery.markUnavailable(observedIdentity)
                return
            }
            isLoading = true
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
            if loadFailed || cards.isEmpty { recovery.markUnavailable(observedIdentity) }
            // Loading or advancing a card never starts audio. Every clip
            // needs an explicit foreground tap in the currently mounted step.
            visit.advance()
        }
        .onChange(of: observedIdentity) { _, owner in
            guard recovery.hasMounted else { return }
            if !recovery.observe(owner) { retireVisit() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireVisit(recoverable: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            applicationActive = false
            retireVisit(recoverable: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            applicationActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            guard allows(currentStep), audioStatus == .playing || audioStatus == .preparing else { return }
            stopCurrentAudio()
            audioStatus = .unavailable
        }
        .onChange(of: settings.plusActive) { _, _ in
            guard selectedTab == .fillInBlank, allows(currentStep),
                  visit.advanceForEntitlementChange(isLoading: isLoading) else { return }
            stopCurrentAudio()
            resetQuiz()
        }
        .onDisappear { retireVisit() }
    }

    private func retireVisit(recoverable: Bool = false) {
        if recoverable {
            guard recovery.hasMounted else { return }
            recovery.markUnavailable(observedIdentity)
        } else {
            recovery.close()
        }
        guard visit.retire() else { return }
        stopCurrentAudio()
        cards = []
        isLoading = false
        currentIndex = 0
        resetQuiz()
    }

    private func unavailableListening(_ message: String) -> some View {
        let renderedTicket = recovery.ticket
        let renderedTab = selectedTab
        return VStack(spacing: 12) {
            ContentUnavailableView(message, systemImage: "headphones")
            if let renderedTicket, foreground, recovery.admits(observedIdentity), !isLoading {
                Button(AppLanguage.localized("Retry")) {
                    reopenListening(ticket: renderedTicket, tab: renderedTab)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
        }
    }

    private func reopenListening(ticket: UUID, tab: ListeningModeTab) {
        guard !isLoading, selectedTab == tab,
              recovery.consume(ticket, observed: observedIdentity, foreground: foreground) else { return }
        // Retire the old instance; never allow it to bind again. Clear all
        // local quiz/audio state before creating a new foreground visit.
        _ = visit.retire()
        stopCurrentAudio()
        cards = []
        currentIndex = 0
        loadFailed = false
        resetQuiz()
        let fresh = ListeningVisitFence()
        guard let observed = observedIdentity, recovery.admits(observed),
              fresh.begin(observed: observed, foreground: foreground) != nil else {
            recovery.close()
            return
        }
        isLoading = true
        visit = fresh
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
        resetQuiz()
    }

    // MARK: - Manual listening

    @ViewBuilder
    private func manualListeningView(card: WordCardCandidate) -> some View {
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
                    Text(card.preview)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                        .multilineTextAlignment(.center)
                    if audioStatus == .unavailable || audioStatus == .preparing {
                        Text(audioStatus == .unavailable
                             ? AppLanguage.localized("Listening audio unavailable")
                             : AppLanguage.localized("Preparing listening audio…"))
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

            Button {
                playManualAudio(card: card, step: step, meaning: false)
            } label: {
                Label(card.headword, systemImage: "speaker.wave.2.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .accessibilityLabel(Text(card.headword))
            Button {
                playManualAudio(card: card, step: step, meaning: true)
            } label: {
                Label(card.preview, systemImage: "speaker.wave.2")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.adaptiveBordered)
            .accessibilityLabel(Text(card.preview))

            Toggle(AppLanguage.localized("Slow 0.65×"), isOn: Binding(
                get: { slowMode },
                set: { value in
                    guard allows(step), value != slowMode else { return }
                    stopCurrentAudio()
                    visit.advance()
                    slowMode = value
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
                    guard allows(step) else { return }
                    stopCurrentAudio()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(AppTheme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(Text(AppLanguage.localized("Stop audio")))
                .disabled(audioStatus != .playing && audioStatus != .preparing)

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
        // A word-only prompt has no sentence tiles. Keep the user's tile
        // preference for subsequent cloze cards, but admit text for this one.
        let usesTiles = ListeningQuizDraft.effectiveUsesTiles(preference: useWordTiles, hasCloze: clozeData != nil)
        let renderedInput = renderedPrompt.map {
            ListeningInputStamp(generation: inputGeneration, usesTiles: usesTiles, prompt: $0)
        }
        let oversizedAnswer = !WordGameTypingAdmission.fits(typedAnswer)
        let renderedDraft = renderedInput.flatMap {
            ListeningQuizDraft.capture(input: $0, answer: typedAnswer, tileIndices: selectedTileIndices)
        }
        let quizAnchorID = "listening-session-input-anchor"

        ScrollViewReader { proxy in
        ScrollView {
        VStack(spacing: 20) {
            ProgressView(value: Double(currentIndex + 1), total: Double(max(1, cards.count)))
                .tint(AppTheme.accent)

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
                        Picker(AppLanguage.localized("Dictation Mode"), selection: Binding(
                            get: { useWordTiles },
                            set: { next in
                                guard allowsInput(renderedInput), next != useWordTiles else { return }
                                inputGeneration = UUID()
                                useWordTiles = next
                                typedAnswer = ""
                                selectedTileIndices = []
                            }
                        )) {
                            Text(AppLanguage.localized("Fill Blank")).tag(false)
                            Text(AppLanguage.localized("Word Tiles")).tag(true)
                        }
                        .pickerStyle(.segmented)

                        VStack(spacing: 12) {
                            if usesTiles {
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
                                    NoSuggestionsTextField(placeholder: "____", text: Binding(
                                        get: { typedAnswer },
                                        set: { value in
                                            guard allowsInput(renderedInput), renderedInput?.usesTiles == false else { return }
                                            typedAnswer = value
                                        }
                                    ), isEnabled: !isSubmitted, returnKeyType: .done,
                                       font: .preferredFont(forTextStyle: .title3),
                                       textAlignment: .center, dismissOnReturn: true, allowEmptyReturn: true,
                                       onEditingBegan: {
                                           if allows(step), inputGeneration == renderedInput?.generation, !isSubmitted {
                                               keyboardFocusPulse = UUID()
                                           }
                                       })
                                        .id(renderedInput?.generation)
                                        .frame(maxWidth: 130)
                                        .disabled(isSubmitted)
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

                        // This note includes the exact missing target; showing
                        // it before submission gives away the spelling.
                        if isSubmitted, step?.identity.origin.mode.partner == .english {
                            DisclosureGroup(AppLanguage.localized("Why did it sound like that?"), isExpanded: $showConnectedNote) {
                                Text(AppLanguage.localized("Natural English links words smoothly (consonant-to-vowel linking and unstressed function words like 'a/to/the/of'). Replay at 0.75× to isolate '\(prompt.target)'."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .padding(.top, 4)
                            }
                            .font(.caption.weight(.semibold))
                        }
                    } else {
                        // A translation may repeat a loanword or the exact
                        // spelling. A word-only dictation gets no answer text
                        // until the learner has checked or skipped.
                        if isSubmitted {
                            Text(card.preview)
                                .font(.title2.weight(.semibold))
                                .multilineTextAlignment(.center)
                        }
                        // The existing word-audio fallback grades the spoken
                        // headword. Offer its missing input, even if the prior
                        // sentence card used the tile preference.
                        NoSuggestionsTextField(placeholder: AppLanguage.localized("Type answer…"), text: Binding(
                            get: { typedAnswer },
                            set: { value in
                                guard allowsInput(renderedInput), renderedInput?.usesTiles == false else { return }
                                typedAnswer = value
                            }
                        ), isEnabled: !isSubmitted, returnKeyType: .done,
                           font: .preferredFont(forTextStyle: .title3),
                           textAlignment: .center, dismissOnReturn: true, allowEmptyReturn: true,
                           onEditingBegan: {
                               if allows(step), inputGeneration == renderedInput?.generation, !isSubmitted {
                                   keyboardFocusPulse = UUID()
                               }
                           })
                            .id(renderedInput?.generation)
                            .disabled(isSubmitted)
                        SpecialCharKeyboardBar(targetLanguage: card.language) { tok in
                            if allowsInput(renderedInput), renderedInput?.usesTiles == false { typedAnswer.append(tok) }
                        }
                    }

                    if oversizedAnswer && !isSubmitted {
                        Text(AppLanguage.localized("Please check a shorter passage."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Button(AppLanguage.localized("Clear")) {
                            guard allowsInput(renderedInput) else { return }
                            typedAnswer = ""
                            selectedTileIndices = []
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
            }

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
                    if !isCorrect {
                        let answer = usesTiles ? clozeData?.0.fullSentence : clozeData?.0.target
                        Text("\(AppLanguage.localized("Answer")): \(answer ?? card.headword)")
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
                    Button(AppLanguage.localized("Skip")) {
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
                    .disabled(renderedDraft == nil || quizAudioCompletedProof == nil ||
                              quizAudioCompletedProof != renderedPrompt ||
                              typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Color.clear
                .frame(height: 1)
                .id(quizAnchorID)
        }
        .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollAnchorOnKeyboard(proxy: proxy, id: quizAnchorID,
            scope: renderedInput?.generation.uuidString ?? "",
            isActive: !usesTiles && !isSubmitted, focusTrigger: keyboardFocusPulse?.uuidString,
            stillCurrent: {
                renderedInput?.usesTiles == false && inputGeneration == renderedInput?.generation &&
                    allows(step) && selectedTab == .fillInBlank && !isSubmitted
            })
        }

    }

    private func stopCurrentAudio() {
        audio.stop()
        audioStatus = .idle
        quizAudioCompletedProof = nil
    }

    /// One tap, one clip. Completion never starts another clip, changes cards,
    /// schedules a recall delay, or exposes a lock-screen/remote command.
    private func playManualAudio(card: WordCardCandidate, step: ListeningVisitFence.Step?,
                                 meaning: Bool) {
        guard let step, allows(step), selectedTab == .manual else { return }
        stopCurrentAudio()
        let speechRate: Float = slowMode ? 0.35 : AVSpeechUtteranceDefaultSpeechRate
        let bundledRate: Float = slowMode ? 0.65 : 1.0
        let language = meaning ? step.identity.origin.mode.translationTarget(for: card.language) : card.language
        let text = meaning ? card.preview : card.headword
        let authorized: @MainActor () -> Bool = {
            allows(step) && selectedTab == .manual
        }
        audio.play(text: text, language: language, speechRate: speechRate,
                   bundledRate: bundledRate, authorized: authorized) { state in
            guard authorized() else { return }
            audioStatus = state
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
        let usesTiles = ListeningQuizDraft.effectiveUsesTiles(preference: useWordTiles, hasCloze: clozeData != nil)
        return rendered.matches(generation: inputGeneration, usesTiles: usesTiles, prompt: currentPrompt)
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

/// One route owns any explicit recovery tickets. A true owner change/loss
/// permanently closes the route, even if the original learner returns later.
@MainActor
@Observable
final class ListeningRouteRecoveryFence {
    private(set) var hasMounted = false
    private(set) var ticket: UUID?
    private var original: ListeningVisitIdentity?
    private var closed = false

    func mount(_ observed: ListeningVisitIdentity?) -> Bool {
        guard !hasMounted, !closed else { return false }
        hasMounted = true
        guard let observed else { close(); return false }
        original = observed
        return true
    }

    func admits(_ observed: ListeningVisitIdentity?) -> Bool {
        guard hasMounted, !closed, let original, let observed else { return false }
        return original == observed
    }

    @discardableResult
    func observe(_ observed: ListeningVisitIdentity?) -> Bool {
        guard hasMounted else { return false }
        guard admits(observed) else { close(); return false }
        return true
    }

    func markUnavailable(_ observed: ListeningVisitIdentity?) {
        guard observe(observed), ticket == nil else { return }
        ticket = UUID()
    }

    func consume(_ candidate: UUID, observed: ListeningVisitIdentity?, foreground: Bool) -> Bool {
        guard observe(observed), foreground, ticket == candidate else { return false }
        ticket = nil
        return true
    }

    func close() {
        closed = true
        ticket = nil
        original = nil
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

    /// While loading, no quiz is mounted. Keep the outstanding deck read's
    /// exact step valid; its eventual view uses the current entitlement.
    /// Once loaded, retire the previous quiz input/playback step immediately.
    @discardableResult
    func advanceForEntitlementChange(isLoading: Bool) -> Bool {
        guard !closed, step != nil, !isLoading else { return false }
        advance()
        return true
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

    static func effectiveUsesTiles(preference: Bool, hasCloze: Bool) -> Bool {
        preference && hasCloze
    }

    static func capture(input: ListeningInputStamp, answer: String, tileIndices: [Int]) -> Self? {
        guard WordGameTypingAdmission.fits(answer) else { return nil }
        return .init(input: input, answer: Array(answer.utf8), tileIndices: tileIndices)
    }

    func matches(answer: String, tileIndices: [Int]) -> Bool {
        guard self.answer.count <= WordGameTypingAdmission.maximumUTF8Bytes,
              WordGameTypingAdmission.fits(answer) else { return false }
        return self.answer == Array(answer.utf8) && self.tileIndices == tileIndices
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
    private let lock = NSLock()
    private var awaitingBundledStart: Bool
    private var discarded = false
    private var bufferedTerminal: Event?

    init(token: UUID, source: UUID, bundled: Bool = false, report: @escaping @Sendable (UUID, UUID, Event) -> Void) {
        self.token = token
        self.source = source
        self.awaitingBundledStart = bundled
        self.report = report
    }

    private func reportBundledTerminal(_ event: Event) {
        lock.withLock {
            guard !discarded, bufferedTerminal == nil else { return }
            bufferedTerminal = event
            if !awaitingBundledStart { report(token, source, event) }
        }
    }

    /// Publish terminal events only after an observed native start. A decoder
    /// failure during startup cannot retire the route before its local fallback.
    func acceptBundledStart() {
        lock.withLock {
            guard !discarded, awaitingBundledStart else { return }
            awaitingBundledStart = false
            if let bufferedTerminal { report(token, source, bufferedTerminal) }
        }
    }

    func discardBundledEvents() {
        lock.withLock { discarded = true; bufferedTerminal = nil }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        reportBundledTerminal(flag ? .completed : .failed)
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        reportBundledTerminal(.failed)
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

private struct ListeningVoiceBox: @unchecked Sendable {
    let voice: AVSpeechSynthesisVoice?
}

private struct ListeningPreparedPlayer: @unchecked Sendable {
    let value: AVAudioPlayer
}

/// Keep AVAudioPlayer creation, prepare, start and stop off @MainActor on the
/// audio session coordinator's serial background queue.
private final class ListeningPlaybackWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var authorizedToken: UUID?
    private var didGrantStart = false
    private var player: AVAudioPlayer?
    private var delegate: ListeningNativeCallback?

    func authorize(_ token: UUID) {
        lock.withLock {
            guard authorizedToken != token else { return }
            authorizedToken = token
            didGrantStart = false
        }
    }

    private func isAuthorized(_ token: UUID) -> Bool {
        lock.withLock { authorizedToken == token }
    }

    /// Only the actual native start of an already-prepared clip is inside
    /// this lock. Revocation and one-shot start share a linearization point.
    private func startAuthorizedOnce(_ token: UUID, operation: () -> Bool) -> Bool? {
        lock.withLock {
            guard authorizedToken == token, !didGrantStart else { return nil }
            didGrantStart = true
            return operation()
        }
    }

    func cancel() {
        lock.withLock { authorizedToken = nil }
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            stopCurrent()
        }
    }

    private func stopCurrent() {
        delegate?.discardBundledEvents()
        player?.delegate = nil
        player?.stop()
        player = nil
        delegate = nil
    }

    func startBundled(url: URL, rate: Float, delegate: ListeningNativeCallback, token: UUID,
                      admitStart: @escaping @MainActor @Sendable () -> Bool,
                      completion: @escaping @Sendable (Bool) -> Void) {
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            guard isAuthorized(token) else { delegate.discardBundledEvents(); return }
            stopCurrent()
            do {
                let prepared = try AVAudioPlayer(contentsOf: url)
                prepared.enableRate = true
                prepared.rate = max(0.5, min(2.0, rate))
                guard isAuthorized(token), prepared.prepareToPlay(), isAuthorized(token) else {
                    prepared.stop()
                    delegate.discardBundledEvents()
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                let box = ListeningPreparedPlayer(value: prepared)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Preparation may have suspended current owner admission.
                        // Revalidate it before asking the queue to start the clip.
                        guard self.isAuthorized(token), admitStart() else {
                            delegate.discardBundledEvents()
                            AudioSessionCoordinator.shared.performPlaybackWork { box.value.stop() }
                            return
                        }
                        self.playPrepared(box, delegate: delegate, token: token, completion: completion)
                    }
                }
            } catch {
                delegate.discardBundledEvents()
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    private func playPrepared(_ box: ListeningPreparedPlayer, delegate: ListeningNativeCallback, token: UUID,
                              completion: @escaping @Sendable (Bool) -> Void) {
        AudioSessionCoordinator.shared.performPlaybackWork { [self] in
            let prepared = box.value
            guard isAuthorized(token) else {
                delegate.discardBundledEvents(); prepared.stop(); return
            }
            prepared.delegate = delegate
            guard let started = startAuthorizedOnce(token, operation: { prepared.play() }) else {
                delegate.discardBundledEvents(); prepared.delegate = nil; prepared.stop(); return
            }
            // AVAudioPlayer's accepted start is not a claim that it remains
            // audible: a short clip may already have completed. Only its exact
            // delegate terminal event completes the clip; do not replay it via TTS.
            if started, isAuthorized(token) {
                player = prepared
                self.delegate = delegate
                DispatchQueue.main.async { completion(true) }
                return
            }
            delegate.discardBundledEvents()
            prepared.delegate = nil
            prepared.stop()
            DispatchQueue.main.async { completion(false) }
        }
    }
}

@MainActor
private final class ListeningOwnedAudio {
    private var synthesizer: AVSpeechSynthesizer?
    private let worker = ListeningPlaybackWorker()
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
        worker.cancel()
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

    private func bindNative(_ token: UUID, bundled: Bool = false) -> ListeningNativeCallback? {
        guard let source = fence.bindSource(token) else { return nil }
        let bridge = ListeningNativeCallback(token: token, source: source, bundled: bundled) { [weak self] token, source, event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.fence.acceptsSource(token, source: source) else { return }
                    switch event {
                    case .started:
                        if self.admitted(token) { self.markStarted(token) } else { self.stop() }
                    case .completed: self.finish(token, successfully: true)
                    case .failed: self.finish(token, successfully: false)
                    }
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
        worker.authorize(token)
        self.authorized = authorized
        self.update = update
        update(.preparing)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard admitted(token), !trimmed.isEmpty else { finish(token, successfully: false); return }
        let asset = PrebundledAudioCatalog.shared.audioAsset(for: language, text: trimmed)
        let url = asset.flatMap { Self.assetURL($0) }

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
            let startSpeechFallback: @MainActor () -> Void = { [weak self] in
                guard let self, self.fence.active(token), self.admitted(token) else { return }
                // Query AVSpeechSynthesisVoice.speechVoices() on a GCD queue (never inside
                // a Swift Concurrency Task) to avoid AXCoreUtilities unsafeForcedSync faults.
                AudioSessionCoordinator.shared.performPlaybackWork { [weak self] in
                    let box = ListeningVoiceBox(voice: Self.localVoice(language))
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.fence.active(token) else { return }
                            guard self.admitted(token) else { self.stop(); return }
                            guard let voice = box.voice, let bridge = self.bindNative(token) else {
                                self.finish(token, successfully: false)
                                return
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
                }
            }
            if let url, let bridge = self.bindNative(token, bundled: true) {
                self.worker.startBundled(url: url, rate: bundledRate, delegate: bridge, token: token,
                                         admitStart: { [weak self] in
                    guard let self, self.fence.active(token) else { return false }
                    guard self.admitted(token) else { self.stop(); return false }
                    return true
                }) { [weak self] started in
                    MainActor.assumeIsolated {
                        guard let self, self.fence.active(token) else {
                            bridge.discardBundledEvents(); return
                        }
                        guard self.admitted(token) else {
                            bridge.discardBundledEvents(); self.stop(); return
                        }
                        if started {
                            self.markStarted(token)
                            bridge.acceptBundledStart()
                        } else {
                            bridge.discardBundledEvents()
                            startSpeechFallback()
                        }
                    }
                }
                return
            }
            startSpeechFallback()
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

    nonisolated private static func localVoice(_ language: Language) -> AVSpeechSynthesisVoice? {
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
