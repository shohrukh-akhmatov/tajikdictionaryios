import Foundation
import Observation
import SwiftUI

private struct PrivateMatchServiceKey: EnvironmentKey {
    static let defaultValue: PrivateMatchWireService? = nil
}

extension EnvironmentValues {
    /// Only a future verified authenticated provider can inject this service.
    /// The current production tree leaves it nil.
    var privateMatchService: PrivateMatchWireService? {
        get { self[PrivateMatchServiceKey.self] }
        set { self[PrivateMatchServiceKey.self] = newValue }
    }
}

/// ID-only word resolution seam for private matches.
/// Raw typed text never leaves this boundary and is never transmitted or rendered.
struct PrivateMatchResolvedWord: Equatable, Sendable {
    let wordId: String
    let displayWord: String
    let startLetter: String
    let nextLetter: String
}

protocol PrivateMatchWordResolver: Sendable {
    func resolveSubmission(rawInput: String, requiredLetter: String, usedWordIds: Set<String>) -> PrivateMatchResolvedWord?
    func displayWord(for wordId: String, requiredLetter: String?) -> String?
}

struct DuelWordEnginePrivateMatchResolver: PrivateMatchWordResolver {
    private let engine: DuelWordEngine

    init(engine: DuelWordEngine) {
        self.engine = engine
    }

    func resolveSubmission(rawInput: String, requiredLetter: String, usedWordIds: Set<String>) -> PrivateMatchResolvedWord? {
        let usedInts = Set(usedWordIds.compactMap(Int64.init))
        let result = engine.validateLocalMove(
            lang: "en",
            rawInput: rawInput,
            requiredLetter: requiredLetter,
            usedLemmaIds: usedInts,
            minLength: 2,
            topicFilter: ""
        )
        guard case .accepted(_, let displayWord, let lemmaEntryId, let nextLetter, _, _, _, _) = result else {
            return nil
        }
        let idString = String(lemmaEntryId)
        guard PrivateCallWire.validID(idString),
              !usedWordIds.contains(idString),
              PrivateMatchWire.validUpperLetter(nextLetter.uppercased()),
              PrivateMatchWire.validUpperLetter(requiredLetter.uppercased()) else {
            return nil
        }
        return .init(
            wordId: idString,
            displayWord: displayWord,
            startLetter: requiredLetter.uppercased(),
            nextLetter: nextLetter.uppercased()
        )
    }

    func displayWord(for wordId: String, requiredLetter: String?) -> String? {
        guard let numericID = Int64(wordId),
              let entry = engine.entry(lang: "en", id: numericID) else {
            return nil
        }
        if let requiredLetter, entry.start.uppercased() != requiredLetter.uppercased() {
            return nil
        }
        return entry.display
    }
}

struct PrivateMatchDisplayEvent: Identifiable, Equatable, Sendable {
    let expectedTurn: Int64
    let wordId: String
    let moverSlot: String
    let nextLetter: String
    /// Resolved strictly through `PrivateMatchWordResolver`; `nil` if unmapped.
    /// Raw `wordId` or rejected typed text is never substituted as display text.
    let displayWord: String?

    var id: Int64 { expectedTurn }
}

enum PrivateMatchNotice: Equatable, Sendable {
    case invalidLocalWord
    case rejected(PrivateMatchRejectReason)
    case moveAccepted
    case unconfirmed
    case unavailable
    case matchSettled

    var localizationKey: String.LocalizationValue {
        switch self {
        case .invalidLocalWord: return "Word is not eligible for this turn."
        case .moveAccepted: return "Move accepted."
        case .unconfirmed: return "Match state could not be confirmed."
        case .unavailable: return "Private match is unavailable."
        case .matchSettled: return "Match finished."
        case .rejected(let reason):
            switch reason {
            case .operationConflict: return "Move could not be confirmed. Check the previous move."
            case .notCurrentTurn: return "It is not your turn."
            case .turnClosed: return "This turn is already closed."
            case .lexiconVersion: return "Word list version mismatch."
            case .wordNotPublished: return "Word is not in the approved list."
            case .wordNotEligible: return "Word is not eligible for this turn."
            case .notTimedOut: return "Turn timer has not expired yet."
            }
        }
    }
}

