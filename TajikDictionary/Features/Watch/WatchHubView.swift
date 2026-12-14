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

struct WatchHubView: View {
    var onOpenYou: () -> Void = {}
    @State private var segment: WatchSegment = .videos
    @State private var showListening = false
    @State private var showReader = false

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
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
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
