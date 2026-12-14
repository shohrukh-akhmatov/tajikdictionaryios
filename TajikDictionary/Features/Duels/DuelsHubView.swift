import SwiftUI

enum DuelsSegment: String, CaseIterable, Identifiable {
    case chain, leagues, sprint
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chain: return AppLanguage.localized("Word-Chain")
        case .leagues: return AppLanguage.localized("Leagues")
        case .sprint: return AppLanguage.localized("Sprint")
        }
    }
}

struct DuelsHubView: View {
    var onOpenYou: () -> Void = {}
    @State private var segment: DuelsSegment = .chain
    @State private var showSprint = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    ForEach(DuelsSegment.allCases) { item in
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
                        case .chain:
                            AppCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("1v1 Word-Chain Duel", systemImage: "gamecontroller")
                                        .font(.headline)
                                    Text("Text-first word retrieval across Tajik, Russian, English & Uzbek with post-match FSRS vocabulary review.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        case .leagues:
                            AppCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("Per-Language Leagues (Bronze–Diamond)", systemImage: "trophy")
                                        .font(.headline)
                                    Text("Separate skill ratings per language. Zero pay-to-win and optional public visibility.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        case .sprint:
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("Weekly Vocabulary Sprint", systemImage: "bolt.fill")
                                        .font(.headline)
                                    Text("Test your fast lexical recall in a focused 10-card round.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Button(AppLanguage.localized("Study")) {
                                        showSprint = true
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
            .navigationTitle(AppLanguage.localized("Duels"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .fullScreenCover(isPresented: $showSprint) {
                WordGameView(source: .smartMix, roundSize: 10)
            }
        }
    }
}
