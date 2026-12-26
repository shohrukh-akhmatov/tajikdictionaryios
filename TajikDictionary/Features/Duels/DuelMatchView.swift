import SwiftData
import SwiftUI
import UIKit

/// A nil planned local bot reply may be a deliberate miss, not exhaustion.
/// The reason affects legacy per-turn feedback; chess-clock hesitations wait for the running bank.
enum LocalBotNoReplyReason: String {
    case exhausted = "bot_out_of_words"
    case missedTurn = "bot_timeout"

    init(exhausted: Bool) {
        self = exhausted ? .exhausted : .missedTurn
    }
}

/// Exact rendered local turn identity. A retired life or restart cannot authorize
/// an old keyboard/send callback, even if the next turn accepts the same letter.
struct LocalDuelTurnReceipt: Equatable {
    let round: Int
    let turnSeq: Int
    let lives: Int
    let deadline: TimeInterval
    var clockID: UUID? = nil
    var clockVisit: UUID? = nil
}

/// Monotonic, fixed total bank per side. Only a valid accepted move switches
/// the active clock; checking an invalid input never resets either bank.
struct LocalChessDuelClock {
    enum Side: Equatable { case player, bot }
    let id = UUID()
    let policy: DuelChessClockPolicy
    private(set) var active: Side? = .player
    private(set) var loser: Side?
    private var playerBank: Duration
    private var botBank: Duration
    private var began: ContinuousClock.Instant

    init(now: ContinuousClock.Instant, policy: DuelChessClockPolicy = .current) {
        self.policy = policy
        playerBank = .milliseconds(policy.bankMs)
        botBank = .milliseconds(policy.bankMs)
        began = now
    }

    func remaining(_ side: Side, now: ContinuousClock.Instant) -> Duration {
        let bank = side == .player ? playerBank : botBank
        guard active == side else { return bank }
        return max(.zero, bank - max(.zero, began.duration(to: now)))
    }

    mutating func expire(now: ContinuousClock.Instant) -> Side? {
        if let loser { return loser }
        guard let active, now >= began, remaining(active, now: now) == .zero else { return nil }
        setBank(.zero, for: active)
        loser = active
        self.active = nil
        return active
    }

    mutating func accept(_ side: Side, now: ContinuousClock.Instant) -> Bool {
        guard active == side, now >= began, expire(now: now) == nil else { return false }
        setBank(remaining(side, now: now), for: side)
        active = side == .player ? .bot : .player
        began = now
        return true
    }

    /// Retain elapsed banks without attributing a timeout, accepted move or winner.
    mutating func stopUnavailable(now: ContinuousClock.Instant) {
        guard let active, now >= began, expire(now: now) == nil else { return }
        setBank(remaining(active, now: now), for: active)
        self.active = nil
    }

    private mutating func setBank(_ bank: Duration, for side: Side) {
        if side == .player { playerBank = bank } else { botBank = bank }
    }

    static func displaySeconds(_ value: Duration) -> Int {
        let components = max(.zero, value).components
        return Int(components.seconds) + (components.attoseconds > 0 ? 1 : 0)
    }
}

struct LocalChessTaskReceipt: Equatable {
    let launchID: UUID
    let visit: UUID
    let round: Int
    let turnSeq: Int
    let clockID: UUID
    let side: LocalChessDuelClock.Side

    func allowsBotPlanning(exhaustedClockID: UUID?) -> Bool {
        side == .bot && clockID != exhaustedClockID
    }

    static func admitted(launchID: UUID, visit: UUID?, round: Int, startedRound: Int?,
                         turnSeq: Int, clock: LocalChessDuelClock?, ongoing: Bool,
                         foreground: Bool, ownerCurrent: Bool) -> Self? {
        guard ongoing, foreground, ownerCurrent, startedRound == round,
              let visit, let clock, let side = clock.active else { return nil }
        return .init(launchID: launchID, visit: visit, round: round, turnSeq: turnSeq,
                     clockID: clock.id, side: side)
    }
}

/// A practice launch uses the exact local mounted profile from its rendered
/// Hub action. A nil/nil comparison is never an authority, and no account,
/// subscription, online provider or adult role is required.
enum LocalDuelOwnerAdmission {
    static func matches(launchingOwner: WordGameMountedOwner?, observedOwner: WordGameMountedOwner?) -> Bool {
        guard let launchingOwner, let observedOwner else { return false }
        return launchingOwner == observedOwner
    }

    static func canIssue(renderedOwner: WordGameMountedOwner?, observedOwner: WordGameMountedOwner?,
                         renderedVisit: UUID?, observedVisit: UUID?) -> Bool {
        guard let renderedVisit, let observedVisit, renderedVisit == observedVisit else { return false }
        return matches(launchingOwner: renderedOwner, observedOwner: observedOwner)
    }
}

struct LocalDuelPracticeVisit: Equatable {
    let id = UUID()
    let owner: WordGameMountedOwner

    func admits(observedOwner: WordGameMountedOwner?) -> Bool {
        LocalDuelOwnerAdmission.matches(launchingOwner: owner, observedOwner: observedOwner)
    }
}

/// Hesitation spends the existing chess bank on the same turn. Genuine
/// exhaustion cannot switch clocks: the same timer adjudicates zero.
/// Legacy per-turn/multi-life play keeps its previous outcome.
enum LocalBotNoReplyDisposition: Equatable {
    case retrySameChessTurn, awaitChessExpiry, legacyOutcome

    static func resolve(usesChessClock: Bool, exhausted: Bool) -> Self {
        guard usesChessClock else { return .legacyOutcome }
        return exhausted ? .awaitChessExpiry : .retrySameChessTurn
    }
}

/// Bot proposals are hints, not admitted words. Derive chain fields from the
/// same local validator used by the player's submission.
struct LocalBotValidatedMove: Equatable {
    let normWord: String
    let displayWord: String
    let startLetter: String
    let nextLetter: String
    let lemmaEntryID: Int64

    static func admit(engine: DuelWordEngine, proposal: DuelLexiconEntry,
                      exhausted: Bool = false, lang: String, requiredLetter: String,
                      usedLemmaIDs: Set<Int64>, minLength: Int, nextMinLength: Int,
                      topicFilter: String) -> Self? {
        guard !exhausted,
              case .accepted(let norm, let display, let lemma, let next, _, _, _, _) =
                engine.validateLocalMove(lang: lang, rawInput: proposal.norm,
                    requiredLetter: requiredLetter, usedLemmaIds: usedLemmaIDs,
                    minLength: minLength, topicFilter: topicFilter, nextMinLength: nextMinLength),
              lemma == proposal.id, sameDuelWireString(norm, proposal.norm) else { return nil }
        return .init(normWord: norm, displayWord: display, startLetter: String(norm.prefix(1)),
                     nextLetter: next, lemmaEntryID: lemma)
    }
}

/// Reuse the assessment raw-input budget before any trimming or dictionary
/// normalization, keeping the original text editable and the live clock unchanged.
enum LocalDuelInputAdmission {
    static func fits(_ raw: String) -> Bool { WordGameTypingAdmission.fits(raw) }

    static func canSubmit(_ raw: String) -> Bool {
        fits(raw) && !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func submittedWord(_ raw: String, language: String) -> String? {
        guard fits(raw) else { return nil }
        let input = language == "en"
            ? DuelWordEngine.stripSingleTrailingAsciiSpace(raw)
            : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return input.isEmpty ? nil : input
    }
}

/// A local timer runs only for an admitted timed player turn. A three-lives
/// expiry may advance the deadline within the same turn; keep that timer key
/// stable so rollover is not dependent on a SwiftUI body refresh.
struct LocalDuelTimerKey: Equatable {
    let launchID: UUID
    let round: Int
    let turnSeq: Int

    static func eligible(launchID: UUID, round: Int, startedRound: Int?, turnSeq: Int,
                         local: Bool, myTurn: Bool, botThinking: Bool, ongoing: Bool,
                         deadline: TimeInterval, duration: TimeInterval) -> Self? {
        guard local, startedRound == round, myTurn, !botThinking, ongoing,
              deadline.isFinite, deadline > 0, duration.isFinite, duration > 0 else { return nil }
        return .init(launchID: launchID, round: round, turnSeq: turnSeq)
    }
}

enum LocalDuelDeadline {
    static let grace: TimeInterval = 0.85

    enum Outcome: Equatable {
        case unchanged
        case lifeLost(remaining: Int, nextDeadline: TimeInterval)
        case timeout(remaining: Int)
    }

