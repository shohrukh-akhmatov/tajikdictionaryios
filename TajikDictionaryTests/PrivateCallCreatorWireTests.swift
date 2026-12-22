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
        XCTAssertEqual(count, 10) // Creator-only subset, no invented accept/start UI.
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

    private func scope(_ object: NSObject, profile: String = "adult", session: UUID = UUID()) -> PrivateCallMountedScope {
        let identity = ObjectIdentifier(object)
        let owner = WordGameMountedOwner(settingsID: identity, profileID: profile, createdAtMs: 1,
            kind: .adult, activation: session, contextID: identity, containerID: identity)
        return .init(owner: .init(owner: owner, practiceSessionID: session, mode: .tjEn),
                     activeProfileID: Data(profile.utf8), repository: object,
                     lexiconVersion: "synthetic-en-v1", service: object)
    }

    func testRetiredShareRecoversOnlyOriginalCallAndReservationWithoutBearer() async throws {
        let waiting = try response("create", status: "waiting")
        let reserved = try response("creatorStatus", status: "reserved")
        let port = Port([waiting, reserved])
        let service = PrivateCallWireService(port: port)
        let object = NSObject()
        let original = scope(object)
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
        XCTAssertFalse(state.mount(scope: scope(object, profile: "other"), visit: UUID()))
        XCTAssertFalse(state.mount(scope: original, visit: UUID())) // No remint after owner change.
        XCTAssertEqual(state.stage, .unavailable)
    }

    func testKnownWaitingCanRecoverOnlyOriginalCreationRequest() async throws {
        let waiting = try response("create", status: "waiting")
        let status = try response("creatorStatus", status: "waiting")
        let port = Port([waiting, status, waiting])
        let service = PrivateCallWireService(port: port)
        let object = NSObject()
        let original = scope(object)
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
}
