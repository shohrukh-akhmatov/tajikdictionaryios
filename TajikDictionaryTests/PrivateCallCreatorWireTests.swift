import Foundation
import XCTest
@testable import TajikDictionary

/// The exact synthetic backend output fixture, Git blob
/// 144a211b6520f19d9f0bc957073518d0c5839501, commit ca005feaed513901492101dc50f22cbcf81facfa.
/// It is test-only: no live capability, provider, user or start receipt.
@MainActor
final class PrivateCallCreatorWireTests: XCTestCase {
    private let fixture = #"{"format":"synthetic-private-challenge-wire-v1","note":"Test-only CSPRNG nonce and synthetic fixed key; no live token or provider. Internal start receipt deliberately excluded.","records":[{"method":"create","actor":"creator","request":{"requestId":"create-1","lexiconVersion":"synthetic-en-v1"},"response":{"status":"waiting","callId":"N_7oM6FRcIGAJzQCIVNRwQ","token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","expiresAtMs":910000}},{"method":"lookupCreateReceipt","actor":"creator","request":{"requestId":"create-1","lexiconVersion":"synthetic-en-v1"},"response":{"status":"waiting","callId":"N_7oM6FRcIGAJzQCIVNRwQ","token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","expiresAtMs":910000}},{"method":"creatorStatus","actor":"creator","request":{"callId":"N_7oM6FRcIGAJzQCIVNRwQ"},"response":{"status":"waiting","callId":"N_7oM6FRcIGAJzQCIVNRwQ","expiresAtMs":910000}},{"method":"accept","actor":"first","request":{"token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","requestId":"accept-1","lexiconVersion":"synthetic-en-v1"},"response":{"status":"reserved","matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"readyDeadlineMs":25000}},{"method":"accept","actor":"first","request":{"token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","requestId":"accept-1","lexiconVersion":"synthetic-en-v1"},"response":{"status":"reserved","matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"readyDeadlineMs":25000}},{"method":"lookupAcceptReceipt","actor":"first","request":{"token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","requestId":"accept-1","lexiconVersion":"synthetic-en-v1"},"response":{"status":"reserved","matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"readyDeadlineMs":25000}},{"method":"accept","actor":"second","request":{"token":"EpZNqnYcTSgbfx8gV12YL5U_ypl_nULo4uKIuOmmucA","requestId":"accept-other","lexiconVersion":"synthetic-en-v1"},"response":{"status":"taken"}},{"method":"creatorStatus","actor":"creator","request":{"callId":"N_7oM6FRcIGAJzQCIVNRwQ"},"response":{"status":"reserved","matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"readyDeadlineMs":25000}},{"method":"creatorStatus","actor":"second","request":{"callId":"N_7oM6FRcIGAJzQCIVNRwQ"},"response":{"status":"unknown"}},{"method":"join","actor":"creator","request":{"matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"requestId":"ready-1"},"response":{"status":"ready","matchId":"qf6pLf443hErFZbgLSlelw","generation":1}},{"method":"lookupJoinReceipt","actor":"creator","request":{"matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"requestId":"ready-1"},"response":{"status":"ready","matchId":"qf6pLf443hErFZbgLSlelw","generation":1}},{"method":"decline","actor":"creator","request":{"matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"requestId":"decline-1"},"response":{"status":"declined"}},{"method":"lookupDeclineReceipt","actor":"creator","request":{"matchId":"qf6pLf443hErFZbgLSlelw","generation":1,"requestId":"decline-1"},"response":{"status":"declined"}},{"method":"creatorStatus","actor":"creator","request":{"callId":"N_7oM6FRcIGAJzQCIVNRwQ"},"response":{"status":"closed"}},{"method":"create","actor":"creator","request":{"requestId":"create-2","lexiconVersion":"synthetic-en-v1"},"response":{"status":"waiting","callId":"9OecyMMpwVpgsczWRD94FA","token":"ln8BQTPYbDXwrMS70H-3H-8fKX3P-MofwwY_jV4XK7U","expiresAtMs":910000}},{"method":"cancel","actor":"creator","request":{"callId":"9OecyMMpwVpgsczWRD94FA","requestId":"cancel-1"},"response":{"status":"cancelled"}},{"method":"lookupCancelReceipt","actor":"creator","request":{"callId":"9OecyMMpwVpgsczWRD94FA","requestId":"cancel-1"},"response":{"status":"cancelled"}},{"method":"creatorStatus","actor":"creator","request":{"callId":"9OecyMMpwVpgsczWRD94FA"},"response":{"status":"closed"}}]}"#

