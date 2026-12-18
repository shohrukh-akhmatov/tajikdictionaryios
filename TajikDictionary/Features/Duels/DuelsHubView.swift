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
    @State private var queueWaitSeconds = 0
    @State private var joinCodeInput = ""
    @State private var statusMessage: String?
    @State private var activeMatches: [SupabaseSyncClient.RemoteDuelMatch] = []
    @State private var leagueCohort: SupabaseSyncClient.DuelLeagueCohort?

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
                            leaguesSection
                        case .sprint:
                            sprintSection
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
                    .environment(settings)
            }
            .fullScreenCover(item: $activeDuelConfig) { cfg in
                if let engine = DuelWordEngine.shared {
                    DuelMatchView(config: cfg, engine: engine) {
                        activeDuelConfig = nil
                        Task { await refreshMatchesAndLeague() }
                    }
                    .environment(settings)
                } else {
                    VStack(spacing: 12) {
                        Text("Duel lexicon not loaded.")
                        Button("Close") { activeDuelConfig = nil }
                    }
                    .padding()
                }
            }
            .task(id: "\(selectedLang)-\(settings.activeProfile.isChild)") {
                await refreshMatchesAndLeague()
            }
            .task(id: pendingInviteCode) {
                let code = pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty, !settings.activeProfile.isChild {
                    joinCodeInput = code.uppercased()
                    pendingInviteCode = ""
                    await joinFriendInvite(code: code)
                }
            }
            .task(id: isQueueing) {
                guard isQueueing else { return }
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
                Button {
                    activeDuelConfig = DuelLaunchConfig(
                        isOnline: false,
                        language: selectedLang,
                        matchFormat: selectedFormat,
                        timerPolicy: "per_turn_30s",
                        topicFilter: selectedTopic,
                        botDifficulty: botDifficulty
                    )
                } label: {
                    Text("Start Practice Bot Duel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
            .padding(16)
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
                        Button("Cancel") {
                            isQueueing = false
                            Task {
                                _ = await SupabaseSyncClient.shared.duelMatchmake(
                                    installId: settings.installId,
                                    secretToken: settings.duelSessionSecret,
                                    action: "cancel",
                                    language: selectedLang
                                )
                            }
                        }
                        .buttonStyle(.adaptiveBordered)
                        if queueWaitSeconds >= 16 {
                            Button("Play Bot Instead") {
                                isQueueing = false
                                Task {
                                    _ = await SupabaseSyncClient.shared.duelMatchmake(
                                        installId: settings.installId,
                                        secretToken: settings.duelSessionSecret,
                                        action: "cancel",
                                        language: selectedLang
                                    )
                                }
                                activeDuelConfig = DuelLaunchConfig(
                                    isOnline: false,
                                    language: selectedLang,
                                    matchFormat: selectedFormat,
                                    timerPolicy: "per_turn_30s",
                                    topicFilter: selectedTopic,
                                    botDifficulty: botDifficulty
                                )
                            }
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
        if !activeMatches.isEmpty {
            HStack {
                Text("Active & Recent Matches")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button("Refresh") { Task { await refreshMatchesAndLeague() } }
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
                                await refreshMatchesAndLeague()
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
                await refreshMatchesAndLeague()
            } else {
                isQueueing = true
            }
        } else {
            statusMessage = res.error ?? "Offline"
        }
    }

    private func joinFriendInvite(code: String) async {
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

    private func refreshMatchesAndLeague() async {
        guard !settings.activeProfile.isChild else { return }
        activeMatches = await SupabaseSyncClient.shared.duelGetActiveMatches(
            installId: settings.installId,
            secretToken: settings.duelSessionSecret
        )
        leagueCohort = await SupabaseSyncClient.shared.duelGetLeagueCohort(
            installId: settings.installId,
            language: selectedLang
        )
    }
}
