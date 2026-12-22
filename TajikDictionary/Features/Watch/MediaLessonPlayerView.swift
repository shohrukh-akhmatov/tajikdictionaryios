import AVFoundation
import SwiftData
import SwiftUI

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

    static func canSubmit(questions: [MediaQuestion], answers: [String: String], alreadySubmitted: Bool) -> Bool {
        guard !alreadySubmitted, hasValidQuestionIDs(questions) else { return false }
        return questions.allSatisfy { question in
            guard let answer = answers[question.id] else { return false }
            return !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

struct MediaLessonPlayerView: View {
    let lessonId: String
    var initialAudioOnly: Bool = false
    var onClose: () -> Void = {}

    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordProfileOrigin
    @Environment(SettingsStore.self) private var settings
    @Query private var mediaProgress: [MediaLessonProgressRecord]

    @State private var lesson: MediaLesson?
    @State private var isAudioOnly: Bool = false
    @State private var activeCueIndex: Int = 0
    @State private var isPlayingDialogue = false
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

    init(lessonId: String, initialAudioOnly: Bool = false, onClose: @escaping () -> Void = {}) {
        self.lessonId = lessonId
        self.initialAudioOnly = initialAudioOnly
        self.onClose = onClose
        _isAudioOnly = State(initialValue: initialAudioOnly)
    }

    private var existingRecord: MediaLessonProgressRecord? {
        mediaProgress.first { $0.lessonId == lessonId }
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
                            headerPlayerCard(lesson, showsTranscript: showsTranscript)

                            Toggle("Data-Saver Audio Only", isOn: $isAudioOnly)
                                .tint(AppTheme.accent)

                            listenFirstControls(lesson, rendered: rendered, revision: revision,
                                                showsTranscript: showsTranscript)

                            if showsTranscript {
                                Divider()
                                transcriptSection(lesson, rendered: rendered, revision: revision)
                            }

                            if WatchQuizAdmission.hasValidQuestionIDs(lesson.questions),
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
            .navigationTitle(presentedLesson?.title ?? "Media Lesson")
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
                if permittedLookup?.id == item.id {
                    QuickLookupSheetView(query: item.word) { _ in }
                }
            }
            .onAppear { beginTranscriptVisit() }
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
                        playSingleCue(idx: idx, lesson: lesson)
                    } label: {
                        Label("Replay line", systemImage: "speaker.wave.2.fill")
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
                    playSingleCue(idx: activeCueIndex, lesson: lesson)
                } label: {
                    Label("Replay line", systemImage: "speaker.wave.2.fill")
                }
                .buttonStyle(.adaptivePlain)
                .disabled(!listenFirst.hasAdopted(rendered))
            }
        }
    }

    private func transcriptOrigin(for lesson: MediaLesson) -> WatchTranscriptOrigin? {
        let profile = settings.activeProfile
        let activation = settings.savedWordActivation
        let containerID = ObjectIdentifier(modelContext.container)
        guard let visit = transcriptVisit, let loaded = self.lesson, loaded == lesson,
              lesson.id.utf8.elementsEqual(lessonId.utf8),
              profile.id.utf8.elementsEqual(settings.activeProfileId.utf8),
              settings.profiles.contains(where: {
                  $0.id.utf8.elementsEqual(profile.id.utf8) && $0.createdAtMs == profile.createdAtMs
              }),
              savedWordProfileOrigin == SavedWordProfileOrigin(profileID: profile.id, activation: activation,
                                                              containerID: containerID) else { return nil }
        return WatchTranscriptOrigin(visit: visit, lesson: lesson, profileID: Array(profile.id.utf8),
                                     profileCreatedAtMs: profile.createdAtMs, profileActivation: activation,
                                     containerID: containerID)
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
        if listenFirst.adopt(current) { selectedWordForLookup = nil }
        reconcileQuizOrigin()
    }

    // The same registered local learner/context and study-session authority used
    // by WordGame launches; capture is read-only, not a new practice receipt.
    private func quizOrigin(for lesson: MediaLesson) -> WatchQuizOrigin? {
        guard let transcript = transcriptOrigin(for: lesson),
              let learner = WordGameLaunchOrigin.capture(
                  settings: settings, context: modelContext, origin: savedWordProfileOrigin
              ) else { return nil }
        return WatchQuizOrigin(transcript: transcript, learner: learner)
    }

    private func reconcileQuizOrigin() {
        let current = lesson.flatMap { quizOrigin(for: $0) }
        guard adoptedQuizOrigin != current else { return }
        adoptedQuizOrigin = current
        quizRevision = UUID()
        answers = [:]
        quizSubmitted = false
        quizScorePct = 0
    }

    private func ownsQuizAction(_ rendered: WatchQuizOrigin?, revision: UUID, lesson: MediaLesson) -> Bool {
        WatchQuizAdmission.hasValidQuestionIDs(lesson.questions) &&
        WatchQuizAdmission.ownsAction(
            from: rendered, revision: revision, adopted: adoptedQuizOrigin,
            current: quizOrigin(for: lesson), currentRevision: quizRevision
        )
    }

    private func beginTranscriptVisit() {
        transcriptVisit = UUID()
        lesson = MediaCatalogRepository.shared.lesson(id: lessonId)
        reconcileTranscriptOrigin()
    }

    private func endTranscriptVisit() {
        transcriptVisit = nil
        reconcileTranscriptOrigin()
    }

    private func headerPlayerCard(_ lesson: MediaLesson, showsTranscript: Bool) -> some View {
        AppCard(cornerRadius: 18, backgroundColor: isAudioOnly ? AppTheme.cardSubtle : AppTheme.accentSoft.opacity(0.45)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PosBadge(label: lesson.cefrLevel)
                    Text(lesson.objective)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if showsTranscript, isPlayingDialogue, lesson.cues.indices.contains(activeCueIndex) {
                    Text("\"\(lesson.cues[activeCueIndex].text)\"")
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                } else {
                    Text(isAudioOnly ? "Offline Audio Dialogue Mode" : "Offline Guided Dialogue Mode")
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                }

                HStack(spacing: 12) {
                    Button {
                        if isPlayingDialogue {
                            stopDialogue()
                        } else {
                            startDialogue(lesson)
                        }
                    } label: {
                        Label(
                            isPlayingDialogue ? "Pause" : "Play Full Lesson",
                            systemImage: isPlayingDialogue ? "pause.circle.fill" : "play.circle.fill"
                        )
                        .font(.subheadline.bold())
                    }
                    .buttonStyle(.adaptiveBorderedProminent)

                    Button {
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
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func comprehensionSection(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID) -> some View {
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
                        TextField("Type answer…", text: Binding(
                            get: { ownsQuizAction(rendered, revision: revision, lesson: lesson) ? (answers[q.id] ?? "") : "" },
                            set: { value in
                                guard !quizSubmitted, ownsQuizAction(rendered, revision: revision, lesson: lesson) else { return }
                                answers[q.id] = value
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .disabled(quizSubmitted)
                    }

                    if quizSubmitted {
                        let ok = q.answer.matches(answers[q.id] ?? "")
                        Text(ok ? "Correct!" : "Answer: \(q.answer.displayValue)")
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
                    Text("Lesson Score: \(quizScorePct)%")
                        .font(.headline)
                    Spacer()
                    Button("Done") {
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
                submitComprehension(lesson, rendered: rendered, revision: revision)
            } label: {
                Text("Check Comprehension")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)
            .disabled(!canSubmitComprehension(lesson, rendered: rendered, revision: revision))
        }
    }

    private func startDialogue(_ lesson: MediaLesson) {
        stopDialogue()
        isPlayingDialogue = true
        let rate: Float = slowSpeed ? 0.75 : 1.0
        if let audioUrl = lesson.audioOnlyUrl, !audioUrl.isEmpty {
            let startMs = lesson.cues.indices.contains(activeCueIndex) ? lesson.cues[activeCueIndex].startMs : 0
            audioPlayer.seekAndPlay(filename: audioUrl, startMs: startMs, rate: rate)
            if audioPlayer.loadError == nil {
                dialogueTask = Task { @MainActor in
                    while !Task.isCancelled && isPlayingDialogue {
                        if !audioPlayer.isPlaying {
                            isPlayingDialogue = false
                            activeCueIndex = 0
                            break
                        }
                        let posMs = audioPlayer.currentTimeMs
                        if let idx = lesson.cues.lastIndex(where: { posMs >= $0.startMs }) {
                            activeCueIndex = idx
                        }
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                }
                return
            }
        }
        // Fallback when bundled MP3 is unavailable
        dialogueTask = Task { @MainActor in
            for idx in activeCueIndex..<lesson.cues.count {
                guard !Task.isCancelled && isPlayingDialogue else { break }
                activeCueIndex = idx
                let cue = lesson.cues[idx]
                speakText(cue.text)
                let durationSec = max(2.2, Double(cue.endMs - cue.startMs) / 1000.0)
                let adjusted = slowSpeed ? durationSec * 1.25 : durationSec
                try? await Task.sleep(for: .seconds(adjusted))
            }
            if !Task.isCancelled {
                isPlayingDialogue = false
                activeCueIndex = 0
            }
        }
    }

    private func playSingleCue(idx: Int, lesson: MediaLesson) {
        stopDialogue()
        activeCueIndex = idx
        let cue = lesson.cues[idx]
        let rate: Float = slowSpeed ? 0.75 : 1.0
        if let audioUrl = lesson.audioOnlyUrl, !audioUrl.isEmpty {
            audioPlayer.seekAndPlay(filename: audioUrl, startMs: cue.startMs, rate: rate)
            if audioPlayer.loadError == nil {
                isPlayingDialogue = true
                let stopAtMs = cue.endMs
                dialogueTask = Task { @MainActor in
                    while !Task.isCancelled && audioPlayer.isPlaying {
                        if audioPlayer.currentTimeMs >= stopAtMs {
                            audioPlayer.stop()
                            isPlayingDialogue = false
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                }
                return
            }
        }
        speakText(cue.text)
    }

    private func speakText(_ text: String) {
        let rate: Float = slowSpeed ? 0.36 : settings.avSpeechRate
        SpeechSpeaker.shared.speak(text, language: .english, rate: rate)
    }

    private func stopDialogue() {
        dialogueTask?.cancel()
        dialogueTask = nil
        isPlayingDialogue = false
        audioPlayer.stop()
        SpeechSpeaker.shared.stop()
        SentenceAudioPlayer.shared.stop()
    }

    private func canSubmitComprehension(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID) -> Bool {
        ownsQuizAction(rendered, revision: revision, lesson: lesson) &&
            WatchQuizAdmission.canSubmit(
                questions: lesson.questions,
                answers: answers,
                alreadySubmitted: quizSubmitted
            )
    }

    private func submitComprehension(_ lesson: MediaLesson, rendered: WatchQuizOrigin?, revision: UUID) {
        guard canSubmitComprehension(lesson, rendered: rendered, revision: revision) else { return }
        let total = lesson.questions.count
        let correct = lesson.questions.filter { q in
            q.answer.matches(answers[q.id] ?? "")
        }.count
        let pct = Int((Double(correct) / Double(total) * 100.0).rounded())
        quizScorePct = pct
        quizSubmitted = true
        // A comprehension answer is not evidence that blind listening completed.
        // Persist only the computed quiz score; the existing 66% completion rule
        // and any previously stored blind-listening flag are left unchanged.
        persistProgress(lesson: lesson, blindListenDone: false, scorePct: pct)
    }

    private func persistProgress(lesson: MediaLesson, blindListenDone: Bool, scorePct: Int) {
        let cueMs = lesson.cues.indices.contains(activeCueIndex) ? Int64(lesson.cues[activeCueIndex].startMs) : 0
        if let existing = existingRecord {
            existing.lastPositionMs = cueMs
            existing.blindListenDone = existing.blindListenDone || blindListenDone
            existing.comprehensionScorePct = max(existing.comprehensionScorePct, scorePct)
            existing.completed = existing.completed || scorePct >= 66 || blindListenDone
            existing.updatedAt = .now
        } else {
            modelContext.insert(MediaLessonProgressRecord(
                lessonId: lesson.id,
                seriesId: lesson.seriesId,
                lastPositionMs: cueMs,
                blindListenDone: blindListenDone,
                comprehensionScorePct: scorePct,
                completed: scorePct >= 66 || blindListenDone,
                downloadedBytes: 0,
                updatedAt: .now
            ))
        }
        try? modelContext.save()
    }

    private func formatTimestamp(ms: Int) -> String {
        let totalSec = max(0, ms / 1000)
        return String(format: "%d:%02d", totalSec / 60, totalSec % 60)
    }
}