/// Authority-free live private match controller driven strictly by fresh
/// participant-gated `currentMatch`, `submitMove`/`lookupMoveReceipt`, and
/// `settleTimeout`/`lookupTimeoutReceipt` responses.
/// No client clock from reservation, no rating/rewards, no bot fallback,
/// and raw typed/rejected text is never stored or transmitted.
@MainActor
@Observable
final class PrivateMatchController {
    let matchId: String
    let generation: Int64
    let slot: String
    let lexiconVersion: String
    private let resolver: PrivateMatchWordResolver

    private(set) var revision = UUID()
    private(set) var busy = false
    private(set) var retired = false
    private(set) var hasSyncedSnapshot = false
    private(set) var currentSlot: String?
    private(set) var turn: Int64 = 0
    private(set) var cursor: Int64 = 0
    private(set) var requiredLetter: String?
    private(set) var serverDeadlineMs: Int64?
    private(set) var serverObservedAtMs: Int64?
    private(set) var snapshotReceivedAt: ContinuousClock.Instant?
    private(set) var events: [PrivateMatchDisplayEvent] = []
    private(set) var usedWordIds: Set<String> = []
    private(set) var pendingMove: PrivateMatchMoveRequest?
    private(set) var pendingTimeout: PrivateMatchTimeoutRequest?
    private(set) var settlement: PrivateMatchSettlement?
    private(set) var notice: PrivateMatchNotice?

    private var boundServiceID: ObjectIdentifier?
    private var operation: UUID?

    init?(matchId: String, generation: Int64, slot: String, lexiconVersion: String,
          resolver: PrivateMatchWordResolver) {
        guard PrivateCallWire.validID(matchId),
              PrivateCallWire.validUInt(generation),
              PrivateMatchWire.validSlot(slot),
              PrivateCallWire.validID(lexiconVersion) else { return nil }
        self.matchId = matchId
        self.generation = generation
        self.slot = slot
        self.lexiconVersion = lexiconVersion
        self.resolver = resolver
    }

    var isMyTurn: Bool {
        hasSyncedSnapshot && settlement == nil && currentSlot == slot && cursor == turn && !retired
    }

    var isSettled: Bool { settlement != nil }

    func retire() {
        retired = true
        operation = nil
        busy = false
        revision = UUID()
    }

    private func serviceMatches(_ service: PrivateMatchWireService) -> Bool {
        let id = ObjectIdentifier(service)
        if let boundServiceID {
            return boundServiceID == id
        }
        boundServiceID = id
        return true
    }

    private func begin(_ rendered: UUID, service: PrivateMatchWireService, current: () -> Bool) -> UUID? {
        guard !retired, !busy, revision == rendered, current() else { return nil }
        guard serviceMatches(service) else {
            retire()
            return nil
        }
        let ticket = UUID()
        operation = ticket
        revision = UUID()
        busy = true
        return ticket
    }

    private func eligible(_ ticket: UUID, current: () -> Bool) -> Bool {
        !retired && operation == ticket && !Task.isCancelled && current()
    }

    private func finish(_ ticket: UUID) {
        guard operation == ticket else { return }
        operation = nil
        busy = false
        revision = UUID()
    }

    /// Monotonic server-time estimate derived solely from the most recent fresh
    /// `currentMatch` snapshot. Never uses device wall clock or reservation time.
    func estimatedServerNowMs(at instant: ContinuousClock.Instant = ContinuousClock.now) -> Int64? {
        guard let observed = serverObservedAtMs, let received = snapshotReceivedAt else { return nil }
        let elapsed = received.duration(to: instant)
        let components = elapsed.components
        let rawMs = components.seconds &* 1_000 &+ components.attoseconds / 1_000_000_000_000_000
        let delta = max(Int64(0), rawMs)
        guard observed <= PrivateMatchWire.maxSafe - delta else { return nil }
        return observed + delta
    }

    func remainingTurnSeconds(at instant: ContinuousClock.Instant = ContinuousClock.now) -> Int? {
        guard settlement == nil,
              let deadline = serverDeadlineMs,
              let nowMs = estimatedServerNowMs(at: instant) else { return nil }
        let diff = deadline - nowMs
        if diff <= 0 { return 0 }
        return Int((diff + 999) / 1_000)
    }

    func canRequestTimeout(at instant: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
        guard !retired, !busy, hasSyncedSnapshot, settlement == nil,
              pendingMove == nil, pendingTimeout == nil,
              let deadline = serverDeadlineMs,
              let nowMs = estimatedServerNowMs(at: instant) else { return false }
        return nowMs - deadline >= PrivateMatchWire.timeoutGraceMs
    }

