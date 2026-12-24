import AVFoundation
import SwiftData
import SwiftUI
import UIKit

struct WatchTranscriptOrigin: Equatable {
    let visit: UUID
    let lesson: MediaLesson
    let profileID: [UInt8]
    let profileCreatedAtMs: Int64
    let profileActivation: UUID
    let containerID: ObjectIdentifier
}

struct WatchListenFirstPresentation {
    private(set) var revision = UUID()
    private var adoptedOrigin: WatchTranscriptOrigin?
    private var optedIn = false
    private var revealed = false

    func hasAdopted(_ current: WatchTranscriptOrigin?) -> Bool {
        current != nil && adoptedOrigin == current
    }

    func isEnabled(for current: WatchTranscriptOrigin?) -> Bool {
        hasAdopted(current) && optedIn
    }

    func showsTranscript(for current: WatchTranscriptOrigin?) -> Bool {
        hasAdopted(current) && (!optedIn || revealed)
    }

    func ownsAction(
        from rendered: WatchTranscriptOrigin?,
        revision: UUID,
        current: WatchTranscriptOrigin?
    ) -> Bool {
        hasAdopted(current) && rendered == current && revision == self.revision
    }

    func ownsLookupDismissal(
        id: UUID?,
        selectedID: UUID?,
        from rendered: WatchTranscriptOrigin?,
        revision: UUID,
        current: WatchTranscriptOrigin?
    ) -> Bool {
        id != nil && id == selectedID && showsTranscript(for: current)
            && ownsAction(from: rendered, revision: revision, current: current)
    }

    // A valid new owner starts in ordinary mode. Unknown and not-yet-adopted owners
    // render no cues, even if the previous owner was in ordinary mode.
    @discardableResult
    mutating func adopt(_ current: WatchTranscriptOrigin?) -> Bool {
        guard adoptedOrigin != current else { return false }
        adoptedOrigin = current
        optedIn = false
        revealed = false
        revision = UUID()
        return true
    }

    mutating func setEnabled(_ enabled: Bool, from rendered: WatchTranscriptOrigin?,
                             revision: UUID, current: WatchTranscriptOrigin?) {
        guard ownsAction(from: rendered, revision: revision, current: current), optedIn != enabled else { return }
        optedIn = enabled
        revealed = false
        self.revision = UUID()
    }

    mutating func setRevealed(_ visible: Bool, from rendered: WatchTranscriptOrigin?,
                              revision: UUID, current: WatchTranscriptOrigin?) {
        guard optedIn, ownsAction(from: rendered, revision: revision, current: current) else { return }
        revealed = visible
        self.revision = UUID()
    }
}

private struct MediaLookupWord: Identifiable {
    let id = UUID()
    let word: String
    let origin: WatchTranscriptOrigin
    let revision: UUID
}

struct WatchQuizOrigin: Equatable {
    let transcript: WatchTranscriptOrigin
    let learner: WordGameLaunchOrigin
}

enum WatchQuizAdmission {
    // Answers and SwiftUI row identity are keyed by String. Canonically equivalent
    // identifiers compare equal, so reject malformed/ambiguous question sets first.
    static func hasValidQuestionIDs(_ questions: [MediaQuestion]) -> Bool {
        let ids = questions.map(\.id)
        return !ids.isEmpty &&
            ids.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
            Set(ids).count == ids.count
    }

    static func validShape(_ question: MediaQuestion) -> Bool {
        func nonblank(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard nonblank(question.prompt) else { return false }
        let options = question.effectiveOptions
        switch question.questionType {
        case "mcq", "multiple_choice":
            // Current approved seed uses mcq; legacy test/content uses
            // multiple_choice. One actual displayed option must be correct.
            guard case .text(let answer) = question.answer, nonblank(answer),
                  options.count >= 2, Set(options).count == options.count,
                  options.allSatisfy(nonblank),
                  options.filter({ question.answer.matches($0) }).count == 1 else { return false }
            return true
        case "true_false":
            guard case .bool = question.answer, options.count == 2,
                  Set(options.map { $0.lowercased() }) == Set(["true", "false"]) else { return false }
            return true
        case "gap_fill":
            guard options.isEmpty, question.prompt.components(separatedBy: "___").count == 2 else { return false }
            switch question.answer {
            case .text(let answer): return nonblank(answer)
            case .choices(let answers): return !answers.isEmpty && answers.allSatisfy(nonblank)
            case .bool: return false
            }
        default:
            // Do not grade an unsupported question modality as plain free text.
            return false
        }
    }

    static func canSubmit(questions: [MediaQuestion], answers: [String: String], alreadySubmitted: Bool) -> Bool {
        guard !alreadySubmitted, hasValidQuestionIDs(questions), answers.count == questions.count else { return false }
        return questions.allSatisfy { question in
            guard validShape(question),
                  let pair = answers.first(where: { $0.key.utf8.elementsEqual(question.id.utf8) }),
                  !pair.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let options = question.effectiveOptions
            return options.isEmpty || options.contains { $0.utf8.elementsEqual(pair.value.utf8) }
        }
    }

    static func ownsAction(
        from rendered: WatchQuizOrigin?,
        revision: UUID,
        adopted: WatchQuizOrigin?,
        current: WatchQuizOrigin?,
        currentRevision: UUID
    ) -> Bool {
        current != nil && adopted == current && rendered == current && revision == currentRevision
    }
}

/// Ephemeral audio authority, distinct from quiz completion or learning evidence.
struct WatchDialogueRequest: Equatable {
    let id: UUID
    let origin: WatchTranscriptOrigin
    let endMs: Int?

