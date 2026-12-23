import SwiftData
import SwiftUI

struct BoardChainMove: Identifiable {
    var id: String { "\(turnSeq)_\(normWord)" }
    let turnSeq: Int
    let isMine: Bool
    let playerLabel: String
    let displayWord: String
    let normWord: String
    let startLetter: String
    let nextLetter: String
    let lemmaEntryId: Int64?
    var peerVerified: Bool = true
}

struct DuelLaunchConfig: Identifiable {
    let id = UUID()
    let isOnline: Bool
    let language: String
    let matchFormat: String
    let timerPolicy: String
    var topicFilter: String = ""
    var botDifficulty: BotDifficulty = .medium
    var initialMatch: SupabaseSyncClient.RemoteDuelMatch? = nil
    var friendInviteCode: String = ""
    var searchForOpponent = false
}

struct DuelMatchView: View {
    let config: DuelLaunchConfig
    let engine: DuelWordEngine
    var onBack: () -> Void

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var favorites: [FavoriteItem]

    @State private var chainMoves: [BoardChainMove] = []
    @State private var glossCache: [Int64: String] = [:]
    @State private var activeMatch: SupabaseSyncClient.RemoteDuelMatch?
    @State private var requiredLetter = "a"
    @State private var minWordLength = 2
    @State private var turnSeq = 0
    @State private var isMyTurn = true
    @State private var isBotThinking = false
    @State private var isSubmitting = false
    @State private var myLives = 3
    @State private var oppLives = 3

    @State private var typedWord = ""
    @State private var localError: String?
    @State private var showGlosses = true
    @State private var showUsedWordsSheet = false
    @State private var showPostMatchSheet = false
    @State private var matchEndedReason: String?
    @State private var matchWon: Bool?
    @State private var disputeBanner: String?
    @State private var peerReaction: String?
    @State private var botTurnDeadlineEpoch: TimeInterval = 0
    @State private var verifiedPeerTurns: Set<Int> = []
    @State private var botRestartNonce = 0
    @State private var startedBotRound: Int?
    @State private var selectedEntryId: Int64?

    private var favIds: Set<Int64> { Set(favorites.map(\.entryId)) }
    private var usedLemmaIds: Set<Int64> { Set(chainMoves.compactMap(\.lemmaEntryId)) }
    private var duelLanguage: String { activeMatch?.language ?? config.language }
    private var matchFormat: String { activeMatch?.matchFormat ?? config.matchFormat }
    private var timerPolicy: String { activeMatch?.timerPolicy ?? config.timerPolicy }
    private var topicFilter: String { activeMatch?.topicFilter ?? config.topicFilter }
    private var targetLanguageObj: Language { duelLanguage == "ru" ? .russian : .english }

    private var glossMode: DictionaryMode {
        if duelLanguage == "ru" {
            return settings.studyMode.languages.contains(.tajik) ? .tjRu : .ruEn
        } else {
            return settings.studyMode.languages.contains(.russian) ? .ruEn : .tjEn
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if config.isOnline, activeMatch?.status == "waiting" {
                    let turnSec = Int(DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy))
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLanguage.localized("Waiting for friend to join…"))
                                .font(.subheadline.weight(.bold))
                            Text("\(turnSec)s / turn · \(AppLanguage.localized("Share the link below — no code needed"))")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        if !config.friendInviteCode.isEmpty {
                            let fmt = AppLinkRoute.InviteFormat(rawValue: matchFormat) ?? .classic
                            let inviteURL = StrictAppLinks.canonicalDuelURL(
                                code: config.friendInviteCode,
                                format: fmt,
                                referral: nil,
                                isChild: settings.activeProfile.isChild
                            )?.absoluteString ?? "https://jahon.web.app/duel/\(config.friendInviteCode)?lang=en&fmt=classic"
                            let msg = "Challenge me to a Jahon Word-Chain Duel (\(turnSec)s/turn)!\nJoin: \(inviteURL)\nDownload Jahon: \(AppLinks.downloadURL().absoluteString)"
                            ShareLink(item: msg) {
                                Label(AppLanguage.localized("Share Link"), systemImage: "link")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                        }
                    }
                    .padding(12)
                    .background(AppTheme.accentSoft)
                }

                statusHeaderBar