    func sync(rendered: UUID, service: PrivateMatchWireService,
              current: @escaping @MainActor () -> Bool,
              now: ContinuousClock.Instant = ContinuousClock.now) async {
        guard let request = PrivateMatchCursorRequest(matchId: matchId, generation: generation, afterTurn: cursor),
              let ticket = begin(rendered, service: service, current: current) else { return }
        defer { finish(ticket) }
        do {
            let reply = try await service.currentMatch(request, slot: slot, lexiconVersion: lexiconVersion, current: {
                self.eligible(ticket, current: current)
            })
            guard eligible(ticket, current: current) else { return }
            switch reply {
            case .unknown:
                notice = .unconfirmed
            case .snapshot(let snap):
                applySnapshot(snap, receivedAt: now)
            }
        } catch {
            if eligible(ticket, current: current) {
                notice = .unconfirmed
            }
        }
    }

    private func applySnapshot(_ snap: PrivateMatchSnapshot, receivedAt: ContinuousClock.Instant) {
        // Stale cursor or regression rejection.
        guard snap.matchId == matchId,
              snap.generation == generation,
              snap.participantSlot == slot,
              snap.lexiconVersion == lexiconVersion,
              snap.fromTurn == cursor,
              snap.nextCursor >= cursor,
              snap.turn >= turn else {
            notice = .unconfirmed
            return
        }
        // Single settlement enforcement: never reopen or replace a confirmed settlement.
        if let existing = settlement {
            if snap.isSettled, snap.settlement == existing {
                return
            }
            notice = .unconfirmed
            return
        }
        // Validate events against duplicate wordIds and resolve display words safely.
        var nextUsed = usedWordIds
        var appended: [PrivateMatchDisplayEvent] = []
        appended.reserveCapacity(snap.events.count)
        for event in snap.events {
            guard !nextUsed.contains(event.wordId) else {
                notice = .unconfirmed
                return
            }
            nextUsed.insert(event.wordId)
            let expectedLetter: String? = (event.expectedTurn == turn && cursor == turn) ? requiredLetter : nil
            let safeDisplay = resolver.displayWord(for: event.wordId, requiredLetter: expectedLetter)
            appended.append(.init(
                expectedTurn: event.expectedTurn,
                wordId: event.wordId,
                moverSlot: event.moverSlot,
                nextLetter: event.nextLetter,
                displayWord: safeDisplay
            ))
        }
        events.append(contentsOf: appended)
        usedWordIds = nextUsed
        cursor = snap.nextCursor
        turn = snap.turn
        currentSlot = snap.currentSlot
        requiredLetter = snap.requiredLetter
        serverDeadlineMs = snap.deadlineMs
        serverObservedAtMs = snap.observedAtMs
        snapshotReceivedAt = receivedAt
        hasSyncedSnapshot = true
        if snap.isSettled, let settled = snap.settlement {
            settlement = settled
            pendingMove = nil
            pendingTimeout = nil
            notice = .matchSettled
        } else if notice == .unconfirmed {
            notice = nil
        }
    }

    func submitLocalInput(_ rawInput: String, rendered: UUID, service: PrivateMatchWireService,
                          current: @escaping @MainActor () -> Bool) async {
        guard !retired, !busy, revision == rendered, hasSyncedSnapshot, settlement == nil,
              pendingMove == nil, pendingTimeout == nil, currentSlot == slot, cursor == turn,
              let requiredLetter, current() else { return }
        guard serviceMatches(service) else {
            retire()
            return
        }
        // Resolve strictly through local ID-only validator; never transmit or store raw text.
        guard let resolved = resolver.resolveSubmission(rawInput: rawInput,
                                                        requiredLetter: requiredLetter,
                                                        usedWordIds: usedWordIds),
              let request = PrivateMatchMoveRequest(
                matchId: matchId,
                generation: generation,
                expectedTurn: turn,
                opId: UUID().uuidString.lowercased(),
                wordId: resolved.wordId,
                lexiconVersion: lexiconVersion
              ) else {
            notice = .invalidLocalWord
            return
        }
        guard let ticket = begin(rendered, service: service, current: current) else { return }
        pendingMove = request
        defer { finish(ticket) }
        await executeMove(request, lookup: false, resolvedDisplay: resolved.displayWord, ticket: ticket, service: service, current: current)
    }

    func lookupPendingMove(rendered: UUID, service: PrivateMatchWireService,
                           current: @escaping @MainActor () -> Bool) async {
        guard let request = pendingMove, settlement == nil,
              let ticket = begin(rendered, service: service, current: current) else { return }
        defer { finish(ticket) }
        let safeDisplay = resolver.displayWord(for: request.wordId, requiredLetter: requiredLetter)
        await executeMove(request, lookup: true, resolvedDisplay: safeDisplay, ticket: ticket, service: service, current: current)
    }