    func owns(activeID: UUID?, currentOrigin: WatchTranscriptOrigin?) -> Bool {
        activeID == id && currentOrigin == origin
    }
}

struct WatchReadAloudTicket: Equatable {
    let request: WatchDialogueRequest
    let cueID: UUID

    func owns(activeID: UUID?, activeCueID: UUID?, currentOrigin: WatchTranscriptOrigin?) -> Bool {
        request.owns(activeID: activeID, currentOrigin: currentOrigin) && activeCueID == cueID
    }
}

enum WatchBundledPlaybackDecision: Equatable {
    case preparing, playing, awaitingTerminal, finished, unavailable

    static func resolve(isPreparing: Bool, isPlaying: Bool, hasError: Bool,
                        confirmedNaturalCompletion: Bool, positionMs: Int, endMs: Int?,
                        preparationTimedOut: Bool) -> Self {
        if hasError || (isPreparing && isPlaying) ||
            (confirmedNaturalCompletion && (isPreparing || isPlaying)) { return .unavailable }
        if isPreparing { return preparationTimedOut ? .unavailable : .preparing }
        if isPlaying {
            if let endMs, positionMs >= endMs { return .finished }
            return .playing
        }
        // Only the matching successful native delegate proves natural completion.
        // A bounded cue must instead reach its own end position during playback.
        return confirmedNaturalCompletion && endMs == nil ? .finished : .unavailable
    }
}

/// Poll only exact native state; a UI start latch cannot stand in for audio.
/// Monotonic elapsed/position and bounded stall/terminal grace prevent
/// indefinite fake playing after an interruption.
struct WatchNativePlaybackFence {
    let startMs: Int
    let endMs: Int?
    let maximumElapsedMs: Int
    private var lastElapsedMs = 0
    private var lastPositionMs: Int?
    private var progressAtMs: Int?
    private var terminalAtMs: Int?

    init(startMs: Int, endMs: Int?, maximumElapsedMs: Int) {
        self.startMs = startMs
        self.endMs = endMs
        self.maximumElapsedMs = maximumElapsedMs
    }

    mutating func observe(elapsedMs: Int, preparing: Bool, acceptedStart: Bool, nativePlaying: Bool,
                          failed: Bool, confirmedFinish: Bool, positionMs: Int?, durationMs: Int?) -> WatchBundledPlaybackDecision {
        guard elapsedMs >= lastElapsedMs, elapsedMs <= maximumElapsedMs,
              startMs >= 0, maximumElapsedMs > 0, !failed,
              !(preparing && (acceptedStart || nativePlaying || confirmedFinish)),
              !(nativePlaying && (!acceptedStart || confirmedFinish)) else { return .unavailable }
        lastElapsedMs = elapsedMs
        // Once a stopped native observation enters terminal grace, a late
        // finish or resumed player cannot revive that expired request.
        if let terminalAtMs, elapsedMs - terminalAtMs > 500 { return .unavailable }
        if preparing { return elapsedMs < 10_000 ? .preparing : .unavailable }
        if confirmedFinish { return endMs == nil ? .finished : .unavailable }
        if nativePlaying {
            guard let positionMs, let durationMs, durationMs > 0, durationMs <= maximumElapsedMs,
                  positionMs >= max(0, startMs - 20), positionMs <= durationMs,
                  lastPositionMs.map({ positionMs >= $0 }) ?? true else { return .unavailable }
            terminalAtMs = nil
            if lastPositionMs.map({ positionMs > $0 }) ?? true { progressAtMs = elapsedMs }
            lastPositionMs = positionMs
            if let endMs, positionMs >= endMs { return .finished }
            guard let progressAtMs, elapsedMs - progressAtMs <= 2_000 else { return .unavailable }
            return .playing
        }
        // A just-ended native player may deliver its exact delegate on the next
        // main-actor turn. Never display ongoing playback during this grace.
        guard acceptedStart || lastPositionMs != nil else { return .unavailable }
        if terminalAtMs == nil { terminalAtMs = elapsedMs }
        guard let terminalAtMs, elapsedMs - terminalAtMs <= 500 else { return .unavailable }
        return .awaitingTerminal
    }
}

struct WatchQuizDraft {
    let lesson: MediaLesson
    let generation: UUID
    let answers: [String: String]

