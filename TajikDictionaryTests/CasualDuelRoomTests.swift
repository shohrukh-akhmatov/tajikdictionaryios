import XCTest
@testable import TajikDictionary

final class CasualDuelRoomTests: XCTestCase {
    private func room(_ fields: [String: Any] = [:]) throws -> CasualDuelRoom {
        var data: [String: Any] = [
            "room": "e6269ab2-fe6f-4380-9225-ccc65b409787", "status": "active", "ready": true,
            "issue": "", "code": "", "letter": "e", "reason": "", "mine": true, "won": false, "seq": 1,
            "myMs": 30000, "theirMs": 27943, "remaining": 0, "words": ["apple"], "revoked": []
        ]
        data.merge(fields) { _, value in value }
        return try JSONDecoder().decode(CasualDuelRoom.self, from: JSONSerialization.data(withJSONObject: data))
    }

    func testOnlineWordsUseBundledLexicon() throws {
        let url = try PortableXCTestResources.app("duel_lexicon_v2", ext: "json")
        let engine = try DuelWordEngine(url: url)
        XCTAssertTrue(try room().isValid)
        XCTAssertTrue(try room().permits("egg", engine: engine))
        XCTAssertFalse(try room().permits("dog", engine: engine))
        XCTAssertFalse(try room().permits("egg!", engine: engine))
        XCTAssertFalse(try room(["mine": false]).permits("egg", engine: engine))
        XCTAssertFalse(try room(["letter": "a"]).permits("apple", engine: engine))
    }

    func testRejectsBrokenRoom() throws {
        XCTAssertFalse(try room(["status": "unknown"]).isValid)
        XCTAssertFalse(try room(["seq": 10]).isValid)
        XCTAssertFalse(try room(["words": ["invalid chat"]]).isValid)
        XCTAssertFalse(try room(["myMs": 31000]).isValid)
    }
}
