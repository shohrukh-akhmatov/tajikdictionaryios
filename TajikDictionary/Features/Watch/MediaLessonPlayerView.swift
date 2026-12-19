import AVFoundation
import SwiftData
import SwiftUI

private struct MediaLookupWord: Identifiable {
    let id = UUID()
    let word: String
}

struct MediaLessonPlayerView: View {
    let lessonId: String
    var initialAudioOnly: Bool = false
    var onClose: () -> Void = {}

    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var mediaProgress: [MediaLessonProgressRecord]

    @State private var lesson: MediaLesson?
    @State private var isAudioOnly: Bool = false
    @State private var activeCueIndex: Int = 0
    @State private var isPlayingDialogue = false
    @State private var slowSpeed = false
    @State private var dialogueTask: Task<Void, Never>?
    @State private var selectedWordForLookup: MediaLookupWord?
    @State private var audioPlayer = BundledSentenceAudioPlayer()

    // Comprehension check state
    @State private var answers: [String: String] = [:]
    @State private var quizSubmitted = false
    @State private var quizScorePct = 0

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
        NavigationStack {
            Group {
                if let lesson {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            headerPlayerCard(lesson)

                            Toggle("Data-Saver Audio Only", isOn: $isAudioOnly)
                                .tint(AppTheme.accent)

                            Divider()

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
                                                guard !cleanWord.isEmpty else { return }
                                                selectedWordForLookup = MediaLookupWord(word: cleanWord)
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

                            if !lesson.questions.isEmpty {
                                Divider()
                                comprehensionSection(lesson)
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
            .navigationTitle(lesson?.title ?? "Media Lesson")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        stopDialogue()
                        onClose()
                    }
                }
            }
            .sheet(item: $selectedWordForLookup) { item in
                QuickLookupSheetView(query: item.word) { _ in }
            }
            .onAppear {
                lesson = MediaCatalogRepository.shared.lesson(id: lessonId)
            }
            .onDisappear {
                stopDialogue()
            }
        }
    }

    private func headerPlayerCard(_ lesson: MediaLesson) -> some View {
        AppCard(cornerRadius: 18, backgroundColor: isAudioOnly ? AppTheme.cardSubtle : AppTheme.accentSoft.opacity(0.45)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PosBadge(label: lesson.cefrLevel)
                    Text(lesson.objective)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if isPlayingDialogue, lesson.cues.indices.contains(activeCueIndex) {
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
    private func comprehensionSection(_ lesson: MediaLesson) -> some View {
        Text("Comprehension Check")
            .font(.headline)

        ForEach(lesson.questions) { q in
            AppCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(q.prompt)
                        .font(.subheadline.weight(.semibold))

                    if let replayIndex = questionReplayCueIndex(q, in: lesson) {
                        Button {
                            playSingleCue(idx: replayIndex, lesson: lesson)
                        } label: {
                            Label("Replay line", systemImage: "speaker.wave.2.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                        .buttonStyle(.adaptivePlain)
                    }

                    let opts = q.effectiveOptions
                    if !opts.isEmpty {
                        ForEach(opts, id: \.self) { opt in
                            let chosen = answers[q.id] == opt
                            Button {
                                guard !quizSubmitted else { return }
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
                            get: { answers[q.id] ?? "" },
                            set: { answers[q.id] = $0 }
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
                    Button("Done") { onClose() }
                        .buttonStyle(.adaptiveBorderedProminent)
                }
                .padding(14)
            }
        } else {
            Button {
                submitComprehension(lesson)
            } label: {
                Text("Check Comprehension")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)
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
                            persistProgress(lesson: lesson, blindListenDone: true, scorePct: existingRecord?.comprehensionScorePct ?? 0)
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
                persistProgress(lesson: lesson, blindListenDone: true, scorePct: existingRecord?.comprehensionScorePct ?? 0)
            }
        }
    }

    private func questionReplayCueIndex(_ question: MediaQuestion, in lesson: MediaLesson) -> Int? {
        let start = question.segmentStartMs
        let end = question.segmentEndMs
        guard start >= 0, end > start else { return nil }

        var match: Int?
        for (index, cue) in lesson.cues.enumerated() where cue.startMs == start && cue.endMs == end {
            guard match == nil else { return nil }
            match = index
        }
        return match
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

    private func submitComprehension(_ lesson: MediaLesson) {
        let total = max(1, lesson.questions.count)
        let correct = lesson.questions.filter { q in
            q.answer.matches(answers[q.id] ?? "")
        }.count
        let pct = Int((Double(correct) / Double(total) * 100.0).rounded())
        quizScorePct = pct
        quizSubmitted = true
        persistProgress(lesson: lesson, blindListenDone: true, scorePct: pct)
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
