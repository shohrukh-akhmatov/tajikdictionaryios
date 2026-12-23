import SwiftData
import SwiftUI

extension BotDifficulty {
    var opponentLabel: String { "\(AppLanguage.localized("Bot")) · \(name)" }
    var practiceTitle: String { AppLanguage.localized("Practice with bot \(name)") }
}

enum DuelsSegment: String, CaseIterable, Identifiable {
    case chain, championship, leagues
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chain: return AppLanguage.localized("Word-Chain")
        case .championship: return AppLanguage.localized("Championship")
        case .leagues: return AppLanguage.localized("Leagues")
        }
    }
}

private struct ChampionsArchiveResponse: Decodable {
    let weeks: [ChampionWeek]
}

private struct ChampionWeek: Decodable, Identifiable {
    var id: String { week }
    let week: String
    let winners: [String]
}

/// Public static archive only; no learner, query, referral or live roster is sent.
enum HallOfChampionsAccess {
    static func destination(renderedOrigin: WordGameLaunchOrigin?,
                            observedOrigin: WordGameLaunchOrigin?,
                            renderedMount: UUID?, currentMount: UUID?) -> URL? {
        guard let renderedOrigin, renderedOrigin.owner.kind == .adult,
              renderedOrigin.matches(observedOrigin),
              let renderedMount, renderedMount == currentMount else { return nil }
        return URL(string: "https://jahon.web.app/champions")
    }

    @MainActor
    static func destination(renderedOrigin: WordGameLaunchOrigin?,
                            settings: SettingsStore, context: ModelContext,
                            mountedOrigin: SavedWordProfileOrigin?,
                            renderedMount: UUID?, currentMount: UUID?) -> URL? {
        destination(renderedOrigin: renderedOrigin,
                    observedOrigin: WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
                    renderedMount: renderedMount, currentMount: currentMount)
    }
}

struct DuelsHubView: View {
    var onOpenYou: () -> Void = {}
    @Binding var pendingInviteCode: String

    @Environment(SettingsStore.self) private var settings
    @State private var segment: DuelsSegment = .chain
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @Environment(\.privateCallService) private var privateCallService
    @Environment(\.privateCallIngressHandoff) private var privateCallIncoming
    @Environment(\.openURL) private var openURL
    @State private var hallMount: UUID?
    @State private var privateCallEpoch = UUID()
    @State private var privateCallController = PrivateCallCreatorController()

    private let selectedLang = "en"
    private let selectedFormat = "classic"
    @State private var botDifficulty: BotDifficulty = .medium
    @State private var selectedTimerPolicy = "per_turn_45s"

    private enum MatchesCheckState: Equatable {
        case notChecked, checking, unconfirmed, available
    }

    @State private var activeDuelConfig: DuelLaunchConfig?
    @State private var isStartingOnlineMatch = false
    @State private var matchesCheckState: MatchesCheckState = .notChecked
    @State private var statusMessage: String?
    @State private var activeMatches: [SupabaseSyncClient.RemoteDuelMatch] = []
    @State private var leagueSnapshot: (key: String, expires: Date, cohort: SupabaseSyncClient.DuelLeagueCohort)?
    @State private var leaguesEnabled = false
    @State private var leagueUnavailable = false
    @State private var updatingLeagueOptOut = false

    @State private var championWeeks: [ChampionWeek] = []
    @State private var isLoadingChampions = false
    @State private var didLoadChampions = false

    private let turnLengthChoices: [(policy: String, label: String)] = [
        ("per_turn_60s", "Usual · 60s"),
        ("per_turn_45s", "Standard · 45s"),
        ("per_turn_30s", "Blitz · 30s"),
    ]

    private var selectedTurnSeconds: Int {
        Int(DuelWordEngine.turnDurationSeconds(forTimerPolicy: selectedTimerPolicy))
    }

    private var currentWeekKey: String {
        SettingsStore.currentUtcIsoWeekKey()
    }

    private var isEnrolledThisWeek: Bool {
        settings.championshipEnrolledWeek == currentWeekKey
    }

