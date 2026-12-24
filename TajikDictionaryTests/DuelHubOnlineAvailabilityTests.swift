import Foundation
import XCTest
@testable import TajikDictionary

final class DuelHubOnlineAvailabilityTests: XCTestCase {
    func testUnboundProviderCannotStartRankedOrChampionshipSearch() {
        XCTAssertFalse(DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: false, championship: false))
        XCTAssertFalse(DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: false, championship: true))
        XCTAssertFalse(DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: true, championship: true))
        XCTAssertTrue(DuelHubOnlineAvailability.permitsRankedSearch(hasQueueService: true, championship: false))
    }

    func testBannerAdmissionOnlyInExactIdleLobby() {
        func allowed(current: Bool = true, cover: Bool = false, lease: Bool = false,
                     incoming: Bool = false, privateIdle: Bool = true, privateBusy: Bool = false,
                     legacy: Bool = false, alert: Bool = false) -> Bool {
            DuelLobbyIdleAdmission.allows(hasCurrentAdultMount: current, hasActiveCover: cover,
                hasOutstandingRankedLease: lease, hasIncomingInvitation: incoming,
                privateCallIdle: privateIdle, privateCallBusy: privateBusy,
                hasPendingLegacyInvite: legacy, hasAlert: alert)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(current: false))
        XCTAssertFalse(allowed(cover: true))
        XCTAssertFalse(allowed(lease: true))
        XCTAssertFalse(allowed(incoming: true))
        XCTAssertFalse(allowed(privateIdle: false))
        XCTAssertFalse(allowed(privateBusy: true))
        XCTAssertFalse(allowed(legacy: true))
        XCTAssertFalse(allowed(alert: true))
    }

    @MainActor
    func testUnconfirmedRankedLeaseNeverLooksIdle() {
        let book = RankedQueueLeaseBook<String>()
        let key = RankedQueueKey(generation: UUID(), language: "en", timerPolicy: "per_turn_45s",
                                 matchFormat: "classic", topicFilter: "", championship: false)
        let now = ContinuousClock.now
        XCTAssertFalse(book.hasOutstandingLease)
        XCTAssertTrue(book.begin(key, owner: "synthetic-owner", now: now))
        XCTAssertTrue(book.hasOutstandingLease)
        book.unknown(key)
        XCTAssertTrue(book.hasOutstandingLease)
        XCTAssertEqual(book.beginRecovery(owner: "synthetic-owner"), key)
        XCTAssertTrue(book.hasOutstandingLease)
        XCTAssertTrue(book.cleared(key, echoed: key))
        XCTAssertFalse(book.hasOutstandingLease)
    }

    func testArchiveNeverClaimsEmptyOrShowsStaleResultsBeforeConfirmedResponse() {
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: true, confirmed: false, hasResults: false), .loading)
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: false, confirmed: false, hasResults: false), .unavailable)
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: false, confirmed: false, hasResults: true), .unavailable)
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: true, confirmed: true, hasResults: true), .loading)
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: false, confirmed: true, hasResults: false), .confirmedEmpty)
        XCTAssertEqual(DuelHubArchivePresentation.resolve(loading: false, confirmed: true, hasResults: true), .results)
    }
    private func archive(_ raw: String, status: Int = 200,
                         url: String = ChampionsArchiveResponse.endpoint) -> ChampionsArchiveResponse? {
        ChampionsArchiveResponse.admit(Data(raw.utf8), statusCode: status, responseURL: URL(string: url))
    }

    func testExactRevisionedArchiveAndConfirmedEmpty() throws {
        let empty = try XCTUnwrap(archive(#"{"revision":1,"weeks":[]}"#))
        XCTAssertEqual(empty.revision, 1)
        XCTAssertTrue(empty.weeks.isEmpty)
        let populated = try XCTUnwrap(archive(#"{"revision":2,"weeks":[{"week":"2024-12-30","winners":["Learner1","Bob 2"]},{"week":"2024-12-23","winners":["CD3"]}]}"#))
        XCTAssertEqual(populated.sortedWeeks.map(\.week), ["2024-12-30", "2024-12-23"])
        XCTAssertEqual(populated.sortedWeeks[0].winners, ["Learner1", "Bob 2"])
        XCTAssertTrue(ChampionsArchiveResponse.isCanonicalMonday("0001-01-01"))
        XCTAssertTrue(ChampionsArchiveResponse.isCanonicalMonday("2024-12-30"))
        XCTAssertFalse(ChampionsArchiveResponse.isCanonicalMonday("2024-02-30"))
        XCTAssertFalse(ChampionsArchiveResponse.isCanonicalMonday("2024-12-31"))
        XCTAssertTrue(populated.follows(revision: empty.revision, weeks: empty.sortedWeeks))
        XCTAssertTrue(populated.follows(revision: populated.revision, weeks: populated.sortedWeeks))
        XCTAssertFalse(populated.follows(revision: populated.revision, weeks: empty.sortedWeeks))
        XCTAssertFalse(empty.follows(revision: populated.revision, weeks: populated.sortedWeeks))
    }

    func testMalformedArchiveCannotShowEmptyOrAnyUnapprovedRow() {
        let invalid = [
            #"{"weeks":[]}"#,
            #"{"revision":0,"weeks":[]}"#,
            #"{"revision":-1,"weeks":[]}"#,
            #"{"revision":true,"weeks":[]}"#,
            #"{"revision":1.0,"weeks":[]}"#,
            #"{"revision":9007199254740992,"weeks":[]}"#,
            #"{"revision":1,"revision":2,"weeks":[]}"#,
            #"{"revision":1,"weeks":[],"unknown":true}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":[]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":["AA","BB","CC","DD"]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":["AA"]},{"week":"2024-12-30","winners":["BB"]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-31","winners":["AA"]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":["A"]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":["AA  BB"]}]}"#,
            #"{"revision":1,"weeks":[{"week":"2024-12-30","winners":["AA"],"rank":1}]}"#
        ]
        for raw in invalid { XCTAssertNil(archive(raw), raw) }
        XCTAssertNil(archive(String(repeating: " ", count: ChampionsArchiveResponse.maxBytes + 1)))
    }

    func testOnlyExactStaticResponseURLAndSuccessStatusAdmit() {
        let raw = #"{"revision":1,"weeks":[]}"#
        XCTAssertNotNil(archive(raw))
        XCTAssertNil(archive(raw, status: 302))
        XCTAssertNil(archive(raw, status: 404))
        XCTAssertNil(archive(raw, url: "https://other.example/champions.json"))
        XCTAssertNil(archive(raw, url: ChampionsArchiveResponse.endpoint + "?extra=1"))
        XCTAssertNil(ChampionsArchiveResponse.admit(Data(raw.utf8), statusCode: 200, responseURL: nil))
    }
}
