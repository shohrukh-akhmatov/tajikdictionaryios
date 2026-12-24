import SwiftData
import SwiftUI
import UIKit
import Foundation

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


struct RankedQueueKey: Equatable, Sendable {
    let generation: UUID
    let language: String
    let timerPolicy: String
    let matchFormat: String
    let topicFilter: String
    let championship: Bool

    func matches(_ match: SupabaseSyncClient.RemoteDuelMatch) -> Bool {
        !match.id.isEmpty && match.status == "active" && match.language == language &&
            match.timerPolicy == timerPolicy && match.matchFormat == matchFormat &&
            match.topicFilter == topicFilter
    }
}

/// Frozen original action receipt; the destination cannot replace the owner.
struct RankedQueueLaunchTicket<Owner: Equatable> {
    let owner: Owner
    let issuerVisit: UUID
    let configID: UUID
    let championship: Bool

    static func canIssue(owner: Owner?, observedOwner: Owner?, visit: UUID?, observedVisit: UUID?) -> Bool {
        guard let owner, let visit else { return false }
        return observedOwner == owner && observedVisit == visit
    }

    func admits(configID: UUID, currentOwner: Owner?) -> Bool {
        self.configID == configID && currentOwner == owner
    }
}

/// The cancellation callback might not run on MainActor. Fence the queued
/// provider dispatch immediately, before the local race retirement is delivered.
final class RankedQueueParentCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func admits() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }
}

enum RankedQueueReply {
    case waiting(RankedQueueKey)
    case matched(RankedQueueKey, SupabaseSyncClient.RemoteDuelMatch)
    case cleared(RankedQueueKey)
    case unconfirmed
}