    private var leagueKey: String {
        "\(settings.activeProfileId)|\(settings.installId)|\(selectedLang)"
    }

    private var leagueCohort: SupabaseSyncClient.DuelLeagueCohort? {
        guard !settings.activeProfile.isChild, let snapshot = leagueSnapshot,
              snapshot.key == leagueKey, snapshot.expires > Date() else { return nil }
        return snapshot.cohort
    }

    init(onOpenYou: @escaping () -> Void = {}, pendingInviteCode: Binding<String> = .constant("")) {
        self.onOpenYou = onOpenYou
        self._pendingInviteCode = pendingInviteCode
    }

    @MainActor
    private func rotatePrivateCallVisit() {
        privateCallController.retire()
        privateCallEpoch = UUID()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !settings.activeProfile.isChild {
                    Picker("", selection: Binding(get: { segment }, set: { value in
                        if segment != value { rotatePrivateCallVisit() }
                        segment = value
                    })) {
                        ForEach(DuelsSegment.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(AppTheme.card)
                }

                ScrollView {
                    VStack(spacing: 12) {
                        switch segment {
                        case .chain:
                            duelLengthCard
                            if !settings.activeProfile.isChild {
                                callForChallengeCard
                            }
                            practiceBotCard
                            if !settings.activeProfile.isChild {
                                friendChallengeCard
                                if privateCallService != nil || privateCallIncoming != nil {
                                    PrivateCallSection(hubEpoch: privateCallEpoch, hubCurrent: { expected in
                                        expected == privateCallEpoch && segment == .chain &&
                                            !settings.activeProfile.isChild &&
                                            activeDuelConfig == nil && !isStartingOnlineMatch
                                    }, controller: privateCallController)
                                }
                                activeMatchesSection
                            } else {
                                AppCard {
                                    Text("Child Mode keeps public 1v1 matchmaking, championships, and leagues turned off. Enjoy unlimited offline Practice Bot duels above!")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .padding(16)
                                }
                            }
                        case .championship:
                            if !settings.activeProfile.isChild {
                                championshipSection
                                    .task {
                                        if !didLoadChampions { await loadChampions() }
                                    }
                            }
                        case .leagues:
                            if !settings.activeProfile.isChild {
                                leaguesSection
                                    .task(id: leagueKey) { await refreshLeague() }
                            }
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
                .refreshable {
                    switch segment {
                    case .chain:
                        if matchesCheckState != .notChecked { await refreshActiveMatches() }
                    case .championship:
                        await loadChampions()
                    case .leagues:
                        await refreshLeague(force: true)
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("Duels"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: { rotatePrivateCallVisit(); onOpenYou() })
                }
            }
            .fullScreenCover(item: Binding(get: { activeDuelConfig }, set: { value in
                rotatePrivateCallVisit()
                activeDuelConfig = value
            })) { cfg in
                if let engine = DuelWordEngine.shared {
                    if cfg.searchForOpponent {
                        LiveDuelSearchView(practice: cfg, engine: engine) { playedOnline in
                            rotatePrivateCallVisit()
                            activeDuelConfig = nil
                            if playedOnline {
                                leagueSnapshot = nil
                                Task { await refreshActiveMatches() }
                            }
                        }
                        .interactiveDismissDisabled()
                    } else {
                        DuelMatchView(config: cfg, engine: engine) {
                            rotatePrivateCallVisit()
                            activeDuelConfig = nil
                            if cfg.isOnline {
                                leagueSnapshot = nil
                                Task { await refreshActiveMatches() }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        Text("Duel lexicon not loaded.")
                        Button("Close") { rotatePrivateCallVisit(); activeDuelConfig = nil }
                    }
                    .padding()
                }
            }
            .onDisappear { rotatePrivateCallVisit() }
            .onChange(of: settings.activeProfileId) { _, _ in rotatePrivateCallVisit() }
            .onChange(of: settings.activeProfile.isChild) { _, isChild in
                guard isChild else { return }
                rotatePrivateCallVisit()
                segment = .chain
                if activeDuelConfig?.searchForOpponent == true { activeDuelConfig = nil }
                activeMatches = []
                matchesCheckState = .notChecked
                leagueSnapshot = nil
                leagueUnavailable = false
            }
            .task(id: activeDuelConfig == nil ? pendingInviteCode : "") {
                guard activeDuelConfig == nil, !settings.activeProfile.isChild else { return }
                let code = pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty {
                    await joinFriendInvite(code: code)
                    if pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines) == code {
                        pendingInviteCode = ""
                    }
                }
            }
            .alert("Duels", isPresented: Binding(get: { statusMessage != nil }, set: { if !$0 { statusMessage = nil } })) {
                Button("OK", role: .cancel) { statusMessage = nil }
            } message: {
                Text(statusMessage ?? "")
            }
        }
    }

    private var duelLengthCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Duel Length"), systemImage: "timer")
                    .font(.subheadline.weight(.bold))
                HStack(spacing: 8) {
                    ForEach(turnLengthChoices, id: \.policy) { choice in
                        choicePill(AppLanguage.localized(String.LocalizationValue(choice.label)), selected: selectedTimerPolicy == choice.policy) {
                            selectedTimerPolicy = choice.policy
                        }
                    }
                }
                Text(AppLanguage.localized("Default is 45s per turn. Whoever calls for a challenge or starts a duel sets the turn length."))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    private var callForChallengeCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Call for Challenge"), systemImage: "bolt.horizontal.fill")
                    .font(.headline)
                Text(String(format: AppLanguage.localized("Find a live opponent (%ds/turn). After 10 seconds you can practice with a bot while searching."), selectedTurnSeconds))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Button {
                    startPractice(searchForOpponent: true)
                } label: {
                    Label(AppLanguage.localized("Call for Challenge"), systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private var practiceBotCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Practice with Bot"), systemImage: "cpu")
                    .font(.headline)
                Picker(AppLanguage.localized("Bot"), selection: $botDifficulty) {
                    ForEach(BotDifficulty.allCases) { diff in
                        Text("\(diff.opponentLabel) · \(diff.label)").tag(diff)
                    }
                }
                .pickerStyle(.menu)
                Text(String(format: AppLanguage.localized("Offline practice (%ds/turn). Wins and losses do not affect your ranking."), selectedTurnSeconds))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Button(action: { startPractice() }) {
                    Label(botDifficulty.practiceTitle, systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBordered)
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private func startPractice(searchForOpponent: Bool = false, timerPolicyOverride: String? = nil) {
        guard activeDuelConfig == nil, !isStartingOnlineMatch else { return }
        guard !searchForOpponent || !settings.activeProfile.isChild else { return }
        rotatePrivateCallVisit()
        activeDuelConfig = DuelLaunchConfig(
            isOnline: false,
            language: selectedLang,
            matchFormat: selectedFormat,
            timerPolicy: timerPolicyOverride ?? selectedTimerPolicy,
            topicFilter: "",
            botDifficulty: botDifficulty,
            searchForOpponent: searchForOpponent
        )
    }

    private var friendChallengeCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Challenge a Friend"), systemImage: "link")
                    .font(.headline)
                Text(String(format: AppLanguage.localized("Create a shareable challenge link (%ds/turn) and send it to a friend. No code needed."), selectedTurnSeconds))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Button {
                    Task {
                        guard !isStartingOnlineMatch, activeDuelConfig == nil else { return }
                        rotatePrivateCallVisit()
                        isStartingOnlineMatch = true
                        defer { rotatePrivateCallVisit(); isStartingOnlineMatch = false }
                        let res = await SupabaseSyncClient.shared.duelMatchmake(
                            installId: settings.installId,
                            secretToken: settings.duelSessionSecret,
                            action: "create_friend_invite",
                            language: selectedLang,
                            timerPolicy: selectedTimerPolicy,
                            matchFormat: selectedFormat,
                            topicFilter: ""
                        )
                        if let m = res.match {
                            rotatePrivateCallVisit()
                            activeDuelConfig = DuelLaunchConfig(
                                isOnline: true,
                                language: m.language,
                                matchFormat: m.matchFormat,
                                timerPolicy: m.timerPolicy,
                                topicFilter: m.topicFilter,
                                initialMatch: m,
                                friendInviteCode: res.code
                            )
                        } else {
                            if res.error == nil || res.error == "OFFLINE" {
                                statusMessage = AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
                            } else {
                                statusMessage = res.error
                            }
                        }
                    }
                } label: {
                    Label(AppLanguage.localized("Create Challenge Link"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBordered)
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private var championshipSection: some View {
        VStack(spacing: 12) {
            AppCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "trophy.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLanguage.localized("Weekly Championship"))
                                .font(.headline)
                            Text("English Word-Chain · \(currentWeekKey)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        if isEnrolledThisWeek {
                            Text(AppLanguage.localized("Enrolled"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppTheme.success)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(AppTheme.success.opacity(0.14), in: Capsule())
                        }
                    }

                    Text(AppLanguage.localized("Compete in weekly 45-second Word-Chain matches. Top 3 players earn a spot in the Hall of Champions."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)

                    HStack(spacing: 6) {
                        metaBadge(AppLanguage.localized("Weekly Season"))
                        metaBadge("45s / turn")
                        metaBadge(AppLanguage.localized("Top 3 Podium"))
                    }

                    if isEnrolledThisWeek {
                        HStack(spacing: 10) {
                            Button {
                                startPractice(searchForOpponent: true, timerPolicyOverride: "per_turn_45s")
                            } label: {
                                Label(AppLanguage.localized("Play Championship Match"), systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)

                            Button(AppLanguage.localized("Withdraw")) {
                                settings.championshipEnrolledWeek = ""
                                let inst = settings.installId
                                let sec = settings.duelSessionSecret
                                let week = currentWeekKey
                                let lang = selectedLang
                                Task {
                                    _ = await SupabaseSyncClient.shared.duelChampionshipWithdraw(
                                        installId: inst,
                                        secretToken: sec,
                                        weekKey: week,
                                        language: lang
                                    )
                                }
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    } else {
                        Button {
                            settings.championshipEnrolledWeek = currentWeekKey
                            statusMessage = AppLanguage.localized("You are enrolled in this week's championship!")
                            let inst = settings.installId
                            let sec = settings.duelSessionSecret
                            let week = currentWeekKey
                            let alias = settings.activeProfile.name
                            let lang = selectedLang
                            Task {
                                _ = await SupabaseSyncClient.shared.duelChampionshipEnroll(
                                    installId: inst,
                                    secretToken: sec,
                                    weekKey: week,
                                    alias: alias,
                                    language: lang
                                )
                            }
                        } label: {
                            Label(AppLanguage.localized("Enroll to Championship"), systemImage: "checkmark.seal.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }

            AppCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(AppLanguage.localized("Champions"), systemImage: "rosette")
                            .font(.headline)
                        Spacer()
                        Button {
                            Task { await loadChampions() }
                        } label: {
                            if isLoadingChampions {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(isLoadingChampions)
                    }

                    if championWeeks.isEmpty {
                        Text(AppLanguage.localized("No weekly champions have been published yet. Enroll now to compete for the first podium!"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(championWeeks) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Week of \(entry.week)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                ForEach(Array(entry.winners.enumerated()), id: \.offset) { idx, name in
                                    HStack(spacing: 10) {
                                        Text(medalSymbol(for: idx))
                                            .font(.subheadline)
                                        Text(name)
                                            .font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text(placeLabel(for: idx))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }

            hallOfChampionsCard
        }
    }

    @ViewBuilder
    private var hallOfChampionsCard: some View {
        // Do not expose the external action on a missing/fallback or child profile.
        if let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
           renderedOrigin.owner.kind == .adult {
            let renderedMount = hallMount
            AppCard {
                Button {
                    guard segment == .championship,
                          let destination = HallOfChampionsAccess.destination(
                            renderedOrigin: renderedOrigin, settings: settings, context: modelContext,
                            mountedOrigin: wordGameOrigin, renderedMount: renderedMount, currentMount: hallMount
                          ) else { return }
                    openURL(destination)
                } label: {
                    Label(AppLanguage.localized("Hall of Champions: archived results, when available"), systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.adaptiveBordered)
                .disabled(renderedMount == nil)
                .padding(12)
            }
            .onAppear { hallMount = UUID() }
            .onDisappear { hallMount = nil }
        }
    }

    @ViewBuilder
    private var activeMatchesSection: some View {
        if activeMatches.isEmpty {
            Button {
                Task { await refreshActiveMatches() }
            } label: {
                if matchesCheckState == .checking {
                    ProgressView()
                } else {
                    Label("Check online matches", systemImage: "arrow.clockwise")
                }
            }
            .disabled(matchesCheckState == .checking)
            if matchesCheckState == .unconfirmed {
                Text("Online matches are currently unavailable.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else if matchesCheckState == .available {
                Text("No online matches to show.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        } else {
            HStack {
                Text("Active & Recent Matches")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button("Refresh") { Task { await refreshActiveMatches() } }
                    .font(.caption.weight(.semibold))
            }
            ForEach(activeMatches) { m in
                let yourTurn = m.status == "active" && m.currentTurnPlayer == settings.installId
                AppCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(m.language.uppercased()) · \(m.mode.replacingOccurrences(of: "_", with: " ")) (Turn \(m.turnSeq))")
                                .font(.subheadline.weight(.bold))
                            Text(
                                m.status == "waiting" ? "Waiting for opponent"
                                : yourTurn ? "Your turn — Letter '\(m.requiredLetter.uppercased())'"
                                : m.status == "active" ? "Opponent's turn"
                                : "Finished (\(m.endReason ?? m.status))"
                            )
                            .font(.caption)
                            .foregroundStyle(yourTurn ? AppTheme.success : AppTheme.textSecondary)
                        }
                        Spacer()
                        Button("Open") {
                            rotatePrivateCallVisit()
                            activeDuelConfig = DuelLaunchConfig(
                                isOnline: true,
                                language: m.language,
                                matchFormat: m.matchFormat,
                                timerPolicy: m.timerPolicy,
                                topicFilter: m.topicFilter,
                                initialMatch: m
                            )
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(14)
                }
            }
        }
    }

    private var leaguesSection: some View {
        VStack(spacing: 12) {
            AppCard {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Per-Language Leagues (\(selectedLang.uppercased()) · Bronze–Diamond)", systemImage: "trophy")
                        .font(.headline)
                    if let c = leagueCohort {
                        Text("\(c.myDivision.capitalized) · \(Int(c.myRating)) Glicko-2 · \(c.myWins)/\(c.myMatches) W")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    } else if !leaguesEnabled {
                        Text("Leagues roll out via Firebase remote config once enough active players join. Play practice duels to stay sharp!")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else if leagueUnavailable {
                        Text("League standings are currently unavailable.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    Text("Separate skill ratings per language. Zero pay-to-win and optional public visibility.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                    Toggle("Opt out of public leaderboards", isOn: Binding(
                        get: { settings.duelLeagueOptOut },
                        set: { optOut in
                            guard leaguesEnabled, !updatingLeagueOptOut else { return }
                            updatingLeagueOptOut = true
                            Task {
                                defer { updatingLeagueOptOut = false }
                                let ok = await SupabaseSyncClient.shared.duelSetLeagueOptOut(
                                    installId: settings.installId,
                                    secretToken: settings.duelSessionSecret,
                                    language: selectedLang,
                                    optOut: optOut
                                )
                                guard ok else {
                                    statusMessage = "Could not update leaderboard preference right now."
                                    return
                                }
                                settings.duelLeagueOptOut = optOut
                                leagueSnapshot = nil
                                if segment == .leagues { await refreshLeague(force: true) }
                            }
                        }
                    ))
                    .disabled(!leaguesEnabled || updatingLeagueOptOut)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }

            if let cohort = leagueCohort?.cohort, !cohort.isEmpty {
                ForEach(Array(cohort.enumerated()), id: \.element.id) { idx, entry in
                    AppCard(backgroundColor: entry.isMe ? AppTheme.accentSoft : AppTheme.card) {
                        HStack {
                            Text("#\(idx + 1) · \(entry.isMe ? "You" : "Learner-\(entry.aliasTag)")")
                                .font(.subheadline.weight(entry.isMe ? .bold : .medium))
                            Spacer()
                            Text("\(Int(entry.rating)) (\(entry.wins)W/\(entry.matchesPlayed)M)")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(12)
                    }
                }
            }
        }
    }

    private func choicePill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
        }
        .buttonStyle(.adaptivePlain)
    }

    private func metaBadge(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(AppTheme.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppTheme.accentSoft.opacity(0.6), in: Capsule())
    }

    private func medalSymbol(for index: Int) -> String {
        switch index {
        case 0: return "🥇"
        case 1: return "🥈"
        default: return "🥉"
        }
    }

    private func placeLabel(for index: Int) -> String {
        switch index {
        case 0: return AppLanguage.localized("Gold")
        case 1: return AppLanguage.localized("Silver")
        default: return AppLanguage.localized("Bronze")
        }
    }

    private func loadChampions() async {
        guard !isLoadingChampions, let url = URL(string: "https://jahon.web.app/champions.json") else { return }
        isLoadingChampions = true
        defer {
            isLoadingChampions = false
            didLoadChampions = true
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.cachePolicy = .reloadRevalidatingCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ChampionsArchiveResponse.self, from: data) else {
            return
        }
        championWeeks = decoded.weeks.sorted { $0.week > $1.week }
    }

    private func joinFriendInvite(code: String) async {
        guard !isStartingOnlineMatch, activeDuelConfig == nil else { return }
        rotatePrivateCallVisit()
        isStartingOnlineMatch = true
        defer { rotatePrivateCallVisit(); isStartingOnlineMatch = false }
        let res = await SupabaseSyncClient.shared.duelMatchmake(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret,
            action: "join_friend_invite",
            code: code
        )
        if let m = res.match {
            rotatePrivateCallVisit()
            activeDuelConfig = DuelLaunchConfig(
                isOnline: true,
                language: m.language,
                matchFormat: m.matchFormat,
                timerPolicy: m.timerPolicy,
                topicFilter: m.topicFilter,
                initialMatch: m
            )
        } else {
            statusMessage = res.error ?? "Invite expired or not found"
        }
    }

    private func refreshActiveMatches() async {
        guard !settings.activeProfile.isChild, !Task.isCancelled else { return }
        guard activeDuelConfig == nil, matchesCheckState != .checking else { return }
        matchesCheckState = .checking
        let profile = settings.activeProfileId
        let result = await SupabaseSyncClient.shared.duelFetchActiveMatchesResult(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret
        )
        guard !Task.isCancelled, !settings.activeProfile.isChild, profile == settings.activeProfileId else {
            matchesCheckState = .notChecked
            return
        }
        if let matches = result {
            activeMatches = matches
            matchesCheckState = .available
        } else {
            activeMatches = []
            matchesCheckState = .unconfirmed
        }
    }

    private func refreshLeague(force: Bool = false) async {
        guard !settings.activeProfile.isChild, !Task.isCancelled else { return }
        let key = leagueKey
        let config = await SupabaseSyncClient.shared.fetchRemoteConfigCached()
        guard !Task.isCancelled, !settings.activeProfile.isChild, key == leagueKey else { return }
        leaguesEnabled = config.duelLeaguesEnabled
        guard config.duelLeaguesEnabled else {
            leagueSnapshot = nil
            leagueUnavailable = false
            return
        }
        if !force, leagueCohort != nil { return }
        guard let cohort = await SupabaseSyncClient.shared.duelGetLeagueCohort(
            installId: settings.installId,
            language: selectedLang
        ), !Task.isCancelled, !settings.activeProfile.isChild, key == leagueKey else {
            if !Task.isCancelled, !settings.activeProfile.isChild, key == leagueKey {
                leagueUnavailable = true
            }
            return
        }
        leagueUnavailable = false
        // Never cache failures or carry a table across the UTC weekly season boundary.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let now = Date()
        let expiry = now.addingTimeInterval(600)
        let weekEnd = calendar.dateInterval(of: .weekOfYear, for: now)?.end ?? expiry
        leagueSnapshot = (key, min(expiry, weekEnd), cohort)
    }
}

// Keep the live request and its clock mounted when the local practice board opens.
private struct LiveDuelSearchView: View {
    let practice: DuelLaunchConfig
    let engine: DuelWordEngine
    let close: (Bool) -> Void
    @Environment(SettingsStore.self) private var settings
    @State private var live: DuelLaunchConfig?
    @State private var practicing = false
    @State private var offerPractice = false
    @State private var searchEnded: String?
    @State private var leaving = false
    @State private var queued = false

    var body: some View {
        VStack(spacing: 0) {
            if let live {
                DuelMatchView(config: live, engine: engine) { close(true) }
                    .id(live.id)
            } else if practicing {
                Text(searchEnded ?? "Bot practice · A live match starts when a player joins")
                    .font(.caption.weight(.medium))
                    .padding(8)
                DuelMatchView(config: practice, engine: engine) { leave() }
            } else {
                Spacer()
                VStack(spacing: 18) {
                    if let searchEnded {
                        Text(searchEnded).font(.headline)
                    } else {
                        ProgressView()
                        Text("We are looking for opponent.")
                            .font(.headline)
                    }
                    if offerPractice {
                        Text(searchEnded == nil
                            ? "Play an unrated round with the bot. Your live duel will open automatically when a player joins."
                            : "You can still play an offline round with a bot.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Button { practicing = true } label: {
                            Label(practice.botDifficulty.practiceTitle, systemImage: "cpu")
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                    Button("Cancel", action: leave).buttonStyle(.adaptiveBordered)
                }
                .multilineTextAlignment(.center)
                .padding(24)
                Spacer()
            }
        }
        .task {
            // Independent of network latency and the active-match polling interval.
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard !Task.isCancelled, live == nil else { return }
            offerPractice = true
        }
        .task { await search() }
    }

    private func leave() {
        guard !leaving else { return }
        leaving = true
        close(false)
    }

    private func search() async {
        guard !settings.activeProfile.isChild, live == nil, !leaving, searchEnded == nil else { return }
        let client = SupabaseSyncClient.shared
        let install = settings.installId
        let token = settings.duelSessionSecret
        let language = practice.language
        defer {
            if queued && live == nil && searchEnded == nil {
                Task {
                    _ = await client.duelMatchmake(installId: install, secretToken: token,
                                                   action: "cancel", language: language)
                }
            }
        }
        let result = await client.duelMatchmake(
            installId: install, secretToken: token, action: "enqueue", language: language,
            timerPolicy: practice.timerPolicy, matchFormat: practice.matchFormat, topicFilter: practice.topicFilter
        )
        queued = result.status == "queued" && result.match == nil
        guard !Task.isCancelled, !leaving else { return }
        if let match = result.match {
            join(match)
            return
        }
        guard queued else {
            searchEnded = "Live search is unavailable."
            offerPractice = true
            return
        }

        // The current ranked service expires live queue entries after one minute.
        let expiry = ContinuousClock.now.advanced(by: .seconds(60))
        while !Task.isCancelled && !leaving {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, !leaving else { return }
            let matches = await client.duelGetActiveMatches(installId: install, secretToken: token)
            guard !Task.isCancelled, !leaving else { return }
            if let match = matches.first(where: {
                $0.status == "active" && $0.mode == "ranked_classic" && $0.language == language &&
                $0.matchFormat == practice.matchFormat && $0.topicFilter == practice.topicFilter &&
                $0.timerPolicy == practice.timerPolicy
            }) {
                join(match)
                return
            }
            if ContinuousClock.now >= expiry {
                searchEnded = "Live search ended."
                return
            }
        }
    }

    private func join(_ match: SupabaseSyncClient.RemoteDuelMatch) {
        live = DuelLaunchConfig(
            isOnline: true, language: match.language, matchFormat: match.matchFormat,
            timerPolicy: match.timerPolicy, topicFilter: match.topicFilter, initialMatch: match
        )
    }
}