    private func executeMove(_ request: PrivateMatchMoveRequest,
                             lookup: Bool,
                             resolvedDisplay: String?,
                             ticket: UUID,
                             service: PrivateMatchWireService,
                             current: @escaping @MainActor () -> Bool) async {
        do {
            let reply = try await service.submitMove(request, slot: slot, lookup: lookup, current: {
                self.eligible(ticket, current: current)
            })
            guard eligible(ticket, current: current) else { return }
            switch reply {
            case .accepted(let ack):
                pendingMove = nil
                guard !usedWordIds.contains(ack.wordId) else {
                    notice = .unconfirmed
                    return
                }
                usedWordIds.insert(ack.wordId)
                let display = resolvedDisplay ?? resolver.displayWord(for: ack.wordId, requiredLetter: nil)
                events.append(.init(
                    expectedTurn: ack.expectedTurn,
                    wordId: ack.wordId,
                    moverSlot: slot,
                    nextLetter: ack.nextLetter,
                    displayWord: display
                ))
                if cursor == ack.expectedTurn { cursor = ack.nextTurn }
                turn = ack.nextTurn
                currentSlot = ack.nextSlot
                requiredLetter = ack.nextLetter
                // Require a fresh currentMatch sync for the next turn's server deadline.
                serverDeadlineMs = nil
                serverObservedAtMs = nil
                snapshotReceivedAt = nil
                notice = .moveAccepted
            case .rejected(let reason):
                pendingMove = nil
                notice = .rejected(reason)
            case .unavailable:
                pendingMove = nil
                notice = .unavailable
            case .unknown:
                notice = .unconfirmed
            }
        } catch {
            // Keep pendingMove locked for lookup-only recovery with exact original opId.
            if eligible(ticket, current: current) {
                notice = .unconfirmed
            }
        }
    }

    func requestTimeout(rendered: UUID, service: PrivateMatchWireService,
                        current: @escaping @MainActor () -> Bool,
                        now: ContinuousClock.Instant = ContinuousClock.now) async {
        if let existing = pendingTimeout {
            guard settlement == nil,
                  let ticket = begin(rendered, service: service, current: current) else { return }
            defer { finish(ticket) }
            await executeTimeout(existing, lookup: true, ticket: ticket, service: service, current: current)
            return
        }
        guard canRequestTimeout(at: now),
              let request = PrivateMatchTimeoutRequest(matchId: matchId, generation: generation, expectedTurn: turn),
              let ticket = begin(rendered, service: service, current: current) else { return }
        pendingTimeout = request
        defer { finish(ticket) }
        await executeTimeout(request, lookup: false, ticket: ticket, service: service, current: current)
    }

    private func executeTimeout(_ request: PrivateMatchTimeoutRequest,
                                lookup: Bool,
                                ticket: UUID,
                                service: PrivateMatchWireService,
                                current: @escaping @MainActor () -> Bool) async {
        do {
            let reply = try await service.settleTimeout(request, lookup: lookup, current: {
                self.eligible(ticket, current: current)
            })
            guard eligible(ticket, current: current) else { return }
            switch reply {
            case .settled(let settled):
                if let existing = settlement {
                    if existing != settled { notice = .unconfirmed }
                    pendingTimeout = nil
                    return
                }
                settlement = settled
                pendingTimeout = nil
                pendingMove = nil
                notice = .matchSettled
            case .rejected(let reason):
                pendingTimeout = nil
                notice = .rejected(reason)
            case .unavailable:
                pendingTimeout = nil
                notice = .unavailable
            case .unknown:
                notice = .unconfirmed
            }
        } catch {
            // Keep pendingTimeout locked for lookup-only recovery with exact original expectedTurn.
            if eligible(ticket, current: current) {
                notice = .unconfirmed
            }
        }
    }
}

/// Live private match view wired ONLY from a trusted `ParticipantReply.started`
/// handoff and fresh participant-gated `currentMatch` reads.
/// Never reuses Supabase `DuelMatchView` / `RemoteDuelMatch` / install ID / bot fallback.
struct PrivateMatchView: View {
    let controller: PrivateMatchController
    let service: PrivateMatchWireService
    let parentCurrent: @MainActor () -> Bool
    let onClose: @MainActor () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var draftWord = ""