    static func adjudicate(now: TimeInterval, deadline: TimeInterval,
                           local: Bool, myTurn: Bool, botThinking: Bool, ongoing: Bool,
                           threeLives: Bool, lives: Int, duration: TimeInterval) -> Outcome {
        guard local, myTurn, !botThinking, ongoing, deadline > 0,
              now > deadline + grace else { return .unchanged }
        guard threeLives else { return .timeout(remaining: lives) }
        let remaining = lives > 0 ? lives - 1 : 0
        guard remaining > 0 else { return .timeout(remaining: 0) }
        return .lifeLost(remaining: remaining, nextDeadline: duration > 0 ? now + duration : 0)
    }
}

/// Glosses follow the exact native study pair, including Uzbek-English and
/// the explicit same-target fallback used by Android.
enum DuelGlossPair {
    static func mode(duelLanguage: String, studyMode: DictionaryMode) -> DictionaryMode {
        let target: Language = duelLanguage == "ru" ? .russian : .english
        let base = studyMode.base
        if base == target { return target == .russian ? .ruEn : .tjEn }
        if let exact = DictionaryMode.allCases.first(where: { $0.base == base && $0.partner == target }) {
            return exact
        }
        if target == .russian { return base == .uzbek ? .uzRu : .tjRu }
        switch base {
        case .russian: return .ruEn
        case .uzbek: return .uzEn
        default: return .tjEn
        }
    }
}

struct DuelGlossScope: Equatable {
    let repositoryID: ObjectIdentifier
    let mode: DictionaryMode
    let online: Bool
    let launchID: UUID
    let localRound: Int
    let matchID: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.repositoryID == rhs.repositoryID && lhs.mode == rhs.mode &&
            lhs.online == rhs.online && lhs.launchID == rhs.launchID &&
            lhs.localRound == rhs.localRound && sameDuelWireOptionalString(lhs.matchID, rhs.matchID)
    }
}

struct DuelGlossRequest: Equatable {
    let scope: DuelGlossScope
    let visibleIDs: [Int64]

    init(scope: DuelGlossScope, lemmaIDs: [Int64?]) {
        self.scope = scope
        var seen = Set<Int64>()
        self.visibleIDs = lemmaIDs.compactMap { id in
            guard let id, id > 0, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func admits(_ current: Self?, id: Int64) -> Bool {
        self == current && id > 0 && visibleIDs.contains(id)
    }
}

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

// Wire identity is byte-exact. Swift String equality can treat distinct
// Unicode spellings as equal; that is useful for display, not immutable rows.
private func sameDuelWireString(_ a: String, _ b: String) -> Bool {
    a.utf8.elementsEqual(b.utf8)
}

private func sameDuelWireOptionalString(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?): return sameDuelWireString(a, b)
    default: return false
    }
}

// Local presentation evidence only; this is not backend authorization.
struct DuelObservedHistoryScope: Equatable {
    let matchId: String
    let actorId: String
    let player1Id: String
    let player2Id: String?
    let language: String
    let matchFormat: String
    let timerPolicy: String
    let topicFilter: String

    static func == (a: Self, b: Self) -> Bool {
        sameDuelWireString(a.matchId, b.matchId) && sameDuelWireString(a.actorId, b.actorId) &&
            sameDuelWireString(a.player1Id, b.player1Id) && sameDuelWireOptionalString(a.player2Id, b.player2Id) &&
            sameDuelWireString(a.language, b.language) && sameDuelWireString(a.matchFormat, b.matchFormat) &&
            sameDuelWireString(a.timerPolicy, b.timerPolicy) && sameDuelWireString(a.topicFilter, b.topicFilter)
    }
}

struct DuelObservedHistory {
    private var current: DuelObservedHistoryScope? = nil
    private var observed: [Int: SupabaseSyncClient.RemoteDuelMove] = [:]
    private var retiredMatchIds: Set<[UInt8]> = []

    mutating func reset() {
        current = nil
        observed.removeAll()
        retiredMatchIds.removeAll()
    }

    private func sameMove(_ a: SupabaseSyncClient.RemoteDuelMove, _ b: SupabaseSyncClient.RemoteDuelMove) -> Bool {
        sameDuelWireString(a.id, b.id) && a.turnSeq == b.turnSeq &&
            sameDuelWireString(a.playerId, b.playerId) &&
            sameDuelWireString(a.submittedText, b.submittedText) &&
            sameDuelWireString(a.canonicalWord, b.canonicalWord) &&
            a.lemmaEntryId == b.lemmaEntryId && sameDuelWireString(a.nextLetter, b.nextLetter) &&
            a.accepted == b.accepted
    }

    mutating func admits(_ scope: DuelObservedHistoryScope, turnSeq: Int, moves: [SupabaseSyncClient.RemoteDuelMove]) -> Bool {
        guard !scope.matchId.isEmpty, !retiredMatchIds.contains(Array(scope.matchId.utf8)) else { return false }
        let previousScope = current
        let replacing = previousScope.map { !sameDuelWireString($0.matchId, scope.matchId) } ?? false
        guard !scope.player1Id.isEmpty, let p2 = scope.player2Id, !p2.isEmpty,
              !sameDuelWireString(scope.player1Id, p2),
              sameDuelWireString(scope.actorId, scope.player1Id) || sameDuelWireString(scope.actorId, p2),
              replacing || previousScope == nil || previousScope == scope,
              turnSeq >= 0, moves.count == turnSeq, replacing || turnSeq >= observed.count else { return false }
        var observedRowIds: Set<[UInt8]> = []
        for (index, move) in moves.enumerated() {
            guard move.accepted, !move.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  observedRowIds.insert(Array(move.id.utf8)).inserted, move.turnSeq == index + 1,
                  sameDuelWireString(move.playerId, scope.player1Id) ||
                    sameDuelWireString(move.playerId, p2) else { return false }
            if !replacing, let previous = observed[move.turnSeq], !sameMove(previous, move) { return false }
        }
        // Only a complete coherent new match replaces the current evidence.
        // Never reopen observations for a retired match in this visit.
        if replacing, let previousScope {
            retiredMatchIds.insert(Array(previousScope.matchId.utf8))
            observed.removeAll()
        }
        current = scope
        for move in moves where observed[move.turnSeq] == nil { observed[move.turnSeq] = move }
        return true
    }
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
    // Local practice and authenticated online launches must freeze the
    // original mounted owner receipt at their issuing action. A destination
    // must not borrow the identity first seen after presentation.
    var launchingOwner: WordGameMountedOwner? = nil
}

// Per-match local presentation only. No transport command, server preference,
// persistence, clock, scoring or ownership side effect. Match identity is
// byte-exact, including the original mounted owner and server generation.
struct DuelQuietScope: Equatable {
    let launchID: UUID
    let visitID: UUID
    let owner: WordGameMountedOwner
    let providerID: UUID
    let matchID: String
    let serverGeneration: String
    let participantUID: String

    init(_ binding: DuelMatchEventBinding) {
        launchID = binding.request.launchID
        visitID = binding.request.visitID
        owner = binding.request.owner
        providerID = binding.providerID
        matchID = binding.request.matchID
        serverGeneration = binding.serverGeneration
        participantUID = binding.participantUID
    }

    static func == (a: Self, b: Self) -> Bool {
        a.launchID == b.launchID && a.visitID == b.visitID && a.owner == b.owner &&
            a.providerID == b.providerID && DuelEventWire.same(a.matchID, b.matchID) &&
            DuelEventWire.same(a.serverGeneration, b.serverGeneration) &&
            DuelEventWire.same(a.participantUID, b.participantUID)
    }
}

struct DuelQuietActionReceipt: Equatable {
    let scope: DuelQuietScope
    let bindingID: UUID
    let foregroundGeneration: UUID
    let controlGeneration: UUID
}

enum DuelQuietPreset: String, CaseIterable {
    case niceWord = "nice_word"
    case goodGame = "good_game"
    case thinking

    static func exact(_ code: String) -> Self? {
        allCases.first { DuelEventWire.same($0.rawValue, code) }
    }
}

struct DuelQuietPresentation {
    private var scope: DuelQuietScope?
    private var quiet = false
    private var controlGeneration = UUID()
    private var observedBindingID: UUID?
    private var observedForegroundGeneration: UUID?
    private var lastObservedPreset: DuelQuietPreset?
    private var presentedPreset: DuelQuietPreset?

    /// Called only after the actual incoming event passed mounted owner,
    /// coherent history and exact binding admission. Do not mint a fresh
    /// presentation on an unexpected scope change within a retained visit.
    mutating func observe(binding: DuelMatchEventBinding, peerCode: String?) {
        let incomingScope = DuelQuietScope(binding)
        if scope == nil { scope = incomingScope }
        guard scope == incomingScope else {
            suspendPresentation()
            return
        }
        if observedBindingID != binding.id ||
            observedForegroundGeneration != binding.request.foregroundGeneration {
            // Retire the old render/action authority before adopting this
            // already admitted binding, while retaining the same-match quiet choice.
            suspendPresentation()
            observedBindingID = binding.id
            observedForegroundGeneration = binding.request.foregroundGeneration
        }
        guard let code = peerCode else {
            // An explicit empty header is observable absence, not a reaction.
            lastObservedPreset = nil
            presentedPreset = nil
            return
        }
        guard let preset = DuelQuietPreset.exact(code) else {
            // No raw text or unapproved/rematch code may reach view/AX.
            // Unknown text also cannot reset the last approved observation.
            presentedPreset = nil
            return
        }
        // A repeated header (including an unrelated later turn/revision)
        // is not evidence of a newly delivered reaction of the same code.
        if preset == lastObservedPreset { return }
        lastObservedPreset = preset
        presentedPreset = quiet ? nil : preset
    }

    func receipt(for binding: DuelMatchEventBinding) -> DuelQuietActionReceipt? {
        let actual = DuelQuietScope(binding)
        guard scope == actual, observedBindingID == binding.id,
              observedForegroundGeneration == binding.request.foregroundGeneration else { return nil }
        return .init(scope: actual, bindingID: binding.id,
                     foregroundGeneration: binding.request.foregroundGeneration,
                     controlGeneration: controlGeneration)
    }

