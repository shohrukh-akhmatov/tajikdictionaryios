import Foundation
import XCTest
@testable import TajikDictionary

final class VoiceSearchAdmissionTests: XCTestCase {
    func testReservationBeforePermissionAndLateDrainDenyOverlap() throws {
        var generation = VoiceRecognitionGeneration()
        let rendered = generation.actionEpoch
        let first = try XCTUnwrap(generation.begin(renderedEpoch: rendered))
        XCTAssertNil(generation.begin(renderedEpoch: generation.actionEpoch))
        XCTAssertTrue(generation.owns(first))
        XCTAssertTrue(generation.retire(first))
        XCTAssertFalse(generation.owns(first))
        // System permission continuation has not returned. No second prompt.
        XCTAssertNil(generation.begin(renderedEpoch: generation.actionEpoch))
        XCTAssertTrue(generation.finishPermission(first))
        XCTAssertNil(generation.begin(renderedEpoch: rendered))
        let second = try XCTUnwrap(generation.begin(renderedEpoch: generation.actionEpoch))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(generation.finishPermission(first))
        XCTAssertFalse(generation.retire(first))
        XCTAssertTrue(generation.owns(second))
        XCTAssertTrue(generation.finishPermission(second))
        XCTAssertNil(generation.begin(renderedEpoch: generation.actionEpoch)) // still active
        let oldRendered = generation.actionEpoch
        XCTAssertTrue(generation.retire(second))
        XCTAssertNil(generation.begin(renderedEpoch: oldRendered))
        XCTAssertNotNil(generation.begin(renderedEpoch: generation.actionEpoch))
    }

    func testExactRouteRejectsVisitRevisionLanguageLocaleAndRawQueryABA() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let repository = NSObject()
        let activation = UUID()
        let session = UUID()
        let epoch = UUID()
        let visit = UUID()
        let revision = UUID()
        func owner(_ id: String = "learner", activationID: UUID? = nil) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: ObjectIdentifier(settings), profileID: id,
                               createdAtMs: 7, kind: .adult, activation: activationID ?? activation,
                               contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
                  practiceSessionID: session, mode: .tjEn)
        }
        func route(id: String = "learner", activationID: UUID? = nil, modeEpoch: UUID? = nil,
                   visitID: UUID? = nil, revisionID: UUID? = nil, language: AppLanguage = .english,
                   segment: DictionarySegment = .explore, locale: String = "en-US", query: String = "caf\u{00E9}") -> VoiceSearchRouteReceipt {
            .init(origin: .init(owner: owner(id, activationID: activationID), dictionaryMode: .tjEn,
                                dictionaryModeActivation: modeEpoch ?? epoch, repositoryID: ObjectIdentifier(repository)),
                  visit: visitID ?? visit, revision: revisionID ?? revision,
                  appLanguage: language, segment: segment, locale: locale, queryBytes: Data(query.utf8))
        }
        let original = route()
        XCTAssertTrue(original.matches(route()))
        XCTAssertFalse(original.matches(nil))
        for changed in [
            route(activationID: UUID()), route(modeEpoch: UUID()), route(visitID: UUID()),
            route(revisionID: UUID()), route(language: .russian), route(segment: .saved),
            route(segment: .history), route(locale: "ru-RU"),
            route(query: "cafe\u{0301}")
        ] {
            XCTAssertFalse(original.matches(changed))
        }
        // Swift String equality alone cannot authorize a raw profile ID.
        XCTAssertFalse(route(id: "caf\u{00E9}").matches(route(id: "cafe\u{0301}")))
    }
}

@MainActor
final class SearchFrameAdmissionTests: XCTestCase {
    func testRawQueryAndModeEpochRejectStaleFrames() {
        let epoch = UUID()
        let receipt = SearchFrameReceipt(generation: UUID(), queryBytes: Data("caf\u{00E9}".utf8),
                                         mode: .tjEn, modeActivation: epoch)
        XCTAssertTrue(receipt.matches(query: "caf\u{00E9}", mode: .tjEn, modeActivation: epoch))
        XCTAssertFalse(receipt.matches(query: "cafe\u{0301}", mode: .tjEn, modeActivation: epoch))
        XCTAssertFalse(receipt.matches(query: "caf\u{00E9}", mode: .tjEn, modeActivation: UUID()))
    }

    func testRealRepositoryCompletionAndABAInvalidateActionableFrame() async throws {
        let vm = SearchViewModel(repository: try DictionaryRepository())
        let mode = DictionaryMode.tjEn
        let epoch = UUID()
        let first = vm.beginSearch(query: "book", mode: mode, modeActivation: epoch)
        await vm.runSearchNow(first)
        XCTAssertNotNil(vm.currentFrame(query: "book", mode: mode, modeActivation: epoch))
        XCTAssertTrue(vm.admits(first, query: "book", mode: mode, modeActivation: epoch))

        let second = vm.beginSearch(query: "other", mode: mode, modeActivation: epoch)
        XCTAssertNil(vm.completedFrame)
        let third = vm.beginSearch(query: "book", mode: mode, modeActivation: epoch)
        XCTAssertNotEqual(first, third)
        await vm.runSearchNow(second)
        XCTAssertNil(vm.completedFrame)
        await vm.runSearchNow(third)
        XCTAssertFalse(vm.admits(first, query: "book", mode: mode, modeActivation: epoch))
        XCTAssertTrue(vm.admits(third, query: "book", mode: mode, modeActivation: epoch))
        XCTAssertFalse(vm.admits(third, query: "book", mode: mode, modeActivation: UUID()))
    }
}
