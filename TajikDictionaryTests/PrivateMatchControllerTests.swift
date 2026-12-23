import Foundation
import XCTest
@testable import TajikDictionary

/// Exact synthetic gameplay wire fixture from
/// `backend/duels/private-challenge-gameplay-wire-fixture.json`.
/// AUTHORED / UNRUN (source-only worktree without Xcode/swiftc).
@MainActor
final class PrivateMatchControllerTests: XCTestCase {
    private let fixture = #"{"format":"synthetic-private-challenge-gameplay-wire-v1","note":"Synthetic local G3 gameplay wire fixture; no bearer/link/UID/rating/raw word text.","records":[{"method":"currentMatch","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"afterTurn":0},"response":{"status":"active","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"participantSlot":"creator","currentSlot":"acceptor","turn":0,"requiredLetter":"A","deadlineMs":42000,"observedAtMs":12000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000,"fromTurn":0,"nextCursor":0,"events":[]}},{"method":"currentMatch","slot":"stranger","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"afterTurn":0},"response":{"status":"unknown"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1,"opId":"gp-op-bad","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"rejected","reason":"not_current_turn"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-raw","wordId":"not-approved","lexiconVersion":"synthetic-en-v1"},"response":{"status":"rejected","reason":"word_not_published"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-wl","wordId":"wrong-letter","lexiconVersion":"synthetic-en-v1"},"response":{"status":"rejected","reason":"word_not_eligible"}},{"method":"submitMove","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-other","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"rejected","reason":"not_current_turn"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"accepted","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1","nextTurn":1,"nextSlot":"creator","nextLetter":"A"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"accepted","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1","nextTurn":1,"nextSlot":"creator","nextLetter":"A"}},{"method":"lookupMoveReceipt","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"accepted","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1","nextTurn":1,"nextSlot":"creator","nextLetter":"A"}},{"method":"lookupMoveReceipt","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1"},"response":{"status":"unknown"}},{"method":"submitMove","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"gp-op-0","wordId":"w-A-9","lexiconVersion":"synthetic-en-v1"},"response":{"status":"rejected","reason":"operation_conflict"}},{"method":"currentMatch","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"afterTurn":0},"response":{"status":"active","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"participantSlot":"creator","currentSlot":"creator","turn":1,"requiredLetter":"A","deadlineMs":42000,"observedAtMs":12000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000,"fromTurn":0,"nextCursor":1,"events":[{"expectedTurn":0,"wordId":"w-A-0","moverSlot":"acceptor","nextLetter":"A"}]}},{"method":"currentMatch","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"afterTurn":5},"response":{"status":"unknown"}},{"method":"settleTimeout","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"rejected","reason":"not_timed_out"}},{"method":"lookupTimeoutReceipt","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"unknown"}},{"method":"settleTimeout","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"settled","reason":"timeout","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1,"winnerSlot":"acceptor","timedOutSlot":"creator"}},{"method":"settleTimeout","slot":"acceptor","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"settled","reason":"timeout","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1,"winnerSlot":"acceptor","timedOutSlot":"creator"}},{"method":"lookupTimeoutReceipt","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"settled","reason":"timeout","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1,"winnerSlot":"acceptor","timedOutSlot":"creator"}},{"method":"lookupTimeoutReceipt","slot":"stranger","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1},"response":{"status":"unknown"}},{"method":"currentMatch","slot":"creator","request":{"matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"afterTurn":0},"response":{"status":"settled","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"participantSlot":"creator","currentSlot":"creator","turn":1,"requiredLetter":"A","deadlineMs":42000,"observedAtMs":42751,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000,"fromTurn":0,"nextCursor":1,"events":[{"expectedTurn":0,"wordId":"w-A-0","moverSlot":"acceptor","nextLetter":"A"}],"winnerSlot":"acceptor","timedOutSlot":"creator","reason":"timeout"}}]}"#

    private final class Port: PrivateMatchBytePort {
        var calls: [(PrivateMatchWireOperation, Data)] = []
        var replies: [Data?]
        var beforeReply: (() -> Void)?
        init(_ replies: [Data?]) { self.replies = replies }

        func invoke(_ operation: PrivateMatchWireOperation, body: Data,
                    admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data {
            guard admitDispatch() else { throw PrivateMatchWireError.unconfirmed }
            calls.append((operation, body))
            beforeReply?()
            guard !replies.isEmpty, let reply = replies.removeFirst() else {
                throw PrivateMatchWireError.unconfirmed
            }
            return reply
        }
    }