    func matches(lesson currentLesson: MediaLesson, generation currentGeneration: UUID,
                 answers currentAnswers: [String: String]) -> Bool {
        guard generation == currentGeneration, WatchLessonLaunchReceipt.sameLesson(lesson, currentLesson),
              answers.count == currentAnswers.count else { return false }
        return answers.allSatisfy { id, answer in
            currentAnswers.contains { key, value in key.utf8.elementsEqual(id.utf8) && value.utf8.elementsEqual(answer.utf8) }
        }
    }
}

struct MediaLessonPlayerView: View {
    let lessonId: String
    var initialAudioOnly: Bool = false
    var onClose: () -> Void = {}

    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordProfileOrigin
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.watchLessonLaunchReceipt) private var launchReceipt
    @Environment(\.watchLessonMountAdmission) private var initialMountAdmission
    @Environment(\.watchLessonPresentationCurrent) private var parentPresentationCurrent
    @State private var capturedLaunch = false
    @State private var acceptedLaunchID: UUID?

    @State private var lesson: MediaLesson?
    @State private var isAudioOnly: Bool = false
    @State private var activeCueIndex: Int = 0
    @State private var isPlayingDialogue = false
    @State private var isPreparingDialogue = false
    @State private var dialogueRequest: WatchDialogueRequest?
    @State private var unavailableAudio = false
    @State private var slowSpeed = false
    @State private var dialogueTask: Task<Void, Never>?
    @State private var selectedWordForLookup: MediaLookupWord?
    @State private var transcriptVisit: UUID?
    @State private var listenFirst = WatchListenFirstPresentation()
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    // Comprehension check state
    @State private var answers: [String: String] = [:]
    @State private var quizSubmitted = false
    @State private var quizScorePct = 0
    @State private var adoptedQuizOrigin: WatchQuizOrigin?
    @State private var quizRevision = UUID()
    @State private var quizDraftGeneration = UUID()

