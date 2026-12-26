import SwiftData
import SwiftUI
import UIKit
import Foundation

extension BotDifficulty {
    var opponentLabel: String { "\(AppLanguage.localized("Bot")) · \(name)" }
    var practiceTitle: String { AppLanguage.localized("Practice with bot \(name)") }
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

    /// Unknown/cancelling/recovering generations are not an idle lobby.
    var hasOutstandingLease: Bool { retained != nil }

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

struct HallArchiveBodyBudget {
    private(set) var data = Data()

    static func admits(statusCode: Int, responseURL: URL?, expectedLength: Int64) -> Bool {
        (200...299).contains(statusCode) &&
            responseURL?.absoluteString.utf8.elementsEqual(ChampionsArchiveResponse.endpoint.utf8) == true &&
            (expectedLength == -1 || (expectedLength >= 0 && expectedLength <= Int64(ChampionsArchiveResponse.maxBytes)))
    }

    mutating func append(_ byte: UInt8) -> Bool {
        guard data.count < ChampionsArchiveResponse.maxBytes else { return false }
        data.append(byte)
        return true
    }
}

private enum HallArchiveTransport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: HallArchiveNoRedirectDelegate(), delegateQueue: nil)
    }()

    @MainActor
    static func fetch(_ request: URLRequest, isCurrent: () -> Bool) async -> (Data, HTTPURLResponse)? {
        guard !Task.isCancelled, isCurrent(),
              request.url?.absoluteString.utf8.elementsEqual(ChampionsArchiveResponse.endpoint.utf8) == true else { return nil }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            var finished = false
            defer { if !finished { bytes.task.cancel() } }
            guard !Task.isCancelled, isCurrent(), let http = response as? HTTPURLResponse,
                  HallArchiveBodyBudget.admits(statusCode: http.statusCode, responseURL: http.url,
                                               expectedLength: http.expectedContentLength) else { return nil }
            var body = HallArchiveBodyBudget()
            for try await byte in bytes {
                guard !Task.isCancelled, (body.data.count % 256 != 0 || isCurrent()), body.append(byte) else { return nil }
            }
            guard !Task.isCancelled, isCurrent() else { return nil }
            finished = true
            return (body.data, http)
        } catch { return nil }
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

/// Separate ad eligibility from online availability. A missing provider is
/// not permission to show ads during a pending/unknown challenge.
enum DuelLobbyIdleAdmission {
    static func allows(hasCurrentAdultMount: Bool, hasActiveCover: Bool,
                       hasOutstandingRankedLease: Bool, hasIncomingInvitation: Bool,
                       privateCallIdle: Bool, privateCallBusy: Bool,
                       hasPendingLegacyInvite: Bool, hasAlert: Bool) -> Bool {
        hasCurrentAdultMount && !hasActiveCover && !hasOutstandingRankedLease &&
            !hasIncomingInvitation && privateCallIdle && !privateCallBusy &&
            !hasPendingLegacyInvite && !hasAlert
    }
}

struct DuelsHubView: View {
    var onOpenYou: () -> Void = {}
    @Binding var pendingInviteCode: String
    private let rankedQueueService: (any RankedQueueService)?
    @State private var rankedLaunchTicket: RankedQueueLaunchTicket<WordGameLaunchOrigin>?
    @State private var rankedHubVisit: UUID?
    @State private var onlineProfile: String?
    @State private var rankedHubMounted = false
    @State private var localPracticeHubVisible = false
    @State private var localPracticeVisit: LocalDuelPracticeVisit?
    @Environment(\.scenePhase) private var rankedHubScenePhase

    @Environment(SettingsStore.self) private var settings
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
    @State private var selectedTimerPolicy = "chess_30s"
     @State private var isPreparingOnline = false
    @State private var friendInvite: OnlineFriendInvite?
    @State private var joinCodeInput = ""
    @State private var isFriendBusy = false

    @State private var activeDuelConfig: DuelLaunchConfig?
    @State private var statusMessage: String?
    @State private var championWeeks: [ChampionWeek] = []
    @State private var isLoadingChampions = false
    @State private var didLoadChampions = false
    @State private var championsArchiveConfirmed = false
    @State private var lastChampionRevision: Int64?
    @State private var championsLoadAttempt: UUID?
    @State private var lastChampionFetch: ContinuousClock.Instant?

