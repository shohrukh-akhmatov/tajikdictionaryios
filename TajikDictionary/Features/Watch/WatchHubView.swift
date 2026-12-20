import SwiftData
import SwiftUI

struct WatchHubView: View {
    var onOpenYou: () -> Void = {}

    enum WatchSegment: String, CaseIterable, Identifiable {
        case videos, listen, read
        var id: String { rawValue }
        var title: String {
            switch self {
            case .videos: return AppLanguage.localized("Videos")
            case .listen: return AppLanguage.localized("Listen")
            case .read: return AppLanguage.localized("Read")
            }
        }
    }

    @Environment(SettingsStore.self) private var settings
    @Query private var mediaProgress: [MediaLessonProgressRecord]
    @State private var segment: WatchSegment = .videos
    @State private var showListening = false
    @State private var showSentenceDictation = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var selectedSeries: MediaSeries?
    @State private var activeLesson: MediaLesson?
    @State private var isAudioOnlyMode = false

    private var seriesList: [MediaSeries] {
        MediaCatalogRepository.shared.sortedSeries()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    ForEach(WatchSegment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.card)

                ScrollView {
                    VStack(spacing: 12) {
                        switch segment {
                        case .videos:
                            AppCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    let lessonCount = MediaCatalogRepository.shared.loadCatalog()?.lessons.count ?? 0
                                    Label("Guided Media Lessons (\(seriesList.count) Series · \(lessonCount) Lessons)", systemImage: "play.circle")
                                        .font(.headline)
                                    Text("Offline interactive dialogue transcripts, tap-to-lookup word cards, data-saver audio mode, and comprehension checks.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Toggle("Audio-Only Mode (Data Saver)", isOn: $isAudioOnlyMode)
                                        .font(.subheadline.bold())
                                        .tint(AppTheme.accent)
                                        .padding(.top, 4)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            ForEach(seriesList) { series in
                                let lessons = MediaCatalogRepository.shared.lessons(inSeries: series.id)
                                let completedCount = lessons.filter { l in
                                    mediaProgress.first(where: { $0.lessonId == l.id })?.completed == true
                                }.count
                                AppCard {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            Text(series.title)
                                                .font(.headline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            Spacer()
                                            Text("\(completedCount)/\(lessons.count)")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(AppTheme.textSecondary)
                                            Text(series.cefrLevel)
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(AppTheme.accent)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                        }

                                        Text(series.description)
                                            .font(.subheadline)
                                            .foregroundStyle(AppTheme.textSecondary)

                                        if let firstLine = lessons.first?.cues.first?.text {
                                            HStack {
                                                Image(systemName: "captions.bubble")
                                                    .font(.caption)
                                                Text("\"\(firstLine)\"")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.textPrimary)
                                            }
                                            .padding(10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 8))
                                        }

                                        Button {
                                            selectedSeries = series
                                        } label: {
                                            Label("Browse Lessons (\(lessons.count))", systemImage: "play.fill")
                                                .font(.headline)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 10)
                                        }
                                        .buttonStyle(.adaptiveBorderedProminent)
                                        .tint(AppTheme.accent)
                                    }
                                    .padding(16)
                                }
                            }

                        case .listen:
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(AppLanguage.localized("Hands-free Listening"), systemImage: "headphones")
                                        .font(.headline)
                                    Text(AppLanguage.localized("Spaced audio review while walking or commuting"))
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        showListening = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(settings.plusActive ? "Sentence Dictation Drill" : "Sentence Dictation Drill · Plus", systemImage: "ear.and.waveform")
                                        .font(.headline)
                                    Text("Practice bundled English sentences with 0.75× speed control, word tiles, and connected speech notes.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button("Start Sentence Drill") {
                                        showSentenceDictation = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        case .read:
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("Graded Readers (i+1)", systemImage: "books.vertical")
                                        .font(.headline)
                                    Text("Read CEFR stories matched to your known vocabulary and mine useful chunks into FSRS.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button("Open Graded Readers") {
                                        showGradedReader = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }

                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(AppLanguage.localized("Contextual Reader"), systemImage: "book")
                                        .font(.headline)
                                    Text(AppLanguage.localized("Paste any text, tap words to save & learn"))
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        showReader = true
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
            }
            .navigationTitle(AppLanguage.localized("Watch"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .sheet(item: $selectedSeries) { series in
                seriesLessonsSheet(series)
            }
            .fullScreenCover(item: $activeLesson) { lesson in
                MediaLessonPlayerView(lessonId: lesson.id, initialAudioOnly: isAudioOnlyMode) {
                    activeLesson = nil
                }
            }
            .fullScreenCover(isPresented: $showListening) {
                ListeningSessionView()
            }
            .fullScreenCover(isPresented: $showSentenceDictation) {
                if settings.plusActive {
                    sentenceDrill
                } else {
                    StudyLockScreen(message: "Unlock sentence dictation and listening drills.")
                }
            }
            .fullScreenCover(isPresented: $showReader) {
                ReaderView()
            }
            .fullScreenCover(isPresented: $showGradedReader) {
                GradedReaderView()
            }
        }
    }

    private var sentenceDrill: some View {
        let sample = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true).first
        let transcript = sample?.text ?? "Good morning welcome to Dushanbe"
        let words = transcript.split(separator: " ").map(String.init)
        let targetWord = words.max(by: { $0.count < $1.count }) ?? "morning"
        let mask = transcript.replacingOccurrences(of: targetWord, with: "___", options: .caseInsensitive)
        return NavigationStack {
            ListeningQuizView(
                item: ListeningSentenceItem(
                    id: sample?.asset ?? "en_sentence_1",
                    transcript: transcript,
                    clozeMask: mask,
                    accepted: [targetWord],
                    connectedSpeechNotes: ["Function words link smoothly at natural speed. Tap 0.75× to isolate consonants."],
                    translationTg: nil,
                    audioFile: sample?.asset ?? "en_sentence_1.mp3"
                ),
                targetLanguage: .english,
                onComplete: { _ in showSentenceDictation = false }
            )
            .navigationTitle("Sentence Dictation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showSentenceDictation = false }
                }
            }
        }
    }

    @ViewBuilder
    private func seriesLessonsSheet(_ series: MediaSeries) -> some View {
        let lessons = MediaCatalogRepository.shared.lessons(inSeries: series.id)
        NavigationStack {
            List(lessons) { lesson in
                let prog = mediaProgress.first { $0.lessonId == lesson.id }
                Button {
                    selectedSeries = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        activeLesson = lesson
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(lesson.sequenceNo). \(lesson.title)")
                                .font(.headline)
                                .foregroundStyle(AppTheme.textPrimary)
                            Text(lesson.objective)
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        if let prog, prog.completed {
                            Label("\(prog.comprehensionScorePct)%", systemImage: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.green)
                        } else {
                            Image(systemName: "play.circle.fill")
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                }
            }
            .navigationTitle(series.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { selectedSeries = nil }
                }
            }
        }
    }
}
