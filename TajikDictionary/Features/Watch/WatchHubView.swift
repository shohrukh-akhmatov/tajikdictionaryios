import Foundation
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

    @Query private var mediaProgress: [MediaLessonProgressRecord]
    @State private var segment: WatchSegment = .videos
    @State private var showListening = false
    @State private var showSentenceDictation = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var selectedSeries: WatchHubSeriesSelection?
    @State private var activeLesson: MediaLesson?
    @State private var isAudioOnlyMode = false

    @State private var catalogLoad = WatchHubCatalogLoad()

    var body: some View {
        let request = catalogLoad.request
        return NavigationStack {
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
                            switch catalogLoad.phase {
                            case .loading:
                                ProgressView(AppLanguage.localized("Loading video lessons…"))
                                    .padding(24)
                            case .empty:
                                ContentUnavailableView {
                                    Label(AppLanguage.localized("No video lessons available"), systemImage: "play.circle")
                                }
                            case .unavailable:
                                ContentUnavailableView {
                                    Label(AppLanguage.localized("Video lessons could not be loaded"), systemImage: "exclamationmark.circle")
                                } description: {
                                    EmptyView()
                                } actions: {
                                    Button(AppLanguage.localized("Retry loading video lessons")) {
                                        catalogLoad.retry(expected: request)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            case .ready(let catalog):
                                AppCard {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Label("Guided Media Lessons (\(catalog.series.count) Series · \(catalog.lessonCount) Lessons)", systemImage: "play.circle")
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

                                ForEach(catalog.series) { series in
                                    let lessons = catalog.lessonsBySeries[series.id, default: []]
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
                                                selectedSeries = WatchHubSeriesSelection(series: series, lessons: lessons)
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
                                    Label("Sentence Dictation Drill", systemImage: "ear.and.waveform")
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
            .task(id: request) {
                await loadCatalog(for: request)
            }
            .sheet(item: $selectedSeries) { selection in
                seriesLessonsSheet(selection)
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
                let sample = PrebundledAudioCatalog.shared.sentenceEntries(for: .english, naturalOnly: true).first
                let transcript = sample?.text ?? "Good morning welcome to Dushanbe"
                let words = transcript.split(separator: " ").map(String.init)
                let targetWord = words.max(by: { $0.count < $1.count }) ?? "morning"
                let mask = transcript.replacingOccurrences(of: targetWord, with: "___", options: .caseInsensitive)
                NavigationStack {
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
            .fullScreenCover(isPresented: $showReader) {
                ReaderView()
            }
            .fullScreenCover(isPresented: $showGradedReader) {
                GradedReaderView()
            }
        }
    }

    @MainActor
    private func loadCatalog(for request: UUID) async {
        guard !Task.isCancelled, let attempt = catalogLoad.begin(expected: request) else { return }
        let loaded = await Task.detached(priority: .userInitiated) {
            WatchHubCatalogPhase.load { MediaCatalogRepository.shared.loadCatalog() }
        }.value
        guard !Task.isCancelled else { return }
        catalogLoad.finish(loaded, expected: request, attempt: attempt)
    }

    @ViewBuilder
    private func seriesLessonsSheet(_ selection: WatchHubSeriesSelection) -> some View {
        NavigationStack {
            List(selection.lessons) { lesson in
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
            .navigationTitle(selection.series.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { selectedSeries = nil }
                }
            }
        }
    }
}

private struct WatchHubSeriesSelection: Identifiable {
    var id: String { series.id }
    let series: MediaSeries
    let lessons: [MediaLesson]
}

struct WatchHubCatalogSnapshot: Sendable {
    let series: [MediaSeries]
    let lessonsBySeries: [String: [MediaLesson]]
    let lessonCount: Int
}

enum WatchHubCatalogPhase: Sendable {
    case loading
    case empty
    case unavailable
    case ready(WatchHubCatalogSnapshot)

    static func load(_ read: () throws -> MediaCatalogSeed?) -> Self {
        guard let seed = try? read() else { return .unavailable }
        let seriesIDs = Set(seed.series.map(\.id))
        let lessonIDs = Set(seed.lessons.map(\.id))
        guard seriesIDs.count == seed.series.count,
              lessonIDs.count == seed.lessons.count,
              seed.lessons.allSatisfy({ seriesIDs.contains($0.seriesId) })
        else { return .unavailable }
        guard !seed.lessons.isEmpty else { return .empty }
        let lessonsBySeries = Dictionary(grouping: seed.lessons, by: \.seriesId)
            .mapValues { $0.sorted { $0.sequenceNo < $1.sequenceNo } }
        return .ready(WatchHubCatalogSnapshot(
            series: seed.series.sorted { $0.sortOrder < $1.sortOrder },
            lessonsBySeries: lessonsBySeries,
            lessonCount: seed.lessons.count
        ))
    }
}

/// One completed load per request. A canceled mount can start again; a rendered failure cannot.
struct WatchHubCatalogLoad {
    private(set) var request = UUID()
    private(set) var phase: WatchHubCatalogPhase = .loading
    private var active: UUID?
    private var completed: UUID?

    mutating func begin(expected: UUID) -> UUID? {
        guard expected == request, completed != expected else { return nil }
        let attempt = UUID()
        active = attempt
        phase = .loading
        return attempt
    }

    mutating func finish(_ result: WatchHubCatalogPhase, expected: UUID, attempt: UUID) {
        guard expected == request, active == attempt else { return }
        active = nil
        completed = expected
        phase = result
    }

    mutating func retry(expected: UUID) {
        guard expected == request, case .unavailable = phase else { return }
        request = UUID()
        phase = .loading
        active = nil
    }
}
