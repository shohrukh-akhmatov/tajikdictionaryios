import SwiftData
import SwiftUI

extension BotDifficulty {
    var opponentLabel: String { "\(AppLanguage.localized("Bot")) · \(name)" }
    var practiceTitle: String { AppLanguage.localized("Practice with bot \(name)") }
}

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
    @Environment(\.openURL) private var openURL
    @State private var hallMount: UUID?
    @State private var privateCallEpoch = UUID()
    @State private var privateCallController = PrivateCallCreatorController()
    @State private var sprintReceipt: WordGameLaunchReceipt?

    // EN and RU only per product rule
    @State private var selectedLang = "en"
    @State private var botDifficulty: BotDifficulty = .medium
    @State private var selectedFormat = "escalating"
    @State private var selectedTopic = ""

    @State private var activeDuelConfig: DuelLaunchConfig?
    @State private var isStartingOnlineMatch = false
    @State private var isCheckingMatches = false
    @State private var didCheckMatches = false
    @State private var joinCodeInput = ""
    @State private var statusMessage: String?
    @State private var activeMatches: [SupabaseSyncClient.RemoteDuelMatch] = []
    @State private var leagueSnapshot: (key: String, expires: Date, cohort: SupabaseSyncClient.DuelLeagueCohort)?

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

    private var topicChoices: [(String, String)] {
        if selectedLang == "ru" {
            return [("", "All Words"), ("torfl", "TORFL"), ("food", "Food"), ("travel", "Travel")]
        }
        return [("", "All Words"), ("ielts", "IELTS"), ("toefl", "TOEFL"), ("food", "Food"), ("travel", "Travel")]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: Binding(get: { segment }, set: { value in
                    if segment != value { rotatePrivateCallVisit() }
                    segment = value
                })) {
                    ForEach(DuelsSegment.allCases.filter { !settings.activeProfile.isChild || $0 != .leagues }) { item in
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
                            languageAndFormatCard
                            practiceBotCard
                            if !settings.activeProfile.isChild {
                                onlineDuelsCard
                                friendChallengeCard
                                PrivateCallSection(hubEpoch: privateCallEpoch, hubCurrent: { expected in
                                    expected == privateCallEpoch && segment == .chain && selectedLang == "en" &&
                                        !settings.activeProfile.isChild &&
                                        activeDuelConfig == nil && sprintReceipt == nil && !isStartingOnlineMatch
                                }, controller: privateCallController)
                                activeMatchesSection
                                hallOfChampionsCard
                            } else {
                                AppCard {
                                    Text("Child Mode keeps public 1v1 matchmaking and leagues turned off. Enjoy unlimited offline Practice Bot duels above!")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .padding(16)
                                }
                            }
                        case .leagues:
                            if !settings.activeProfile.isChild {
                                leaguesSection
                                    .task(id: leagueKey) { await refreshLeague() }
                            }
                        case .sprint:
                            sprintSection
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
                .refreshable {
                    switch segment {
                    case .chain:
                        if didCheckMatches { await refreshActiveMatches() }
                    case .leagues: await refreshLeague(force: true)
                    case .sprint: break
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
            .fullScreenCover(item: Binding(get: { sprintReceipt }, set: { value in
                rotatePrivateCallVisit()
                sprintReceipt = value
            })) { receipt in
                WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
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
            .onChange(of: selectedLang) { _, _ in rotatePrivateCallVisit() }
            // Opening the hub for practice must not register a token or fetch online matches.
            .onChange(of: settings.activeProfile.isChild) { _, isChild in
                guard isChild else { return }
                rotatePrivateCallVisit()
                segment = .chain
                if activeDuelConfig?.searchForOpponent == true { activeDuelConfig = nil }
                activeMatches = []
                didCheckMatches = false
                leagueSnapshot = nil
            }
            .task(id: activeDuelConfig == nil ? pendingInviteCode : "") {
                guard activeDuelConfig == nil, !settings.activeProfile.isChild else { return }
                let code = pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty {
                    joinCodeInput = code.uppercased()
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

    @ViewBuilder
    private var hallOfChampionsCard: some View {
        // Do not expose the external action on a missing/fallback or child profile.
        if let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
           renderedOrigin.owner.kind == .adult {
            let renderedMount = hallMount
            AppCard {
                Button {
                    guard segment == .chain,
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

    private var languageAndFormatCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Duel Language (EN / RU)")
                    .font(.subheadline.weight(.bold))
                HStack(spacing: 8) {
                    choicePill("English (EN)", selected: selectedLang == "en") { if selectedLang != "en" { rotatePrivateCallVisit() }; selectedLang = "en"; selectedTopic = "" }
                    choicePill("Русский (RU)", selected: selectedLang == "ru") { if selectedLang != "ru" { rotatePrivateCallVisit() }; selectedLang = "ru"; selectedTopic = "" }
                }
                Text("Format")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        choicePill("Escalating (30s→15s)", selected: selectedFormat == "escalating") { selectedFormat = "escalating" }
                        choicePill("3 Lives", selected: selectedFormat == "three_lives") { selectedFormat = "three_lives" }
                        choicePill("Classic 30s", selected: selectedFormat == "classic") { selectedFormat = "classic" }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(topicChoices, id: \.0) { key, label in
                            choicePill(label, selected: selectedTopic == key) { selectedTopic = key }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var practiceBotCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Bot practice"), systemImage: "cpu")
                    .font(.headline)
                Picker(AppLanguage.localized("Bot"), selection: $botDifficulty) {
                    ForEach(BotDifficulty.allCases) { diff in
                        Text("\(diff.opponentLabel) · \(diff.label)").tag(diff)
                    }
                }
                .pickerStyle(.menu)
                Text("Practice on this device. Wins and losses do not affect your ranking.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Button(action: { startPractice() }) {
                    Label(botDifficulty.practiceTitle, systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private func startPractice(searchForOpponent: Bool = false) {
        guard activeDuelConfig == nil, !isStartingOnlineMatch else { return }
        guard !searchForOpponent || !settings.activeProfile.isChild else { return }
        rotatePrivateCallVisit()
        activeDuelConfig = DuelLaunchConfig(
            isOnline: false,
            language: selectedLang,
            matchFormat: selectedFormat,
            timerPolicy: "per_turn_30s",
            topicFilter: selectedTopic,
            botDifficulty: botDifficulty,
            searchForOpponent: searchForOpponent
        )
    }

    private var onlineDuelsCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("1v1 Ranked & Async Duels", systemImage: "globe")
                    .font(.headline)
                Text("After 10 seconds you can practice with a local bot while the search continues.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                HStack(spacing: 8) {
                    Button("Live 1v1") { startPractice(searchForOpponent: true) }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .frame(maxWidth: .infinity)
                    Button("Async 24h") { Task { await enqueueAsync() } }
                        .buttonStyle(.adaptiveBordered)
                        .frame(maxWidth: .infinity)
                }
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private var friendChallengeCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Friend Challenge", systemImage: "person.2.fill")
                    .font(.headline)
                Button("Create Invite Code") {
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
                            timerPolicy: "per_turn_45s",
                            matchFormat: selectedFormat,
                            topicFilter: selectedTopic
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
                            statusMessage = res.error ?? "Offline"
                        }
                    }
                }
                .buttonStyle(.adaptiveBorderedProminent)

                HStack {
                    TextField("Enter 6-char code", text: $joinCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.allCharacters)
                    Button("Join") {
                        let code = joinCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                        joinCodeInput = ""
                        Task { await joinFriendInvite(code: code) }
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(joinCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private var activeMatchesSection: some View {
        if activeMatches.isEmpty {
            Button {
                Task { await refreshActiveMatches() }
            } label: {
                if isCheckingMatches {
                    ProgressView()
                } else {
                    Label("Check online matches", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isCheckingMatches)
            if didCheckMatches && !isCheckingMatches {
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
                    }
                    Text("Separate skill ratings per language. Zero pay-to-win and optional public visibility.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                    Toggle("Opt out of public leaderboards", isOn: Binding(
                        get: { settings.duelLeagueOptOut },
                        set: { optOut in
                            settings.duelLeagueOptOut = optOut
                            Task {
                                _ = await SupabaseSyncClient.shared.duelSetLeagueOptOut(
                                    installId: settings.installId,
                                    secretToken: settings.duelSessionSecret,
                                    language: selectedLang,
                                    optOut: optOut
                                )
                                leagueSnapshot = nil
                                if segment == .leagues { await refreshLeague() }
                            }
                        }
                    ))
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

    private var sprintSection: some View {
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Weekly Vocabulary Sprint", systemImage: "bolt.fill")
                    .font(.headline)
                Text("Test your fast lexical recall in a focused 10-card round.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
                Button(AppLanguage.localized("Study")) {
                    guard sprintReceipt == nil, let renderedOrigin,
                          renderedOrigin.isCurrent(settings: settings, context: modelContext, origin: wordGameOrigin) else { return }
                    rotatePrivateCallVisit()
                    sprintReceipt = renderedOrigin.receipt(source: .smartMix, roundSize: 10)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }

    private func choicePill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
        }
        .buttonStyle(.adaptivePlain)
    }

    private func enqueueAsync() async {
        guard !isStartingOnlineMatch, activeDuelConfig == nil else { return }
        rotatePrivateCallVisit()
        isStartingOnlineMatch = true
        defer { rotatePrivateCallVisit(); isStartingOnlineMatch = false }
        let res = await SupabaseSyncClient.shared.duelMatchmake(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret,
            action: "enqueue",
            language: selectedLang,
            timerPolicy: "async_24h",
            matchFormat: "async_24h",
            topicFilter: selectedTopic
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
        } else if res.status == "queued" {
            statusMessage = "Async match queued — check back anytime!"
            await refreshActiveMatches()
        } else {
            statusMessage = res.error ?? "Offline"
        }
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
        guard activeDuelConfig == nil, !isCheckingMatches else { return }
        isCheckingMatches = true
        defer { isCheckingMatches = false }
        let profile = settings.activeProfileId
        let matches = await SupabaseSyncClient.shared.duelGetActiveMatches(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret
        )
        guard !Task.isCancelled, !settings.activeProfile.isChild, profile == settings.activeProfileId else { return }
        didCheckMatches = true
        activeMatches = matches
    }

    private func refreshLeague(force: Bool = false) async {
        guard !settings.activeProfile.isChild, !Task.isCancelled else { return }
        let key = leagueKey
        if !force, leagueCohort != nil { return }
        guard let cohort = await SupabaseSyncClient.shared.duelGetLeagueCohort(
            installId: settings.installId,
            language: selectedLang
        ), !Task.isCancelled, !settings.activeProfile.isChild, key == leagueKey else { return }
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
