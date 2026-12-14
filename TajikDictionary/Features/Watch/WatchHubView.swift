import SwiftUI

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

private struct VideoSeriesItem: Identifiable {
    let id: String
    let title: String
    let description: String
    let level: String
    let lessonCount: Int
    let sampleTranscript: String
}

private let mediaSeriesList: [VideoSeriesItem] = [
    VideoSeriesItem(
        id: "series_travel_basics",
        title: "Travel & Getting Around",
        description: "4 practical dialogues at the station, airport, hotel, and city streets.",
        level: "A2",
        lessonCount: 4,
        sampleTranscript: "Good morning! Excuse me, which platform does the train leave from?"
    ),
    VideoSeriesItem(
        id: "series_work_interviews",
        title: "Work & Job Interviews",
        description: "4 short workplace episodes covering interviews, meetings, schedules, and projects.",
        level: "B1",
        lessonCount: 4,
        sampleTranscript: "Could you briefly describe your work experience with language projects?"
    ),
    VideoSeriesItem(
        id: "series_everyday_stories",
        title: "Everyday Conversations",
        description: "4 natural conversations with family, friends, cafe orders, and health visits.",
        level: "A2",
        lessonCount: 4,
        sampleTranscript: "Hello! I would like to order hot tea and fresh bread, please."
    ),
]

struct WatchHubView: View {
    var onOpenYou: () -> Void = {}
    @State private var segment: WatchSegment = .videos
    @State private var showListening = false
    @State private var showReader = false
    @State private var selectedVideo: VideoSeriesItem?
    @State private var isAudioOnlyMode = false

    // In a full implementation, we instantiate AVPlayer here:
    // @State private var avPlayer = AVPlayer()
    // We would fetch MEDIA_SERIES from Supabase:
    // @State private var mediaSeries: [VideoSeriesItem] = []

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
                                    Label("Short-Form Video Pilot (3 Series · 12 Lessons)", systemImage: "play.circle")
                                        .font(.headline)
                                    Text("Interactive captions, tap-to-lookup dictionary cards, data-saver streaming, and active comprehension checks.")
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

                            ForEach(mediaSeriesList) { series in
                                AppCard {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            Text(series.title)
                                                .font(.headline)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            Spacer()
                                            Text(series.level)
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(AppTheme.accent)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                        }

                                        Text(series.description)
                                            .font(.subheadline)
                                            .foregroundStyle(AppTheme.textSecondary)

                                        HStack {
                                            Image(systemName: "captions.bubble")
                                                .font(.caption)
                                            Text("\"\(series.sampleTranscript)\"")
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.textPrimary)
                                        }
                                        .padding(10)
                                        .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 8))

                                        Button {
                                            selectedVideo = series
                                        } label: {
                                            Label("Watch & Practice (\(series.lessonCount) Lessons)", systemImage: "play.fill")
                                                .font(.headline)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 10)
                                        }
                                        .buttonStyle(.borderedProminent)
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
                                    .buttonStyle(.borderedProminent)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        case .read:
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
                                    .buttonStyle(.borderedProminent)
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
            .fullScreenCover(isPresented: $showListening) {
                ListeningSessionView()
            }
            .fullScreenCover(isPresented: $showReader) {
                ReaderView()
            }
        }
    }
}