    init(lessonId: String, initialAudioOnly: Bool = false, onClose: @escaping () -> Void = {}) {
        self.lessonId = lessonId
        self.initialAudioOnly = initialAudioOnly
        self.onClose = onClose
        _isAudioOnly = State(initialValue: initialAudioOnly)
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var currentLaunchOwner: WordGameLaunchOrigin? {
        guard let owner = WordGameLaunchOrigin.capture(settings: settings, context: modelContext,
                                                       origin: savedWordProfileOrigin),
              let registry = QualifiedStorePathAdmission.registeredIdentities(settings.qualifiedStoreRegistrationObservation()),
              registry.active.id.utf8.elementsEqual(owner.owner.profileID.utf8),
              registry.active.role == owner.owner.kind.rawValue,
              registry.active.createdAtMs == owner.owner.createdAtMs else { return nil }
        return owner
    }

    private var admittedLaunch: WatchLessonLaunchReceipt? {
        guard foreground, let receipt = launchReceipt, receipt.id == acceptedLaunchID,
              parentPresentationCurrent?() == true,
              receipt.lesson.id.utf8.elementsEqual(lessonId.utf8),
              receipt.route.repositoryID == repository.map({ ObjectIdentifier($0) }),
              receipt.admits(owner: currentLaunchOwner, catalog: MediaCatalogRepository.shared.loadCatalog()) else { return nil }
        return receipt
    }

    var body: some View {
        let presentedLesson = lesson.flatMap { $0.id.utf8.elementsEqual(lessonId.utf8) ? $0 : nil }
        let rendered = presentedLesson.flatMap { transcriptOrigin(for: $0) }
        let renderedQuiz = presentedLesson.flatMap { quizOrigin(for: $0) }
        let renderedQuizRevision = quizRevision
        let revision = listenFirst.revision
        let showsTranscript = listenFirst.showsTranscript(for: rendered)
        let renderedLookup = permittedLookup
        return NavigationStack {
            Group {
                if let lesson = presentedLesson {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            headerPlayerCard(lesson, rendered: rendered, showsTranscript: showsTranscript)

                            Toggle("Data-Saver Audio Only", isOn: $isAudioOnly)
                                .tint(AppTheme.accent)

                            listenFirstControls(lesson, rendered: rendered, revision: revision,
                                                showsTranscript: showsTranscript)

                            if showsTranscript {
                                Divider()
                                transcriptSection(lesson, rendered: rendered, revision: revision)
                            } else if launchReceipt == nil {
                                // Legacy direct links retain public text; never mint learner authority.
                                Divider()
                                Text(AppLanguage.localized("Open this lesson from Watch for audio and practice."))
                                    .font(.caption).foregroundStyle(AppTheme.textSecondary)
                                ForEach(Array(lesson.cues.enumerated()), id: \.offset) { _, cue in
                                    Text(cue.text).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }

                            if WatchQuizAdmission.hasValidQuestionIDs(lesson.questions),
                               lesson.questions.allSatisfy(WatchQuizAdmission.validShape),
                               WatchQuizAdmission.ownsAction(
                                   from: renderedQuiz, revision: renderedQuizRevision, adopted: adoptedQuizOrigin,
                                   current: renderedQuiz, currentRevision: quizRevision
                               ) {
                                Divider()
                                comprehensionSection(lesson, rendered: renderedQuiz, revision: renderedQuizRevision)
                            }
                        }
                        .padding()
                    }
                } else {
                    ContentUnavailableView(
                        "Lesson not found",
                        systemImage: "play.slash",
                        description: Text("Could not load offline lesson '\(lessonId)'.")
                    )
                }
            }
            .background(AppTheme.background)
            .navigationTitle(presentedLesson?.title ?? AppLanguage.localized("Media Lesson"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        endTranscriptVisit()
                        stopDialogue()
                        onClose()
                    }
                }
            }
            .sheet(item: transcriptLookupBinding(for: renderedLookup)) { item in
                if permittedLookup?.id == item.id, let receipt = admittedLaunch {
                    QuickLookupSheetView(query: item.word, readerMode: receipt.route.owner.mode,
                        readerParentCurrent: { permittedLookup?.id == item.id && admittedLaunch?.id == receipt.id },
                        readerExpectedOwner: receipt.route.owner.owner) { _ in }
                }
            }
            .onAppear { beginTranscriptVisit() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in endTranscriptVisit() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { beginTranscriptVisit() } else { endTranscriptVisit() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if transcriptVisit == nil, foreground { beginTranscriptVisit() }
            }
            .onChange(of: launchReceipt?.id) { _, _ in endTranscriptVisit() }
            .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in endTranscriptVisit() }
            .onChange(of: rendered) { _, _ in reconcileTranscriptOrigin() }
            .onChange(of: renderedQuiz) { _, _ in reconcileQuizOrigin() }
            .onChange(of: lessonId) { _, _ in
                // A reused routed view is a new lesson visit, not permission to display the old cue.
                stopDialogue()
                activeCueIndex = 0
                answers = [:]
                quizSubmitted = false
                quizScorePct = 0
                beginTranscriptVisit()
            }
            .onDisappear {
                endTranscriptVisit()
                stopDialogue()
            }
        }
    }

    @ViewBuilder
    private func transcriptSection(_ lesson: MediaLesson, rendered: WatchTranscriptOrigin?, revision: UUID) -> some View {
        Text("Interactive Transcript (Tap any word to look up)")
            .font(.headline)

        ForEach(Array(lesson.cues.enumerated()), id: \.element.id) { idx, cue in
            let isCurrent = idx == activeCueIndex && isPlayingDialogue
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(formatTimestamp(ms: cue.startMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Button {
                        guard ownsTranscriptAction(rendered, revision: revision, lesson: lesson) else { return }
                        playSingleCue(idx: idx, lesson: lesson, rendered: rendered)
                    } label: {
                        Label(AppLanguage.localized("Play audio"), systemImage: "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(.adaptivePlain)
                }

                FlowLayout(spacing: 4) {
                    let words = cue.text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                    ForEach(words.indices, id: \.self) { wIdx in
                        let rawWord = words[wIdx]
                        let cleanWord = rawWord
                            .lowercased()
                            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                        Button {
                            guard !cleanWord.isEmpty, let rendered,
                                  ownsTranscriptAction(rendered, revision: revision, lesson: lesson) else { return }
                            selectedWordForLookup = MediaLookupWord(word: cleanWord, origin: rendered, revision: revision)
                        } label: {
                            Text(rawWord)
                                .font(.body.weight(isCurrent ? .bold : .medium))
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
            }
            .padding(14)
            .background(
                isCurrent ? AppTheme.accentSoft.opacity(0.6) : AppTheme.card,
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isCurrent ? AppTheme.accent : AppTheme.border.opacity(0.5), lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func listenFirstControls(_ lesson: MediaLesson,
                                     rendered: WatchTranscriptOrigin?,
                                     revision: UUID,
                                     showsTranscript: Bool) -> some View {
        Toggle(AppLanguage.localized("Listen First"), isOn: Binding {
            listenFirst.isEnabled(for: transcriptOrigin(for: lesson))
        } set: { enabled in
            listenFirst.setEnabled(enabled, from: rendered, revision: revision, current: transcriptOrigin(for: lesson))
            if !listenFirst.showsTranscript(for: transcriptOrigin(for: lesson)) {
                selectedWordForLookup = nil
            }
        })
        .tint(AppTheme.accent)
        .disabled(!listenFirst.hasAdopted(rendered))

        if listenFirst.isEnabled(for: rendered) {
            Button(showsTranscript ? AppLanguage.localized("Hide transcript") : AppLanguage.localized("Show transcript")) {
                listenFirst.setRevealed(!showsTranscript, from: rendered, revision: revision,
                                        current: transcriptOrigin(for: lesson))
                if !listenFirst.showsTranscript(for: transcriptOrigin(for: lesson)) {
                    selectedWordForLookup = nil
                }
            }
            .buttonStyle(.adaptiveBordered)
            .disabled(!listenFirst.hasAdopted(rendered))

            if !showsTranscript, lesson.cues.indices.contains(activeCueIndex) {
                Button {
                    guard listenFirst.ownsAction(from: rendered, revision: revision,
                                                 current: transcriptOrigin(for: lesson)),
                          lesson.cues.indices.contains(activeCueIndex) else { return }
                    playSingleCue(idx: activeCueIndex, lesson: lesson, rendered: rendered)
                } label: {
                    Label(AppLanguage.localized("Play audio"), systemImage: "speaker.wave.2.fill")
                }
                .buttonStyle(.adaptivePlain)
                .disabled(!listenFirst.hasAdopted(rendered))
            }
        }
    }

    private func transcriptOrigin(for lesson: MediaLesson) -> WatchTranscriptOrigin? {
        guard let receipt = admittedLaunch, let visit = transcriptVisit, let loaded = self.lesson,
              WatchLessonLaunchReceipt.sameLesson(loaded, lesson),
              WatchLessonLaunchReceipt.sameLesson(receipt.lesson, lesson) else { return nil }
        let owner = receipt.route.owner.owner
        return WatchTranscriptOrigin(visit: visit, lesson: lesson, profileID: Array(owner.profileID.utf8),
                                     profileCreatedAtMs: owner.createdAtMs, profileActivation: owner.activation,
                                     containerID: owner.containerID)
    }

    private func ownsTranscriptAction(_ rendered: WatchTranscriptOrigin?, revision: UUID, lesson: MediaLesson) -> Bool {
        let current = transcriptOrigin(for: lesson)
        return listenFirst.ownsAction(from: rendered, revision: revision, current: current)
            && listenFirst.showsTranscript(for: current)
    }

    private var permittedLookup: MediaLookupWord? {
        guard let selectedWordForLookup, let lesson,
              ownsTranscriptAction(selectedWordForLookup.origin, revision: selectedWordForLookup.revision,
                                   lesson: lesson) else { return nil }
        return selectedWordForLookup
    }

    private func transcriptLookupBinding(for rendered: MediaLookupWord?) -> Binding<MediaLookupWord?> {
        Binding {
            guard let rendered, let current = permittedLookup, current.id == rendered.id else { return nil }
            return current
        } set: { value in
            guard value == nil, let rendered, let lesson,
                  listenFirst.ownsLookupDismissal(
                    id: rendered.id, selectedID: selectedWordForLookup?.id, from: rendered.origin,
                    revision: rendered.revision, current: transcriptOrigin(for: lesson)
                  ) else { return }
            selectedWordForLookup = nil
        }
    }

    private func reconcileTranscriptOrigin() {
        let current = lesson.flatMap { transcriptOrigin(for: $0) }
        if listenFirst.adopt(current) {
            selectedWordForLookup = nil
            // Invalidate the old audio generation before clearing its presentation.
            stopDialogue()
            activeCueIndex = 0
        }
        reconcileQuizOrigin()
    }

    // The same registered local learner/context and study-session authority used
    // by WordGame launches; capture is read-only, not a new practice receipt.
    private func quizOrigin(for lesson: MediaLesson) -> WatchQuizOrigin? {
        guard let transcript = transcriptOrigin(for: lesson), let receipt = admittedLaunch else { return nil }
        return WatchQuizOrigin(transcript: transcript, learner: receipt.route.owner)
    }

    private func reconcileQuizOrigin() {
        let current = lesson.flatMap { quizOrigin(for: $0) }
        guard adoptedQuizOrigin != current else { return }
        adoptedQuizOrigin = current
        quizRevision = UUID()
        quizDraftGeneration = UUID()
        answers = [:]
        quizSubmitted = false
        quizScorePct = 0
    }

    private func ownsQuizAction(_ rendered: WatchQuizOrigin?, revision: UUID, lesson: MediaLesson) -> Bool {
        WatchQuizAdmission.hasValidQuestionIDs(lesson.questions) &&
        lesson.questions.allSatisfy(WatchQuizAdmission.validShape) &&
        WatchQuizAdmission.ownsAction(
            from: rendered, revision: revision, adopted: adoptedQuizOrigin,
            current: quizOrigin(for: lesson), currentRevision: quizRevision
        )
    }

    private func beginTranscriptVisit() {
        if !capturedLaunch {
            capturedLaunch = true
            if let receipt = launchReceipt, foreground,
               receipt.route.repositoryID == repository.map({ ObjectIdentifier($0) }),
               receipt.admits(owner: currentLaunchOwner, catalog: MediaCatalogRepository.shared.loadCatalog()),
               initialMountAdmission?() == true {
                acceptedLaunchID = receipt.id
            }
        }
        transcriptVisit = nil
        if let receipt = admittedLaunch {
            lesson = receipt.lesson
            transcriptVisit = UUID()
        } else if launchReceipt == nil {
            let matches = MediaCatalogRepository.shared.loadCatalog()?.lessons.filter {
                $0.id.utf8.elementsEqual(lessonId.utf8)
            } ?? []
            lesson = matches.count == 1 ? matches[0] : nil
        } else {
            lesson = nil
        }
        reconcileTranscriptOrigin()
    }

    private func endTranscriptVisit() {
        transcriptVisit = nil
        reconcileTranscriptOrigin()
    }

    private func headerPlayerCard(_ lesson: MediaLesson, rendered: WatchTranscriptOrigin?,
                                  showsTranscript: Bool) -> some View {
        let admitted = listenFirst.hasAdopted(rendered)
        let active = dialogueRequest.map { $0.origin == rendered } == true
        let hasBundledAudio = lesson.audioOnlyUrl?.isEmpty == false
        return AppCard(cornerRadius: 18, backgroundColor: isAudioOnly ? AppTheme.cardSubtle : AppTheme.accentSoft.opacity(0.45)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PosBadge(label: lesson.cefrLevel)
                    Text(lesson.objective)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if showsTranscript, active, isPlayingDialogue,
                   lesson.cues.indices.contains(activeCueIndex) {
                    Text("\"\(lesson.cues[activeCueIndex].text)\"")
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                } else {
                    Text(isAudioOnly ? AppLanguage.localized("Offline Audio Dialogue Mode") : AppLanguage.localized("Offline Guided Dialogue Mode"))
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                }

                HStack(spacing: 12) {
                    Button {
                        guard let rendered, ownsAudioOrigin(rendered, lesson: lesson) else { return }
                        if let request = dialogueRequest, ownsDialogueRequest(request, lesson: lesson) {
                            stopDialogue()
                        } else {
                            startDialogue(lesson, rendered: rendered)
                        }
                    } label: {
                        Label(
                            active && isPreparingDialogue ? AppLanguage.localized("Cancel") :
                                active ? AppLanguage.localized("Stop audio") :
                                hasBundledAudio ? AppLanguage.localized("Play audio") : AppLanguage.localized("Listening audio unavailable"),
                            systemImage: active ? "stop.circle.fill" : "play.circle.fill"
                        )
                        .font(.subheadline.bold())
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(!admitted || !hasBundledAudio)

                    Button {
                        guard let rendered, ownsAudioOrigin(rendered, lesson: lesson) else { return }
                        slowSpeed.toggle()
                        audioPlayer.setRate(slowSpeed ? 0.75 : 1.0)
                    } label: {
                        Text(slowSpeed ? "0.75×" : "1.00×")
                            .font(.caption.monospacedDigit().bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(AppTheme.card, in: Capsule())
                    }
                    .buttonStyle(.adaptivePlain)
                    .disabled(!admitted)
                }
                if active && isPreparingDialogue {
                    Text(AppLanguage.localized("Preparing listening audio…"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                if admitted && unavailableAudio {
                    Text(AppLanguage.localized("Listening audio unavailable"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func comprehensionSection(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID) -> some View {
        let draft = WatchQuizDraft(lesson: lesson, generation: quizDraftGeneration, answers: answers)
        Text("Comprehension Check")
            .font(.headline)

        ForEach(lesson.questions) { q in
            AppCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(q.prompt)
                        .font(.subheadline.weight(.semibold))

                    let opts = q.effectiveOptions
                    if !opts.isEmpty {
                        ForEach(opts, id: \.self) { opt in
                            let chosen = answers[q.id] == opt
                            Button {
                                guard !quizSubmitted, ownsQuizAction(rendered, revision: revision, lesson: lesson) else { return }
                                if answers[q.id]?.utf8.elementsEqual(opt.utf8) != true { quizDraftGeneration = UUID() }
                                answers[q.id] = opt
                            } label: {
                                HStack {
                                    Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(chosen ? AppTheme.accent : AppTheme.textSecondary)
                                    Text(opt)
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    } else {
                        NoSuggestionsTextField(placeholder: "Type answer…", text: Binding(
                            get: { ownsQuizAction(rendered, revision: revision, lesson: lesson) ? (answers[q.id] ?? "") : "" },
                            set: { value in
                                guard !quizSubmitted, ownsQuizAction(rendered, revision: revision, lesson: lesson) else { return }
                                if answers[q.id]?.utf8.elementsEqual(value.utf8) != true { quizDraftGeneration = UUID() }
                                answers[q.id] = value
                            }
                        ), isEnabled: !quizSubmitted && ownsQuizAction(rendered, revision: revision, lesson: lesson),
                           returnKeyType: .done, capitalization: .sentences, dismissOnReturn: true, allowEmptyReturn: true)
                        .id(revision)
                        .disabled(quizSubmitted)
                    }

                    if quizSubmitted {
                        let ok = q.answer.matches(answers[q.id] ?? "")
                        Text(ok ? AppLanguage.localized("Correct!") : AppLanguage.localized("Answer: \(q.answer.displayValue)"))
                            .font(.caption.bold())
                            .foregroundStyle(ok ? .green : .orange)
                        if let exp = q.explanation, !exp.isEmpty {
                            Text(exp)
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                }
                .padding(14)
            }
        }

        if quizSubmitted {
            AppCard(backgroundColor: quizScorePct >= 70 ? Color.green.opacity(0.12) : Color.orange.opacity(0.12)) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Lesson Score: \(quizScorePct)%").font(.headline)
                        Text(AppLanguage.localized("Local comprehension feedback. No progress saved."))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                    Spacer()
                    Button(AppLanguage.localized("Done")) {
                        guard ownsQuizAction(rendered, revision: revision, lesson: lesson) else { return }
                        endTranscriptVisit()
                        stopDialogue()
                        onClose()
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
                .padding(14)
            }
        } else {
            Button {
                submitComprehension(lesson, rendered: rendered, revision: revision, draft: draft)
            } label: {
                Text(AppLanguage.localized("Submit"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)
            .disabled(!canSubmitComprehension(lesson, rendered: rendered, revision: revision, draft: draft))
        }
    }

    private func ownsAudioOrigin(_ rendered: WatchTranscriptOrigin, lesson: MediaLesson) -> Bool {
        transcriptOrigin(for: lesson) == rendered && listenFirst.hasAdopted(rendered)
    }

    private func ownsDialogueRequest(_ request: WatchDialogueRequest, lesson: MediaLesson) -> Bool {
        request.owns(activeID: dialogueRequest?.id, currentOrigin: transcriptOrigin(for: lesson))
            && listenFirst.hasAdopted(request.origin)
    }

    private func startDialogue(_ lesson: MediaLesson, rendered: WatchTranscriptOrigin) {
        guard ownsAudioOrigin(rendered, lesson: lesson) else { return }
        if let audioURL = lesson.audioOnlyUrl, !audioURL.isEmpty {
            let startMs = lesson.cues.indices.contains(activeCueIndex) ? lesson.cues[activeCueIndex].startMs : 0
            startBundledDialogue(lesson, rendered: rendered, filename: audioURL, startMs: startMs, cueIndex: nil)
        } else {
            stopDialogue()
            unavailableAudio = true
        }
    }

    private func playSingleCue(idx: Int, lesson: MediaLesson, rendered: WatchTranscriptOrigin?) {
        guard let rendered, ownsAudioOrigin(rendered, lesson: lesson),
              lesson.cues.indices.contains(idx) else { return }
        activeCueIndex = idx
        if let audioURL = lesson.audioOnlyUrl, !audioURL.isEmpty {
            startBundledDialogue(lesson, rendered: rendered, filename: audioURL,
                                 startMs: lesson.cues[idx].startMs, cueIndex: idx)
        } else {
            stopDialogue()
            unavailableAudio = true
        }
    }

    private func startBundledDialogue(_ lesson: MediaLesson, rendered: WatchTranscriptOrigin,
                                      filename: String, startMs: Int, cueIndex: Int?) {
        guard ownsAudioOrigin(rendered, lesson: lesson) else { return }
        stopDialogue()
        let endMs = cueIndex.flatMap { lesson.cues.indices.contains($0) ? lesson.cues[$0].endMs : nil }
        guard startMs >= 0, (1...1800).contains(lesson.durationSec),
              cueIndex == nil || (endMs.map { $0 > startMs } == true) else {
            unavailableAudio = true
            return
        }
        let request = WatchDialogueRequest(id: UUID(), origin: rendered, endMs: endMs)
        dialogueRequest = request
        isPreparingDialogue = true
        let rate: Float = slowSpeed ? 0.75 : 1.0
        audioPlayer.seekAndPlay(filename: filename, startMs: startMs, rate: rate,
                                admit: { ownsDialogueRequest(request, lesson: lesson) })
        dialogueTask = Task { @MainActor in
            let clock = ContinuousClock()
            let startedAt = clock.now
            var fence = WatchNativePlaybackFence(startMs: startMs, endMs: endMs,
                                                 maximumElapsedMs: lesson.durationSec * 2000 + 15_000)
            while !Task.isCancelled {
                guard ownsDialogueRequest(request, lesson: lesson) else {
                    if dialogueRequest?.id == request.id { stopDialogue() }
                    return
                }
                let parts = startedAt.duration(to: clock.now).components
                guard parts.seconds >= 0, parts.seconds <= 3600 + 15 else {
                    stopDialogue(); unavailableAudio = true; return
                }
                let elapsedMs = Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
                let position = audioPlayer.nativePositionMs
                switch fence.observe(elapsedMs: elapsedMs, preparing: audioPlayer.isPreparing,
                    acceptedStart: audioPlayer.isPlaying, nativePlaying: audioPlayer.nativeIsPlaying,
                    failed: audioPlayer.loadError != nil, confirmedFinish: audioPlayer.didFinishSuccessfully,
                    positionMs: position, durationMs: audioPlayer.nativeDurationMs) {
                case .preparing:
                    break
                case .awaitingTerminal:
                    isPreparingDialogue = false
                    isPlayingDialogue = false
                case .playing:
                    isPreparingDialogue = false
                    isPlayingDialogue = true
                    if cueIndex == nil, let position, let idx = lesson.cues.lastIndex(where: { position >= $0.startMs }) {
                        activeCueIndex = idx
                    }
                case .finished:
                    stopDialogue()
                    if cueIndex == nil { activeCueIndex = 0 }
                    return
                case .unavailable:
                    stopDialogue()
                    unavailableAudio = true
                    return
                }
                // Keep a short bounded cue check; native timing/route tests must
                // still establish the physical stop tolerance on actual hardware.
                try? await Task.sleep(for: .milliseconds(cueIndex == nil ? 80 : 20))
            }
        }
    }

    private func stopDialogue() {
        // Revoke before any stop callbacks or cancelled tasks can run.
        dialogueRequest = nil
        dialogueTask?.cancel()
        dialogueTask = nil
        isPreparingDialogue = false
        isPlayingDialogue = false
        unavailableAudio = false
        audioPlayer.stop()
    }

    private func canSubmitComprehension(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID, draft: WatchQuizDraft) -> Bool {
        ownsQuizAction(rendered, revision: revision, lesson: lesson) &&
            draft.matches(lesson: lesson, generation: quizDraftGeneration, answers: answers) &&
            WatchQuizAdmission.canSubmit(questions: lesson.questions, answers: draft.answers, alreadySubmitted: quizSubmitted)
    }

    private func submitComprehension(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID, draft: WatchQuizDraft) {
        guard canSubmitComprehension(lesson, rendered: rendered, revision: revision, draft: draft) else { return }
        let total = lesson.questions.count
        let correct = lesson.questions.filter { q in
            q.answer.matches(draft.answers[q.id] ?? "")
        }.count
        let pct = Int((Double(correct) / Double(total) * 100.0).rounded())
        quizScorePct = pct
        quizSubmitted = true
        // Local comprehension feedback only. Existing progress rows have no
        // exact lesson-version/current-owner durable writer receipt.
        // Never claim completion, blind listening, XP or saved progress.
        stopDialogue()
    }

    private func formatTimestamp(ms: Int) -> String {
        let totalSec = max(0, ms / 1000)
        return String(format: "%d:%02d", totalSec / 60, totalSec % 60)
    }
}