/// Future exact authenticated generation contract only. The legacy uid/bucket
/// endpoint cannot implement it. Provider must test admission at dispatch and
/// Cleared must fence even an in-flight enqueue for this same generation.
@MainActor
protocol RankedQueueService {
    func enqueue(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply
    func observe(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply
    func cancel(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply
    func recover(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply
}

@MainActor
final class RankedQueueLeaseBook<Owner: Equatable> {
    enum Phase: Equatable { case starting, waiting, cancelling, unknown, recovering }
    struct Lease {
        let key: RankedQueueKey
        let owner: Owner
        let start: ContinuousClock.Instant
        var phase: Phase
    }
    private var retained: Lease?

    func begin(_ key: RankedQueueKey, owner: Owner, now: ContinuousClock.Instant) -> Bool {
        guard retained == nil else { return false }
        retained = Lease(key: key, owner: owner, start: now, phase: .starting)
        return true
    }
    func current(_ key: RankedQueueKey) -> Lease? { retained?.key == key ? retained : nil }
    func remaining(_ key: RankedQueueKey, now: ContinuousClock.Instant) -> Duration {
        guard let lease = current(key), now >= lease.start else { return .zero }
        return max(.zero, now.duration(to: lease.start.advanced(by: .seconds(60))))
    }
    func canObserve(_ key: RankedQueueKey, now: ContinuousClock.Instant) -> Bool {
        current(key)?.phase == .waiting && remaining(key, now: now) > .zero
    }
    func waiting(_ key: RankedQueueKey, echoed: RankedQueueKey, now: ContinuousClock.Instant) -> Bool {
        guard let lease = current(key), lease.phase == .starting || lease.phase == .waiting,
              echoed == key, remaining(key, now: now) > .zero else { return false }
        retained?.phase = .waiting
        return true
    }
    func matched(_ key: RankedQueueKey, echoed: RankedQueueKey, now: ContinuousClock.Instant) -> Bool {
        guard let lease = current(key), lease.phase == .starting || lease.phase == .waiting,
              echoed == key, remaining(key, now: now) > .zero else { return false }
        retained = nil
        return true
    }
    func beginCancel(_ key: RankedQueueKey) -> Bool {
        guard let lease = current(key), lease.phase == .starting || lease.phase == .waiting else { return false }
        retained?.phase = .cancelling
        return true
    }
    func cleared(_ key: RankedQueueKey, echoed: RankedQueueKey) -> Bool {
        guard let lease = current(key), key == echoed, lease.phase != .unknown else { return false }
        retained = nil
        return true
    }
    func unknown(_ key: RankedQueueKey) {
        guard current(key) != nil else { return }
        retained?.phase = .unknown
    }
    func beginRecovery(owner: Owner) -> RankedQueueKey? {
        guard let lease = retained, lease.phase == .unknown, lease.owner == owner else { return nil }
        retained?.phase = .recovering
        return lease.key
    }
}


/** Bounded local reply race. Never block the cover on a provider that ignores
 * cancellation; expiry retires the local generation, not the remote lease. */
@MainActor
final class RankedQueueReplyRace {
    private var continuation: CheckedContinuation<RankedQueueReply?, Never>?
    private var rpc: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var resolved = false
    private let onUnconfirmed: @MainActor () -> Void

    init(onUnconfirmed: @escaping @MainActor () -> Void) { self.onUnconfirmed = onUnconfirmed }

    func setContinuation(_ value: CheckedContinuation<RankedQueueReply?, Never>) {
        if resolved { value.resume(returning: nil) } else { continuation = value }
    }
    func setTasks(rpc: Task<Void, Never>, timer: Task<Void, Never>) {
        if resolved { rpc.cancel(); timer.cancel() }
        else { self.rpc = rpc; self.timer = timer }
    }
    func resolve(_ value: RankedQueueReply?) {
        guard !resolved else { return }
        resolved = true
        if case nil = value { onUnconfirmed() }
        let pending = continuation
        continuation = nil
        rpc?.cancel()
        timer?.cancel()
        rpc = nil
        timer = nil
        pending?.resume(returning: value)
    }
}

// Main actor, process-local nonsecret lease. Durable recovery/account binding is
// a provider gate; do not discard uncertain state just because a cover closes.
@MainActor private let rankedQueueLeases = RankedQueueLeaseBook<WordGameLaunchOrigin>()

struct ChampionsArchiveResponse: Decodable {
    static let endpoint = "https://jahon.web.app/champions.json"
    static let maxBytes = 16 * 1024
    let revision: Int64
    let weeks: [ChampionWeek]

    /// Strict public Hall projection contract. A successfully decoded but
    /// unrevisioned, ambiguous or malformed payload is not a confirmed archive.
    static func admit(_ data: Data, statusCode: Int, responseURL: URL?) -> Self? {
        guard (200...299).contains(statusCode),
              responseURL?.absoluteString.utf8.elementsEqual(endpoint.utf8) == true,
              FavoritesBackupImportPreflight.hasStrictJSONShape(
                data, maxBytes: maxBytes, canonicalIntegerFields: ["revision"], requireASCIIKeys: true),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == Set(["revision", "weeks"]),
              let rows = root["weeks"] as? [[String: Any]], rows.count <= 104,
              rows.allSatisfy({ Set($0.keys) == Set(["week", "winners"]) }),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.revision >= 1, decoded.revision <= 9_007_199_254_740_991 else { return nil }
        var seen = Set<String>()
        for row in decoded.weeks {
            guard isCanonicalMonday(row.week), seen.insert(row.week).inserted,
                  (1...3).contains(row.winners.count),
                  row.winners.allSatisfy(isPublicAlias) else { return nil }
        }
        return decoded
    }

    var sortedWeeks: [ChampionWeek] { weeks.sorted { $0.week > $1.week } }

    /// A stale CDN response or a conflicting body at an already confirmed
    /// revision is not a new confirmed archive. Prior state remains untouched.
    func follows(revision previous: Int64?, weeks previousWeeks: [ChampionWeek]) -> Bool {
        guard let previous else { return true }
        return revision > previous || (revision == previous && sortedWeeks == previousWeeks)
    }

    // Proleptic Gregorian UTC Monday, matching the approved ISO-week
    // projector rather than the device calendar, locale or time zone.
    static func isCanonicalMonday(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy({ (48...57).contains(bytes[$0]) })
        else { return false }
        func digits(_ range: Range<Int>) -> Int {
            range.reduce(0) { $0 * 10 + Int(bytes[$1] - 48) }
        }
        let year = digits(0..<4), month = digits(5..<7), day = digits(8..<10)
        guard year >= 1, (1...12).contains(month) else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(day) else { return false }
        let offsets = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let y = month < 3 ? year - 1 : year
        return (y + y / 4 - y / 100 + y / 400 + offsets[month - 1] + day) % 7 == 1
    }

    static func isPublicAlias(_ value: String) -> Bool {
        let words = value.utf8.split(separator: 32, omittingEmptySubsequences: false)
        func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        func alphanumeric(_ byte: UInt8) -> Bool { letter(byte) || (48...57).contains(byte) }
        guard (1...2).contains(words.count), let first = words.first,
              (2...12).contains(first.count), let initial = first.first, letter(initial),
              first.allSatisfy(alphanumeric) else { return false }
        return words.count == 1 || ((1...12).contains(words[1].count) && words[1].allSatisfy(alphanumeric))
    }
}

struct ChampionWeek: Decodable, Identifiable, Equatable {
    var id: String { week }
    let week: String
    let winners: [String]
}

/// The public static archive has no learner identifier or credential. Even
/// here, never follow redirects or treat another origin as this archive.
private final class HallArchiveNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum HallArchiveTransport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: HallArchiveNoRedirectDelegate(), delegateQueue: nil)
    }()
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

/// Championship admission and league authority remain separate and unbound.
enum DuelHubOnlineAvailability {
    static func permitsRankedSearch(hasQueueService: Bool, championship: Bool) -> Bool {
        hasQueueService && !championship
    }
}

enum DuelHubArchivePresentation: Equatable {
    case loading, unavailable, confirmedEmpty, results

    static func resolve(loading: Bool, confirmed: Bool, hasResults: Bool) -> Self {
        if loading { return .loading }
        guard confirmed else { return .unavailable }
        return hasResults ? .results : .confirmedEmpty
    }
}

struct DuelsHubView: View {
    var onOpenYou: () -> Void = {}
    @Binding var pendingInviteCode: String
    private let rankedQueueService: (any RankedQueueService)?
    @State private var rankedLaunchTicket: RankedQueueLaunchTicket<WordGameLaunchOrigin>?
    @State private var rankedHubVisit: UUID?
    @State private var rankedHubMounted = false
    @Environment(\.scenePhase) private var rankedHubScenePhase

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

    @State private var activeDuelConfig: DuelLaunchConfig?
    @State private var statusMessage: String?
    @State private var championWeeks: [ChampionWeek] = []
    @State private var isLoadingChampions = false
    @State private var didLoadChampions = false
    @State private var championsArchiveConfirmed = false
    @State private var lastChampionRevision: Int64?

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

    init(onOpenYou: @escaping () -> Void = {}, pendingInviteCode: Binding<String> = .constant(""),
         rankedQueueService: (any RankedQueueService)? = nil) {
        self.rankedQueueService = rankedQueueService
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
                        if segment != value { rotatePrivateCallVisit(); rotateRankedHubVisit() }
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
                                            activeDuelConfig == nil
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
                            }
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
                .refreshable {
                    switch segment {
                    case .chain:
                        break // Legacy unqualified match listing is held.
                    case .championship:
                        await loadChampions()
                    case .leagues:
                        break // Qualified league provider is not bound.
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("Duels"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: { rotatePrivateCallVisit(); rankedHubVisit = nil; onOpenYou() })
                }
            }
            .fullScreenCover(item: Binding(get: { activeDuelConfig }, set: { value in
                rotatePrivateCallVisit()
                activeDuelConfig = value
                if value == nil { rankedLaunchTicket = nil; rotateRankedHubVisit() }
            })) { cfg in
                if let engine = DuelWordEngine.shared {
                    if cfg.searchForOpponent {
                        LiveDuelSearchView(practice: cfg, engine: engine, launch: rankedLaunchTicket,
                                           service: rankedQueueService) { _ in
                            guard activeDuelConfig?.id == cfg.id else { return }
                            rotatePrivateCallVisit()
                            activeDuelConfig = nil
                            rankedLaunchTicket = nil
                            rotateRankedHubVisit()
                        }
                        .interactiveDismissDisabled()
                    } else {
                        DuelMatchView(config: cfg, engine: engine) {
                            guard activeDuelConfig?.id == cfg.id else { return }
                            rotatePrivateCallVisit()
                            activeDuelConfig = nil
                            rankedLaunchTicket = nil
                            rotateRankedHubVisit()
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        Text("Duel lexicon not loaded.")
                        Button("Close") {
                            guard activeDuelConfig?.id == cfg.id else { return }
                            rotatePrivateCallVisit()
                            activeDuelConfig = nil
                            rankedLaunchTicket = nil
                            rotateRankedHubVisit()
                        }
                    }
                    .padding()
                }
            }
            .onAppear { rankedHubMounted = true; rotateRankedHubVisit() }
            .onDisappear {
                rankedHubMounted = false
                rankedHubVisit = nil
                rotatePrivateCallVisit()
            }
            .onChange(of: rankedHubScenePhase) { _, _ in rotateRankedHubVisit() }
            .onChange(of: settings.activeProfileId) { _, _ in
                rotatePrivateCallVisit()
                rotateRankedHubVisit()
            }
            .onChange(of: settings.practiceSessionID) { _, _ in rotateRankedHubVisit() }
            .onChange(of: settings.savedWordActivation) { _, _ in rotateRankedHubVisit() }
            .onChange(of: settings.studyMode) { _, _ in rotateRankedHubVisit() }
            .onChange(of: settings.activeProfile.isChild) { _, isChild in
                rotateRankedHubVisit()
                guard isChild else { return }
                rotatePrivateCallVisit()
                segment = .chain
                if activeDuelConfig?.searchForOpponent == true {
                    activeDuelConfig = nil
                    rankedLaunchTicket = nil
                }
            }
            .task(id: activeDuelConfig == nil ? pendingInviteCode : "") {
                guard activeDuelConfig == nil, !settings.activeProfile.isChild else { return }
                let code = pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty {
                    // Legacy ingress is parse-only; no automatic remote join.
                    // Canonical private calls use the separate section above.
                    if pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines) == code {
                        pendingInviteCode = ""
                        statusMessage = AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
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
        let renderedOwner = rankedHubOwner()
        let renderedVisit = rankedHubVisit
        let renderedTimer = selectedTimerPolicy
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Call for Challenge"), systemImage: "bolt.horizontal.fill")
                    .font(.headline)
                if DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: rankedQueueService != nil,
                                                                    championship: false) {
                    Text(String(format: AppLanguage.localized("Find a live opponent (%ds/turn). After 10 seconds you can practice with a bot while searching."), selectedTurnSeconds))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    Button {
                        guard selectedTimerPolicy == renderedTimer else { return }
                        startRanked(renderedOwner: renderedOwner, renderedVisit: renderedVisit,
                                    segment: .chain, timer: renderedTimer, championship: false)
                    } label: {
                        Label(AppLanguage.localized("Call for Challenge"), systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(renderedOwner == nil || renderedVisit == nil || activeDuelConfig != nil)
                } else {
                    Text(AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!"))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                }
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
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(activeDuelConfig != nil)
            }
            .padding(16)
        }
    }

    @MainActor
    private func rotateRankedHubVisit() {
        rankedHubVisit = rankedHubMounted && rankedHubScenePhase == .active &&
            UIApplication.shared.applicationState == .active ? UUID() : nil
    }

    @MainActor
    private func rankedHubOwner() -> WordGameLaunchOrigin? {
        guard rankedHubMounted, rankedHubVisit != nil, rankedHubScenePhase == .active,
              UIApplication.shared.applicationState == .active,
              let origin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
              origin.owner.kind == .adult else { return nil }
        return origin
    }

    @MainActor
    private func startRanked(renderedOwner: WordGameLaunchOrigin?, renderedVisit: UUID?,
                             segment expectedSegment: DuelsSegment, timer: String, championship: Bool) {
        guard DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: rankedQueueService != nil,
                                                               championship: championship),
              activeDuelConfig == nil, segment == expectedSegment,
              let owner = renderedOwner, let visit = renderedVisit,
              RankedQueueLaunchTicket<WordGameLaunchOrigin>.canIssue(
                owner: owner, observedOwner: rankedHubOwner(), visit: visit, observedVisit: rankedHubVisit)
        else { return }
        let cfg = DuelLaunchConfig(isOnline: false, language: selectedLang,
                                   matchFormat: selectedFormat, timerPolicy: timer,
                                   topicFilter: "", botDifficulty: botDifficulty,
                                   searchForOpponent: true, launchingOwner: owner.owner)
        rankedLaunchTicket = .init(owner: owner, issuerVisit: visit,
                                   configID: cfg.id, championship: championship)
        // This control is retired synchronously before presentation.
        rankedHubVisit = nil
        rotatePrivateCallVisit()
        activeDuelConfig = cfg
    }

    private func startPractice() {
        guard activeDuelConfig == nil else { return }
        rankedLaunchTicket = nil
        rotatePrivateCallVisit()
        activeDuelConfig = DuelLaunchConfig(
            isOnline: false,
            language: selectedLang,
            matchFormat: selectedFormat,
            timerPolicy: selectedTimerPolicy,
            topicFilter: "",
            botDifficulty: botDifficulty
        )
    }

    private var friendChallengeCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Challenge a Friend"), systemImage: "link")
                    .font(.headline)
                Text(AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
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
                    }

                    Text(AppLanguage.localized("Compete in weekly 45-second Word-Chain matches. Top 3 players earn a spot in the Hall of Champions."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)

                    HStack(spacing: 6) {
                        metaBadge(AppLanguage.localized("Weekly Season"))
                        metaBadge("45s / turn")
                        metaBadge(AppLanguage.localized("Top 3 Podium"))
                    }

                    // An unverified historical local marker is not enrollment.
                    // Leave it unchanged until the qualified provider can reconcile it.
                    Text(AppLanguage.localized("Online matches are currently unavailable."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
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

                    switch DuelHubArchivePresentation.resolve(loading: isLoadingChampions,
                                                               confirmed: championsArchiveConfirmed,
                                                               hasResults: !championWeeks.isEmpty) {
                    case .loading:
                        ProgressView()
                    case .unavailable:
                        Text(AppLanguage.localized("Champion results unavailable right now."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.vertical, 6)
                    case .confirmedEmpty:
                        Text(AppLanguage.localized("No archived champion results yet."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.vertical, 6)
                    case .results:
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

    private var activeMatchesSection: some View {
        Text(AppLanguage.localized("Online matches are currently unavailable."))
            .font(.caption)
            .foregroundStyle(AppTheme.textSecondary)
    }

    private var leaguesSection: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(AppLanguage.localized("Leagues"), systemImage: "trophy")
                    .font(.headline)
                // Never query or modify legacy install-scoped league data
                // while the qualified learner/provider boundary is held.
                Text(AppLanguage.localized("Online matches are currently unavailable."))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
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
        guard !isLoadingChampions, let url = URL(string: ChampionsArchiveResponse.endpoint) else { return }
        isLoadingChampions = true
        defer {
            isLoadingChampions = false
            didLoadChampions = true
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.cachePolicy = .reloadRevalidatingCacheData
        guard let (data, response) = try? await HallArchiveTransport.session.data(for: request),
              let http = response as? HTTPURLResponse,
              let decoded = ChampionsArchiveResponse.admit(data, statusCode: http.statusCode, responseURL: http.url),
              decoded.follows(revision: lastChampionRevision, weeks: championWeeks),
              !Task.isCancelled else {
            championsArchiveConfirmed = false
            return
        }
        championWeeks = decoded.sortedWeeks
        lastChampionRevision = decoded.revision
        championsArchiveConfirmed = true
    }


}

// Online queue and offline practice are separate. An expired, uncertain or
// unmounted queue never starts a match or silently creates a replacement.
private struct LiveDuelSearchView: View {
    let practice: DuelLaunchConfig
    let engine: DuelWordEngine
    let launch: RankedQueueLaunchTicket<WordGameLaunchOrigin>?
    let service: (any RankedQueueService)?
    let close: (Bool) -> Void
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var wordGameOrigin
    @Environment(\.scenePhase) private var scenePhase
    @State private var live: DuelLaunchConfig?
    @State private var practicing = false
    @State private var offerPractice = false
    @State private var searchEnded: String?
    @State private var leaving = false
    @State private var queueKey: RankedQueueKey?
    @State private var queueOwner: WordGameLaunchOrigin?
    @State private var recoveryKey: RankedQueueKey?
    @State private var recoveryAttempt: UUID?
    @State private var mountEpoch = UUID()
    @State private var mountActive = false
    @State private var launchRetired = false
    @State private var searchStarted = false

    private var unavailable: String {
        AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let live {
                DuelMatchView(config: live, engine: engine) { close(true) }
                    .id(live.id)
            } else if practicing {
                Text(AppLanguage.localized("Practice with Bot"))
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
                    if offerPractice && launchCurrent() {
                        Text(AppLanguage.localized("You can still play an offline round with a bot."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Button { choosePractice() } label: {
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
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard !Task.isCancelled, launchCurrent(), live == nil, !leaving else { return }
            offerPractice = true
        }
        .task(id: mountActive) {
            guard mountActive, !searchStarted else { return }
            searchStarted = true
            await search()
        }
        .task(id: queueKey) {
            // Independent deadline even if the provider's request has not
            // answered. The dispatch gate will refuse observations at expiry.
            guard let key = queueKey, let owner = queueOwner else { return }
            let remaining = rankedQueueLeases.remaining(key, now: ContinuousClock.now)
            do { try await Task.sleep(for: remaining) } catch { return }
            guard !Task.isCancelled, queueAdmits(owner, key) else { return }
            searchEnded = AppLanguage.localized("Live search ended.")
            offerPractice = true
            if rankedQueueLeases.beginCancel(key) {
                _ = await sendReservedCancel(key, owner: owner)
                finishLocal(key)
            }
        }
        .onAppear { mountActive = true }
        .onChange(of: scenePhase) { _, value in if value != .active { retireQueue() } }
        .onChange(of: settings.activeProfileId) { _, _ in retireQueue() }
        .onChange(of: settings.practiceSessionID) { _, _ in retireQueue() }
        .onChange(of: settings.savedWordActivation) { _, _ in retireQueue() }
        .onChange(of: settings.studyMode) { _, _ in retireQueue() }
        .onChange(of: settings.activeProfile.isChild) { _, _ in retireQueue() }
        .onDisappear { mountActive = false; retireQueue() }
    }

    @MainActor
    private func mountedOwner() -> WordGameLaunchOrigin? {
        guard mountActive, !launchRetired, scenePhase == .active,
              UIApplication.shared.applicationState == .active,
              !settings.activeProfile.isChild, !leaving, live == nil, !practicing,
              let launch, launch.owner.owner.kind == .adult,
              practice.launchingOwner == launch.owner.owner,
              launch.admits(configID: practice.id, currentOwner:
                WordGameLaunchOrigin.capture(settings: settings, context: context, origin: wordGameOrigin))
        else { return nil }
        return launch.owner
    }

    @MainActor
    private func launchCurrent() -> Bool { mountedOwner() != nil }

    @MainActor
    private func queueAdmits(_ owner: WordGameLaunchOrigin, _ key: RankedQueueKey) -> Bool {
        queueKey == key && queueOwner == owner && owner.matches(mountedOwner())
    }

    @MainActor
    private func finishLocal(_ key: RankedQueueKey) {
        guard queueKey == key else { return }
        queueKey = nil
        queueOwner = nil
    }

    @MainActor
    private func retireQueue(revokeLaunch: Bool = true) {
        mountEpoch = UUID()
        if revokeLaunch { launchRetired = true }
        if let recoveryKey {
            rankedQueueLeases.unknown(recoveryKey)
            self.recoveryKey = nil
            recoveryAttempt = nil
        }
        if let key = queueKey {
            rankedQueueLeases.unknown(key)
            finishLocal(key)
        }
        searchEnded = unavailable
        offerPractice = !revokeLaunch && launchCurrent()
    }

    @MainActor
    private func boundedQueueReply(onUnconfirmed: @escaping @MainActor () -> Void,
                                   _ request: @escaping @MainActor (RankedQueueParentCancellation) async -> RankedQueueReply) async -> RankedQueueReply? {
        let race = RankedQueueReplyRace(onUnconfirmed: onUnconfirmed)
        let parent = RankedQueueParentCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.setContinuation(continuation)
                guard parent.admits(), !Task.isCancelled else {
                    parent.cancel()
                    race.resolve(nil)
                    return
                }
                let rpc = Task { @MainActor in
                    guard parent.admits(), !Task.isCancelled else { race.resolve(nil); return }
                    let reply = await request(parent)
                    race.resolve(parent.admits() && !Task.isCancelled ? reply : nil)
                }
                let timer = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    parent.cancel()
                    race.resolve(nil)
                }
                race.setTasks(rpc: rpc, timer: timer)
            }
        } onCancel: {
            // Synchronous parent fence, not just a queued MainActor callback.
            parent.cancel()
            Task { @MainActor in race.resolve(nil) }
        }
    }

    @MainActor
    private func sendReservedCancel(_ key: RankedQueueKey, owner: WordGameLaunchOrigin) async -> Bool {
        let admits = { @MainActor in queueAdmits(owner, key) &&
            rankedQueueLeases.current(key)?.phase == .cancelling }
        guard let service, admits() else { rankedQueueLeases.unknown(key); return false }
        let response = await boundedQueueReply(onUnconfirmed: { rankedQueueLeases.unknown(key) }) { parent in
            let dispatchAdmits = { @MainActor in parent.admits() && !Task.isCancelled && admits() }
            guard dispatchAdmits() else { return .unconfirmed }
            return await service.cancel(key, admits: dispatchAdmits)
        }
        if !Task.isCancelled, admits(), case .cleared(let echoed)? = response,
           rankedQueueLeases.cleared(key, echoed: echoed) { return true }
        rankedQueueLeases.unknown(key)
        return true
    }

    @MainActor
    private func choosePractice() {
        guard offerPractice, !practicing, launchCurrent() else { return }
        let visit = mountEpoch
        if queueKey == nil {
            guard queueOwner == nil else { return }
            if recoveryKey != nil { retireQueue(revokeLaunch: false) }
            guard launchCurrent() else { return }
            practicing = true
            return
        }
        guard let key = queueKey, let owner = queueOwner, queueAdmits(owner, key)
        else { retireQueue(); return }
        if rankedQueueLeases.current(key)?.phase == .cancelling {
            // A second explicit current action may leave the conditional
            // cancellation unknown and enter local practice.
            retireQueue(revokeLaunch: false)
            guard launchCurrent() else { return }
            practicing = true
            return
        }
        // Reserve cancellation in the action callback, before Task scheduling.
        guard rankedQueueLeases.beginCancel(key) else { retireQueue(); return }
        Task {
            _ = await sendReservedCancel(key, owner: owner)
            guard !Task.isCancelled, mountEpoch == visit, queueAdmits(owner, key) else { return }
            finishLocal(key)
            guard launchCurrent() else { return }
            practicing = true
        }
    }

    @MainActor
    private func leave() {
        guard !leaving else { return }
        guard let key = queueKey, let owner = queueOwner, queueAdmits(owner, key),
              rankedQueueLeases.beginCancel(key) else {
            retireQueue()
            leaving = true
            close(false)
            return
        }
        // The exact cancelling phase is now reserved synchronously; a queued
        // match cannot win between the tap and this asynchronous cleanup.
        Task {
            _ = await sendReservedCancel(key, owner: owner)
            guard !leaving else { return }
            if queueKey == key {
                if rankedQueueLeases.current(key) != nil { rankedQueueLeases.unknown(key) }
                finishLocal(key)
            }
            leaving = true
            close(false)
        }
    }

    @MainActor
    private func search() async {
        guard !Task.isCancelled, let service, let launch, let owner = mountedOwner(),
              searchEnded == nil else {
            searchEnded = unavailable
            offerPractice = launchCurrent()
            return
        }
        // This task is mounted only after the user presses the search action.
        // Exact recovery is a single explicit request; never auto-enqueue.
        if let recovery = rankedQueueLeases.beginRecovery(owner: owner) {
            recoveryKey = recovery
            let attempt = UUID()
            recoveryAttempt = attempt
            let visit = mountEpoch
            let ownsAttempt = { @MainActor in recoveryKey == recovery && recoveryAttempt == attempt }
            let admits = { @MainActor in ownsAttempt() && mountEpoch == visit &&
                owner.matches(mountedOwner()) && searchEnded == nil &&
                rankedQueueLeases.current(recovery)?.phase == .recovering }
            let result = await boundedQueueReply(onUnconfirmed: {
                if ownsAttempt() { rankedQueueLeases.unknown(recovery) }
            }) { parent in
                let dispatchAdmits = { @MainActor in parent.admits() && !Task.isCancelled && admits() }
                guard dispatchAdmits() else { return .unconfirmed }
                return await service.recover(recovery, admits: dispatchAdmits)
            }
            if ownsAttempt() {
                if Task.isCancelled || !admits() {
                    rankedQueueLeases.unknown(recovery)
                } else if case .cleared(let echoed)? = result,
                          rankedQueueLeases.cleared(recovery, echoed: echoed) {
                    // A later explicit search may create a new generation.
                } else {
                    rankedQueueLeases.unknown(recovery)
                }
                recoveryKey = nil
                recoveryAttempt = nil
                searchEnded = unavailable
                offerPractice = launchCurrent()
            }
            return
        }
        let key = RankedQueueKey(generation: UUID(), language: practice.language,
                                 timerPolicy: practice.timerPolicy, matchFormat: practice.matchFormat,
                                 topicFilter: practice.topicFilter, championship: launch.championship)
        let start = ContinuousClock.now
        let visit = mountEpoch
        guard rankedQueueLeases.begin(key, owner: owner, now: start) else {
            searchEnded = unavailable
            offerPractice = true
            return
        }
        queueKey = key
        queueOwner = owner
        let admits = { @MainActor in mountEpoch == visit && queueAdmits(owner, key) }
        let enqueueAdmits = { @MainActor in
            !Task.isCancelled && admits() && rankedQueueLeases.current(key)?.phase == .starting &&
                rankedQueueLeases.remaining(key, now: ContinuousClock.now) > .zero
        }
        let observeAdmits = { @MainActor in
            !Task.isCancelled && admits() && rankedQueueLeases.canObserve(key, now: ContinuousClock.now)
        }
        defer {
            if let phase = rankedQueueLeases.current(key)?.phase, phase == .starting || phase == .waiting {
                rankedQueueLeases.unknown(key)
            }
            if rankedQueueLeases.current(key)?.phase != .cancelling { finishLocal(key) }
        }
        var result = await service.enqueue(key, admits: enqueueAdmits)
        searchLoop: while !Task.isCancelled, admits(),
              let phase = rankedQueueLeases.current(key)?.phase, phase == .starting || phase == .waiting {
            let now = ContinuousClock.now
            switch result {
            case .matched(let echoed, let match):
                if key.matches(match), admits(), rankedQueueLeases.matched(key, echoed: echoed, now: now) {
                    finishLocal(key)
                    join(match, original: owner, visit: visit)
                    return
                }
                break searchLoop
            case .cleared(let echoed):
                if rankedQueueLeases.cleared(key, echoed: echoed) {
                    searchEnded = AppLanguage.localized("Live search ended.")
                    offerPractice = true
                    return
                }
                break searchLoop
            case .waiting(let echoed):
                guard rankedQueueLeases.waiting(key, echoed: echoed, now: now) else { break searchLoop }
            case .unconfirmed:
                break searchLoop
            }
            let remaining = rankedQueueLeases.remaining(key, now: now)
            guard remaining > .zero else { break }
            do { try await Task.sleep(for: min(.seconds(2), remaining)) } catch { return }
            guard !Task.isCancelled, observeAdmits() else { break }
            result = await service.observe(key, admits: observeAdmits)
        }
        guard !Task.isCancelled, admits() else { return }
        if rankedQueueLeases.beginCancel(key) {
            searchEnded = unavailable
            offerPractice = true
            _ = await sendReservedCancel(key, owner: owner)
            finishLocal(key)
        }
    }

    @MainActor
    private func join(_ match: SupabaseSyncClient.RemoteDuelMatch,
                      original: WordGameLaunchOrigin, visit: UUID) {
        guard !Task.isCancelled, mountEpoch == visit, original.matches(mountedOwner()),
              launch?.owner == original, practice.launchingOwner == original.owner else { return }
        live = DuelLaunchConfig(isOnline: true, language: match.language,
            matchFormat: match.matchFormat, timerPolicy: match.timerPolicy,
            topicFilter: match.topicFilter, initialMatch: match, launchingOwner: original.owner)
    }
}