    func isQuiet(for expected: DuelQuietScope) -> Bool {
        scope == expected && quiet
    }

    func visiblePreset(for receipt: DuelQuietActionReceipt) -> DuelQuietPreset? {
        guard scope == receipt.scope, receipt.controlGeneration == controlGeneration,
              observedBindingID == receipt.bindingID,
              observedForegroundGeneration == receipt.foregroundGeneration, !quiet else { return nil }
        return presentedPreset
    }

    /// The mounted view recomputes the current receipt synchronously at the
    /// event boundary; an old action, binding or foreground cannot toggle.
    @discardableResult
    mutating func setQuiet(_ desired: Bool, expected: DuelQuietActionReceipt,
                           current: DuelQuietActionReceipt?) -> Bool {
        guard current == expected, scope == expected.scope,
              observedBindingID == expected.bindingID,
              observedForegroundGeneration == expected.foregroundGeneration,
              controlGeneration == expected.controlGeneration, quiet != desired else { return false }
        quiet = desired
        // Don't restore an old hidden reaction on unmute.
        presentedPreset = nil
        controlGeneration = UUID()
        return true
    }

    /// Keep the same-match preference across temporary foreground suspension,
    /// but never re-present a prior header or accept an old rendered action.
    mutating func suspendPresentation() {
        presentedPreset = nil
        observedBindingID = nil
        observedForegroundGeneration = nil
        controlGeneration = UUID()
    }
}

@MainActor
struct DuelMatchView: View {
    let config: DuelLaunchConfig
    let engine: DuelWordEngine
    var onBack: () -> Void

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var eventMountedOrigin
    @Environment(\.scenePhase) private var eventScenePhase
    @Environment(\.duelMatchEventProvider) private var eventProvider

    @State private var chainMoves: [BoardChainMove] = []
    @State private var glossCache: [Int64: String] = [:]
    @State private var glossCacheScope: DuelGlossScope?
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
    @State private var quietPresentation = DuelQuietPresentation()
    @State private var botTurnDeadlineEpoch: TimeInterval = 0
    @State private var chessClock: LocalChessDuelClock?
    @State private var localClockVisit: UUID?
    @State private var localClockOwner: WordGameMountedOwner?
    @State private var localChessViewVisible = false
    @State private var localChessOwnerRetired = false
    @State private var localChessExhaustedBotClockID: UUID?
    @State private var observedHistory = DuelObservedHistory()
    @State private var botRestartNonce = 0
    @State private var startedBotRound: Int?
    @State private var selectedEntryId: Int64?
    @State private var eventOwner: WordGameMountedOwner?
    @State private var eventOwnerLatched = false
    @State private var onlineTickNow: TimeInterval = Date().timeIntervalSince1970
    @State private var showResignConfirm = false
    @State private var onlineReactionSentSeq = -1
    @State private var eventVisitID = UUID()
    @State private var eventGeneration = UUID()
    @State private var attemptedEventGeneration: UUID?
    @State private var eventVisible = false
    @State private var eventBinding: DuelMatchEventBinding?
    @State private var eventHistory = DuelObservedEventHistory()
    @State private var eventAvailable = false