    private struct StubResolver: PrivateMatchWordResolver {
        let words: [String: PrivateMatchResolvedWord]
        let byId: [String: String]

        init(entries: [(word: String, id: String, start: String, next: String)]) {
            var map: [String: PrivateMatchResolvedWord] = [:]
            var ids: [String: String] = [:]
            for item in entries {
                map[item.word.lowercased()] = .init(wordId: item.id, displayWord: item.word,
                                                    startLetter: item.start.uppercased(),
                                                    nextLetter: item.next.uppercased())
                ids[item.id] = item.word
            }
            self.words = map
            self.byId = ids
        }

        func resolveSubmission(rawInput: String, requiredLetter: String, usedWordIds: Set<String>) -> PrivateMatchResolvedWord? {
            let trimmed = rawInput.lowercased()
            guard let resolved = words[trimmed],
                  resolved.startLetter == requiredLetter.uppercased(),
                  !usedWordIds.contains(resolved.wordId) else { return nil }
            return resolved
        }

        func displayWord(for wordId: String, requiredLetter: String?) -> String? {
            byId[wordId]
        }
    }

    private func fixtureRecords() throws -> [[String: Any]] {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 20)
        return rows
    }

    private func makeSnapshotData(turn: Int64 = 0, currentSlot: String = "acceptor",
                                  deadlineMs: Int64 = 42_000, observedAtMs: Int64 = 12_000,
                                  fromTurn: Int64 = 0, nextCursor: Int64 = 0,
                                  eventsJSON: String = "[]", status: String = "active",
                                  extra: String = "") -> Data {
        Data(#"{"status":"\#(status)","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"participantSlot":"acceptor","currentSlot":"\#(currentSlot)","turn":\#(turn),"requiredLetter":"A","deadlineMs":\#(deadlineMs),"observedAtMs":\#(observedAtMs),"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000,"fromTurn":\#(fromTurn),"nextCursor":\#(nextCursor),"events":\#(eventsJSON)\#(extra)}"#.utf8)
    }

    func testGameplayFixtureParityAll20Records() async throws {
        let rows = try fixtureRecords()
        var verified = 0
        for row in rows {
            let method = try XCTUnwrap(row["method"] as? String)
            let op = try XCTUnwrap(PrivateMatchWireOperation(rawValue: method))
            let rawSlot = try XCTUnwrap(row["slot"] as? String)
            let decodeSlot = rawSlot == "stranger" ? "creator" : rawSlot
            let req = try XCTUnwrap(row["request"] as? [String: Any])
            let resp = try XCTUnwrap(row["response"] as? [String: Any])
            let respData = try JSONSerialization.data(withJSONObject: resp)
            let port = Port([respData])
            let service = PrivateMatchWireService(port: port)

            switch op {
            case .currentMatch:
                let cursorReq = try XCTUnwrap(PrivateMatchCursorRequest(
                    matchId: try XCTUnwrap(req["matchId"] as? String),
                    generation: try XCTUnwrap((req["generation"] as? NSNumber)?.int64Value),
                    afterTurn: try XCTUnwrap((req["afterTurn"] as? NSNumber)?.int64Value)
                ))
                let reply = try await service.currentMatch(cursorReq, slot: decodeSlot,
                                                           lexiconVersion: "synthetic-en-v1", current: { true })
                if resp["status"] as? String == "unknown" {
                    XCTAssertEqual(reply, .unknown)
                } else if resp["status"] as? String == "settled" {
                    guard case .snapshot(let snap) = reply else { return XCTFail("expected settled snapshot") }
                    XCTAssertTrue(snap.isSettled)
                    XCTAssertEqual(snap.settlement?.winnerSlot, "acceptor")
                    XCTAssertEqual(snap.settlement?.timedOutSlot, "creator")
                    XCTAssertEqual(snap.observedAtMs, 42_751)
                } else {
                    guard case .snapshot(let snap) = reply else { return XCTFail("expected active snapshot") }
                    XCTAssertFalse(snap.isSettled)
                    XCTAssertEqual(snap.events.count, (resp["events"] as? [[String: Any]])?.count ?? -1)
                }
            case .submitMove, .lookupMoveReceipt:
                let moveReq = try XCTUnwrap(PrivateMatchMoveRequest(
                    matchId: try XCTUnwrap(req["matchId"] as? String),
                    generation: try XCTUnwrap((req["generation"] as? NSNumber)?.int64Value),
                    expectedTurn: try XCTUnwrap((req["expectedTurn"] as? NSNumber)?.int64Value),
                    opId: try XCTUnwrap(req["opId"] as? String),
                    wordId: try XCTUnwrap(req["wordId"] as? String),
                    lexiconVersion: try XCTUnwrap(req["lexiconVersion"] as? String)
                ))
                let reply = try await service.submitMove(moveReq, slot: decodeSlot,
                                                         lookup: op == .lookupMoveReceipt, current: { true })
                switch resp["status"] as? String {
                case "accepted":
                    guard case .accepted(let ack) = reply else { return XCTFail("expected accepted") }
                    XCTAssertEqual(ack.nextTurn, 1)
                    XCTAssertEqual(ack.nextSlot, "creator")
                    XCTAssertEqual(ack.nextLetter, "A")
                case "rejected":
                    let reason = try XCTUnwrap(PrivateMatchRejectReason(rawValue: try XCTUnwrap(resp["reason"] as? String)))
                    XCTAssertEqual(reply, .rejected(reason))
                case "unknown":
                    XCTAssertEqual(reply, .unknown)
                default:
                    XCTFail("unexpected move status")
                }
            case .settleTimeout, .lookupTimeoutReceipt:
                let timeoutReq = try XCTUnwrap(PrivateMatchTimeoutRequest(
                    matchId: try XCTUnwrap(req["matchId"] as? String),
                    generation: try XCTUnwrap((req["generation"] as? NSNumber)?.int64Value),
                    expectedTurn: try XCTUnwrap((req["expectedTurn"] as? NSNumber)?.int64Value)
                ))
                let reply = try await service.settleTimeout(timeoutReq, lookup: op == .lookupTimeoutReceipt,
                                                            current: { true })
                switch resp["status"] as? String {
                case "settled":
                    guard case .settled(let s) = reply else { return XCTFail("expected settled") }
                    XCTAssertEqual(s.winnerSlot, "acceptor")
                    XCTAssertEqual(s.timedOutSlot, "creator")
                case "rejected":
                    XCTAssertEqual(reply, .rejected(.notTimedOut))
                case "unknown":
                    XCTAssertEqual(reply, .unknown)
                default:
                    XCTFail("unexpected timeout status")
                }
            }
            XCTAssertEqual(port.calls.count, 1)
            XCTAssertEqual(port.calls[0].0, op)
            let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: port.calls[0].1) as? [String: Any])
            XCTAssertEqual(sent as NSDictionary, req as NSDictionary)
            verified += 1
        }
        XCTAssertEqual(verified, 20)
    }

    func testRejectsCorruptDeadlineAndStaleCursorAndOversizedPage() {
        let req = PrivateMatchCursorRequest(matchId: "82-tvw_7J_wrr-FG7Nezqw", generation: 1, afterTurn: 0)!
        // Corrupt future deadline > observedAtMs + 30_000.
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(deadlineMs: 42_001, observedAtMs: 12_000),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // Valid boundary deadline == observedAtMs + 30_000.
        XCTAssertNotNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(deadlineMs: 42_000, observedAtMs: 12_000),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // Allowed 45s and 60s turn durations pass when deadline is within turnDurationMs,
        // and unsupported durations (e.g. 20s) are rejected.
        let s45 = Data(String(decoding: makeSnapshotData(deadlineMs: 57_000, observedAtMs: 12_000), as: UTF8.self)
            .replacingOccurrences(of: "\"turnDurationMs\":30000", with: "\"turnDurationMs\":45000").utf8)
        XCTAssertNotNil(PrivateMatchWire.decodeCurrentMatch(s45, request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"))
        let s60 = Data(String(decoding: makeSnapshotData(deadlineMs: 72_000, observedAtMs: 12_000), as: UTF8.self)
            .replacingOccurrences(of: "\"turnDurationMs\":30000", with: "\"turnDurationMs\":60000").utf8)
        XCTAssertNotNil(PrivateMatchWire.decodeCurrentMatch(s60, request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"))
        let s20 = Data(String(decoding: makeSnapshotData(deadlineMs: 32_000, observedAtMs: 12_000), as: UTF8.self)
            .replacingOccurrences(of: "\"turnDurationMs\":30000", with: "\"turnDurationMs\":20000").utf8)
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(s20, request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"))
        // Settled timeout before deadlineMs + 750ms grace is rejected; at grace passes.
        let settledExtra = #","winnerSlot":"creator","timedOutSlot":"acceptor","reason":"timeout""#
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(deadlineMs: 42_000, observedAtMs: 42_749, status: "settled", extra: settledExtra),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        XCTAssertNotNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(deadlineMs: 42_000, observedAtMs: 42_750, status: "settled", extra: settledExtra),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // Stale cursor (fromTurn mismatch and nextCursor > turn).
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(turn: 1, fromTurn: 1, nextCursor: 1),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(turn: 0, fromTurn: 0, nextCursor: 1),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // Non-alternating mover slots rejected.
        let nonAlternating = #"[{"expectedTurn":0,"wordId":"w-0","moverSlot":"acceptor","nextLetter":"A"},{"expectedTurn":1,"wordId":"w-1","moverSlot":"acceptor","nextLetter":"A"}]"#
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(turn: 2, currentSlot: "creator", fromTurn: 0, nextCursor: 2, eventsJSON: nonAlternating),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // > 32 events per page rejected.
        let tooManyEvents = "[" + (0..<33).map { i in
            let mover = (i % 2 == 0) ? "acceptor" : "creator"
            return #"{"expectedTurn":\#(i),"wordId":"w-\#(i)","moverSlot":"\#(mover)","nextLetter":"A"}"#
        }.joined(separator: ",") + "]"
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            makeSnapshotData(turn: 33, currentSlot: "creator", fromTurn: 0, nextCursor: 33, eventsJSON: tooManyEvents),
            request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
        // > 16384 bytes rejected.
        let padded = String(data: makeSnapshotData(), encoding: .utf8)! + String(repeating: " ", count: 16_384)
        XCTAssertNil(PrivateMatchWire.decodeCurrentMatch(
            Data(padded.utf8), request: req, slot: "acceptor", lexiconVersion: "synthetic-en-v1"
        ))
    }

    func testLocalIDOnlyValidationNeverTransmitsOrRendersRawText() async throws {
        let resolver = StubResolver(entries: [(word: "alpha", id: "w-A-0", start: "A", next: "A")])
        let controller = try XCTUnwrap(PrivateMatchController(
            matchId: "82-tvw_7J_wrr-FG7Nezqw", generation: 1,
            slot: "acceptor", lexiconVersion: "synthetic-en-v1", resolver: resolver
        ))
        let snapWithUnknownWord = makeSnapshotData(
            turn: 1, currentSlot: "acceptor", fromTurn: 0, nextCursor: 1,
            eventsJSON: #"[{"expectedTurn":0,"wordId":"unmapped-raw-id","moverSlot":"creator","nextLetter":"A"}]"#
        )
        let port = Port([snapWithUnknownWord])
        let service = PrivateMatchWireService(port: port)
        await controller.sync(rendered: controller.revision, service: service, current: { true })
        // Unknown server wordId never leaks raw text into displayWord.
        XCTAssertEqual(controller.events.count, 1)
        XCTAssertNil(controller.events[0].displayWord)
        // Rejected raw user input never dispatches over the wire.
        await controller.submitLocalInput("bad! raw text", rendered: controller.revision,
                                          service: service, current: { true })
        XCTAssertEqual(controller.notice, .invalidLocalWord)
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertNil(controller.pendingMove)
    }

    func testSingleFlightMoveLockAndLostAckLookupReplaysExactOpId() async throws {
        let resolver = StubResolver(entries: [(word: "alpha", id: "w-A-0", start: "A", next: "A")])
        let controller = try XCTUnwrap(PrivateMatchController(
            matchId: "82-tvw_7J_wrr-FG7Nezqw", generation: 1,
            slot: "acceptor", lexiconVersion: "synthetic-en-v1", resolver: resolver
        ))
        let initial = makeSnapshotData(turn: 0, currentSlot: "acceptor")
        let port = Port([initial, nil])
        let service = PrivateMatchWireService(port: port)
        await controller.sync(rendered: controller.revision, service: service, current: { true })

        await controller.submitLocalInput("alpha", rendered: controller.revision,
                                          service: service, current: { true })
        let pending = try XCTUnwrap(controller.pendingMove)
        XCTAssertEqual(pending.wordId, "w-A-0")
        XCTAssertEqual(controller.notice, .unconfirmed)

        // Concurrent/duplicate submitMove must be refused while pendingMove is locked.
        await controller.submitLocalInput("alpha", rendered: controller.revision,
                                          service: service, current: { true })
        XCTAssertEqual(port.calls.count, 2)

        // Reply with exact accepted receipt matching the generated opId.
        let ack = Data(#"{"status":"accepted","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":0,"opId":"\#(pending.opId)","wordId":"w-A-0","lexiconVersion":"synthetic-en-v1","nextTurn":1,"nextSlot":"creator","nextLetter":"A"}"#.utf8)
        port.replies.append(ack)
        await controller.lookupPendingMove(rendered: controller.revision, service: service, current: { true })
        XCTAssertNil(controller.pendingMove)
        XCTAssertEqual(controller.turn, 1)
        XCTAssertEqual(controller.currentSlot, "creator")
        XCTAssertEqual(controller.events.first?.displayWord, "alpha")
        // Server deadline is cleared until next fresh sync.
        XCTAssertNil(controller.serverDeadlineMs)
        XCTAssertEqual(port.calls.map(\.0), [.currentMatch, .submitMove, .lookupMoveReceipt])
        XCTAssertEqual(port.calls[1].1, port.calls[2].1)
    }

    func testTimeoutRespects750msGraceAndSingleSettlement() async throws {
        let resolver = StubResolver(entries: [(word: "alpha", id: "w-A-0", start: "A", next: "A")])
        let controller = try XCTUnwrap(PrivateMatchController(
            matchId: "82-tvw_7J_wrr-FG7Nezqw", generation: 1,
            slot: "acceptor", lexiconVersion: "synthetic-en-v1", resolver: resolver
        ))
        let base = ContinuousClock.now
        let snap = makeSnapshotData(turn: 1, currentSlot: "creator", deadlineMs: 42_000, observedAtMs: 42_000)
        let settledJSON = Data(#"{"status":"settled","reason":"timeout","matchId":"82-tvw_7J_wrr-FG7Nezqw","generation":1,"expectedTurn":1,"winnerSlot":"acceptor","timedOutSlot":"creator"}"#.utf8)
        let port = Port([snap, nil, settledJSON])
        let service = PrivateMatchWireService(port: port)

        await controller.sync(rendered: controller.revision, service: service, current: { true }, now: base)
        // 749ms after deadline must NOT permit timeout.
        XCTAssertFalse(controller.canRequestTimeout(at: base.advanced(by: .milliseconds(749))))
        await controller.requestTimeout(rendered: controller.revision, service: service,
                                        current: { true }, now: base.advanced(by: .milliseconds(749)))
        XCTAssertEqual(port.calls.count, 1)

        // 750ms after deadline permits timeout; lost ACK locks to lookupTimeoutReceipt.
        let atGrace = base.advanced(by: .milliseconds(750))
        XCTAssertTrue(controller.canRequestTimeout(at: atGrace))
        await controller.requestTimeout(rendered: controller.revision, service: service,
                                        current: { true }, now: atGrace)
        XCTAssertNotNil(controller.pendingTimeout)
        XCTAssertEqual(port.calls.map(\.0), [.currentMatch, .settleTimeout])

        // Recovery uses lookupTimeoutReceipt with identical expectedTurn.
        await controller.requestTimeout(rendered: controller.revision, service: service,
                                        current: { true }, now: atGrace)
        XCTAssertTrue(controller.isSettled)
        XCTAssertNil(controller.pendingTimeout)
        XCTAssertEqual(controller.settlement?.winnerSlot, "acceptor")
        XCTAssertEqual(port.calls.map(\.0), [.currentMatch, .settleTimeout, .lookupTimeoutReceipt])
        XCTAssertEqual(port.calls[1].1, port.calls[2].1)

        // Single settlement: subsequent move and timeout calls do nothing.
        await controller.submitLocalInput("alpha", rendered: controller.revision, service: service, current: { true })
        await controller.requestTimeout(rendered: controller.revision, service: service, current: { true }, now: atGrace)
        XCTAssertEqual(port.calls.count, 3)
    }

    func testServiceSwapAndRetireBlockLateCallbacks() async throws {
        let resolver = StubResolver(entries: [(word: "alpha", id: "w-A-0", start: "A", next: "A")])
        let controller = try XCTUnwrap(PrivateMatchController(
            matchId: "82-tvw_7J_wrr-FG7Nezqw", generation: 1,
            slot: "acceptor", lexiconVersion: "synthetic-en-v1", resolver: resolver
        ))
        let port1 = Port([makeSnapshotData()])
        let service1 = PrivateMatchWireService(port: port1)
        let port2 = Port([makeSnapshotData()])
        let service2 = PrivateMatchWireService(port: port2)
        await controller.sync(rendered: controller.revision, service: service1, current: { true })
        XCTAssertTrue(controller.hasSyncedSnapshot)
        // Swapping to service2 permanently retires controller.
        await controller.sync(rendered: controller.revision, service: service2, current: { true })
        XCTAssertTrue(controller.retired)
        XCTAssertTrue(port2.calls.isEmpty)
        // Returning to service1 stays retired.
        await controller.sync(rendered: controller.revision, service: service1, current: { true })
        XCTAssertEqual(port1.calls.count, 1)
    }
}