                if let disputeBanner {
                    Text(disputeBanner)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.error)
                }

                if let peerReaction {
                    Text(reactionLabel(peerReaction))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.secondary.opacity(0.15))
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(chainMoves) { move in
                                chainTile(move)
                                    .id(move.id)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: chainMoves.count) { _, _ in
                        if let last = chainMoves.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .task(id: chainMoves.count) { await refreshGlosses() }
                }
                .background(AppTheme.background)

                if let localError {
                    Text(localError)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.error)
                }

                if config.isOnline, activeMatch?.status == "active" {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([("nice_word", "Nice word!"), ("good_game", "Good game!"), ("thinking", "Thinking…")], id: \.0) { key, label in
                                Button(label) {
                                    guard let m = activeMatch else { return }
                                    Task {
                                        _ = await SupabaseSyncClient.shared.duelSendReaction(
                                            matchId: m.id,
                                            actorId: settings.installId,
                                            secretToken: settings.duelSessionSecret,
                                            reaction: key
                                        )
                                    }
                                }
                                .font(.caption)
                                .buttonStyle(.adaptiveBordered)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                    }
                }

                VStack(spacing: 8) {
                    SpecialCharKeyboardBar(targetLanguage: targetLanguageObj) { tok in
                        typedWord += tok
                    }
                    HStack {
                        NoSuggestionsTextField(
                            placeholder: "Word starting with '\(requiredLetter.uppercased())'\(minWordLength > 2 ? " (\(minWordLength)+)" : "")",
                            text: $typedWord,
                            asciiOnly: duelLanguage == "en",
                            isEnabled: isMyTurn && !isBotThinking && !isSubmitting && matchEndedReason == nil,
                            onSubmit: submitMove
                        )
                        .frame(minHeight: 36)
                        .onChange(of: typedWord) { _, _ in localError = nil }

                        Button { submitMove() } label: {
                            Image(systemName: "paperplane.fill")
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                        }
                        .disabled(!isMyTurn || typedWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBotThinking || isSubmitting || matchEndedReason != nil)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.card)
            }
            .navigationTitle(config.isOnline
                ? (config.initialMatch?.mode == "ranked_classic" ? AppLanguage.localized("Live opponent") : "1v1 (\(duelLanguage.uppercased()))")
                : config.botDifficulty.opponentLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLanguage.localized("Back")) { onBack() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showUsedWordsSheet = true
                    } label: {
                        Label("Used (\(chainMoves.count))", systemImage: "list.bullet")
                            .font(.caption.weight(.semibold))
                    }
                    if config.isOnline, activeMatch?.status == "active" {
                        Button(role: .destructive) {
                            guard let m = activeMatch else { return }
                            Task {
                                if let res = await SupabaseSyncClient.shared.duelFinishOrClaim(
                                    matchId: m.id,
                                    actorId: settings.installId,
                                    secretToken: settings.duelSessionSecret,
                                    action: "resign"
                                ) {
                                    applyRemoteState(res, moves: [])
                                }
                            }
                        } label: {
                            Image(systemName: "flag.fill")
                        }
                    }
                }
            }
            .navigationDestination(item: $selectedEntryId) { EntryDetailView(entryId: $0) }
            .sheet(isPresented: $showUsedWordsSheet) {
                UsedWordsSheetView(
                    moves: chainMoves,
                    favIds: favIds,
                    glossCache: glossCache,
                    onToggleSave: toggleSaveWord
                )
            }
            .sheet(isPresented: $showPostMatchSheet) {
                DuelPostMatchSheetView(
                    won: matchWon,
                    endReason: matchEndedReason ?? "",
                    duelLanguage: duelLanguage,
                    turnSeconds: Int(DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: 0)),
                    moves: chainMoves,
                    favIds: favIds,
                    glossCache: glossCache,
                    practiceBot: config.isOnline ? nil : config.botDifficulty,
                    opponentId: activeMatch.flatMap { $0.player1Id == settings.installId ? $0.player2Id : $0.player1Id },
                    onToggleSave: toggleSaveWord,
                    onReportMissingWord: { word in
                        guard config.isOnline else { return }
                        Task {
                            _ = await SupabaseSyncClient.shared.submitContentFeedback(
                                installId: settings.installId,
                                entryId: nil,
                                headword: word,
                                feedbackType: "duel_missing_word",
                                payload: ["language": duelLanguage, "word": word]
                            )
                        }
                    },
                    onBlockOpponent: { oppId in
                        guard config.isOnline else { return }
                        Task {
                            _ = await SupabaseSyncClient.shared.duelBlockOrReport(
                                actorId: settings.installId,
                                secretToken: settings.duelSessionSecret,
                                targetId: oppId,
                                action: "block_and_report",
                                matchId: activeMatch?.id,
                                reason: "post_match"
                            )
                        }
                    },
                    onRematch: {
                        showPostMatchSheet = false
                        if !config.isOnline {
                            botRestartNonce += 1
                        } else if let m = activeMatch {
                            Task {
                                if let next = await SupabaseSyncClient.shared.duelRematch(
                                    prevMatchId: m.id,
                                    actorId: settings.installId,
                                    secretToken: settings.duelSessionSecret
                                ) {
                                    verifiedPeerTurns.removeAll()
                                    disputeBanner = nil
                                    matchEndedReason = nil
                                    matchWon = nil
                                    applyRemoteState(next, moves: [])
                                }
                            }
                        }
                    },
                    onDone: {
                        showPostMatchSheet = false
                        onBack()
                    }
                )
            }
            .task(id: botRestartNonce) {
                if !config.isOnline, startedBotRound != botRestartNonce {
                    startedBotRound = botRestartNonce
                    startOfflineBotMatch()
                }
            }
            .task(id: isBotThinking ? turnSeq : nil) {
                guard !config.isOnline, isBotThinking else { return }
                await playBotTurn()
            }
            .task(id: activeMatch?.id ?? config.initialMatch?.id) {
                if config.isOnline, let match = activeMatch ?? config.initialMatch {
                    activeMatch = match
                    await runOnlineSyncLoop(matchId: match.id)
                }
            }
            .task(id: "\(turnSeq)-\(isMyTurn)-\(matchEndedReason ?? "")") {
                await runTimerLoop()
            }
        }
    }

    private var statusHeaderBar: some View {
        let deadline = config.isOnline ? (activeMatch?.turnDeadlineEpoch ?? 0) : botTurnDeadlineEpoch
        let windowSec: Double = max(1, DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq))
        let isEnded = matchEndedReason != nil
        return VStack(spacing: 6) {
            HStack {
                Text(
                    isEnded ? "Match Ended"
                    : isBotThinking ? "Bot thinking…"
                    : isMyTurn ? "Your Turn · '\(requiredLetter.uppercased())'"
                    : "Opponent's Turn · '\(requiredLetter.uppercased())'"
                )
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isMyTurn ? AppTheme.accent : AppTheme.secondary, in: RoundedRectangle(cornerRadius: 8))

                if matchFormat == "three_lives" {
                    HStack(spacing: 2) {
                        ForEach(0..<3, id: \.self) { idx in
                            Image(systemName: idx < myLives ? "heart.fill" : "heart")
                                .font(.caption)
                                .foregroundStyle(idx < myLives ? AppTheme.error : AppTheme.textSecondary)
                        }
                    }
                }
                Spacer()
                if deadline > 0 && !isEnded {
                    DuelCountdownLabel(deadline: deadline)
                }
                Button(showGlosses ? "Gloss: On" : "Gloss: Off") {
                    showGlosses.toggle()
                }
                .font(.caption2.weight(.semibold))
            }
            if deadline > 0 && !isEnded {
                DuelCountdownBar(deadline: deadline, windowSec: windowSec)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppTheme.cardSubtle)
    }

    private func chainTile(_ move: BoardChainMove) -> some View {
        let saved = move.lemmaEntryId.map { favIds.contains($0) } ?? false
        let gloss = move.lemmaEntryId.flatMap { glossCache[$0] } ?? ""
        return HStack {
            if move.isMine { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("#\(move.turnSeq) · \(move.playerLabel)")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    if !move.isMine && move.peerVerified {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.success)
                    }
                    if (move.lemmaEntryId ?? -1) > 0 {
                        Button { toggleSaveWord(move) } label: {
                            Image(systemName: saved ? "star.fill" : "star")
                                .font(.caption)
                                .foregroundStyle(saved ? AppTheme.accent : AppTheme.textSecondary)
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
                Text(move.displayWord)
                    .font(.headline)
                    .foregroundStyle(AppTheme.textPrimary)
                if showGlosses && !gloss.isEmpty {
                    Text(gloss)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            .padding(12)
            .background(move.isMine ? AppTheme.accentSoft : AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(move.peerVerified ? Color.clear : AppTheme.error, lineWidth: 1)
            )
            .onTapGesture {
                if let id = move.lemmaEntryId, id > 0, (!config.isOnline || matchEndedReason != nil) {
                    selectedEntryId = id
                }
            }
            if !move.isMine { Spacer(minLength: 36) }
        }
    }

    private func startOfflineBotMatch() {
        isBotThinking = false
        isMyTurn = false
        typedWord = ""
        turnSeq = 0
        botTurnDeadlineEpoch = 0
        chainMoves.removeAll()
        verifiedPeerTurns.removeAll()
        matchEndedReason = nil
        matchWon = nil
        showPostMatchSheet = false
        disputeBanner = nil
        localError = nil
        myLives = 3
        oppLives = 3

        let bot = OfflinePracticeBotEngine(engine: engine)
        if let opener = bot.pickOpeningWord(lang: duelLanguage, difficulty: config.botDifficulty, topicFilter: topicFilter) {
            let (nxt, _) = engine.pickFallbackNextLetter(lang: duelLanguage, preferred: opener.next, usedLemmaIds: [opener.id], minLength: 2, topicFilter: topicFilter)
            chainMoves = [
                BoardChainMove(
                    turnSeq: 1,
                    isMine: false,
                    playerLabel: "\(config.botDifficulty.opponentLabel) · \(config.botDifficulty.label)",
                    displayWord: opener.display,
                    normWord: opener.norm,
                    startLetter: opener.start,
                    nextLetter: nxt,
                    lemmaEntryId: opener.id
                )
            ]
            requiredLetter = nxt
            turnSeq = 1
            minWordLength = 2
            isMyTurn = true
            let turnDuration = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq)
            let now = Date().timeIntervalSince1970
            botTurnDeadlineEpoch = turnDuration > 0 ? now + turnDuration : 0
        } else {
            matchEndedReason = "empty_topic"
            showPostMatchSheet = true
        }
    }

    private func playBotTurn() async {
        let bot = OfflinePracticeBotEngine(engine: engine)
        while !Task.isCancelled && isBotThinking && matchEndedReason == nil {
            let plan = bot.planTurn(
                lang: duelLanguage, requiredLetter: requiredLetter, usedLemmaIds: usedLemmaIds,
                difficulty: config.botDifficulty, minLength: minWordLength, topicFilter: topicFilter,
                turn: turnSeq / 2
            )
            do { try await Task.sleep(for: .seconds(plan.delay)) } catch { return }
            guard !Task.isCancelled, isBotThinking, matchEndedReason == nil else { return }
            guard let reply = plan.word else {
                if matchFormat == "three_lives", !plan.exhausted {
                    oppLives -= 1
                    if oppLives > 0 {
                        localError = "The bot missed a word. Bot lives left: \(oppLives)."
                        continue
                    }
                }
                isBotThinking = false
                matchEndedReason = "bot_out_of_words"
                matchWon = true
                showPostMatchSheet = true
                return
            }
            localError = nil
            let next = engine.pickFallbackNextLetter(
                lang: duelLanguage, preferred: reply.next, usedLemmaIds: usedLemmaIds.union([reply.id]),
                minLength: minWordLength, topicFilter: topicFilter
            ).0
            turnSeq += 1
            chainMoves.append(BoardChainMove(
                turnSeq: turnSeq, isMine: false, playerLabel: config.botDifficulty.opponentLabel,
                displayWord: reply.display, normWord: reply.norm, startLetter: reply.start,
                nextLetter: next, lemmaEntryId: reply.id
            ))
            requiredLetter = next
            isBotThinking = false
            isMyTurn = true
            let duration = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq)
            let now = Date().timeIntervalSince1970
            botTurnDeadlineEpoch = duration > 0 ? now + duration : 0
        }
    }

    private func submitMove() {
        guard isMyTurn, !isBotThinking, !isSubmitting, matchEndedReason == nil else { return }
        let raw = duelLanguage == "en"
            ? DuelWordEngine.stripSingleTrailingAsciiSpace(typedWord)
            : typedWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        switch engine.validateLocalMove(
            lang: duelLanguage,
            rawInput: raw,
            requiredLetter: requiredLetter,
            usedLemmaIds: usedLemmaIds,
            minLength: minWordLength,
            topicFilter: topicFilter
        ) {
        case .rejected(let reason, _, _):
            if reason == .wrongStartLetter {
                localError = "Must start with '\(requiredLetter.uppercased())'."
            } else if reason == .belowMinLength {
                localError = "Escalation active: word needs at least \(minWordLength) letters."
            } else {
                localError = reason.message
            }
        case .accepted(let normWord, let displayWord, let lemmaEntryId, let nextLetter, let isInflectedForm, _, _, _):
            localError = nil
            typedWord = ""

            if !config.isOnline {
                let newSeq = turnSeq + 1
                chainMoves.append(
                    BoardChainMove(
                        turnSeq: newSeq,
                        isMine: true,
                        playerLabel: "You",
                        displayWord: displayWord,
                        normWord: normWord,
                        startLetter: String(normWord.prefix(1)),
                        nextLetter: nextLetter,
                        lemmaEntryId: lemmaEntryId
                    )
                )
                turnSeq = newSeq
                requiredLetter = nextLetter
                if matchFormat == "escalating" {
                    minWordLength = newSeq >= 24 ? 5 : (newSeq >= 12 ? 4 : 2)
                }
                isMyTurn = false
                // The player's clock stops as soon as a valid word is submitted.
                botTurnDeadlineEpoch = 0
                isBotThinking = true
            } else if let match = activeMatch {
                isSubmitting = true
                let wireFormId = engine.opaqueFormId(
                    lang: match.language,
                    normWord: normWord,
                    lemmaEntryId: lemmaEntryId,
                    isInflectedForm: isInflectedForm
                )
                Task {
                    let res = await SupabaseSyncClient.shared.duelSubmitMove(
                        matchId: match.id,
                        playerId: settings.installId,
                        secretToken: settings.duelSessionSecret,
                        expectedTurnSeq: match.turnSeq,
                        submittedText: raw,
                        normWord: normWord,
                        displayWord: displayWord,
                        lemmaEntryId: lemmaEntryId,
                        nextLetter: nextLetter,
                        idempotencyKey: UUID().uuidString,
                        language: match.language,
                        formId: wireFormId
                    )
                    await MainActor.run { isSubmitting = false }
                    if res.outcome == "ACCEPTED", let updated = res.match {
                        // Use returned move directly instead of a redundant 2nd network fetch per turn!
                        var nextMoves = chainMoves.map {
                            SupabaseSyncClient.RemoteDuelMove(
                                id: "\(match.id):\($0.turnSeq)",
                                turnSeq: $0.turnSeq,
                                playerId: $0.isMine ? settings.installId : (updated.player2Id ?? ""),
                                submittedText: $0.normWord,
                                canonicalWord: $0.displayWord,
                                lemmaEntryId: $0.lemmaEntryId,
                                nextLetter: $0.nextLetter,
                                accepted: true
                            )
                        }
                        if let mv = res.move { nextMoves.append(mv) }
                        applyRemoteState(updated, moves: nextMoves)
                    } else {
                        await MainActor.run { localError = "Move rejected (\(res.outcome))." }
                    }
                }
            }
        }
    }

    @MainActor
    private func applyRemoteState(_ match: SupabaseSyncClient.RemoteDuelMatch, moves: [SupabaseSyncClient.RemoteDuelMove]) {
        activeMatch = match
        requiredLetter = match.requiredLetter
        turnSeq = match.turnSeq
        minWordLength = match.minWordLength
        let amP1 = match.player1Id == settings.installId
        myLives = amP1 ? match.p1Lives : match.p2Lives
        oppLives = amP1 ? match.p2Lives : match.p1Lives
        isMyTurn = match.status == "active" && match.currentTurnPlayer == settings.installId
        peerReaction = amP1 ? match.p2Reaction : match.p1Reaction

        var runningUsed: Set<Int64> = []
        var expectedStart = ""
        var rebuilt: [BoardChainMove] = []
        for m in moves {
            let mine = m.playerId == settings.installId
            // §30.18.2: Resolve opaque ID-only wire payloads (`en:w:<id>` / `en:i:<id>:<idx>`) locally through approved lexicon.
            let isOpaqueWire = m.submittedText.contains(":") || m.submittedText.isEmpty
            let localResolved = engine.resolveApprovedForm(
                lang: match.language,
                formIdOrText: m.submittedText,
                lemmaEntryId: m.lemmaEntryId
            )
            let resolvedNorm = localResolved?.normWord ?? m.submittedText
            let resolvedDisplay = (isOpaqueWire || m.canonicalWord.contains(":") || m.canonicalWord.isEmpty)
                ? (localResolved?.displayWord ?? m.canonicalWord)
                : m.canonicalWord
            var verified = true
            if !mine && !verifiedPeerTurns.contains(m.turnSeq) && match.status == "active" {
                let minLen = (match.matchFormat == "escalating" && m.turnSeq >= 24) ? 5
                    : (match.matchFormat == "escalating" && m.turnSeq >= 12) ? 4 : 2
                let check: PeerVerifyResult = (isOpaqueWire && localResolved == nil)
                    ? .invalid(reason: DuelRejectReason.notInLexicon.rawValue)
                    : engine.verifyPeerMove(
                        lang: match.language,
                        submittedText: resolvedNorm,
                        expectedStartLetter: expectedStart,
                        claimedLemmaEntryId: m.lemmaEntryId,
                        claimedNextLetter: m.nextLetter,
                        usedLemmaIds: runningUsed,
                        minLength: minLen,
                        topicFilter: match.topicFilter
                    )
                verifiedPeerTurns.insert(m.turnSeq)
                if case .invalid(let reason) = check {
                    verified = false
                    disputeBanner = "Opponent move failed local lexicon check (\(reason)) — reported."
                    Task {
                        _ = await SupabaseSyncClient.shared.duelPeerDispute(
                            matchId: match.id,
                            reporterId: settings.installId,
                            secretToken: settings.duelSessionSecret,
                            turnSeq: m.turnSeq,
                            reason: reason
                        )
                    }
                }
            }
            if let lid = m.lemmaEntryId { runningUsed.insert(lid) }
            expectedStart = m.nextLetter
            rebuilt.append(
                BoardChainMove(
                    turnSeq: m.turnSeq,
                    isMine: mine,
                    playerLabel: mine ? "You" : "Opponent",
                    displayWord: resolvedDisplay,
                    normWord: resolvedNorm.lowercased(),
                    startLetter: String(resolvedDisplay.prefix(1)).lowercased(),
                    nextLetter: m.nextLetter,
                    lemmaEntryId: m.lemmaEntryId,
                    peerVerified: verified
                )
            )
        }
        chainMoves = rebuilt
        if match.status == "finished" || match.status == "voided" {
            matchEndedReason = match.endReason ?? match.status
            matchWon = match.winnerId.map { $0 == settings.installId }
            showPostMatchSheet = true
        }
    }

    private func runOnlineSyncLoop(matchId: String) async {
        let initial = await SupabaseSyncClient.shared.duelFetchMatchAndMoves(matchId: matchId)
        guard !Task.isCancelled, activeMatch?.id == matchId, matchEndedReason == nil else { return }
        if let m = initial.0 { applyRemoteState(m, moves: initial.1) }
        var waitingElapsedSec: Double = 0
        while !Task.isCancelled, (activeMatch?.status == "waiting" || activeMatch?.status == "active") {
            // Cap waiting lobby sync at 15 minutes (INVITE_TTL_MS) to prevent idle forever-polling
            if activeMatch?.status == "waiting", waitingElapsedSec >= 15 * 60 { break }
            let delaySec: Double = activeMatch?.status == "waiting" ? 2.0
                : (isMyTurn ? 4.5 : 1.5)
            do { try await Task.sleep(for: .seconds(delaySec)) } catch { return }
            if activeMatch?.status == "waiting" { waitingElapsedSec += delaySec }
            guard !Task.isCancelled, activeMatch?.id == matchId, matchEndedReason == nil else { return }
            let (m, mvs) = await SupabaseSyncClient.shared.duelFetchMatchAndMoves(matchId: matchId)
            guard !Task.isCancelled, activeMatch?.id == matchId, matchEndedReason == nil else { return }
            if let m { applyRemoteState(m, moves: mvs) }
        }
    }

    private func runTimerLoop() async {
        var lastClaimAttempt: ContinuousClock.Instant? = nil
        while !Task.isCancelled && matchEndedReason == nil {
            let now = Date().timeIntervalSince1970
            let deadline = config.isOnline ? (activeMatch?.turnDeadlineEpoch ?? 0) : botTurnDeadlineEpoch
            if deadline > 0 && now > deadline + 0.85 {
                if !config.isOnline {
                    await MainActor.run {
                        guard !Task.isCancelled, isMyTurn, !isBotThinking, matchEndedReason == nil else { return }
                        if matchFormat == "three_lives" {
                            myLives -= 1
                            if myLives <= 0 {
                                matchEndedReason = "timeout"
                                matchWon = false
                                showPostMatchSheet = true
                            } else {
                                localError = "Time's up! Lost 1 life (\(myLives) left)."
                                let dur = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq)
                                botTurnDeadlineEpoch = dur > 0 ? Date().timeIntervalSince1970 + dur : 0
                            }
                        } else {
                            matchEndedReason = "timeout"
                            matchWon = false
                            showPostMatchSheet = true
                        }
                    }
                } else if !isMyTurn, let m = activeMatch, m.status == "active" {
                    let shouldAttempt = lastClaimAttempt.map { $0.duration(to: .now) >= .seconds(3) } ?? true
                    if shouldAttempt {
                        lastClaimAttempt = .now
                        if let claimed = await SupabaseSyncClient.shared.duelFinishOrClaim(
                            matchId: m.id,
                            actorId: settings.installId,
                            secretToken: settings.duelSessionSecret,
                            action: "claim_timeout"
                        ) {
                            let currentMoves = chainMoves.map {
                                SupabaseSyncClient.RemoteDuelMove(
                                    id: "\(m.id):\($0.turnSeq)",
                                    turnSeq: $0.turnSeq,
                                    playerId: $0.isMine ? settings.installId : (claimed.player2Id ?? ""),
                                    submittedText: $0.normWord,
                                    canonicalWord: $0.displayWord,
                                    lemmaEntryId: $0.lemmaEntryId,
                                    nextLetter: $0.nextLetter,
                                    accepted: true
                                )
                            }
                            applyRemoteState(claimed, moves: currentMoves)
                        }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func refreshGlosses() async {
        guard let repository else { return }
        for mv in chainMoves {
            guard let id = mv.lemmaEntryId, id > 0, glossCache[id] == nil else { continue }
            guard !Task.isCancelled else { return }
            if let p = try? await repository.preview(id: id, mode: glossMode), !Task.isCancelled, !p.isEmpty {
                glossCache[id] = p
            }
        }
    }

    private func toggleSaveWord(_ move: BoardChainMove) {
        guard let id = move.lemmaEntryId, id > 0 else { return }
        let gloss = glossCache[id] ?? ""
        if let existing = try? modelContext.fetch(FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })).first {
            modelContext.delete(existing)
            settings.recordDeletedFavoriteId(id)
        } else {
            modelContext.insert(FavoriteItem(entryId: id, lang: targetLanguageObj.rawValue, headword: move.displayWord, preview: gloss))
            settings.clearDeletedFavoriteId(id)
            if (try? modelContext.fetch(FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })).first) == nil {
                modelContext.insert(FlashcardProgress(entryId: id, lang: targetLanguageObj.rawValue, headword: move.displayWord, preview: gloss))
            }
        }
        try? modelContext.save()
    }

    private func reactionLabel(_ code: String) -> String {
        switch code {
        case "nice_word": return "Opponent: Nice word!"
        case "good_game": return "Opponent: Good game!"
        case "thinking": return "Opponent: Thinking…"
        case "rematch": return "Opponent wants a rematch!"
        default: return code
        }
    }
}