    private func currentEventOwner() -> WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: eventMountedOrigin)
    }

    private func eventForegroundCurrent() -> Bool {
        eventVisible && eventScenePhase == .active && UIApplication.shared.applicationState == .active &&
            DuelEventWire.launchingOwnerCurrent(config.launchingOwner, actual: currentEventOwner()) &&
            eventOwner == config.launchingOwner
    }

    private func currentEventBinding(_ binding: DuelMatchEventBinding) -> Bool {
        guard config.isOnline, eventForegroundCurrent(), !eventHistory.held,
              let provider = eventProvider, provider.id == binding.providerID, eventBinding == binding
        else { return false }
        return binding.request.launchID == config.id && binding.request.visitID == eventVisitID &&
            binding.request.foregroundGeneration == eventGeneration &&
            binding.request.owner == eventOwner && DuelEventWire.same(binding.request.installID, settings.installId) &&
            config.initialMatch.map { DuelEventWire.same($0.id, binding.request.matchID) } == true &&
            DuelEventWire.same(binding.request.language, config.language) &&
            DuelEventWire.same(binding.request.matchFormat, config.matchFormat) &&
            DuelEventWire.same(binding.request.timerPolicy, config.timerPolicy) &&
            DuelEventWire.same(binding.request.topicFilter, config.topicFilter) && provider.isCurrent(binding)
    }

    private func currentOnlineObservation() -> Bool {
        guard eventAvailable, let binding = eventBinding else { return false }
        return currentEventBinding(binding)
    }

    private func currentQuietReceipt() -> DuelQuietActionReceipt? {
        guard config.isOnline, currentOnlineObservation(), let binding = eventBinding,
              let match = activeMatch, DuelEventWire.same(match.id, binding.request.matchID)
        else { return nil }
        return quietPresentation.receipt(for: binding)
    }

    private func setQuietDuel(_ desired: Bool, receipt: DuelQuietActionReceipt) {
        // No optional outgoing reaction command exists in the event-only
        // view. This is a local presentation toggle, never a network action.
        let actual = currentQuietReceipt()
        quietPresentation.setQuiet(desired, expected: receipt, current: actual)
    }

    private func retireEventPresentation(clearPrivate: Bool) {
        if clearPrivate { quietPresentation = DuelQuietPresentation() }
        else { quietPresentation.suspendPresentation() }
        eventGeneration = UUID()
        if let binding = eventBinding, let provider = eventProvider, provider.id == binding.providerID {
            provider.cancel(binding)
        }
        eventBinding = nil
        eventAvailable = false
        typedWord = ""
        isSubmitting = false
        showUsedWordsSheet = false
        showPostMatchSheet = false
        selectedEntryId = nil
        if clearPrivate {
            eventHistory = DuelObservedEventHistory()
            observedHistory.reset()
            activeMatch = nil
            chainMoves.removeAll()
            glossCache.removeAll()
            glossCacheScope = nil
            disputeBanner = nil
            matchEndedReason = nil
            matchWon = nil
        }
    }

    private func retireEventForBack() {
        if config.isOnline {
            eventVisible = false
            retireEventPresentation(clearPrivate: true)
        } else {
            localChessViewVisible = false
            localClockVisit = nil
        }
        onBack()
    }

    private var usedLemmaIds: Set<Int64> { Set(chainMoves.compactMap(\.lemmaEntryId)) }
    private var duelLanguage: String { activeMatch?.language ?? config.language }
    private var matchFormat: String { activeMatch?.matchFormat ?? config.matchFormat }
    private var timerPolicy: String { activeMatch?.timerPolicy ?? config.timerPolicy }
    private var topicFilter: String { activeMatch?.topicFilter ?? config.topicFilter }
    private var targetLanguageObj: Language { duelLanguage == "ru" ? .russian : .english }

    private var currentGlossRequest: DuelGlossRequest? {
        guard let repository, localChessPresentationCurrent,
              !config.isOnline || currentOnlineObservation() else { return nil }
        let scope = DuelGlossScope(repositoryID: ObjectIdentifier(repository),
            mode: DuelGlossPair.mode(duelLanguage: duelLanguage, studyMode: settings.studyMode),
            online: config.isOnline, launchID: config.id, localRound: botRestartNonce, matchID: activeMatch?.id)
        return .init(scope: scope, lemmaIDs: chainMoves.map(\.lemmaEntryId))
    }

    private func admittedGlossCache(for request: DuelGlossRequest?) -> [Int64: String] {
        guard let request, request.scope == glossCacheScope else { return [:] }
        return glossCache
    }

    var body: some View {
        let timerKey = localTimerKey
        let chessTask = localChessReceipt
        let renderedGlossRequest = currentGlossRequest
        let renderedGlossCache = admittedGlossCache(for: renderedGlossRequest)
        return NavigationStack {
            VStack(spacing: 0) {
                if (config.isOnline && !currentOnlineObservation()) ||
                    !localChessPresentationCurrent {
                    ContentUnavailableView(AppLanguage.localized("Match state could not be confirmed."), systemImage: "wifi.slash")
                    if let disputeBanner, eventOwner == currentEventOwner() {
                        Text(disputeBanner).font(.caption).foregroundStyle(AppTheme.error)
                    }
                } else {
                if config.isOnline, activeMatch?.status == "waiting" {
                    let turnSec = Int(DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy))
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLanguage.localized("Waiting for friend to join…"))
                                .font(.subheadline.weight(.bold))
                            Text(chessPolicy.map { $0 == .thirty
                                ? AppLanguage.localized("30 seconds per player") : AppLanguage.localized("45 seconds per player") }
                                ?? "\(turnSec)s / turn")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        // Invitation sharing awaits an exact link-to-room admission; no legacy fallback.
                    }
                    .padding(12)
                    .background(AppTheme.accentSoft)
                }

                if !config.isOnline || activeMatch?.status != "waiting" { statusHeaderBar }
                if !config.isOnline {
                    // The local chain has no qualified learner/sense save receipt.
                    Text(AppLanguage.localized("Saving words directly from a duel is unavailable. Open the dictionary to save words."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }

                if let disputeBanner {
                    Text(disputeBanner)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.error)
                }

                if let quietReceipt = currentQuietReceipt() {
                    Toggle(AppLanguage.localized("Quiet duel"), isOn: Binding(
                        get: { quietPresentation.isQuiet(for: quietReceipt.scope) },
                        set: { setQuietDuel($0, receipt: quietReceipt) }
                    ))
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .accessibilityHint(Text(AppLanguage.localized("Hides reactions without affecting turns.")))

                    // Conditionally remove the banner itself, including AX.
                    if let preset = quietPresentation.visiblePreset(for: quietReceipt) {
                        Text(reactionLabel(preset))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.secondary.opacity(0.15))
                    }
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(chainMoves) { move in
                                chainTile(move, glosses: renderedGlossCache)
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
                    .task(id: renderedGlossRequest) { await refreshGlosses(renderedGlossRequest) }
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

                if config.isOnline && activeMatch?.status == "active" {
                    let oppDeadline = activeMatch?.turnDeadlineEpoch ?? 0
                    let canClaimTimeout = !isMyTurn && oppDeadline > 0 &&
                        (chessPolicy != nil ? onlineTickNow >= oppDeadline : onlineTickNow > oppDeadline + 1.0)
                    HStack(spacing: 8) {
                        Button(AppLanguage.localized("Nice!")) { sendOnlineReaction("nice_word") }
                            .buttonStyle(.adaptiveBordered)
                            .disabled(onlineReactionSentSeq == turnSeq)
                        Button(AppLanguage.localized("GG")) { sendOnlineReaction("good_game") }
                            .buttonStyle(.adaptiveBordered)
                            .disabled(onlineReactionSentSeq == turnSeq)
                        Button("🤔") { sendOnlineReaction("thinking") }
                            .buttonStyle(.adaptiveBordered)
                            .disabled(onlineReactionSentSeq == turnSeq)
                        Spacer()
                        if canClaimTimeout {
                            Button(AppLanguage.localized("Claim Timeout")) { finishOnlineMatch(action: "claim_timeout") }
                                .buttonStyle(.adaptiveBorderedProminent)
                        }
                        Button(AppLanguage.localized("Resign"), role: .destructive) { showResignConfirm = true }
                            .buttonStyle(.adaptiveBordered)
                    }
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.cardSubtle)
                    .task(id: "\(activeMatch?.id ?? ""):\(turnSeq)") {
                        while !Task.isCancelled && activeMatch?.status == "active" {
                            onlineTickNow = Date().timeIntervalSince1970
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
                }

                if !config.isOnline || (activeMatch?.status == "active" && eventAvailable) {
                let renderedTurn = localTurnReceipt
                VStack(spacing: 8) {
                    if !LocalDuelInputAdmission.fits(typedWord) {
                        HStack {
                            Text(AppLanguage.localized("Please enter a shorter answer."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            Button(AppLanguage.localized("Clear")) {
                                guard renderedTurn == localTurnReceipt else { return }
                                typedWord = ""
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    }
                    SpecialCharKeyboardBar(targetLanguage: targetLanguageObj) { tok in
                        typedWord += tok
                    }
                    HStack {
                        NoSuggestionsTextField(
                            placeholder: AppLanguage.localized("Word starting with '\(requiredLetter.uppercased())'\(minWordLength > 2 ? " (\(minWordLength)+)" : "")"),
                            text: $typedWord,
                            asciiOnly: duelLanguage == "en",
                            isEnabled: isMyTurn && !isBotThinking && !isSubmitting && matchEndedReason == nil,
                            onSubmit: {
                                if config.isOnline { submitOnlineMove() }
                                else { submitMove(renderedTurn: renderedTurn) }
                            }
                        )
                        .frame(minHeight: 36)
                        .onChange(of: typedWord) { _, _ in localError = nil }

                        Button {
                            if config.isOnline { submitOnlineMove() }
                            else { submitMove(renderedTurn: renderedTurn) }
                        } label: {
                            Image(systemName: "paperplane.fill")
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                        }
                        .accessibilityLabel(AppLanguage.localized("Submit"))
                        .disabled(!isMyTurn || !LocalDuelInputAdmission.canSubmit(typedWord) || isBotThinking || isSubmitting || matchEndedReason != nil)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.card)
                }
                }
            }
            .navigationTitle(config.isOnline
                ? (config.initialMatch?.mode == "ranked_classic" ? AppLanguage.localized("Live opponent") : "1v1 (\(duelLanguage.uppercased()))")
                : config.botDifficulty.opponentLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLanguage.localized("Back")) { retireEventForBack() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if localChessPresentationCurrent && (!config.isOnline || currentOnlineObservation()) {
                        Button {
                            guard localChessPresentationCurrent, !config.isOnline || currentOnlineObservation() else { return }
                            showUsedWordsSheet = true
                        } label: {
                            Label("Used (\(chainMoves.count))", systemImage: "list.bullet")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            .alert(AppLanguage.localized("Resign Duel?"), isPresented: $showResignConfirm) {
                Button(AppLanguage.localized("Cancel"), role: .cancel) {}
                Button(AppLanguage.localized("Resign"), role: .destructive) { finishOnlineMatch(action: "resign") }
            } message: {
                Text(AppLanguage.localized("You will forfeit this match."))
            }
            .navigationDestination(item: $selectedEntryId) { EntryDetailView(entryId: $0) }
            .sheet(isPresented: $showUsedWordsSheet) {
                if localChessPresentationCurrent && (!config.isOnline || currentOnlineObservation()) {
                UsedWordsSheetView(
                    moves: chainMoves,
                    glossCache: admittedGlossCache(for: currentGlossRequest),
                    showsLocalSaveNotice: !config.isOnline
                )
                }
            }
            .sheet(isPresented: $showPostMatchSheet) {
                if localChessPresentationCurrent && (!config.isOnline || (currentOnlineObservation() && eventHistory.isTerminal)) {
                DuelPostMatchSheetView(
                    won: matchWon,
                    endReason: matchEndedReason ?? "",
                    duelLanguage: duelLanguage,
                    turnSeconds: chessPolicy?.seconds ?? Int(DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: 0)),
                    usesChessBank: chessPolicy != nil,
                    moves: chainMoves,
                    glossCache: admittedGlossCache(for: currentGlossRequest),
                    practiceBot: config.isOnline ? nil : config.botDifficulty,
                    isVoided: config.isOnline && activeMatch?.status == "voided",
                    // No participant/owner-bound feedback acknowledgment is available.
                    // The sheet exposes local draft only, with external actions held.
                    onRematch: {
                        guard !config.isOnline, localChessPresentationCurrent else { return }
                        showPostMatchSheet = false
                        botRestartNonce += 1
                    },
                    onDone: {
                        showPostMatchSheet = false
                        retireEventForBack()
                    }
                )
                }
            }
            .onAppear {
                if !config.isOnline {
                    localChessViewVisible = true
                    resumeLocalChessVisit()
                    return
                }
                if !eventVisible { eventGeneration = UUID() }
                eventVisible = true
                if !eventOwnerLatched {
                    eventOwnerLatched = true
                    eventOwner = config.launchingOwner
                    eventVisitID = UUID()
                }
            }
            .onDisappear {
                guard config.isOnline else {
                    localChessViewVisible = false
                    localClockVisit = nil
                    return
                }
                eventVisible = false
                retireEventPresentation(clearPrivate: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                if config.isOnline { retireEventPresentation(clearPrivate: false) }
                else { localClockVisit = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if !config.isOnline { resumeLocalChessVisit() }
            }
            .onChange(of: eventScenePhase) { _, phase in
                if !config.isOnline {
                    if phase == .active { resumeLocalChessVisit() }
                    else { localClockVisit = nil }
                    return
                }
                if phase != .active { retireEventPresentation(clearPrivate: false) }
                else if eventVisible { eventGeneration = UUID() }
            }
            .onChange(of: currentEventOwner()) { _, observed in
                if config.isOnline && observed != eventOwner {
                    retireEventPresentation(clearPrivate: true)
                } else if usesChessClock && !localChessOwnerCurrent(observed: observed) {
                    retireLocalChessOwner()
                }
            }
            .onChange(of: eventProvider?.id) { _, _ in
                if config.isOnline { retireEventPresentation(clearPrivate: false) }
            }
            .task(id: botRestartNonce) {
                if usesChessClock { resumeLocalChessVisit() }
                else { startPendingLocalBotRound() }
            }
            .task(id: !usesChessClock && isBotThinking ? turnSeq : nil) {
                guard !config.isOnline, !usesChessClock, isBotThinking else { return }
                await playBotTurn(expectedChess: nil)
            }
            .task(id: isBotThinking && chessTask?.allowsBotPlanning(exhaustedClockID: localChessExhaustedBotClockID) == true ? chessTask : nil) {
                guard let chessTask, isBotThinking, localChessReceipt == chessTask,
                      chessTask.allowsBotPlanning(exhaustedClockID: localChessExhaustedBotClockID) else { return }
                await playBotTurn(expectedChess: chessTask)
            }
            .task(id: eventGeneration) {
                if config.isOnline { await observeOnlineEvents() }
            }
            .task(id: timerKey) {
                guard let timerKey else { return }
                await runTimerLoop(expected: timerKey)
            }
            .task(id: chessTask) {
                guard let chessTask else { return }
                await runChessTimer(expected: chessTask)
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
                    isEnded ? AppLanguage.localized("Match Ended")
                    : isBotThinking ? AppLanguage.localized("Bot thinking…")
                    : isMyTurn ? AppLanguage.localized("Your Turn · '\(requiredLetter.uppercased())'")
                    : AppLanguage.localized("Opponent's Turn · '\(requiredLetter.uppercased())'")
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
                if chessPolicy == nil, deadline > 0 && !isEnded {
                    DuelCountdownLabel(deadline: deadline)
                }
                Button(showGlosses ? AppLanguage.localized("Gloss: On") : AppLanguage.localized("Gloss: Off")) {
                    showGlosses.toggle()
                }
                .font(.caption2.weight(.semibold))
            }
            if chessPolicy != nil {
                chessClocks
            } else if deadline > 0 && !isEnded {
                DuelCountdownBar(deadline: deadline, windowSec: windowSec)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppTheme.cardSubtle)
    }

    @ViewBuilder
    private var chessClocks: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            if usesChessClock, let clock = chessClock {
                let now = ContinuousClock.now
                HStack {
                    chessClockLabel(AppLanguage.localized("Your time (seconds)"),
                        seconds: LocalChessDuelClock.displaySeconds(clock.remaining(.player, now: now)),
                        active: clock.active == .player)
                    chessClockLabel(AppLanguage.localized("Bot time (seconds)"),
                        seconds: LocalChessDuelClock.displaySeconds(clock.remaining(.bot, now: now)),
                        active: clock.active == .bot)
                }
            } else if config.isOnline, let match = activeMatch, let binding = eventBinding,
                      currentOnlineObservation(), match.hasValidChessBanks {
                let mineIsP1 = sameDuelWireString(match.player1Id, binding.participantUID)
                let banks = match.chessRemainingMs(nowEpoch: Date().timeIntervalSince1970)
                HStack {
                    chessClockLabel(AppLanguage.localized("Your time (seconds)"),
                        seconds: ((mineIsP1 ? banks.p1 : banks.p2) + 999) / 1000, active: isMyTurn && match.status == "active")
                    chessClockLabel(AppLanguage.localized("Opponent time (seconds)"),
                        seconds: ((mineIsP1 ? banks.p2 : banks.p1) + 999) / 1000, active: !isMyTurn && match.status == "active")
                }
            }
        }
    }

    private func chessClockLabel(_ title: String, seconds: Int, active: Bool) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(AppTheme.textSecondary)
            Text(verbatim: String(seconds)).font(.title3.monospacedDigit().weight(.bold))
                .foregroundStyle(active ? AppTheme.accent : AppTheme.textPrimary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func chainTile(_ move: BoardChainMove, glosses: [Int64: String]) -> some View {
        let gloss = move.lemmaEntryId.flatMap { glosses[$0] } ?? ""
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
                if let id = move.lemmaEntryId, id > 0, !config.isOnline {
                    selectedEntryId = id
                }
            }
            if !move.isMine { Spacer(minLength: 36) }
        }
    }

    private func localChessOwnerCurrent(observed: WordGameMountedOwner?) -> Bool {
        !localChessOwnerRetired &&
            LocalDuelOwnerAdmission.matches(launchingOwner: config.launchingOwner, observedOwner: observed) &&
            (startedBotRound == nil ||
                LocalDuelOwnerAdmission.matches(launchingOwner: config.launchingOwner, observedOwner: localClockOwner))
    }

    private var localChessPresentationCurrent: Bool {
        !usesChessClock || localChessOwnerCurrent(observed: currentEventOwner())
    }

    private var localChessForegroundCurrent: Bool {
        localChessViewVisible && eventScenePhase == .active &&
            UIApplication.shared.applicationState == .active
    }

    private func retireLocalChessOwner() {
        // An observed away-and-back owner transition must not remount the old
        // round. Back/new launch is the recovery; never recapture here.
        localChessOwnerRetired = true
        localClockVisit = nil
        showUsedWordsSheet = false
        showPostMatchSheet = false
        selectedEntryId = nil
        typedWord = ""
    }

    private func resumeLocalChessVisit() {
        guard usesChessClock, localChessForegroundCurrent, !localChessOwnerRetired else { return }
        guard localChessOwnerCurrent(observed: currentEventOwner()) else {
            retireLocalChessOwner()
            return
        }
        if localClockVisit == nil { localClockVisit = UUID() }
        // A deferred start or explicit replay starts once. Ordinary resume
        // gives the existing clock a fresh task receipt, not a bank.
        startPendingLocalBotRound()
    }

    private func startPendingLocalBotRound() {
        guard !config.isOnline, startedBotRound != botRestartNonce else { return }
        if usesChessClock {
            guard localChessForegroundCurrent, !localChessOwnerRetired,
                  localClockVisit != nil else { return }
            guard let launchingOwner = config.launchingOwner,
                  localChessOwnerCurrent(observed: currentEventOwner()) else {
                retireLocalChessOwner()
                return
            }
            if startedBotRound == nil { localClockOwner = launchingOwner }
        }
        startedBotRound = botRestartNonce
        startOfflineBotMatch()
    }

    private func startOfflineBotMatch() {
        isBotThinking = false
        isMyTurn = false
        typedWord = ""
        turnSeq = 0
        requiredLetter = "a"
        minWordLength = 2
        botTurnDeadlineEpoch = 0
        chessClock = nil
        localChessExhaustedBotClockID = nil
        chainMoves.removeAll()
        observedHistory.reset()
        matchEndedReason = nil
        matchWon = nil
        showPostMatchSheet = false
        disputeBanner = nil
        localError = nil
        myLives = 3
        oppLives = 3

        let bot = OfflinePracticeBotEngine(engine: engine)
        if let opener = bot.pickOpeningWord(lang: duelLanguage, difficulty: config.botDifficulty, topicFilter: topicFilter) {
            guard let opening = LocalBotValidatedMove.admit(engine: engine, proposal: opener,
                lang: duelLanguage, requiredLetter: opener.start, usedLemmaIDs: [],
                minLength: 3, nextMinLength: 2, topicFilter: topicFilter) else {
                finishLocalBotUnavailable()
                return
            }
            chainMoves = [
                BoardChainMove(
                    turnSeq: 1,
                    isMine: false,
                    playerLabel: "\(config.botDifficulty.opponentLabel) · \(config.botDifficulty.label)",
                    displayWord: opening.displayWord,
                    normWord: opening.normWord,
                    startLetter: opening.startLetter,
                    nextLetter: opening.nextLetter,
                    lemmaEntryId: opening.lemmaEntryID
                )
            ]
            requiredLetter = opening.nextLetter
            turnSeq = 1
            minWordLength = 2
            isMyTurn = true
            let turnDuration = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq)
            let now = Date().timeIntervalSince1970
            if let chessPolicy, !config.isOnline {
                chessClock = LocalChessDuelClock(now: ContinuousClock.now, policy: chessPolicy)
            } else {
                botTurnDeadlineEpoch = turnDuration > 0 ? now + turnDuration : 0
            }
        } else {
            matchEndedReason = "empty_topic"
            showPostMatchSheet = true
        }
    }

    private func playBotTurn(expectedChess: LocalChessTaskReceipt?) async {
        let bot = OfflinePracticeBotEngine(engine: engine)
        while !Task.isCancelled && isBotThinking && matchEndedReason == nil {
            if usesChessClock {
                guard let expectedChess, localChessReceipt == expectedChess,
                      expectedChess.side == .bot, !adjudicateChessDeadline(expected: expectedChess) else { return }
            }
            let expectedRound = botRestartNonce
            let expectedTurn = turnSeq
            let replyLanguage = duelLanguage
            let replyLetter = requiredLetter
            let replyUsed = usedLemmaIds
            let replyMinimum = minWordLength
            let replyTopic = topicFilter
            let nextSeq = expectedTurn + 1
            let nextMinimum = DuelWordEngine.minimumWordLengthAfterAcceptedEvents(
                matchFormat: matchFormat, completedEvents: nextSeq, currentMinLength: replyMinimum)
            let plan = bot.planTurn(
                lang: replyLanguage, requiredLetter: replyLetter, usedLemmaIds: replyUsed,
                difficulty: config.botDifficulty, minLength: replyMinimum, topicFilter: replyTopic,
                turn: expectedTurn / 2
            )
            do { try await Task.sleep(for: .seconds(plan.delay)) } catch { return }
            guard !Task.isCancelled, isBotThinking, matchEndedReason == nil,
                  botRestartNonce == expectedRound, turnSeq == expectedTurn,
                  requiredLetter == replyLetter, minWordLength == replyMinimum,
                  duelLanguage == replyLanguage, topicFilter == replyTopic,
                  usedLemmaIds == replyUsed else { return }
            if usesChessClock {
                guard let expectedChess, localChessReceipt == expectedChess,
                      expectedChess.side == .bot, !adjudicateChessDeadline(expected: expectedChess) else { return }
            }
            guard let reply = plan.word else {
                switch LocalBotNoReplyDisposition.resolve(usesChessClock: usesChessClock, exhausted: plan.exhausted) {
                case .retrySameChessTurn: continue
                case .awaitChessExpiry:
                    // Keep the exact exhausted clock marked across a foreground
                    // visit change. Only the timer can end this unchanged turn.
                    guard let expectedChess, localChessReceipt == expectedChess else { return }
                    localChessExhaustedBotClockID = expectedChess.clockID
                    return
                case .legacyOutcome: break
                }
                if matchFormat == "three_lives", !plan.exhausted {
                    oppLives -= 1
                    if oppLives > 0 {
                        localError = AppLanguage.localized("The bot missed a word. Bot lives left: \(oppLives).")
                        continue
                    }
                }
                isBotThinking = false
                matchEndedReason = LocalBotNoReplyReason(exhausted: plan.exhausted).rawValue
                matchWon = true
                showPostMatchSheet = true
                return
            }
            let validated = LocalBotValidatedMove.admit(engine: engine, proposal: reply,
                exhausted: plan.exhausted, lang: replyLanguage, requiredLetter: replyLetter,
                usedLemmaIDs: replyUsed, minLength: replyMinimum,
                nextMinLength: nextMinimum, topicFilter: replyTopic)
            if usesChessClock {
                guard let expectedChess, localChessReceipt == expectedChess,
                      !adjudicateChessDeadline(expected: expectedChess) else { return }
            }
            guard let validated else {
                finishLocalBotUnavailable(expectedChess: expectedChess)
                return
            }
            if usesChessClock {
                guard let expectedChess, acceptChessMove(expected: expectedChess, side: .bot) else { return }
            }
            localError = nil
            turnSeq = nextSeq
            minWordLength = nextMinimum
            chainMoves.append(BoardChainMove(
                turnSeq: turnSeq, isMine: false, playerLabel: config.botDifficulty.opponentLabel,
                displayWord: validated.displayWord, normWord: validated.normWord, startLetter: validated.startLetter,
                nextLetter: validated.nextLetter, lemmaEntryId: validated.lemmaEntryID
            ))
            requiredLetter = validated.nextLetter
            isBotThinking = false
            isMyTurn = true
            let duration = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy, matchFormat: matchFormat, turnSeq: turnSeq)
            let now = Date().timeIntervalSince1970
            if !usesChessClock { botTurnDeadlineEpoch = duration > 0 ? now + duration : 0 }
        }
    }

    private func finishLocalBotUnavailable(expectedChess: LocalChessTaskReceipt? = nil) {
        if usesChessClock, chessClock != nil {
            let now = ContinuousClock.now
            guard let expectedChess, localChessReceipt == expectedChess,
                  !adjudicateChessDeadline(expected: expectedChess, now: now), var clock = chessClock else { return }
            clock.stopUnavailable(now: now)
            chessClock = clock
        }
        isBotThinking = false
        isMyTurn = false
        localError = nil
        matchEndedReason = "bot_reply_unavailable"
        matchWon = nil
        showPostMatchSheet = true
    }

    private var chessPolicy: DuelChessClockPolicy? { DuelChessClockPolicy(rawValue: timerPolicy) }
    private var usesChessClock: Bool { !config.isOnline && chessPolicy != nil }

    private var localChessReceipt: LocalChessTaskReceipt? {
        guard usesChessClock else { return nil }
        return LocalChessTaskReceipt.admitted(launchID: config.id, visit: localClockVisit,
            round: botRestartNonce, startedRound: startedBotRound, turnSeq: turnSeq,
            clock: chessClock, ongoing: matchEndedReason == nil,
            foreground: localChessForegroundCurrent,
            ownerCurrent: localChessOwnerCurrent(observed: currentEventOwner()))
    }

    @discardableResult
    private func adjudicateChessDeadline(expected: LocalChessTaskReceipt,
                                        now: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
        guard localChessReceipt == expected, var clock = chessClock,
              let loser = clock.expire(now: now) else { return false }
        chessClock = clock
        isBotThinking = false
        isMyTurn = false
        matchEndedReason = loser == .player ? "timeout" : "bot_timeout"
        matchWon = loser == .bot
        showPostMatchSheet = true
        return true
    }

    private func acceptChessMove(expected: LocalChessTaskReceipt, side: LocalChessDuelClock.Side) -> Bool {
        guard localChessReceipt == expected, expected.side == side,
              var clock = chessClock else { return false }
        guard clock.accept(side, now: ContinuousClock.now) else {
            _ = adjudicateChessDeadline(expected: expected)
            return false
        }
        chessClock = clock
        return true
    }

    private func runChessTimer(expected: LocalChessTaskReceipt) async {
        while !Task.isCancelled && localChessReceipt == expected {
            if adjudicateChessDeadline(expected: expected) { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    private var localTurnReceipt: LocalDuelTurnReceipt {
        LocalDuelTurnReceipt(round: botRestartNonce, turnSeq: turnSeq,
                             lives: myLives, deadline: botTurnDeadlineEpoch, clockID: chessClock?.id,
                             clockVisit: usesChessClock ? localClockVisit : nil)
    }

    private var localTimerKey: LocalDuelTimerKey? {
        guard !usesChessClock else { return nil }
        return LocalDuelTimerKey.eligible(launchID: config.id, round: botRestartNonce,
            startedRound: startedBotRound, turnSeq: turnSeq, local: !config.isOnline,
            myTurn: isMyTurn, botThinking: isBotThinking, ongoing: matchEndedReason == nil,
            deadline: botTurnDeadlineEpoch,
            duration: DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy,
                                                         matchFormat: matchFormat, turnSeq: turnSeq))
    }

    /// Both the timer and submission call this against the same live MainActor
    /// state. Return true whenever this turn just expired; the original submit
    /// must stop even if a remaining life has already opened a new deadline.
    @discardableResult
    private func adjudicateLocalDeadline(now: TimeInterval) -> Bool {
        let duration = DuelWordEngine.turnDurationSeconds(forTimerPolicy: timerPolicy,
                                                           matchFormat: matchFormat, turnSeq: turnSeq)
        switch LocalDuelDeadline.adjudicate(now: now, deadline: botTurnDeadlineEpoch,
            local: !config.isOnline, myTurn: isMyTurn, botThinking: isBotThinking,
            ongoing: matchEndedReason == nil, threeLives: matchFormat == "three_lives",
            lives: myLives, duration: duration) {
        case .unchanged:
            return false
        case .lifeLost(let remaining, let nextDeadline):
            myLives = remaining
            botTurnDeadlineEpoch = nextDeadline
            localError = AppLanguage.localized("Time's up! Lost 1 life (\(myLives) left).")
            return true
        case .timeout(let remaining):
            myLives = remaining
            botTurnDeadlineEpoch = 0
            matchEndedReason = "timeout"
            matchWon = false
            showPostMatchSheet = true
            return true
        }
    }

    private func submitOnlineMove() {
        guard config.isOnline, isMyTurn, !isSubmitting, matchEndedReason == nil,
              let match = activeMatch, let binding = eventBinding else { return }
        guard let raw = LocalDuelInputAdmission.submittedWord(typedWord, language: duelLanguage) else { return }
        let newSeq = turnSeq + 1
        let nextMinimum = DuelWordEngine.minimumWordLengthAfterAcceptedEvents(
            matchFormat: matchFormat, completedEvents: newSeq, currentMinLength: minWordLength)
        switch engine.validateLocalMove(
            lang: duelLanguage,
            rawInput: raw,
            requiredLetter: requiredLetter,
            usedLemmaIds: usedLemmaIds,
            minLength: minWordLength,
            topicFilter: topicFilter,
            nextMinLength: nextMinimum
        ) {
        case .rejected(let reason, _, _):
            if reason == .wrongStartLetter {
                localError = AppLanguage.localized("Must start with '\(requiredLetter.uppercased())'.")
            } else if reason == .belowMinLength {
                localError = AppLanguage.localized("Escalation active: word needs at least \(minWordLength) letters.")
            } else {
                localError = reason.message
            }
        case .accepted(let normWord, let displayWord, let lemmaEntryId, let nextLetter, _, _, _, let isInflected):
            localError = nil
            let savedWord = typedWord
            typedWord = ""
            isSubmitting = true
            let formId = engine.opaqueFormId(
                lang: duelLanguage, normWord: normWord,
                lemmaEntryId: lemmaEntryId, isInflectedForm: isInflected
            )
            let expectedSeq = turnSeq
            let actorUID = binding.participantUID
            let matchId = match.id
            let lexVersion = engine.lexiconVersion
            let opId = UUID().uuidString.lowercased()
            Task { @MainActor in
                defer { isSubmitting = false }
                _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
                let res = await SupabaseSyncClient.shared.duelSubmitMove(
                    matchId: matchId, playerId: actorUID, secretToken: "",
                    expectedTurnSeq: expectedSeq, submittedText: raw,
                    normWord: normWord, displayWord: displayWord,
                    lemmaEntryId: lemmaEntryId, nextLetter: nextLetter,
                    idempotencyKey: opId, language: duelLanguage,
                    formId: formId, generation: matchId, lexiconVersion: lexVersion
                )
                if res.outcome != "ACCEPTED" {
                    typedWord = savedWord
                    localError = res.outcome
                }
            }
        }
    }

    private func finishOnlineMatch(action: String) {
        guard config.isOnline, let match = activeMatch, let binding = eventBinding else { return }
        let matchId = match.id
        let actorUID = binding.participantUID
        let seq = turnSeq
        Task { @MainActor in
            _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
            _ = await SupabaseSyncClient.shared.duelFinishOrClaim(
                matchId: matchId, actorId: actorUID, secretToken: "",
                action: action, generation: matchId, expectedTurnSeq: seq,
                opId: UUID().uuidString.lowercased()
            )
        }
    }

    private func sendOnlineReaction(_ reaction: String) {
        guard config.isOnline, let match = activeMatch, let binding = eventBinding,
              let rev = eventHistory.cursor else { return }
        onlineReactionSentSeq = turnSeq
        let matchId = match.id
        let actorUID = binding.participantUID
        Task { @MainActor in
            _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
            _ = await SupabaseSyncClient.shared.duelSendReaction(
                matchId: matchId, actorId: actorUID, secretToken: "",
                reaction: reaction, generation: matchId, expectedRevision: Int(rev)
            )
        }
    }

    private func submitMove(renderedTurn: LocalDuelTurnReceipt) {
        guard !config.isOnline, isMyTurn, !isBotThinking, !isSubmitting,
              matchEndedReason == nil, renderedTurn == localTurnReceipt else { return }
        let expectedChess = usesChessClock ? localChessReceipt : nil
        if usesChessClock {
            guard let expectedChess, expectedChess.side == .player,
                  !adjudicateChessDeadline(expected: expectedChess) else { return }
        } else {
            guard !adjudicateLocalDeadline(now: Date().timeIntervalSince1970) else { return }
        }
        // A stale Return/send callback cannot normalize or look up a huge paste.
        // Deadline adjudication above remains the ordinary timer policy.
        guard let raw = LocalDuelInputAdmission.submittedWord(typedWord, language: duelLanguage) else { return }

        let newSeq = turnSeq + 1
        let nextMinimum = DuelWordEngine.minimumWordLengthAfterAcceptedEvents(
            matchFormat: matchFormat, completedEvents: newSeq, currentMinLength: minWordLength)
        switch engine.validateLocalMove(
            lang: duelLanguage,
            rawInput: raw,
            requiredLetter: requiredLetter,
            usedLemmaIds: usedLemmaIds,
            minLength: minWordLength,
            topicFilter: topicFilter,
            nextMinLength: nextMinimum
        ) {
        case .rejected(let reason, _, _):
            if let expectedChess, adjudicateChessDeadline(expected: expectedChess) { return }
            if reason == .wrongStartLetter {
                localError = AppLanguage.localized("Must start with '\(requiredLetter.uppercased())'.")
            } else if reason == .belowMinLength {
                localError = AppLanguage.localized("Escalation active: word needs at least \(minWordLength) letters.")
            } else {
                localError = reason.message
            }
        case .accepted(let normWord, let displayWord, let lemmaEntryId, let nextLetter, _, _, _, _):
            if usesChessClock {
                guard let expectedChess, acceptChessMove(expected: expectedChess, side: .player) else { return }
            }
            localError = nil
            typedWord = ""

            if !config.isOnline {
                chainMoves.append(
                    BoardChainMove(
                        turnSeq: newSeq,
                        isMine: true,
                        playerLabel: AppLanguage.localized("You"),
                        displayWord: displayWord,
                        normWord: normWord,
                        startLetter: String(normWord.prefix(1)),
                        nextLetter: nextLetter,
                        lemmaEntryId: lemmaEntryId
                    )
                )
                turnSeq = newSeq
                requiredLetter = nextLetter
                minWordLength = nextMinimum
                isMyTurn = false
                // The player's clock stops as soon as a valid word is submitted.
                botTurnDeadlineEpoch = 0
                isBotThinking = true
            }
        }
    }

    @MainActor
    private func applyObservedEvent(_ match: SupabaseSyncClient.RemoteDuelMatch, moves: [SupabaseSyncClient.RemoteDuelMove],
                                    binding: DuelMatchEventBinding) {
        guard currentEventBinding(binding) else { return }
        let actorID = binding.participantUID

        let historyScope = DuelObservedHistoryScope(
            matchId: match.id, actorId: actorID, player1Id: match.player1Id, player2Id: match.player2Id,
            language: match.language, matchFormat: match.matchFormat, timerPolicy: match.timerPolicy, topicFilter: match.topicFilter
        )
        var chainVerified = match.player2Id == nil && moves.isEmpty && match.turnSeq == 0
        if !chainVerified {
            chainVerified = observedHistory.admits(historyScope, turnSeq: match.turnSeq, moves: moves)
        }
        guard chainVerified else {
            disputeBanner = AppLanguage.localized("Opponent move could not be verified. Reporting is unavailable.")
            eventHistory.hold()
            eventAvailable = false
            return
        }
        var runningUsed: Set<Int64> = []
        // The adapter saw the actual active seq0 header, and admits each
        // later actor against the preceding current-turn UID. Without that
        // initial required letter, never render a locally "verified" chain.
        guard moves.isEmpty || eventHistory.initialRequiredLetter != nil else {
            eventHistory.hold()
            eventAvailable = false
            return
        }
        var expectedStart = eventHistory.initialRequiredLetter ?? ""
        var rebuilt: [BoardChainMove] = []
        for m in moves {
            let mine = sameDuelWireString(m.playerId, actorID)
            // Resolve every opaque event row through the local approved lexicon.
            // Never present an opaque ID or unsupported raw text as a learned word.
            guard let resolved = engine.resolveApprovedForm(lang: match.language,
                    formIdOrText: m.submittedText, lemmaEntryId: m.lemmaEntryId) else {
                disputeBanner = AppLanguage.localized("Opponent move could not be verified. Reporting is unavailable.")
                eventHistory.hold()
                eventAvailable = false
                return
            }
            let resolvedNorm = resolved.normWord
            let resolvedDisplay = resolved.displayWord
            guard let minLen = DuelWordEngine.minimumWordLengthForObservedEvent(
                matchFormat: match.matchFormat, eventSeq: m.turnSeq) else {
                disputeBanner = AppLanguage.localized("Opponent move could not be verified. Reporting is unavailable.")
                eventHistory.hold()
                eventAvailable = false
                return
            }
            let check = engine.verifyPeerMove(lang: match.language, submittedText: resolvedNorm,
                expectedStartLetter: expectedStart, claimedLemmaEntryId: m.lemmaEntryId,
                claimedNextLetter: m.nextLetter, usedLemmaIds: runningUsed, minLength: minLen,
                topicFilter: match.topicFilter)
            if case .invalid = check {
                // Local verification is not a report receipt. Never auto-send.
                disputeBanner = AppLanguage.localized("Opponent move could not be verified. Reporting is unavailable.")
                eventHistory.hold()
                eventAvailable = false
                return
            }
            if let lid = m.lemmaEntryId { runningUsed.insert(lid) }
            expectedStart = m.nextLetter
            rebuilt.append(
                BoardChainMove(
                    turnSeq: m.turnSeq,
                    isMine: mine,
                    playerLabel: mine ? AppLanguage.localized("You") : AppLanguage.localized("Opponent"),
                    displayWord: resolvedDisplay,
                    normWord: resolvedNorm.lowercased(),
                    startLetter: String(resolvedDisplay.prefix(1)).lowercased(),
                    nextLetter: m.nextLetter,
                    lemmaEntryId: m.lemmaEntryId,
                    peerVerified: true
                )
            )
        }
        guard currentEventBinding(binding) else { return }
        let amP1 = sameDuelWireString(match.player1Id, actorID)
        activeMatch = match
        requiredLetter = match.requiredLetter
        turnSeq = match.turnSeq
        minWordLength = match.minWordLength
        myLives = amP1 ? match.p1Lives : match.p2Lives
        oppLives = amP1 ? match.p2Lives : match.p1Lives
        isMyTurn = match.status == "active" && sameDuelWireOptionalString(match.currentTurnPlayer, actorID)
        quietPresentation.observe(binding: binding, peerCode: amP1 ? match.p2Reaction : match.p1Reaction)
        chainMoves = rebuilt
        eventAvailable = true
        if match.status == "finished" || match.status == "voided" {
            matchEndedReason = match.endReason ?? match.status
            matchWon = match.winnerId.map { sameDuelWireString($0, actorID) }
            showPostMatchSheet = true
        }
    }

    private func observeOnlineEvents() async {
        let generation = eventGeneration
        guard eventForegroundCurrent(), attemptedEventGeneration != generation,
              !eventHistory.held, let owner = eventOwner, let provider = eventProvider,
              let match = config.initialMatch, !match.id.isEmpty else { return }
        attemptedEventGeneration = generation
        let request = DuelMatchEventRequest(launchID: config.id, visitID: eventVisitID,
            foregroundGeneration: generation, owner: owner, installID: settings.installId,
            matchID: match.id, language: config.language, matchFormat: config.matchFormat,
            timerPolicy: config.timerPolicy, topicFilter: config.topicFilter,
            resumeAfterCursor: eventHistory.cursor)
        guard let binding = provider.bind(request) else { return }
        // The exact returned resource belongs to this provider's bind call:
        // retire it even if later identity/foreground admission fails.
        defer { provider.cancel(binding) }
        guard binding.providerID == provider.id,
              binding.request == request, !binding.participantUID.isEmpty,
              eventHistory.participantUID.map({ DuelEventWire.same($0, binding.participantUID) }) ?? true,
              eventHistory.providerID.map({ $0 == provider.id }) ?? true,
              DuelEventWire.canonicalGeneration(binding.serverGeneration),
              eventHistory.serverGeneration.map({ DuelEventWire.same($0, binding.serverGeneration) }) ?? true
        else { return }
        eventBinding = binding
        guard currentEventBinding(binding), !Task.isCancelled else { return }
        // A previously observed terminal receipt is retained locally only if the
        // exact same participant/provider/mounted owner is still admitted.
        if eventHistory.isTerminal, let header = eventHistory.header {
            applyObservedEvent(header, moves: eventHistory.moves, binding: binding)
            return
        }

        // Explicit cancellable observation plus a single initial deadline:
        // a stalled SDK listener is not a reason to poll, retry, or fabricate
        // a match state. Cancellation of the containing SwiftUI task also
        // cancels both children; the exact provider cancel is idempotent.
        let collection = Task { @MainActor in
            guard !Task.isCancelled, currentEventBinding(binding) else { return }
            do {
                for try await event in provider.events(binding) {
                    guard !Task.isCancelled, currentEventBinding(binding) else { return }
                    switch eventHistory.consume(event, binding: binding) {
                    case .rejected:
                        eventAvailable = false
                        return
                    case .duplicate:
                        // On foreground rebind the cached presentation may
                        // have been retired; re-admit its exact verified rows.
                        if !eventAvailable { applyObservedEvent(event.header, moves: eventHistory.moves, binding: binding) }
                    case .accepted:
                        applyObservedEvent(event.header, moves: eventHistory.moves, binding: binding)
                    }
                    if eventHistory.held { return }
                    if eventHistory.isTerminal { return }
                }
            } catch {
                // No callable, whole-room read, or automatic retry.
            }
            if eventBinding == binding && eventGeneration == generation && !eventHistory.isTerminal {
                eventAvailable = false
            }
        }
        let initialDeadline = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled, eventGeneration == generation,
                  eventBinding == binding, !eventAvailable else { return }
            // The attempt for this foreground generation stays consumed.
            // A future explicit foreground visit may re-admit a new listener.
            eventAvailable = false
            collection.cancel()
            provider.cancel(binding)
            eventBinding = nil
        }
        await withTaskCancellationHandler(operation: {
            await collection.value
        }, onCancel: {
            collection.cancel()
            initialDeadline.cancel()
        })
        initialDeadline.cancel()
    }

    private func runTimerLoop(expected: LocalDuelTimerKey) async {
        // Immediately check the original wall-clock deadline on an eligible
        // start or reappearance. Never pause or extend it for optimization.
        while !Task.isCancelled && localTimerKey == expected {
            adjudicateLocalDeadline(now: Date().timeIntervalSince1970)
            guard !Task.isCancelled, localTimerKey == expected else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        }
    }

    private func refreshGlosses(_ request: DuelGlossRequest?) async {
        guard !Task.isCancelled, let request, request == currentGlossRequest,
              let repository, ObjectIdentifier(repository) == request.scope.repositoryID else { return }
        let binding = eventBinding
        if glossCacheScope != request.scope {
            glossCache = [:]
            glossCacheScope = request.scope
        }
        let visible = Set(request.visibleIDs)
        if glossCache.keys.contains(where: { !visible.contains($0) }) {
            glossCache = glossCache.filter { visible.contains($0.key) }
        }
        func admits(_ id: Int64) -> Bool {
            !Task.isCancelled && request.admits(currentGlossRequest, id: id) &&
                glossCacheScope == request.scope &&
                (!request.scope.online || (binding != nil && eventBinding == binding && currentOnlineObservation()))
        }
        for id in request.visibleIDs {
            guard admits(id) else { return }
            if glossCache[id] != nil { continue }
            do {
                let preview = try await repository.preview(id: id, mode: request.scope.mode)
                guard admits(id) else { return }
                // Cache a successful empty read too; an error or cancellation
                // is not a negative dictionary result.
                glossCache[id] = preview
            } catch is CancellationError {
                return
            } catch {
                // Retry only on the next real chain/scope change.
                continue
            }
        }
    }

    private func reactionLabel(_ preset: DuelQuietPreset) -> String {
        switch preset {
        case .niceWord: return AppLanguage.localized("Opponent: Nice word!")
        case .goodGame: return AppLanguage.localized("Opponent: Good game!")
        case .thinking: return AppLanguage.localized("Opponent: Thinking…")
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

/// Reject an oversized raw draft before normalization or any row traversal.
/// nil means not admitted, never an ordinary empty search/result.
enum UsedDuelWordsSearch {
    static func filtered(_ moves: [BoardChainMove], rawSearch: String,
                         selectedLetter: String) -> [BoardChainMove]? {
        guard LocalDuelInputAdmission.fits(rawSearch) else { return nil }
        let q = rawSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return moves.filter { mv in
            (selectedLetter == "ALL" || mv.startLetter.uppercased() == selectedLetter) &&
            (q.isEmpty || mv.displayWord.lowercased().contains(q) || mv.normWord.contains(q))
        }
    }

    static func clearedOversized(_ current: String) -> String? {
        LocalDuelInputAdmission.fits(current) ? nil : ""
    }
}

private struct UsedWordsSheetView: View {
    let moves: [BoardChainMove]
    let glossCache: [Int64: String]
    let showsLocalSaveNotice: Bool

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

    var body: some View {
        let filtered = UsedDuelWordsSearch.filtered(moves, rawSearch: search, selectedLetter: selectedLetter)
        return NavigationStack {
            VStack(spacing: 10) {
                if showsLocalSaveNotice {
                    Text(AppLanguage.localized("Saving words directly from a duel is unavailable. Open the dictionary to save words."))
                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 16)
                }
                TextField("Search used words…", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 16)

                if let filtered {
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
                        }
                    }
                } else {
                    HStack {
                        Text(AppLanguage.localized("Please enter a shorter answer."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Button(AppLanguage.localized("Clear")) {
                            // A stale clear action must not erase a now-valid draft.
                            guard let cleared = UsedDuelWordsSearch.clearedOversized(search) else { return }
                            search = cleared
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                    .padding(.horizontal, 16)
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
    let usesChessBank: Bool
    let moves: [BoardChainMove]
    let glossCache: [Int64: String]
    let practiceBot: BotDifficulty?
    let isVoided: Bool
    let onRematch: () -> Void
    let onDone: () -> Void

    @State private var reportWord = ""

    private var resultTitle: String {
        if practiceBot != nil && endReason == "bot_reply_unavailable" {
            return AppLanguage.localized("Match state could not be confirmed.")
        }
        if isVoided { return AppLanguage.localized("Match Voided") }
        if won == true { return AppLanguage.localized("Victory!") }
        if won == false { return AppLanguage.localized("Defeat") }
        if practiceBot == nil { return AppLanguage.localized("Match Ended") }
        if endReason == "peer_dispute" { return AppLanguage.localized("Match Voided (Dispute)") }
        return AppLanguage.localized("Match Draw")
    }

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
                        Text(resultTitle)
                            .font(.title2.bold())
                        if usesChessBank && endReason == "bot_timeout" {
                            Text(AppLanguage.localized("Bot time ran out."))
                        } else if usesChessBank && endReason == "timeout" && practiceBot != nil {
                            Text(AppLanguage.localized("Your time ran out."))
                        } else if endReason == LocalBotNoReplyReason.exhausted.rawValue {
                            Text("The bot couldn’t find another word.")
                        } else if practiceBot != nil && endReason == LocalBotNoReplyReason.missedTurn.rawValue {
                            Text("The practice bot missed its turn.")
                        } else if endReason == "empty_topic" {
                            Text("No opening words are available. Try another topic.")
                        }
                        let longest = moves.max(by: { $0.displayWord.count < $1.displayWord.count })?.displayWord ?? ""
                        Text(AppLanguage.localized("Chain length: \(moves.count) words") + (longest.isEmpty ? "" : AppLanguage.localized(" · Longest: \(longest)")))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        HStack(spacing: 12) {
                            if let practiceBot {
                                Button(AppLanguage.localized("Replay with bot"), action: onRematch)
                                    .buttonStyle(.adaptiveBorderedProminent)
                                if endReason != "bot_reply_unavailable" {
                                    let oppLabel = practiceBot.opponentLabel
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
                                            myWordsCount: myWordsCount,
                                            usesChessBank: usesChessBank
                                        ),
                                        title: AppLanguage.localized("Share"),
                                        style: .pill
                                    )
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                }

                Section(String(format: AppLanguage.localized("Used Words (%lld)"), Int64(moves.count))) {
                    if practiceBot != nil {
                        Text(AppLanguage.localized("Saving words directly from a duel is unavailable. Open the dictionary to save words."))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                    ForEach(moves.filter { !$0.isMine } + moves.filter { $0.isMine }) { mv in
                        let gloss = mv.lemmaEntryId.flatMap { glossCache[$0] } ?? ""
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(mv.displayWord) (\(mv.playerLabel))").font(.subheadline.weight(.semibold))
                                if !gloss.isEmpty { Text(gloss).font(.caption).foregroundStyle(AppTheme.textSecondary) }
                            }
                            Spacer()
                        }
                    }
                }

                if practiceBot == nil {
                    Section {
                        Text(AppLanguage.localized("Reporting and opponent blocking are unavailable."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        HStack {
                            // Draft stays local; no action can transmit it or claim success.
                            TextField(AppLanguage.localized("Report missing word"), text: $reportWord)
                            Button(AppLanguage.localized("Report missing word")) {}
                                .disabled(true)
                        }
                    }
                }
            }
            .navigationTitle(practiceBot == nil ? AppLanguage.localized("Match Summary") : AppLanguage.localized("Bot practice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Done"), action: onDone)
                }
            }
        }
    }
}
