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
    @Binding var pendingInviteCode: String

    @Environment(SettingsStore.self) private var settings
    @State private var segment: DuelsSegment = .chain
    @State private var showSprint = false

    // EN and RU only per product rule
    @State private var selectedLang = "en"
    @State private var botDifficulty: BotDifficulty = .medium
    @State private var selectedFormat = "escalating"
    @State private var selectedTopic = ""

    @State private var activeDuelConfig: DuelLaunchConfig?
    @State private var isQueueing = false
    @State private var isStartingOnlineMatch = false
    @State private var isCheckingMatches = false
    @State private var didCheckMatches = false
    @State private var queueWaitSeconds = 0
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

    private var topicChoices: [(String, String)] {
        if selectedLang == "ru" {
            return [("", "All Words"), ("torfl", "TORFL"), ("food", "Food"), ("travel", "Travel")]
        }
        return [("", "All Words"), ("ielts", "IELTS"), ("toefl", "TOEFL"), ("food", "Food"), ("travel", "Travel")]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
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
                                activeMatchesSection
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
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .fullScreenCover(isPresented: $showSprint) {
                WordGameView(source: .smartMix, roundSize: 10)
            }
            .fullScreenCover(item: $activeDuelConfig) { cfg in
                if let engine = DuelWordEngine.shared {
                    DuelMatchView(config: cfg, engine: engine) {
                        activeDuelConfig = nil
                        if cfg.isOnline {
                            leagueSnapshot = nil
                            Task { await refreshActiveMatches() }
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        Text("Duel lexicon not loaded.")
                        Button("Close") { activeDuelConfig = nil }
                    }
                    .padding()
                }
            }
            // Opening the hub for practice must not register a token or fetch online matches.
            .onChange(of: settings.activeProfile.isChild) { _, isChild in
                guard isChild else { return }
                segment = .chain
                isQueueing = false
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
            .task(id: isQueueing) {
                guard isQueueing, !settings.activeProfile.isChild else { return }
                queueWaitSeconds = 0
                while isQueueing && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard isQueueing, !Task.isCancelled else { return }
                    queueWaitSeconds += 2
                    let active = await SupabaseSyncClient.shared.duelGetActiveMatches(
                        installId: settings.installId,
                        secretToken: settings.duelSessionSecret
                    )
                    guard isQueueing, !Task.isCancelled else { return }
                    if let matched = active.first(where: { $0.status == "active" && $0.mode == "ranked_classic" && $0.language == selectedLang }) {
                        isQueueing = false
                        activeDuelConfig = DuelLaunchConfig(
                            isOnline: true,
                            language: matched.language,
                            matchFormat: matched.matchFormat,
                            timerPolicy: matched.timerPolicy,
                            topicFilter: matched.topicFilter,
                            initialMatch: matched
                        )
                        break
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

    private var languageAndFormatCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Duel Language (EN / RU)")
                    .font(.subheadline.weight(.bold))
                HStack(spacing: 8) {
                    choicePill("English (EN)", selected: selectedLang == "en") { selectedLang = "en"; selectedTopic = "" }
                    choicePill("Русский (RU)", selected: selectedLang == "ru") { selectedLang = "ru"; selectedTopic = "" }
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
                Label("Offline Practice Bot", systemImage: "cpu")
                    .font(.headline)
                Text("Zero server load — runs locally against \(selectedLang == "ru" ? "19,500+ Russian" : "13,000+ English") words with inline glosses & Used Words board.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                HStack(spacing: 8) {
                    ForEach(BotDifficulty.allCases) { diff in
                        choicePill(diff.label, selected: botDifficulty == diff) { botDifficulty = diff }
                    }
                }
                Button(action: startPractice) {
                    Text("Start Practice Bot Duel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(isStartingOnlineMatch)
            }
            .padding(16)
        }
    }

    private func startPractice() {
        // Leaving an existing human queue is the only online cleanup. Never enqueue a bot.
        if isQueueing { cancelQueue() }
        activeDuelConfig = DuelLaunchConfig(
            isOnline: false,
            language: selectedLang,
            matchFormat: selectedFormat,
            timerPolicy: "per_turn_30s",
            topicFilter: selectedTopic,
            botDifficulty: botDifficulty
        )
    }

    private func cancelQueue() {
        isQueueing = false
        Task { [selectedLang] in
            _ = await SupabaseSyncClient.shared.duelMatchmake(
                installId: settings.installId,
                secretToken: settings.duelSessionSecret,
                action: "cancel",
                language: selectedLang
            )
        }
    }

    private var onlineDuelsCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("1v1 Ranked & Async Duels", systemImage: "globe")
                    .font(.headline)
                Text("Both apps verify every word locally. Only valid words touch Supabase.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                if isQueueing {
                    Text("Searching opponent (\(queueWaitSeconds)s)…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                    HStack(spacing: 8) {
                        Button("Cancel", action: cancelQueue)
                            .buttonStyle(.adaptiveBordered)
                        if queueWaitSeconds >= 16 {
                            Button("Play Bot Instead", action: startPractice)
                                .buttonStyle(.adaptiveBorderedProminent)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("Live 1v1") {
                            Task { await enqueue(timerPolicy: "per_turn_30s", format: selectedFormat) }
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .frame(maxWidth: .infinity)

                        Button("Async 24h") {
                            Task { await enqueue(timerPolicy: "async_24h", format: "async_24h") }
                        }
                        .buttonStyle(.adaptiveBordered)
                        .frame(maxWidth: .infinity)
                    }
                }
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
                        isStartingOnlineMatch = true
                        defer { isStartingOnlineMatch = false }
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
            .disabled(isCheckingMatches || isQueueing)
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

    private func enqueue(timerPolicy: String, format: String) async {
        guard !isStartingOnlineMatch, activeDuelConfig == nil else { return }
        isStartingOnlineMatch = true
        defer { isStartingOnlineMatch = false }
        let res = await SupabaseSyncClient.shared.duelMatchmake(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret,
            action: "enqueue",
            language: selectedLang,
            timerPolicy: timerPolicy,
            matchFormat: format,
            topicFilter: selectedTopic
        )
        if let m = res.match {
            activeDuelConfig = DuelLaunchConfig(
                isOnline: true,
                language: m.language,
                matchFormat: m.matchFormat,
                timerPolicy: m.timerPolicy,
                topicFilter: m.topicFilter,
                initialMatch: m
            )
        } else if res.status == "queued" {
            if timerPolicy.hasPrefix("async_") {
                statusMessage = "Async match queued — check back anytime!"
                await refreshActiveMatches()
            } else {
                isQueueing = true
            }
        } else {
            statusMessage = res.error ?? "Offline"
        }
    }

    private func joinFriendInvite(code: String) async {
        guard !isStartingOnlineMatch, activeDuelConfig == nil else { return }
        isStartingOnlineMatch = true
        defer { isStartingOnlineMatch = false }
        let res = await SupabaseSyncClient.shared.duelMatchmake(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret,
            action: "join_friend_invite",
            code: code
        )
        if let m = res.match {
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
        guard activeDuelConfig == nil, !isCheckingMatches, !isQueueing else { return }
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