    @MainActor
    private var current: Bool {
        scenePhase == .active && parentCurrent() && !controller.retired
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let notice = controller.notice {
                        Text(AppLanguage.localized(notice.localizationKey))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    if let settlement = controller.settlement {
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.localized("Match finished."))
                                    .font(.headline)
                                Text(AppLanguage.localized(settlement.winnerSlot == controller.slot
                                    ? "You won on time."
                                    : "Your turn timed out."))
                                    .font(.subheadline)
                                Text(AppLanguage.localized("Unrated private match. No rating or rewards."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .padding(16)
                        }
                    } else if !controller.hasSyncedSnapshot {
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.localized("Syncing private match..."))
                                    .font(.subheadline)
                                if controller.busy {
                                    ProgressView()
                                } else {
                                    let rev = controller.revision
                                    Button(AppLanguage.localized("Refresh match")) {
                                        Task { @MainActor in
                                            await controller.sync(rendered: rev, service: service, current: { current })
                                        }
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                            .padding(16)
                        }
                    } else {
                        activeBoard
                    }

                    if !controller.events.isEmpty {
                        AppCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(AppLanguage.localized("Moves"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                ForEach(controller.events) { event in
                                    HStack {
                                        Text("#\(event.expectedTurn + 1)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(AppTheme.textSecondary)
                                        Text(event.displayWord ?? AppLanguage.localized("Approved word"))
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text(event.moverSlot == controller.slot
                                            ? AppLanguage.localized("You")
                                            : AppLanguage.localized("Opponent"))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Private match"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) {
                        controller.retire()
                        onClose()
                    }
                }
            }
        }
        .task {
            let rev = controller.revision
            await controller.sync(rendered: rev, service: service, current: { current })
        }
        .onDisappear { controller.retire() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                draftWord = ""
                controller.retire()
                onClose()
            }
        }
    }

    @ViewBuilder
    private var activeBoard: some View {
        let rev = controller.revision
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(controller.isMyTurn
                        ? AppLanguage.localized("Your turn")
                        : AppLanguage.localized("Opponent's turn"))
                        .font(.headline)
                    Spacer()
                    if let seconds = controller.remainingTurnSeconds() {
                        Text(AppLanguage.localized("\(seconds) s"))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                }
                if let letter = controller.requiredLetter {
                    Text("\(AppLanguage.localized("Required letter")): \(letter)")
                        .font(.subheadline)
                }
                Text(AppLanguage.localized("Unrated private match. No rating or rewards."))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                if controller.busy {
                    ProgressView()
                } else if controller.pendingMove != nil {
                    Button(AppLanguage.localized("Check previous move")) {
                        Task { @MainActor in
                            await controller.lookupPendingMove(rendered: rev, service: service, current: { current })
                        }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                } else if controller.pendingTimeout != nil {
                    Button(AppLanguage.localized("Check match timeout")) {
                        Task { @MainActor in
                            await controller.requestTimeout(rendered: rev, service: service, current: { current })
                        }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                } else {
                    if controller.isMyTurn {
                        HStack {
                            NoSuggestionsTextField(
                                placeholder: AppLanguage.localized("Enter English word"),
                                text: $draftWord,
                                asciiOnly: true,
                                isEnabled: true,
                                onSubmit: {
                                    let candidate = DuelWordEngine.stripSingleTrailingAsciiSpace(draftWord)
                                    guard !candidate.isEmpty else { return }
                                    draftWord = ""
                                    Task { @MainActor in
                                        await controller.submitLocalInput(candidate, rendered: rev, service: service, current: { current })
                                    }
                                }
                            )
                            .frame(minHeight: 36)
                            Button(AppLanguage.localized("Submit")) {
                                let candidate = DuelWordEngine.stripSingleTrailingAsciiSpace(draftWord)
                                guard !candidate.isEmpty else { return }
                                draftWord = ""
                                Task { @MainActor in
                                    await controller.submitLocalInput(candidate, rendered: rev, service: service, current: { current })
                                }
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(draftWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    HStack {
                        Button(AppLanguage.localized("Refresh match")) {
                            Task { @MainActor in
                                await controller.sync(rendered: rev, service: service, current: { current })
                            }
                        }
                        .buttonStyle(.adaptiveBordered)
                        if controller.canRequestTimeout() {
                            Button(AppLanguage.localized("Claim timeout")) {
                                Task { @MainActor in
                                    await controller.requestTimeout(rendered: rev, service: service, current: { current })
                                }
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }
}