    private let turnLengthChoices: [(policy: String, label: String)] = [
        ("chess_30s", "30 seconds per player"),
    ]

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
            ScrollView {
                VStack(spacing: 12) {
                    Button {
                        onlineProfile = settings.activeProfileId
                    } label: {
                        Label("Online Duels · Quick Match or Code", systemImage: "globe")
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(DuelWordEngine.shared == nil || activeDuelConfig != nil)
                    practiceBotCard
                    if !settings.activeProfile.isChild {
                        if privateCallService != nil || privateCallIncoming != nil {
                            PrivateCallSection(hubEpoch: privateCallEpoch, hubCurrent: { expected in
                                expected == privateCallEpoch &&
                                    !settings.activeProfile.isChild && activeDuelConfig == nil
                            }, controller: privateCallController)
                        }

                        if rankedHubOwner() != nil {
                            hallOfChampionsCard
                            championsArchiveCard
                        }

                        // This is the sole banner on Duels. Recheck the *live*
                        // Hub and exact private/ranked states before SDK dispatch;
                        // never treat a hidden/uncertain match as idle.
                        if mayMountLobbyBanner {
                            InlineBannerAd(placement: .duelsLobby, admitted: { mayMountLobbyBanner })
                                .padding(.vertical, 24)
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .refreshable { await loadChampions() }
            .task(id: isIdleLobby ? rankedHubVisit : nil) {
                if championsRefreshDue, isIdleLobby { await loadChampions() }
            }
            .navigationTitle(AppLanguage.localized("Duels"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HeaderProfileActions(onOpenYou: {
                        localPracticeVisit = nil
                        rotatePrivateCallVisit(); rankedHubVisit = nil; onOpenYou()
                    })
                }
            }
            .fullScreenCover(isPresented: Binding(get: { onlineProfile != nil }, set: {
                if !$0 { onlineProfile = nil }
            })) {
                if let profile = onlineProfile, let engine = DuelWordEngine.shared {
                    CasualDuelView(profile: profile, engine: engine)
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
            .onAppear {
                rankedHubMounted = true; rotateRankedHubVisit()
                localPracticeHubVisible = true
                resumeLocalPracticeVisit()
            }
            .onDisappear {
                rankedHubMounted = false
                rotateRankedHubVisit()
                rotatePrivateCallVisit()
                localPracticeHubVisible = false
                localPracticeVisit = nil
            }
            .onChange(of: rankedHubScenePhase) { _, phase in
                rotateRankedHubVisit()
                if phase == .active { resumeLocalPracticeVisit() }
                else { localPracticeVisit = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                localPracticeVisit = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                resumeLocalPracticeVisit()
            }
            .onChange(of: activeDuelConfig?.id) { _, cover in
                if cover == nil { resumeLocalPracticeVisit() }
                else { localPracticeVisit = nil }
            }
            .onChange(of: observedLocalPracticeOwner()) { _, _ in
                localPracticeVisit = nil
                resumeLocalPracticeVisit()
            }
            .onChange(of: settings.activeProfileId) { _, _ in
                onlineProfile = nil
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
                if activeDuelConfig?.searchForOpponent == true {
                    activeDuelConfig = nil
                    rankedLaunchTicket = nil
                }
            }
            .task(id: activeDuelConfig == nil ? pendingInviteCode : "") {
                handlePendingLegacyInvite()
            }
            .modifier(DuelsHubAlertsModifier(statusMessage: $statusMessage))
        }
    }

    @MainActor
    private func handlePendingLegacyInvite() {
        guard activeDuelConfig == nil, !settings.activeProfile.isChild else { return }
        let code = pendingInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        pendingInviteCode = ""
        joinCodeInput = code
    }

    private struct DuelsHubAlertsModifier: ViewModifier {
    @Binding var statusMessage: String?

    func body(content: Content) -> some View {
        content
            .alert("Duels", isPresented: Binding(get: { statusMessage != nil }, set: { if !$0 { statusMessage = nil } })) {
                Button("OK", role: .cancel) { statusMessage = nil }
            } message: {
                Text(statusMessage ?? "")
            }
    }
}

/// A compact timing selector inside the action card preserves the approved
    /// choices without a separate explanatory panel.
    private var duelLengthMenu: some View {
        Picker(AppLanguage.localized("Duel Length"), selection: $selectedTimerPolicy) {
            ForEach(turnLengthChoices, id: \.policy) { choice in
                Text(AppLanguage.localized(String.LocalizationValue(choice.label))).tag(choice.policy)
            }
        }
        .pickerStyle(.menu)
        .disabled(activeDuelConfig != nil)
    }

    @MainActor
    private var isIdleLobby: Bool {
        DuelLobbyIdleAdmission.allows(
            hasCurrentAdultMount: rankedHubOwner() != nil,
            hasActiveCover: activeDuelConfig != nil,
            hasOutstandingRankedLease: rankedQueueLeases.hasOutstandingLease,
            hasIncomingInvitation: privateCallIncoming != nil,
            privateCallIdle: privateCallController.stage == .idle || privateCallController.stage == .closed,
            privateCallBusy: privateCallController.busy,
            hasPendingLegacyInvite: !pendingInviteCode.isEmpty,
            hasAlert: statusMessage != nil
        )
    }

    @MainActor
    private var mayMountLobbyBanner: Bool {
        onlineProfile == nil && isIdleLobby && didLoadChampions && !isLoadingChampions
    }

    @MainActor
    private func runAfterVerifiedPilot(_ action: @escaping () -> Void) {
        guard FirebaseOnlinePilotRuntime.hasVerifiedProvider else {
            statusMessage = AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
            return
        }
        action()
    }

    @MainActor
    private func prepareOnlineAndStartRanked(renderedOwner: WordGameLaunchOrigin?, renderedVisit: UUID?) {
        guard FirebaseOnlinePilotRuntime.hasVerifiedProvider, !isPreparingOnline else { return }
        isPreparingOnline = true
        Task { @MainActor in
            defer { isPreparingOnline = false }
            guard await FirebaseOnlineIdentityManager.shared.ensureReadyForOnline(
                settings: settings, appLang: settings.appLanguage.rawValue
            ) != nil else {
                statusMessage = FirebaseOnlineIdentityManager.shared.lastError
                    ?? AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
                return
            }
            FirebaseRankedQueueProvider.shared.setInstallId(settings.installId)
            let ownerNow = rankedHubOwner() ?? renderedOwner
            let visitNow = rankedHubVisit ?? renderedVisit
            startRanked(renderedOwner: ownerNow, renderedVisit: visitNow,
                        timer: "chess_30s", championship: false)
        }
    }

    private var callForChallengeCard: some View {
        let renderedOwner = rankedHubOwner()
        let renderedVisit = rankedHubVisit
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(AppLanguage.localized("Quick Match · EN · 30s per player"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                Button {
                    runAfterVerifiedPilot {
                        prepareOnlineAndStartRanked(renderedOwner: renderedOwner, renderedVisit: renderedVisit)
                    }
                } label: {
                    if isPreparingOnline {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Label(AppLanguage.localized("Call for Challenge"), systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(!FirebaseOnlinePilotRuntime.hasVerifiedProvider || isPreparingOnline || renderedOwner == nil || renderedVisit == nil || activeDuelConfig != nil ||
                          !DuelHubOnlineAvailability.permitsRankedSearch(
                            hasQueueService: rankedQueueService != nil, championship: false))
                if !FirebaseOnlinePilotRuntime.hasVerifiedProvider || rankedQueueService == nil {
                    Text(AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .padding(16)
        }
    }

    private var practiceBotCard: some View {
        let renderedOwner = localPracticeOwner()
        let renderedVisit = localPracticeVisit?.id
        return AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Picker(AppLanguage.localized("Bot"), selection: $botDifficulty) {
                    ForEach(BotDifficulty.allCases) { diff in
                        Text("\(diff.opponentLabel) · \(diff.label)").tag(diff)
                    }
                }
                .pickerStyle(.menu)
                Text(AppLanguage.localized("30 seconds per player"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Button(action: { startPractice(renderedOwner: renderedOwner, renderedVisit: renderedVisit) }) {
                    Label(botDifficulty.practiceTitle, systemImage: "cpu")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .disabled(activeDuelConfig != nil || renderedOwner == nil || renderedVisit == nil)
                if renderedOwner == nil || renderedVisit == nil {
                    Text(AppLanguage.localized("Match state could not be confirmed."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .padding(16)
        }
    }

    @MainActor
    private func rotateRankedHubVisit() {
        // Retire any pending public archive response along with the visit.
        championsLoadAttempt = nil
        isLoadingChampions = false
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
                             timer: String, championship: Bool) {
        guard FirebaseOnlinePilotRuntime.hasVerifiedProvider,
              DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: rankedQueueService != nil,
                                                               championship: championship),
              activeDuelConfig == nil,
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

    @MainActor
    private func observedLocalPracticeOwner() -> WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: wordGameOrigin)
    }

    @MainActor
    private var localPracticeForeground: Bool {
        localPracticeHubVisible && rankedHubScenePhase == .active &&
            UIApplication.shared.applicationState == .active && activeDuelConfig == nil
    }

    @MainActor
    private func resumeLocalPracticeVisit() {
        guard localPracticeForeground, let owner = observedLocalPracticeOwner() else {
            localPracticeVisit = nil
            return
        }
        if localPracticeVisit?.admits(observedOwner: owner) != true {
            localPracticeVisit = .init(owner: owner)
        }
    }

    @MainActor
    private func localPracticeOwner() -> WordGameMountedOwner? {
        guard localPracticeForeground, let visit = localPracticeVisit,
              visit.admits(observedOwner: observedLocalPracticeOwner()) else { return nil }
        return visit.owner
    }

    @MainActor
    private func startPractice(renderedOwner: WordGameMountedOwner?, renderedVisit: UUID?) {
        guard activeDuelConfig == nil, let owner = renderedOwner,
              LocalDuelOwnerAdmission.canIssue(renderedOwner: owner, observedOwner: localPracticeOwner(),
                  renderedVisit: renderedVisit, observedVisit: localPracticeVisit?.id) else { return }
        localPracticeVisit = nil
        rankedLaunchTicket = nil
        rotatePrivateCallVisit()
        activeDuelConfig = DuelLaunchConfig(
            isOnline: false,
            language: selectedLang,
            matchFormat: selectedFormat,
            timerPolicy: selectedTimerPolicy,
            topicFilter: "",
            botDifficulty: botDifficulty,
            launchingOwner: owner
        )
    }

    private var friendChallengeCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                if !FirebaseOnlinePilotRuntime.hasVerifiedProvider {
                    Label(AppLanguage.localized("Challenge a Friend"), systemImage: "link")
                        .foregroundStyle(AppTheme.textSecondary)
                    Text(AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!"))
                        .font(.caption).foregroundStyle(AppTheme.textSecondary)
                } else if let invite = friendInvite {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Share this code with your friend:"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Text(invite.code)
                            .font(.title2.monospaced().weight(.bold))
                            .tracking(4)
                        HStack(spacing: 8) {
                            ShareLink(item: "Join my Jahon duel with code: \(invite.code)") {
                                Label(AppLanguage.localized("Share"), systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            Button(AppLanguage.localized("Cancel")) {
                                let code = invite.code
                                friendInvite = nil
                                Task { await FirebaseRankedQueueProvider.shared.cancelFriendInvite(code: code) }
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    }
                    .task(id: invite.code) {
                        while FirebaseOnlinePilotRuntime.hasVerifiedProvider && !Task.isCancelled && friendInvite?.code == invite.code {
                            try? await Task.sleep(for: .milliseconds(1500))
                            guard !Task.isCancelled && friendInvite?.code == invite.code else { break }
                            let res = await FirebaseRankedQueueProvider.shared.pollFriendInvite(code: invite.code)
                            if res.status == "matched", let match = res.match, let owner = rankedHubOwner() {
                                friendInvite = nil
                                rotatePrivateCallVisit()
                                activeDuelConfig = DuelLaunchConfig(
                                    isOnline: true, language: match.language,
                                    matchFormat: match.matchFormat, timerPolicy: match.timerPolicy,
                                    topicFilter: match.topicFilter, initialMatch: match,
                                    launchingOwner: owner.owner
                                )
                                break
                            } else if res.status == "expired" || res.status == "cancelled" {
                                friendInvite = nil
                                break
                            }
                        }
                    }
                } else {
                    Button {
                        runAfterVerifiedPilot { createFriendDuel() }
                    } label: {
                        Label(AppLanguage.localized("Challenge a Friend"), systemImage: "link")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(isFriendBusy || activeDuelConfig != nil)

                    HStack(spacing: 8) {
                        TextField(AppLanguage.localized("6-letter code"), text: $joinCodeInput)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .frame(minHeight: 40)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))
                        Button(AppLanguage.localized("Join")) {
                            runAfterVerifiedPilot { joinFriendDuel() }
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(isFriendBusy || joinCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 6 || activeDuelConfig != nil)
                    }
                }
            }
            .padding(16)
        }
    }

    @MainActor
    private func createFriendDuel() {
        guard FirebaseOnlinePilotRuntime.hasVerifiedProvider, !isFriendBusy else { return }
        isFriendBusy = true
        Task { @MainActor in
            defer { isFriendBusy = false }
            guard await FirebaseOnlineIdentityManager.shared.ensureReadyForOnline(
                settings: settings, appLang: settings.appLanguage.rawValue
            ) != nil else {
                statusMessage = FirebaseOnlineIdentityManager.shared.lastError
                    ?? AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
                return
            }
            if let invite = await FirebaseRankedQueueProvider.shared.createFriendInvite(
                installId: settings.installId, format: selectedFormat
            ) {
                friendInvite = invite
            } else {
                statusMessage = AppLanguage.localized("Could not create invite code right now.")
            }
        }
    }

    @MainActor
    private func joinFriendDuel() {
        let code = joinCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard FirebaseOnlinePilotRuntime.hasVerifiedProvider, code.count >= 6, !isFriendBusy else { return }
        isFriendBusy = true
        Task { @MainActor in
            defer { isFriendBusy = false }
            guard await FirebaseOnlineIdentityManager.shared.ensureReadyForOnline(
                settings: settings, appLang: settings.appLanguage.rawValue
            ) != nil else {
                statusMessage = FirebaseOnlineIdentityManager.shared.lastError
                    ?? AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
                return
            }
            let result = await FirebaseRankedQueueProvider.shared.joinFriendInvite(
                installId: settings.installId, code: code
            )
            if let match = result.match, let owner = rankedHubOwner() {
                joinCodeInput = ""
                rotatePrivateCallVisit()
                activeDuelConfig = DuelLaunchConfig(
                    isOnline: true, language: match.language,
                    matchFormat: match.matchFormat, timerPolicy: match.timerPolicy,
                    topicFilter: match.topicFilter, initialMatch: match,
                    launchingOwner: owner.owner
                )
            } else {
                statusMessage = result.error ?? AppLanguage.localized("Could not join invite right now.")
            }
        }
    }

    private var championsArchiveCard: some View {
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
                    .disabled(isLoadingChampions || !isIdleLobby)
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
                    // Latest confirmed week in this compact lobby; the Hall
                    // link above opens the full public archive.
                    ForEach(Array(championWeeks.prefix(1))) { entry in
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
    }

    @ViewBuilder
    private var hallOfChampionsCard: some View {
        // Do not expose the external action on a missing/fallback or child profile.
        if let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: wordGameOrigin),
           renderedOrigin.owner.kind == .adult {
            let renderedMount = hallMount
            AppCard {
                Button {
                    guard isIdleLobby,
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
                .disabled(renderedMount == nil || !isIdleLobby)
                .padding(12)
            }
            .onAppear { hallMount = UUID() }
            .onDisappear { hallMount = nil }
        }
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

    private var championsRefreshDue: Bool {
        guard let lastChampionFetch else { return true }
        return lastChampionFetch.duration(to: ContinuousClock.now) >= .seconds(600)
    }

    @MainActor
    private func archiveAdmits(_ owner: WordGameLaunchOrigin, visit: UUID) -> Bool {
        isIdleLobby && rankedHubVisit == visit && owner.matches(rankedHubOwner())
    }

    @MainActor
    private func loadChampions() async {
        guard !isLoadingChampions, !Task.isCancelled,
              let owner = rankedHubOwner(), let visit = rankedHubVisit,
              archiveAdmits(owner, visit: visit),
              let url = URL(string: ChampionsArchiveResponse.endpoint) else { return }
        let attempt = UUID()
        championsLoadAttempt = attempt
        isLoadingChampions = true
        defer {
            if championsLoadAttempt == attempt {
                championsLoadAttempt = nil
                isLoadingChampions = false
            }
        }
        // Public CDN data only, no authenticated Firestore request or
        // learner identifiers. Respect Hosting's cache headers.
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.cachePolicy = .useProtocolCachePolicy
        let result = await HallArchiveTransport.fetch(request) {
            archiveAdmits(owner, visit: visit) && championsLoadAttempt == attempt
        }
        guard !Task.isCancelled, championsLoadAttempt == attempt,
              archiveAdmits(owner, visit: visit) else { return }
        didLoadChampions = true
        lastChampionFetch = ContinuousClock.now
        guard let (data, http) = result,
              let decoded = ChampionsArchiveResponse.admit(data, statusCode: http.statusCode, responseURL: http.url),
              decoded.follows(revision: lastChampionRevision, weeks: championWeeks) else {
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
    @State private var activeReservation: OnlineReservationState?
    @State private var readyBusy = false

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
                    if let res = activeReservation {
                        Text(AppLanguage.localized("Opponent found!"))
                            .font(.title3.weight(.bold))
                        Text(res.opponentAlias)
                            .font(.headline)
                            .foregroundStyle(AppTheme.accent)
                        if res.yourReady {
                            ProgressView()
                            Text(AppLanguage.localized("Waiting for opponent to tap Ready…"))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        } else {
                            HStack(spacing: 12) {
                                Button(AppLanguage.localized("Ready")) {
                                    tapReservationReady()
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .disabled(readyBusy)

                                Button(AppLanguage.localized("Decline")) {
                                    tapReservationDecline()
                                }
                                .buttonStyle(.adaptiveBordered)
                                .disabled(readyBusy)
                            }
                        }
                    } else if let searchEnded {
                        Text(searchEnded).font(.headline)
                    } else {
                        ProgressView()
                        Text("We are looking for opponent.")
                            .font(.headline)
                    }
                    if offerPractice && activeReservation == nil && launchCurrent() {
                        Text(AppLanguage.localized("You can still play an offline round with a bot."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        Button { choosePractice() } label: {
                            Label(practice.botDifficulty.practiceTitle, systemImage: "cpu")
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                    if activeReservation == nil {
                        Button("Cancel", action: leave).buttonStyle(.adaptiveBordered)
                    }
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
                if let fb = service as? FirebaseRankedQueueProvider {
                    activeReservation = fb.reservation(for: key)
                }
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
    private func tapReservationReady() {
        guard !readyBusy, let key = queueKey, let owner = queueOwner,
              let fb = service as? FirebaseRankedQueueProvider else { return }
        readyBusy = true
        let visit = mountEpoch
        Task { @MainActor in
            defer { readyBusy = false }
            let reply = await fb.sendReady(key)
            activeReservation = fb.reservation(for: key)
            if case .matched(let echoed, let match) = reply,
               rankedQueueLeases.matched(key, echoed: echoed, now: ContinuousClock.now) {
                activeReservation = nil
                finishLocal(key)
                join(match, original: owner, visit: visit)
            } else if case .cleared = reply {
                activeReservation = nil
                finishLocal(key)
                searchEnded = AppLanguage.localized("Opponent declined.")
                offerPractice = launchCurrent()
            }
        }
    }

    @MainActor
    private func tapReservationDecline() {
        guard !readyBusy, let key = queueKey,
              let fb = service as? FirebaseRankedQueueProvider else { return }
        readyBusy = true
        Task { @MainActor in
            defer { readyBusy = false }
            _ = await fb.sendDecline(key)
            activeReservation = nil
            finishLocal(key)
            leaving = true
            close(false)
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