private struct DuelCountdownLabel: View {
    let deadline: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let remSec = max(0, Int(deadline - context.date.timeIntervalSince1970))
            Text(remSec >= 3600 ? "\(remSec / 3600)h" : "\(remSec)s")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(remSec <= 5 ? AppTheme.error : AppTheme.textPrimary)
        }
    }
}

private struct DuelCountdownBar: View {
    let deadline: TimeInterval
    let windowSec: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let remSec = max(0, Int(deadline - context.date.timeIntervalSince1970))
            ProgressView(value: min(1.0, max(0.0, Double(remSec) / max(1, windowSec))))
                .tint(remSec <= 5 ? AppTheme.error : AppTheme.accent)
        }
    }
}

private struct UsedWordsSheetView: View {
    let moves: [BoardChainMove]
    let favIds: Set<Int64>
    let glossCache: [Int64: String]
    let onToggleSave: (BoardChainMove) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selectedLetter = "ALL"

    private var letterCounts: [(String, Int)] {
        var counts: [String: Int] = [:]
        for mv in moves {
            counts[mv.startLetter.uppercased(), default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }
    }

    private var filtered: [BoardChainMove] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return moves.filter { mv in
            (selectedLetter == "ALL" || mv.startLetter.uppercased() == selectedLetter) &&
            (q.isEmpty || mv.displayWord.lowercased().contains(q) || mv.normWord.contains(q))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                TextField("Search used words…", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button("All (\(moves.count))") { selectedLetter = "ALL" }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .tint(selectedLetter == "ALL" ? AppTheme.accent : AppTheme.cardSubtle)
                        ForEach(letterCounts, id: \.0) { letter, cnt in
                            Button("\(letter) (\(cnt))") { selectedLetter = letter }
                                .buttonStyle(.adaptiveBordered)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                List(filtered) { mv in
                    let saved = mv.lemmaEntryId.map { favIds.contains($0) } ?? false
                    let gloss = mv.lemmaEntryId.flatMap { glossCache[$0] } ?? ""
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(mv.displayWord) · #\(mv.turnSeq) \(mv.playerLabel)")
                                .font(.subheadline.weight(.bold))
                            if !gloss.isEmpty {
                                Text(gloss)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        Spacer()
                        if (mv.lemmaEntryId ?? -1) > 0 {
                            Button { onToggleSave(mv) } label: {
                                Image(systemName: saved ? "star.fill" : "star")
                                    .foregroundStyle(saved ? AppTheme.accent : AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }
            }
            .navigationTitle("Used Words (\(moves.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done")) { dismiss() }
                }
            }
        }
    }
}

private struct DuelPostMatchSheetView: View {
    let won: Bool?
    let endReason: String
    let duelLanguage: String
    let turnSeconds: Int
    let moves: [BoardChainMove]
    let favIds: Set<Int64>
    let glossCache: [Int64: String]
    let practiceBot: BotDifficulty?
    let opponentId: String?
    let onToggleSave: (BoardChainMove) -> Void
    let onReportMissingWord: (String) -> Void
    let onBlockOpponent: (String) -> Void
    let onRematch: () -> Void
    let onDone: () -> Void

    @State private var reportWord = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        if let practiceBot {
                            Label(practiceBot.opponentLabel, systemImage: "cpu")
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                        }
                        Text(won == true ? "Victory!" : (won == false ? "Defeat" : (endReason == "peer_dispute" ? "Match Voided (Dispute)" : "Match Draw")))
                            .font(.title2.bold())
                        if endReason == "bot_out_of_words" {
                            Text("The bot couldn’t find another word.")
                        } else if endReason == "empty_topic" {
                            Text("No opening words are available. Try another topic.")
                        }
                        let longest = moves.max(by: { $0.displayWord.count < $1.displayWord.count })?.displayWord ?? ""
                        Text("Chain length: \(moves.count) words" + (longest.isEmpty ? "" : " · Longest: \(longest)"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        HStack(spacing: 12) {
                            Button(practiceBot == nil ? "Rematch" : AppLanguage.localized("Replay with bot"), action: onRematch)
                                .buttonStyle(.adaptiveBorderedProminent)
                            let oppLabel = practiceBot?.opponentLabel ?? AppLanguage.localized("Live opponent")
                            let myWordsCount = moves.count(where: { $0.isMine })
                            ShareCardButton(
                                content: .duelResult(
                                    won: won,
                                    endReason: endReason,
                                    opponentLabel: oppLabel,
                                    language: duelLanguage,
                                    turnSeconds: turnSeconds,
                                    totalWords: moves.count,
                                    longestWord: longest,
                                    myWordsCount: myWordsCount
                                ),
                                title: AppLanguage.localized("Share"),
                                style: .pill
                            )
                        }
                        .padding(.top, 6)
                    }
                }

                Section("Save Words from This Duel (FSRS)") {
                    ForEach(moves.filter { !$0.isMine } + moves.filter { $0.isMine }) { mv in
                        let saved = mv.lemmaEntryId.map { favIds.contains($0) } ?? false
                        let gloss = mv.lemmaEntryId.flatMap { glossCache[$0] } ?? ""
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(mv.displayWord) (\(mv.playerLabel))").font(.subheadline.weight(.semibold))
                                if !gloss.isEmpty { Text(gloss).font(.caption).foregroundStyle(AppTheme.textSecondary) }
                            }
                            Spacer()
                            if (mv.lemmaEntryId ?? -1) > 0 {
                                Button(saved ? "Saved ★" : "Save +") { onToggleSave(mv) }
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                }

                if practiceBot == nil {
                    Section("Feedback & Safety") {
                        HStack {
                            TextField("Report missing valid word…", text: $reportWord)
                            Button("Report") {
                                let w = reportWord.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !w.isEmpty { onReportMissingWord(w); reportWord = "" }
                            }
                            .disabled(reportWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let oppId = opponentId, !oppId.isEmpty {
                            Button("Block & Report Opponent", role: .destructive) { onBlockOpponent(oppId) }
                        }
                    }
                }
            }
            .navigationTitle(practiceBot == nil ? "Match Summary" : AppLanguage.localized("Bot practice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done"), action: onDone)
                }
            }
        }
    }
}
