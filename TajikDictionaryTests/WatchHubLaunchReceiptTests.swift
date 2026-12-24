import Foundation
import XCTest
@testable import TajikDictionary

final class WatchHubLaunchReceiptTests: XCTestCase {
    private func owner(activation: UUID, mode: DictionaryMode = .tjEn,
                       identity: NSObject, context: NSObject) -> WordGameLaunchOrigin {
        .init(owner: .init(settingsID: ObjectIdentifier(identity), profileID: "test-owner",
                          createdAtMs: 7, kind: .adult, activation: activation,
                          contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(context)),
              practiceSessionID: activation, mode: mode)
    }

    private func lesson(id: String = "lesson-1", cue: String = "a", asset: String? = "clip.mp3") -> MediaLesson {
        .init(id: id, seriesId: "series-1", sequenceNo: 1, kind: "dialogue",
              title: "Fixture", objective: "Listen", cefrLevel: "A1",
              durationSec: 2, hlsUrl: nil, audioOnlyUrl: asset,
              cues: [.init(startMs: 0, endMs: 2000, text: cue, tokens: [])],
              questions: [])
    }

    private func catalog(_ lessons: [MediaLesson], version: String = "fixture", schema: Int = 1) -> MediaCatalogSeed {
        .init(schemaVersion: schema, pilotVersion: version, series: [], lessons: lessons)
    }

    func testExactLessonIdentityAndVersionMustRemainCurrent() {
        let settings = NSObject(), context = NSObject()
        let owner = owner(activation: UUID(), identity: settings, context: context)
        let value = lesson()
        let route = WatchHubRoute(owner: owner, visit: UUID(), repositoryID: nil)
        let receipt = WatchLessonLaunchReceipt(id: UUID(), route: route, lesson: value,
                                              schemaVersion: 1, pilotVersion: Array("fixture".utf8), audioOnly: true)
        XCTAssertTrue(receipt.admits(owner: owner, catalog: catalog([value])))
        XCTAssertFalse(receipt.admits(owner: nil, catalog: catalog([value])))
        XCTAssertFalse(receipt.admits(owner: owner, catalog: catalog([value], version: "replacement")))
        XCTAssertFalse(receipt.admits(owner: owner, catalog: catalog([value], schema: 2)))
        XCTAssertFalse(receipt.admits(owner: owner, catalog: catalog([value, value])))
        XCTAssertFalse(receipt.admits(owner: owner, catalog: catalog([lesson(cue: "changed")])))
        XCTAssertFalse(receipt.admits(owner: owner, catalog: catalog([lesson(asset: nil)])))
    }

    func testSameIDReplacementAndOwnerABARejectBeforePresentation() {
        let settings = NSObject(), context = NSObject()
        let first = owner(activation: UUID(), identity: settings, context: context)
        let replacement = owner(activation: UUID(), identity: settings, context: context)
        let value = lesson()
        let receipt = WatchLessonLaunchReceipt(id: UUID(), route: .init(owner: first, visit: UUID(), repositoryID: nil),
                                              lesson: value, schemaVersion: 1,
                                              pilotVersion: Array("fixture".utf8), audioOnly: false)
        XCTAssertFalse(receipt.admits(owner: replacement, catalog: catalog([value])))
        XCTAssertFalse(receipt.admits(owner: first, catalog: catalog([lesson(id: "lesson-2")])))
        XCTAssertFalse(receipt.admits(owner: first, catalog: nil))
    }

    func testCanonicallyEquivalentButByteDifferentCueDoesNotRebind() {
        let original = lesson(cue: "\u{00E9}")
        let changed = lesson(cue: "e\u{0301}")
        XCTAssertEqual(original, changed)
        XCTAssertFalse(WatchLessonLaunchReceipt.sameLesson(original, changed))
    }
    func testInitialMountMustBeAcknowledgedBeforeRetirementAndCannotRevive() {
        let id = UUID()
        var pending = WatchInitialMountGate(id: id)
        XCTAssertTrue(pending.permits(id: id, current: true, foreground: true))
        XCTAssertFalse(pending.permits(id: id, current: true, foreground: false))
        XCTAssertFalse(pending.admit(id: UUID(), current: true))
        pending.retirePending()
        XCTAssertFalse(pending.permits(id: id, current: true, foreground: true))
        XCTAssertFalse(pending.admit(id: id, current: true))

        var mounted = WatchInitialMountGate(id: id)
        XCTAssertTrue(mounted.admit(id: id, current: true))
        mounted.retirePending()
        XCTAssertTrue(mounted.permits(id: id, current: true, foreground: false))
        XCTAssertFalse(mounted.permits(id: id, current: false, foreground: true))
        XCTAssertFalse(mounted.admit(id: id, current: true))
        var stale = WatchInitialMountGate(id: id)
        XCTAssertFalse(stale.admit(id: id, current: false))
        XCTAssertFalse(stale.admit(id: id, current: true))
    }
    func testOriginalSegmentCannotRebindPendingReceiptAtEqualOwnerRepositoryAndVisit() {
        let settings = NSObject(), context = NSObject()
        let mounted = owner(activation: UUID(), identity: settings, context: context)
        let visit = UUID()
        let videos = WatchHubRoute(owner: mounted, visit: visit, repositoryID: nil, segment: .videos)
        let read = WatchHubRoute(owner: mounted, visit: visit, repositoryID: nil, segment: .read)
        XCTAssertNotEqual(videos, read)
        var pending = WatchInitialMountGate(id: visit)
        XCTAssertFalse(pending.admit(id: visit, current: videos == read))
        XCTAssertFalse(pending.admit(id: visit, current: true))
        var mountedGate = WatchInitialMountGate(id: visit)
        XCTAssertTrue(mountedGate.admit(id: visit, current: videos == videos))
        // A genuine mounted cover need not retain visible parent route.
        XCTAssertTrue(mountedGate.permits(id: visit, current: true, foreground: false))
    }

    func testPresentationOccupancyPreventsOverlappingSeriesMediaAndCompanionLeases() {
        XCTAssertTrue(WatchPresentationOccupancy(series: false, media: false, companion: false).vacant)
        for occupied in [
            WatchPresentationOccupancy(series: true, media: false, companion: false),
            .init(series: false, media: true, companion: false),
            .init(series: false, media: false, companion: true),
            .init(series: true, media: true, companion: false),
            .init(series: true, media: false, companion: true)
        ] { XCTAssertFalse(occupied.vacant) }
        XCTAssertTrue(WatchPresentationOccupancy(series: true, media: false, companion: false).permitsSeriesSelection)
        XCTAssertFalse(WatchPresentationOccupancy(series: true, media: true, companion: false).permitsSeriesSelection)
        XCTAssertFalse(WatchPresentationOccupancy(series: true, media: false, companion: true).permitsSeriesSelection)
        XCTAssertFalse(WatchPresentationOccupancy(series: false, media: false, companion: false).permitsSeriesSelection)
    }
}