    private func records() throws -> [[String: Any]] {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 18)
        return rows
    }

    private func response(_ method: String, status: String, index: Int = 0) throws -> Data {
        let rows = try records().filter { row in
            row["method"] as? String == method && (row["response"] as? [String: Any])?["status"] as? String == status
        }
        return try JSONSerialization.data(withJSONObject: XCTUnwrap(rows[index]["response"] as? [String: Any]))
    }

    private final class Port: PrivateCallBytePort {
        var calls: [(PrivateCallWireOperation, Data)] = []
        var replies: [Data?]
        var beforeReply: (() -> Void)?
        var beforeDispatch: (() -> Void)?
        var omitAdmission = false
        var repeatedAdmission: Bool?
        init(_ replies: [Data?]) { self.replies = replies }
        func invoke(_ operation: PrivateCallWireOperation, body: Data,
                    admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data {
            beforeDispatch?()
            if !omitAdmission {
                guard admitDispatch() else { throw PrivateCallWireError.unconfirmed }
                repeatedAdmission = admitDispatch()
                calls.append((operation, body))
            }
            beforeReply?()
            guard !replies.isEmpty, let reply = replies.removeFirst() else { throw PrivateCallWireError.unconfirmed }
            return reply
        }
    }

    func testActualCreatorFixtureDecodesAllCreatorOperationsAndRequestBodies() async throws {
        let rows = try records()
        var count = 0
        for row in rows {
            guard let method = row["method"] as? String,
                  let operation = PrivateCallWireOperation(rawValue: method) else { continue }
            let request = try XCTUnwrap(row["request"] as? [String: Any])
            let response = try XCTUnwrap(row["response"] as? [String: Any])
            let data = try JSONSerialization.data(withJSONObject: response)
            let port = Port([data])
            let service = PrivateCallWireService(port: port)
            switch operation {
            case .accept, .lookupAcceptReceipt:
                let token = try XCTUnwrap(request["token"] as? String)
                let url = try XCTUnwrap(URL(string: "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-" + token))
                guard case .privateCall(let capability)? = StrictAppLinks.parse(url) else { return XCTFail("token") }
                let input = try XCTUnwrap(PrivateCallCreateRequest(requestId: try XCTUnwrap(request["requestId"] as? String),
                    lexiconVersion: try XCTUnwrap(request["lexiconVersion"] as? String)))
                let result = try await service.accept(capability, request: input, lookup: operation == .lookupAcceptReceipt,
                                                      current: { true })
                if response["status"] as? String == "taken" { XCTAssertEqual(result, .taken) }
                else {
                    XCTAssertEqual(result, .reserved(.init(matchId: try XCTUnwrap(response["matchId"] as? String),
                        generation: try XCTUnwrap((response["generation"] as? NSNumber)?.int64Value),
                        readyDeadlineMs: try XCTUnwrap((response["readyDeadlineMs"] as? NSNumber)?.int64Value))))
                }
            case .create, .lookupCreateReceipt:
                let input = try XCTUnwrap(PrivateCallCreateRequest(requestId: try XCTUnwrap(request["requestId"] as? String),
                    lexiconVersion: try XCTUnwrap(request["lexiconVersion"] as? String)))
                let value = try await service.create(input, lookup: operation == .lookupCreateReceipt, current: { true })
                guard case .waiting(let receipt) = value else { return XCTFail("actual waiting fixture") }
                XCTAssertEqual(receipt.callId, response["callId"] as? String)
                XCTAssertEqual(receipt.expiresAtMs, (response["expiresAtMs"] as? NSNumber)?.int64Value)
                let token = try XCTUnwrap(response["token"] as? String)
                XCTAssertFalse(String(describing: receipt).contains(token))
                XCTAssertFalse(String(reflecting: receipt).contains(token))
                XCTAssertEqual(receipt.shareURL(isChild: false)?.absoluteString,
                    "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-\(token)")
                XCTAssertNil(receipt.shareURL(isChild: true))
            case .creatorStatus:
                let value = try await service.creatorStatus(callId: try XCTUnwrap(request["callId"] as? String), current: { true })
                switch response["status"] as? String {
                case "waiting":
                    XCTAssertEqual(value, .waiting(callId: try XCTUnwrap(response["callId"] as? String),
                        expiresAtMs: try XCTUnwrap((response["expiresAtMs"] as? NSNumber)?.int64Value)))
                case "reserved":
                    XCTAssertEqual(value, .reserved(.init(matchId: try XCTUnwrap(response["matchId"] as? String),
                        generation: try XCTUnwrap((response["generation"] as? NSNumber)?.int64Value),
                        readyDeadlineMs: try XCTUnwrap((response["readyDeadlineMs"] as? NSNumber)?.int64Value))))
                case "closed": XCTAssertEqual(value, .closed)
                case "unknown": XCTAssertEqual(value, .unknown)
                default: XCTFail("unexpected creator fixture")
                }
            case .join, .lookupJoinReceipt, .decline, .lookupDeclineReceipt:
                let reservation = PrivateCallReservation(matchId: try XCTUnwrap(request["matchId"] as? String),
                                                         generation: 1, readyDeadlineMs: 25000)
                let result = try await service.participant(operation, reservation, requestId: request["requestId"] as? String,
                                                           slot: "creator", lexicon: "synthetic-en-v1", current: { true })
                XCTAssertEqual(result, response["status"] as? String == "ready" ? .ready : .closed)
            case .reservationStatus, .startForParticipant, .lookupParticipantStartReceipt:
                return XCTFail("unexpected fixture")
            case .cancel, .lookupCancel:
                let input = try XCTUnwrap(PrivateCallCancelRequest(callId: try XCTUnwrap(request["callId"] as? String),
                    requestId: try XCTUnwrap(request["requestId"] as? String)))
                let value = try await service.cancel(input, lookup: operation == .lookupCancel, current: { true })
                XCTAssertEqual(value, .cancelled)
            }
            XCTAssertEqual(port.calls.count, 1)
            XCTAssertEqual(port.calls.first?.0, operation)
            XCTAssertEqual(port.calls.first?.0.rawValue, method)
            XCTAssertEqual(port.repeatedAdmission, false)
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(port.calls.first?.1)) as? [String: Any])
            XCTAssertEqual(encoded as NSDictionary, request as NSDictionary)
            count += 1
        }
        XCTAssertEqual(count, 18)
    }

    func testParticipantProjectionsRequireExactSlotGenerationTimingAndSchema() throws {
        let source = #"[{"method":"reservationStatus","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"reserved","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"creator","selfReady":false,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000}},{"method":"reservationStatus","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"reserved","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"acceptor","selfReady":true,"otherReady":false,"observedAtMs":10000,"readyDeadlineMs":25000}},{"method":"reservationStatus","slot":"stranger","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unknown"}},{"method":"startForParticipant","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unavailable"}},{"method":"lookupParticipantStartReceipt","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unknown"}},{"method":"reservationStatus","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"countdown","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"creator","selfReady":true,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000,"countdownDeadlineMs":12000,"reservationExpiresAtMs":14000}},{"method":"reservationStatus","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"countdown","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"acceptor","selfReady":true,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000,"countdownDeadlineMs":12000,"reservationExpiresAtMs":14000}},{"method":"startForParticipant","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unavailable"}},{"method":"startForParticipant","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"started","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"creator","firstSlot":"creator","firstLetter":"A","startedAtMs":12000,"deadlineMs":42000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000}},{"method":"startForParticipant","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"started","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"acceptor","firstSlot":"creator","firstLetter":"A","startedAtMs":12000,"deadlineMs":42000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000}},{"method":"lookupParticipantStartReceipt","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"started","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"creator","firstSlot":"creator","firstLetter":"A","startedAtMs":12000,"deadlineMs":42000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000}},{"method":"lookupParticipantStartReceipt","slot":"acceptor","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"started","matchId":"ZT37556FpnL95yIXCEGaPA","generation":1,"participantSlot":"acceptor","firstSlot":"creator","firstLetter":"A","startedAtMs":12000,"deadlineMs":42000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000}},{"method":"startForParticipant","slot":"stranger","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unavailable"}},{"method":"lookupParticipantStartReceipt","slot":"stranger","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unknown"}},{"method":"reservationStatus","slot":"creator","request":{"matchId":"ZT37556FpnL95yIXCEGaPA","generation":1},"response":{"status":"unknown"}},{"method":"reservationStatus","slot":"creator","request":{"matchId":"MvxxQkNo_3Z1nxMUBGjZkQ","generation":1},"response":{"status":"closed"}},{"method":"reservationStatus","slot":"acceptor","request":{"matchId":"MvxxQkNo_3Z1nxMUBGjZkQ","generation":1},"response":{"status":"closed"}},{"method":"reservationStatus","slot":"stranger","request":{"matchId":"MvxxQkNo_3Z1nxMUBGjZkQ","generation":1},"response":{"status":"unknown"}}]"#
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(source.utf8)) as? [[String: Any]])
        XCTAssertEqual(rows.count, 18)
        for row in rows {
            let slot = row["slot"] as? String == "acceptor" ? "acceptor" : "creator"
            let op = try XCTUnwrap(PrivateCallWireOperation(rawValue: try XCTUnwrap(row["method"] as? String)))
            let req = try XCTUnwrap(row["request"] as? [String: Any])
            var response = try XCTUnwrap(row["response"] as? [String: Any])
            let id = try XCTUnwrap(req["matchId"] as? String)
            let r = PrivateCallReservation(matchId: id, generation: 1, readyDeadlineMs: 25000)
            let data = try XCTUnwrap(PrivateCallWire.participantBody(r, requestId: nil))
            XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? NSDictionary, req as NSDictionary)
            func read(_ side: String) throws -> PrivateCallWire.ParticipantReply? {
                PrivateCallWire.participantReply(op, try JSONSerialization.data(withJSONObject: response),
                                                 r, slot: side, lexicon: "synthetic-en-v1")
            }
            let value = try XCTUnwrap(read(slot))
            switch response["status"] as? String {
            case "reserved":
                XCTAssertEqual(value, .status(ready: slot == "acceptor", otherReady: slot == "creator",
                                              observed: 10000, countdown: nil, expires: nil))
            case "countdown":
                XCTAssertEqual(value, .status(ready: true, otherReady: true, observed: 10000, countdown: 12000, expires: 14000))
            case "started": XCTAssertEqual(value, .started(firstSlot: "creator", letter: "A", started: 12000, deadline: 42000))
            case "unknown": XCTAssertEqual(value, .unknown)
            case "unavailable": XCTAssertEqual(value, .unavailable)
            case "closed": XCTAssertEqual(value, .closed)
            default: XCTFail("unsupported fixture")
            }
            if response["participantSlot"] != nil {
                XCTAssertNil(try read(slot == "creator" ? "acceptor" : "creator"))
                response["generation"] = 2
                XCTAssertNil(try read(slot))
                response["generation"] = 1
                if response["selfReady"] != nil { response["selfReady"] = 1 }
                else { response["deadlineMs"] = 42001 }
                XCTAssertNil(try read(slot))
            }
            response["uid"] = "invalid"
            XCTAssertNil(try read(slot))
        }
    }

    func testParticipantJoinLostAckLocksRequestUntilLookup() async throws {
        let port = Port([Data(#"{"status":"reserved","matchId":"m","generation":1,"participantSlot":"creator","selfReady":false,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000}"#.utf8),
                         nil, Data(#"{"status":"ready","matchId":"m","generation":1}"#.utf8)])
        let service = PrivateCallWireService(port: port)
        let session = ParticipantSession()
        let reservation = PrivateCallReservation(matchId: "m", generation: 1, readyDeadlineMs: 25000)
        func tap(_ op: PrivateCallWireOperation, _ rendered: UUID? = nil) async {
            await session.send(op, rendered: rendered ?? session.revision, reservation: reservation, slot: "creator",
                               version: "v1", service: service, current: { true })
        }
        let old = session.revision
        await tap(.join)
        await tap(.reservationStatus)
        await tap(.join, old)
        await tap(.join)
        await tap(.decline)
        XCTAssertEqual(session.actions, [.lookupJoinReceipt])
        await tap(.lookupJoinReceipt)
        XCTAssertEqual(session.reply, .ready)
        XCTAssertEqual(session.actions, [.reservationStatus])
        session.retire()
        await tap(.reservationStatus)
        XCTAssertEqual(port.calls.map(\.0), [.reservationStatus, .join, .lookupJoinReceipt])
        XCTAssertEqual(port.calls.dropFirst().first?.1, port.calls.last?.1)
    }

    func testInvitationRequiresTapThenOnlyExactLookupAfterLostResponse() async throws {
        let url = try XCTUnwrap(URL(string: "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-" +
            String(repeating: "A", count: 43)))
        guard case .privateCall(let token)? = StrictAppLinks.parse(url) else { return XCTFail("syntax") }
        let invitation = PrivateInvitation(token)
        let visit = UUID()
        let port = Port([nil, try response("lookupAcceptReceipt", status: "reserved")])
        let service = PrivateCallWireService(port: port)
        func tap(_ revision: UUID) async {
            await invitation.submit(rendered: revision, mounted: visit, version: "synthetic-en-v1",
                                    service: service, current: { true })
        }
        let first = invitation.revision
        XCTAssertTrue(port.calls.isEmpty)
        await tap(first)
        XCTAssertEqual(invitation.reply, .unknown)
        await tap(first)
        XCTAssertEqual(port.calls.count, 1)
        await tap(invitation.revision)
        guard case .reserved? = invitation.reply else { return XCTFail("reservation only") }
        await tap(invitation.revision)
        XCTAssertEqual(port.calls.map { $0.0 }, [.accept, .lookupAcceptReceipt])
        XCTAssertEqual(port.calls.first?.1, port.calls.last?.1)
        XCTAssertNil(PrivateCallWire.decodeAcceptance(Data(#"{"status":"taken"}"#.utf8), lookup: true))
        XCTAssertNil(PrivateCallWire.decodeAcceptance(Data(#"{"status":"taken","uid":"x"}"#.utf8), lookup: false))
    }

    func testStrictReplySchemaRejectsAmbiguousAndMalformedValues() throws {
        let waiting = try response("create", status: "waiting")
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: waiting) as? [String: Any])
        let token = try XCTUnwrap(valid["token"] as? String)
        let base = "{\"status\":\"waiting\",\"callId\":\"fixture\",\"token\":\"\(token)\",\"expiresAtMs\":1"
        for raw in [
            base + ",\"status\":\"waiting\"}", base + ",\"other\":0}", base + "} trailing",
            base.replacingOccurrences(of: "\"expiresAtMs\":1", with: "\"expiresAtMs\":-0") + "}",
            base.replacingOccurrences(of: "\"expiresAtMs\":1", with: "\"expiresAtMs\":1.0") + "}",
            base.replacingOccurrences(of: "\"expiresAtMs\":1", with: "\"expiresAtMs\":9007199254740992") + "}",
            base.replacingOccurrences(of: token, with: token + "=") + "}",
            base.replacingOccurrences(of: "fixture", with: "not valid") + "}",
            "{\"status\":\"unknown\"}",
        ] { XCTAssertNil(PrivateCallWire.decodeCreate(Data(raw.utf8), lookup: false)) }
        XCTAssertNil(PrivateCallWire.decodeStatus(waiting)) // Creator status never contains a bearer.
        XCTAssertNil(PrivateCallWire.decodeStatus(Data("{\"status\":\"closed\",\"extra\":0}".utf8)))
        XCTAssertNil(PrivateCallWire.decodeCancel(Data("{\"status\":\"unavailable\"}".utf8), lookup: true))
        XCTAssertEqual(PrivateCallWire.decodeCreate(Data("{\"status\":\"unknown\"}".utf8), lookup: true), .unknown)
        XCTAssertEqual(PrivateCallWire.decodeCreate(Data("{\"status\":\"unavailable\"}".utf8), lookup: false), .unavailable)
        XCTAssertEqual(PrivateCallWire.decodeCancel(Data("{\"status\":\"unknown\"}".utf8), lookup: true), .unknown)
        XCTAssertNil(PrivateCallCreateRequest(requestId: "bad id", lexiconVersion: "v1"))
    }

    func testLostCreateAckLooksUpSameRequestAndOldButtonCannotRemint() async throws {
        let waiting = try response("create", status: "waiting")
        let port = Port([nil, waiting])
        let service = PrivateCallWireService(port: port)
        let state = PrivateCallCreatorController()
        let original = state.revision
        await state.create(rendered: original, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        guard case .createUnknown(let frozen) = state.stage else { return XCTFail("unknown receipt") }
        await state.create(rendered: original, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        XCTAssertEqual(port.calls.count, 1)
        await state.create(rendered: state.revision, lexiconVersion: "different", service: service, current: { true })
        XCTAssertEqual(port.calls.count, 1)
        await state.create(rendered: state.revision, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        XCTAssertEqual(port.calls.map { $0.0 }, [.create, .lookupCreateReceipt])
        XCTAssertEqual(port.calls[0].1, PrivateCallWire.createBytes(frozen))
        XCTAssertEqual(port.calls[0].1, port.calls[1].1)
        guard case .waiting = state.stage else { return XCTFail("confirmed original receipt") }
    }

    func testShareRequiresExactCurrentWaitingAndReservationNeverReopens() async throws {
        let created = try response("create", status: "waiting")
        let waiting = try response("creatorStatus", status: "waiting")
        let reserved = try response("creatorStatus", status: "reserved")
        let closed = try response("creatorStatus", status: "closed")
        let port = Port([created, waiting, reserved, waiting, closed])
        let service = PrivateCallWireService(port: port)
        let state = PrivateCallCreatorController()
        var shares = 0
        await state.create(rendered: state.revision, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        await state.status(rendered: state.revision, service: service, share: true, current: { true }, publishShare: { _ in shares += 1 })
        XCTAssertEqual(shares, 1)
        await state.status(rendered: state.revision, service: service, share: true, current: { true }, publishShare: { _ in shares += 1 })
        XCTAssertEqual(shares, 1)
        guard case .reserved = state.stage else { return XCTFail("reservation is not a start") }
        await state.status(rendered: state.revision, service: service, share: false, current: { true }, publishShare: { _ in XCTFail("no share") })
        guard case .reservedUnknown = state.stage else { return XCTFail("no reopening") }
        await state.status(rendered: state.revision, service: service, share: false, current: { true }, publishShare: { _ in XCTFail("no share") })
        XCTAssertEqual(state.stage, .closed)
        XCTAssertEqual(port.calls.map { $0.0 }, [.create, .creatorStatus, .creatorStatus, .creatorStatus, .creatorStatus])
    }

    func testLostCancelAckUsesReadOnlySameRequestAndRetiredVisitPublishesNothing() async throws {
        let created = try response("create", status: "waiting")
        let cancelled = try response("cancel", status: "cancelled")
        let port = Port([created, nil, cancelled])
        let service = PrivateCallWireService(port: port)
        let state = PrivateCallCreatorController()
        await state.create(rendered: state.revision, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        await state.cancel(rendered: state.revision, service: service, current: { true })
        guard case .cancelUnknown(_, let request) = state.stage else { return XCTFail("unknown cancellation") }
        await state.cancel(rendered: state.revision, service: service, current: { true })
        XCTAssertEqual(state.stage, .closed)
        XCTAssertEqual(port.calls.map { $0.0 }, [.create, .cancel, .lookupCancel])
        XCTAssertEqual(port.calls[1].1, PrivateCallWire.cancelBytes(request))
        XCTAssertEqual(port.calls[1].1, port.calls[2].1)

        let latePort = Port([created])
        let lateService = PrivateCallWireService(port: latePort)
        let retired = PrivateCallCreatorController()
        var current = true
        latePort.beforeReply = { current = false; retired.retire() }
        await retired.create(rendered: retired.revision, lexiconVersion: "synthetic-en-v1",
                             service: lateService, current: { current })
        guard case .createUnknown = retired.stage else { return XCTFail("retired request stays unknown") }
        await retired.create(rendered: retired.revision, lexiconVersion: "synthetic-en-v1",
                             service: lateService, current: { true })
        XCTAssertEqual(latePort.calls.count, 1)
    }

    private func scope(_ object: NSObject, service: PrivateCallWireService, profile: String = "adult", session: UUID = UUID()) -> PrivateCallMountedScope {
        let identity = ObjectIdentifier(object)
        let owner = WordGameMountedOwner(settingsID: identity, profileID: profile, createdAtMs: 1,
            kind: .adult, activation: session, contextID: identity, containerID: identity)
        return .init(owner: .init(owner: owner, practiceSessionID: session, mode: .tjEn),
                     activeProfileID: Data(profile.utf8), repository: object,
                     lexiconVersion: "synthetic-en-v1", service: service)
    }

    func testRetiredShareRecoversOnlyOriginalCallAndReservationWithoutBearer() async throws {
        let waiting = try response("create", status: "waiting")
        let reserved = try response("creatorStatus", status: "reserved")
        let port = Port([waiting, reserved])
        let service = PrivateCallWireService(port: port)
        let object = NSObject()
        let original = scope(object, service: service)
        let state = PrivateCallCreatorController()
        let visit = UUID()
        XCTAssertTrue(state.mount(scope: original, visit: visit))
        await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                           service: service, current: { state.allowsVisit(visit) })
        let oldRevision = state.revision
        state.retire(expected: visit)
        guard case .recoverKnown(let known) = state.stage else { return XCTFail("nonsecret recovery") }
        let next = UUID()
        XCTAssertTrue(state.mount(scope: original, visit: next))
        XCTAssertFalse(state.allowsVisit(visit))
        state.retire(expected: visit) // Stale disposal must not retire the newer view.
        XCTAssertTrue(state.allowsVisit(next))
        await state.create(rendered: oldRevision, lexiconVersion: original.lexiconVersion,
                           service: service, current: { true })
        await state.status(rendered: state.revision, service: service, share: false,
                           current: { state.allowsVisit(next) }, publishShare: { _ in XCTFail("no bearer") })
        guard case .reserved(let callId, _) = state.stage else { return XCTFail("actual reservation") }
        XCTAssertEqual(callId, known.callId)
        XCTAssertEqual(port.calls.map { $0.0 }, [.create, .creatorStatus])
        state.retire(expected: next)
        guard case .reservedUnknown(let retiredID, _) = state.stage else { return XCTFail("stale reservation") }
        XCTAssertEqual(retiredID, known.callId)
        let third = UUID()
        XCTAssertTrue(state.mount(scope: original, visit: third))
        port.replies.append(reserved)
        await state.status(rendered: state.revision, service: service, share: false,
                           current: { state.allowsVisit(third) }, publishShare: { _ in XCTFail("no share") })
        guard case .reserved = state.stage else { return XCTFail("fresh reservation") }
        state.retire(expected: third)
        XCTAssertFalse(state.mount(scope: scope(object, service: service, profile: "other"), visit: UUID()))
        XCTAssertFalse(state.mount(scope: original, visit: UUID())) // No remint after owner change.
        XCTAssertEqual(state.stage, .unavailable)
    }

    func testKnownWaitingCanRecoverOnlyOriginalCreationRequest() async throws {
        let waiting = try response("create", status: "waiting")
        let status = try response("creatorStatus", status: "waiting")
        let port = Port([waiting, status, waiting])
        let service = PrivateCallWireService(port: port)
        let object = NSObject()
        let original = scope(object, service: service)
        let state = PrivateCallCreatorController()
        let first = UUID()
        XCTAssertTrue(state.mount(scope: original, visit: first))
        await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion, service: service, current: { true })
        state.retire(expected: first)
        XCTAssertTrue(state.mount(scope: original, visit: UUID()))
        await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion, service: service, current: { true })
        XCTAssertEqual(port.calls.count, 1)
        await state.status(rendered: state.revision, service: service, share: false, current: { true }, publishShare: { _ in XCTFail("no share") })
        guard case .recoverToken = state.stage else { return XCTFail("exact waiting status required") }
        await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion, service: service, current: { true })
        XCTAssertEqual(port.calls.map { $0.0 }, [.create, .creatorStatus, .lookupCreateReceipt])
        XCTAssertEqual(port.calls[0].1, port.calls[2].1)
        guard case .waiting = state.stage else { return XCTFail("original bearer only") }
    }

    func testFailedTokenRecoveryRequiresNewStatusBeforeExactRetry() async throws {
        let waiting = try response("create", status: "waiting")
        let status = try response("creatorStatus", status: "waiting")
        let other = try response("create", status: "waiting", index: 1)
        let changed = String(decoding: waiting, as: UTF8.self).replacingOccurrences(of: "910000", with: "910001")
        let failures: [Data?] = [other, Data(changed.utf8), nil, Data(#"{"status":"unknown"}"#.utf8), waiting]
        for (index, reply) in failures.enumerated() {
            let port = Port([waiting, status, reply, status, waiting])
            let service = PrivateCallWireService(port: port)
            let state = PrivateCallCreatorController()
            let object = NSObject()
            let original = scope(object, service: service)
            XCTAssertTrue(state.mount(scope: original, visit: UUID()))
            await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                               service: service, current: { true })
            state.retire()
            XCTAssertTrue(state.mount(scope: original, visit: UUID()))
            await state.status(rendered: state.revision, service: service, share: false,
                               current: { true }, publishShare: { _ in XCTFail("no share") })
            guard case .recoverToken(let known) = state.stage else { return XCTFail("waiting proof") }
            let lookup = Task { @MainActor in
                if index == failures.count - 1 {
                    port.beforeReply = { withUnsafeCurrentTask { $0?.cancel() } }
                }
                await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                                   service: service, current: { true })
            }
            await lookup.value
            port.beforeReply = nil
            XCTAssertEqual(state.stage, .recoverKnown(known))
            await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                               service: service, current: { true })
            XCTAssertEqual(port.calls.count, 3)
            await state.status(rendered: state.revision, service: service, share: false,
                               current: { true }, publishShare: { _ in XCTFail("no share") })
            await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                               service: service, current: { true })
            XCTAssertEqual(port.calls.map { $0.0 }, [.create, .creatorStatus, .lookupCreateReceipt,
                                                    .creatorStatus, .lookupCreateReceipt])
            XCTAssertEqual(port.calls.last?.1, port.calls.first?.1)
            guard case .waiting = state.stage else { return XCTFail("same request recovered") }
        }
    }

    func testLocalDispatchDenialAndUnadmittedResponseRemainUnknown() async throws {
        let waiting = try response("create", status: "waiting")
        let port = Port([waiting])
        let service = PrivateCallWireService(port: port)
        let state = PrivateCallCreatorController()
        port.beforeDispatch = { state.retire() }
        await state.create(rendered: state.revision, lexiconVersion: "synthetic-en-v1", service: service, current: { true })
        XCTAssertTrue(port.calls.isEmpty)
        guard case .createUnknown = state.stage else { return XCTFail("same request remains unknown") }

        let bypass = Port([waiting])
        bypass.omitAdmission = true
        let second = PrivateCallCreatorController()
        await second.create(rendered: second.revision, lexiconVersion: "synthetic-en-v1",
                            service: PrivateCallWireService(port: bypass), current: { true })
        guard case .createUnknown = second.stage else { return XCTFail("no unadmitted response") }
    }

    func testProfileABASwitchAndRetiredVisitCannotReviveController() async throws {
        let waiting = try response("create", status: "waiting")
        let port = Port([waiting])
        let service = PrivateCallWireService(port: port)
        let objA = NSObject()
        let objB = NSObject()
        let scopeA = scope(objA, service: service, profile: "profile-a")
        let scopeB = scope(objB, service: service, profile: "profile-b")
        let state = PrivateCallCreatorController()
        let visit1 = UUID()
        XCTAssertTrue(state.mount(scope: scopeA, visit: visit1))
        await state.create(rendered: state.revision, lexiconVersion: scopeA.lexiconVersion,
                           service: service, current: { state.allowsVisit(visit1) })
        state.retire(expected: visit1)
        // Reusing a retired visit UUID must fail even on the same scope.
        XCTAssertFalse(state.mount(scope: scopeA, visit: visit1))
        // Profile switch A -> B -> A must permanently block the controller.
        state.invalidateIfScopeChanged(scopeB)
        XCTAssertEqual(state.stage, .unavailable)
        XCTAssertFalse(state.mount(scope: scopeA, visit: UUID()))
        XCTAssertFalse(state.allowsVisit(visit1))
    }

    func testServiceSwapStaleCallbackCannotMutateState() async throws {
        let waiting = try response("create", status: "waiting")
        let port1 = Port([waiting])
        let service1 = PrivateCallWireService(port: port1)
        let port2 = Port([waiting])
        let service2 = PrivateCallWireService(port: port2)
        let obj = NSObject()
        let identity = ObjectIdentifier(obj)
        let session = UUID()
        let owner = WordGameMountedOwner(settingsID: identity, profileID: "adult", createdAtMs: 1,
            kind: .adult, activation: session, contextID: identity, containerID: identity)
        let initialScope = PrivateCallMountedScope(
            owner: .init(owner: owner, practiceSessionID: session, mode: .tjEn),
            activeProfileID: Data("adult".utf8),
            repository: obj,
            lexiconVersion: "synthetic-en-v1",
            service: service1
        )
        let state = PrivateCallCreatorController()
        let visit = UUID()
        XCTAssertTrue(state.mount(scope: initialScope, visit: visit))
        port1.beforeReply = {
            let swappedScope = PrivateCallMountedScope(
                owner: initialScope.owner,
                activeProfileID: initialScope.activeProfileID,
                repository: obj,
                lexiconVersion: initialScope.lexiconVersion,
                service: service2
            )
            state.invalidateIfScopeChanged(swappedScope)
        }
        await state.create(rendered: state.revision, lexiconVersion: initialScope.lexiconVersion,
                           service: service1, current: { state.allowsVisit(visit) })
        XCTAssertEqual(state.stage, .unavailable)
        // Attempting to call with swapped service or returning to service1 fails.
        await state.create(rendered: state.revision, lexiconVersion: initialScope.lexiconVersion,
                           service: service2, current: { true })
        await state.create(rendered: state.revision, lexiconVersion: initialScope.lexiconVersion,
                           service: service1, current: { true })
        XCTAssertEqual(port1.calls.count, 1)
        XCTAssertTrue(port2.calls.isEmpty)
        XCTAssertFalse(state.mount(scope: initialScope, visit: UUID()))
    }

    func testRecoverKnownResetsOnMismatchedLexiconDuringTokenRecovery() async throws {
        let waiting = try response("create", status: "waiting")
        let status = try response("creatorStatus", status: "waiting")
        let port = Port([waiting, status, status, waiting])
        let service = PrivateCallWireService(port: port)
        let obj = NSObject()
        let original = scope(obj, service: service)
        let state = PrivateCallCreatorController()
        XCTAssertTrue(state.mount(scope: original, visit: UUID()))
        await state.create(rendered: state.revision, lexiconVersion: original.lexiconVersion,
                           service: service, current: { true })
        state.retire()
        XCTAssertTrue(state.mount(scope: original, visit: UUID()))
        await state.status(rendered: state.revision, service: service, share: false,
                           current: { true }, publishShare: { _ in XCTFail("no share") })
        guard case .recoverToken(let known) = state.stage else { return XCTFail("expected recoverToken") }
        await state.create(rendered: state.revision, lexiconVersion: "wrong-lexicon",
                           service: service, current: { true })
        XCTAssertEqual(state.stage, .recoverKnown(known))
        XCTAssertEqual(port.calls.count, 2)
    }

    func testParticipantDeclineAndStartLostAckLockExactLookup() async throws {
        let reservedJSON = Data(#"{"status":"reserved","matchId":"m1","generation":1,"participantSlot":"creator","selfReady":false,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000}"#.utf8)
        let declinePort = Port([reservedJSON, nil, Data(#"{"status":"declined"}"#.utf8)])
        let declineService = PrivateCallWireService(port: declinePort)
        let declineSession = ParticipantSession()
        let reservation = PrivateCallReservation(matchId: "m1", generation: 1, readyDeadlineMs: 25000)
        await declineSession.send(.reservationStatus, rendered: declineSession.revision, reservation: reservation,
                                  slot: "creator", version: "synthetic-en-v1", service: declineService, current: { true })
        await declineSession.send(.decline, rendered: declineSession.revision, reservation: reservation,
                                  slot: "creator", version: "synthetic-en-v1", service: declineService, current: { true })
        let capturedDeclineId = try XCTUnwrap(declineSession.pendingLookupRequestId)
        XCTAssertEqual(declineSession.actions, [.lookupDeclineReceipt])
        // Blind retry of decline or join must be ignored.
        await declineSession.send(.decline, rendered: declineSession.revision, reservation: reservation,
                                  slot: "creator", version: "synthetic-en-v1", service: declineService, current: { true })
        await declineSession.send(.join, rendered: declineSession.revision, reservation: reservation,
                                  slot: "creator", version: "synthetic-en-v1", service: declineService, current: { true })
        XCTAssertEqual(declinePort.calls.count, 2)
        await declineSession.send(.lookupDeclineReceipt, rendered: declineSession.revision, reservation: reservation,
                                  slot: "creator", version: "synthetic-en-v1", service: declineService, current: { true })
        XCTAssertEqual(declineSession.reply, .closed)
        XCTAssertEqual(declineSession.actions, [])
        XCTAssertEqual(declinePort.calls.map(\.0), [.reservationStatus, .decline, .lookupDeclineReceipt])
        XCTAssertEqual(declinePort.calls[1].1, declinePort.calls[2].1)
        XCTAssertTrue(String(decoding: declinePort.calls[2].1, as: UTF8.self).contains(capturedDeclineId))

        let countdownJSON = Data(#"{"status":"countdown","matchId":"m1","generation":1,"participantSlot":"creator","selfReady":true,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000,"countdownDeadlineMs":12000,"reservationExpiresAtMs":14000}"#.utf8)
        let startedJSON = Data(#"{"status":"started","matchId":"m1","generation":1,"participantSlot":"creator","firstSlot":"creator","firstLetter":"A","startedAtMs":12000,"deadlineMs":42000,"lexiconVersion":"synthetic-en-v1","language":"en","format":"classic","timing":"fixed-live","turnDurationMs":30000}"#.utf8)
        let startPort = Port([countdownJSON, nil, startedJSON])
        let startService = PrivateCallWireService(port: startPort)
        let startSession = ParticipantSession()
        await startSession.send(.reservationStatus, rendered: startSession.revision, reservation: reservation,
                                slot: "creator", version: "synthetic-en-v1", service: startService, current: { true })
        await startSession.send(.startForParticipant, rendered: startSession.revision, reservation: reservation,
                                slot: "creator", version: "synthetic-en-v1", service: startService, current: { true })
        XCTAssertEqual(startSession.actions, [.lookupParticipantStartReceipt])
        XCTAssertNil(startSession.pendingLookupRequestId)
        await startSession.send(.startForParticipant, rendered: startSession.revision, reservation: reservation,
                                slot: "creator", version: "synthetic-en-v1", service: startService, current: { true })
        XCTAssertEqual(startPort.calls.count, 2)
        await startSession.send(.lookupParticipantStartReceipt, rendered: startSession.revision, reservation: reservation,
                                slot: "creator", version: "synthetic-en-v1", service: startService, current: { true })
        guard case .started(firstSlot: "creator", letter: "A", started: 12000, deadline: 42000)? = startSession.reply else {
            return XCTFail("expected started reply")
        }
        XCTAssertEqual(startSession.actions, [])
        XCTAssertEqual(startPort.calls.map(\.0), [.reservationStatus, .startForParticipant, .lookupParticipantStartReceipt])
    }

    func testParticipantSessionRetiresOnScopeOrServiceSwap() async throws {
        let reservedJSON = Data(#"{"status":"reserved","matchId":"m1","generation":1,"participantSlot":"creator","selfReady":false,"otherReady":true,"observedAtMs":10000,"readyDeadlineMs":25000}"#.utf8)
        let service1 = PrivateCallWireService(port: Port([reservedJSON]))
        let port2 = Port([reservedJSON])
        let service2 = PrivateCallWireService(port: port2)
        let reservation = PrivateCallReservation(matchId: "m1", generation: 1, readyDeadlineMs: 25000)
        let session = ParticipantSession()
        await session.send(.reservationStatus, rendered: session.revision, reservation: reservation,
                           slot: "creator", version: "synthetic-en-v1", service: service1, current: { true })
        // Swapping service must retire and never invoke service2.
        await session.send(.reservationStatus, rendered: session.revision, reservation: reservation,
                           slot: "creator", version: "synthetic-en-v1", service: service2, current: { true })
        XCTAssertTrue(port2.calls.isEmpty)
        XCTAssertEqual(session.actions, [])
        // Even switching back to service1 must remain retired.
        await session.send(.reservationStatus, rendered: session.revision, reservation: reservation,
                           slot: "creator", version: "synthetic-en-v1", service: service1, current: { true })
        XCTAssertEqual(session.actions, [])
    }

    func testReservedRetirementTransitionsToReservedUnknownAndCannotShare() async throws {
        let created = try response("create", status: "waiting")
        let reserved = try response("creatorStatus", status: "reserved")
        let port = Port([created, reserved])
        let service = PrivateCallWireService(port: port)
        let state = PrivateCallCreatorController()
        let obj = NSObject()
        let s = scope(obj, service: service)
        let visit1 = UUID()
        XCTAssertTrue(state.mount(scope: s, visit: visit1))
        await state.create(rendered: state.revision, lexiconVersion: s.lexiconVersion,
                           service: service, current: { state.allowsVisit(visit1) })
        await state.status(rendered: state.revision, service: service, share: false,
                           current: { state.allowsVisit(visit1) }, publishShare: { _ in XCTFail("no share") })
        guard case .reserved(let callId, let reservation) = state.stage else {
            return XCTFail("expected reserved")
        }
        state.retire(expected: visit1)
        XCTAssertEqual(state.stage, .reservedUnknown(callId: callId, reservation: reservation))
        let visit2 = UUID()
        XCTAssertTrue(state.mount(scope: s, visit: visit2))
        await state.status(rendered: state.revision, service: service, share: true,
                           current: { state.allowsVisit(visit2) }, publishShare: { _ in XCTFail("no share after reservation") })
        XCTAssertEqual(port.calls.map(\.0), [.create, .creatorStatus])
    }
}
