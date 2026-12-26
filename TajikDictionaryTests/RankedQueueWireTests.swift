import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class RankedQueueWireTests: XCTestCase {
    private let objects = [NSObject(), NSObject(), NSObject()]
    private let server = "11111111-1111-4111-8111-111111111111"
    private let otherServer = "22222222-2222-4222-8222-222222222222"
    private let reservation = "33333333-3333-4333-8333-333333333333"

    private func binding(epoch: String = "owner-epoch", child: Bool = false) -> RankedQueueTrustedBinding {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: "adult",
            createdAtMs: 1, kind: child ? .child : .adult, activation: UUID(),
            contextID: ObjectIdentifier(objects[1]), containerID: ObjectIdentifier(objects[2]))
        return .init(providerID: UUID(), owner: .init(owner: owner, practiceSessionID: UUID(), mode: .tjRu),
                     uid: "firebase-uid", installID: "registered-install", ownerEpoch: epoch)
    }

    private func key(language: String = "en", topic: String = "", champ: Bool = false,
                     timer: String = "chess_30s") -> RankedQueueKey {
        .init(generation: UUID(), language: language, timerPolicy: timer,
              matchFormat: "classic", topicFilter: topic, championship: champ)
    }

    private func ticket(_ status: String, generation: String? = nil, expiry: Int = 123456) -> Data {
        Data("{\"status\":\"\(status)\",\"ticketGeneration\":\"\(generation ?? server)\",\"expiresAtMs\":\(expiry)}".utf8)
    }

    private func offered(yours: Bool = false, theirs: Bool = false, id: String? = nil,
                         expiry: Int = 123456, alias: String = "Дилноза") -> Data {
        let both = yours && theirs
        return Data("{\"status\":\"\(both ? "both_ready" : "reservation")\",\"ticketGeneration\":\"\(server)\",\"reservationId\":\"\(id ?? reservation)\",\"expiresAtMs\":\(expiry),\"yourReady\":\(yours),\"opponentReady\":\(theirs),\"opponentAlias\":\"\(alias)\",\"startAuthorized\":\(both)}".utf8)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private final class Port: RankedQueueBytePort {
        var binding: RankedQueueTrustedBinding?
        var replies: [Data]
        var calls: [Data] = []
        var dispatch = true
        var afterDispatch: (() -> Void)?
        init(_ binding: RankedQueueTrustedBinding, replies: [Data]) { self.binding = binding; self.replies = replies }
        func currentBinding() -> RankedQueueTrustedBinding? { binding }
        func invokeDuelMatchmake(body: Data, binding expected: RankedQueueTrustedBinding,
                                 admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data {
            guard expected == binding, !replies.isEmpty else { throw CancellationError() }
            if dispatch {
                guard admitDispatch() else { throw CancellationError() }
                XCTAssertFalse(admitDispatch()) // a port cannot dispatch twice
                calls.append(body)
                afterDispatch?()
            }
            return replies.removeFirst()
        }
    }

    func testExactBackendRequestKeepsLocalOperationSeparateFromServerTicket() throws {
        let local = key()
        let body = try object(XCTUnwrap(RankedQueueWire.enqueue(local, installID: "registered-install")))
        XCTAssertEqual(Set(body.keys), ["action", "installId", "opId", "language", "timerPolicy", "matchFormat", "championship"])
        XCTAssertEqual(body["opId"] as? String, local.generation.uuidString.lowercased())
        XCTAssertEqual(body["matchFormat"] as? String, "classic")
        XCTAssertEqual(body["timerPolicy"] as? String, "chess_30s")
        XCTAssertNil(body["ticketGeneration"])
        XCTAssertNil(RankedQueueWire.enqueue(key(language: "ru"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(topic: "unknown"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(champ: true), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(timer: "chess_45s"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(timer: "per_turn_30s"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(timer: "per_turn_45s"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(key(timer: "per_turn_60s"), installID: "registered-install"))
        XCTAssertNil(RankedQueueWire.enqueue(local, installID: "__internal__"))
        let cancel = try object(XCTUnwrap(RankedQueueWire.command(.cancel, installID: "registered-install", generation: server)))
        XCTAssertEqual(Set(cancel.keys), ["action", "installId", "ticketGeneration"])
        XCTAssertEqual(cancel["ticketGeneration"] as? String, server)
        XCTAssertNil(RankedQueueWire.command(.ready, installID: "registered-install", generation: server))
        let ready = try object(XCTUnwrap(RankedQueueWire.command(.ready, installID: "registered-install", generation: server, reservationID: reservation)))
        XCTAssertEqual(Set(ready.keys), ["action", "installId", "ticketGeneration", "reservationId"])
        XCTAssertEqual(ready["reservationId"] as? String, reservation)
    }

    func testStrictRepliesRejectDuplicateMalformedAndInventedLiveMatches() throws {
        XCTAssertEqual(RankedQueueWire.decode(ticket("queued")), .ticket(.queued, generation: server, expiresAtMs: 123456))
        if case .reservation(let view)? = RankedQueueWire.decode(offered(yours: true, theirs: true)) {
            XCTAssertEqual(view.state, .bothReady)
            XCTAssertTrue(view.startAuthorized)
            XCTAssertEqual(view.opponentAlias, "Дилноза")
        } else { XCTFail("Expected both-ready reservation, never active match") }
        for raw in [
            "{\"status\":\"queued\",\"status\":\"cancelled\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":123}",
            "{\"status\":\"queued\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":true}",
            "{\"status\":\"queued\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":1.0}",
            "{\"status\":\"queued\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":9007199254740992}",
            "{\"status\":\"matched\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":123}",
            "{\"status\":\"queued\",\"ticketGeneration\":\"\(server)\",\"expiresAtMs\":123,\"match\":{}}",
            "{\"status\":\"reservation\",\"ticketGeneration\":\"\(server)\",\"reservationId\":\"\(reservation)\",\"expiresAtMs\":123,\"yourReady\":false,\"opponentReady\":false,\"opponentAlias\":\"a\\u0000b\",\"startAuthorized\":false}",
            "{\"status\":\"reservation\",\"ticketGeneration\":\"\(server)\",\"reservationId\":\"\(reservation)\",\"expiresAtMs\":123,\"yourReady\":false,\"opponentReady\":false,\"opponentAlias\":\"Learner\",\"startAuthorized\":true}"
        ] { XCTAssertNil(RankedQueueWire.decode(Data(raw.utf8)), raw) }
        XCTAssertNil(RankedQueueWire.decode(offered(id: server)))
        XCTAssertNil(RankedQueueWire.decode(offered(alias: "e\u{301}")))
        XCTAssertNotEqual(RankedQueueWire.decode(offered(alias: "가가")),
                          RankedQueueWire.decode(offered(alias: "\u{1100}\u{1161}\u{1100}\u{1161}")))
        XCTAssertNil(RankedQueueWire.decode(Data(repeating: 32, count: 4097)))
    }

    func testQueueCancelRecoveryUsesOnlyExactServerGenerationAndTerminalReply() async throws {
        let b = binding(), local = key()
        let port = Port(b, replies: [ticket("queued"), ticket("cancelled", generation: otherServer),
            ticket("cancelled", expiry: 123457), ticket("cancelled")])
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        if case .waiting(let echoed) = await service.enqueue(local, admits: { true }) {
            XCTAssertEqual(echoed, local)
        } else { XCTFail("Expected verified queue acknowledgement") }
        if case .unconfirmed = await service.cancel(local, admits: { true }) {} else { XCTFail("Wrong ticket cleared") }
        if case .unconfirmed = await service.recover(local, admits: { true }) {} else { XCTFail("Changed ticket expiry cleared") }
        if case .cleared(let echoed) = await service.recover(local, admits: { true }) {
            XCTAssertEqual(echoed, local)
        } else { XCTFail("Exact terminal recovery required") }
        XCTAssertEqual(port.calls.count, 4)
        let commands = try port.calls.map(object)
        XCTAssertEqual(commands[0]["opId"] as? String, local.generation.uuidString.lowercased())
        XCTAssertEqual(commands[1]["ticketGeneration"] as? String, server)
        XCTAssertEqual(commands[2]["ticketGeneration"] as? String, server)
        XCTAssertEqual(commands[2]["action"] as? String, "cancel")
        XCTAssertEqual(commands[3]["ticketGeneration"] as? String, server)
    }

    func testUnknownInitialAckAndUndispatchedReplyNeverReenqueueOrClear() async throws {
        let local = key()
        let port = Port(binding(), replies: [ticket("queued")])
        port.dispatch = false
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        if case .unconfirmed = await service.enqueue(local, admits: { true }) {} else { XCTFail("Undispatched reply accepted") }
        port.dispatch = true
        if case .unconfirmed = await service.recover(local, admits: { true }) {} else { XCTFail("Unknown generation cleared") }
        if case .unconfirmed = await service.enqueue(key(), admits: { true }) {} else { XCTFail("Second enqueue admitted") }
        XCTAssertTrue(port.calls.isEmpty)
    }

    func testReservationRequiresExplicitPreviewAndReadyNeverProducesMatch() async throws {
        let local = key()
        let port = Port(binding(), replies: [offered(), offered(), offered(yours: true, theirs: true)])
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        if case .unconfirmed = await service.enqueue(local, admits: { true }) {} else { XCTFail("Reservation was treated as live match") }
        XCTAssertEqual(port.calls.count, 1)
        let maybePreview = await service.preview(local, admits: { true })
        let preview = try XCTUnwrap(maybePreview)
        let ready = await service.ready(preview, admits: { true })
        XCTAssertEqual(ready?.state, .bothReady)
        XCTAssertTrue(ready?.startAuthorized == true)
        let replay = await service.ready(preview, admits: { true })
        XCTAssertNil(replay)
        XCTAssertEqual(try port.calls.map { try object($0)["action"] as? String }, ["enqueue", "preview", "ready"])
    }

    func testReservationIdentityExpiryAliasAndReadyBitsCannotRegress() async throws {
        let local = key()
        let port = Port(binding(), replies: [
            offered(theirs: true), offered(theirs: true, alias: "Other"),
            offered(theirs: true, expiry: 123457), offered(),
            offered(theirs: true), offered(yours: true, theirs: true),
            offered(theirs: true), offered(theirs: true), offered(yours: true, theirs: true)
        ])
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        if case .unconfirmed = await service.enqueue(local, admits: { true }) {} else { XCTFail("Reservation not active match") }
        for _ in 0..<3 {
            let changed = await service.preview(local, admits: { true })
            XCTAssertNil(changed)
        }
        let same = await service.preview(local, admits: { true })
        let preview = try XCTUnwrap(same)
        let ready = await service.ready(preview, admits: { true })
        XCTAssertEqual(ready?.state, .bothReady)
        if case .unconfirmed = await service.observe(local, admits: { true }) {} else { XCTFail("Old reservation not active match") }
        let stale = await service.preview(local, admits: { true })
        XCTAssertNil(stale)
        let confirmed = await service.preview(local, admits: { true })
        XCTAssertTrue(confirmed?.reservation.yourReady == true)
        XCTAssertTrue(confirmed?.reservation.opponentReady == true)
        XCTAssertEqual(port.calls.count, 9)
    }

    func testCancelCannotAdoptReservationAndExplicitDeclineNeedsExactTerminalReceipt() async throws {
        let local = key()
        let port = Port(binding(), replies: [offered(), offered(), ticket("cancelled"), ticket("cancelled"), ticket("declined")])
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        if case .unconfirmed = await service.enqueue(local, admits: { true }) {} else { XCTFail("Reservation not active match") }
        if case .unconfirmed = await service.cancel(local, admits: { true }) {} else { XCTFail("Nonterminal cancel accepted") }
        if case .unconfirmed = await service.cancel(local, admits: { true }) {} else { XCTFail("Queued terminal cannot clear reservation") }
        if case .unconfirmed = await service.decline(local, admits: { true }) {} else { XCTFail("Wrong terminal action accepted") }
        if case .cleared(let echoed) = await service.decline(local, admits: { true }) { XCTAssertEqual(echoed, local) }
        else { XCTFail("Expected exact confirmed decline") }
        let commands = try port.calls.map(object)
        XCTAssertEqual(commands[3]["action"] as? String, "decline")
        XCTAssertEqual(commands[3]["reservationId"] as? String, reservation)
        XCTAssertEqual(commands[4]["ticketGeneration"] as? String, server)
    }

    func testReplacedBindingOrRetiredCallerCannotPublish() async throws {
        let local = key()
        let port = Port(binding(), replies: [ticket("queued")])
        let service = try XCTUnwrap(RankedQueueWireService(port: port))
        port.afterDispatch = { port.binding = self.binding(epoch: "replacement") }
        if case .unconfirmed = await service.enqueue(local, admits: { true }) {} else { XCTFail("Replaced binding accepted") }
        if case .unconfirmed = await service.cancel(local, admits: { true }) {} else { XCTFail("Replaced binding cleared") }
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertNil(RankedQueueWireService(port: Port(binding(child: true), replies: [])))

        let retiredPort = Port(binding(), replies: [ticket("queued")])
        let retiredService = try XCTUnwrap(RankedQueueWireService(port: retiredPort))
        var current = true
        retiredPort.afterDispatch = { current = false }
        if case .unconfirmed = await retiredService.enqueue(local, admits: { current }) {} else { XCTFail("Stale caller published") }
        XCTAssertEqual(retiredPort.calls.count, 1)
    }
}
