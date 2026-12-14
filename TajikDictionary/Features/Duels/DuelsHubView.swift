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

private struct DuelMove: Identifiable {
    let id = UUID()
    let player: String
    let word: String
    let isBot: Bool
}

private let sampleBotVocab: [Character: [String]] = [
    "e": ["egg", "elephant", "eagle", "earth", "example"],
    "g": ["garden", "green", "glass", "giant", "gift"],
    "n": ["night", "notebook", "nature", "number", "nest"],
    "t": ["tree", "train", "table", "tiger", "town"],
    "d": ["dushanbe", "day", "door", "desk", "duck"],
    "k": ["key", "kitchen", "king", "kite", "kitten"],
    "r": ["rain", "river", "road", "room", "ruler"]
]

struct DuelsHubView: View {
    var onOpenYou: () -> Void = {}
    @State private var segment: DuelsSegment = .chain
    @State private var showSprint = false

    // Word Chain Bot state
    @State private var typedWord = ""
    @State private var moveHistory: [DuelMove] = [
        DuelMove(player: "Practice Bot", word: "dushanbe", isBot: true)
    ]
    @State private var userScore = 0
    @State private var botScore = 0
    @State private var isBotThinking = false

    private var lastLetter: Character {
        moveHistory.last?.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().last ?? "e"
    }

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
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Label("1v1 Practice Bot Duel", systemImage: "antenna.radiowaves.left.and.right")
                                            .font(.headline)
                                        Spacer()
                                        Text("You: \(userScore) XP")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(AppTheme.accent)
                                        Text("Bot: \(botScore) XP")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }

                                    HStack {
                                        Text("Target Letter: '\(String(lastLetter).uppercased())'")
                                            .font(.headline)
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                                    HStack {
                                        TextField("Word starting with '\(String(lastLetter).uppercased())'", text: $typedWord)
                                            .textFieldStyle(.roundedBorder)
                                            .autocapitalization(.none)
                                            .disabled(isBotThinking)

                                        Button {
                                            submitUserMove()
                                        } label: {
                                            Image(systemName: "paperplane.fill")
                                                .font(.headline)
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        .disabled(typedWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBotThinking)
                                    }
                                }
                                .padding(16)
                            }

                            Text("Move History")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            ForEach(moveHistory.reversed()) { move in
                                AppCard(backgroundColor: move.isBot ? AppTheme.card : AppTheme.accent.opacity(0.1)) {
                                    HStack {
                                        Text("\(move.player): \(move.word)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Spacer()
                                        Text("+\(move.word.count * 10) XP")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(move.isBot ? AppTheme.textSecondary : AppTheme.accent, in: Capsule())
                                    }
                                    .padding(12)
                                }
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

    private func submitUserMove() {
        let input = typedWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !input.isEmpty, !isBotThinking else { return }

        guard input.first == lastLetter else { return }
        guard !moveHistory.contains(where: { $0.word.lowercased() == input }) else { return }

        moveHistory.append(DuelMove(player: "You", word: input, isBot: false))
        userScore += input.count * 10
        typedWord = ""
        isBotThinking = true

        Task {
            try? await Task.sleep(for: .seconds(1.2))
            let nextReqChar = input.last ?? "e"
            let candidates = sampleBotVocab[nextReqChar] ?? ["apple", "orange", "end", "entry"]
            let botWord = candidates.first(where: { w in !moveHistory.contains(where: { $0.word.lowercased() == w }) }) ?? "word"
            moveHistory.append(DuelMove(player: "Practice Bot", word: botWord, isBot: true))
            botScore += botWord.count * 10
            isBotThinking = false
        }
    }
}
