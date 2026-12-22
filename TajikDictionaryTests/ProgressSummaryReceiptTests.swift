import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class ProgressSummaryReceiptTests: XCTestCase {
    func testFrozenSourceRejectsOtherLearnerStoreRoleRestoreAndSession() {
        let settings = NSObject()
        let modelContext = NSObject()
        let container = NSObject()
        let otherSettings = NSObject()
        let otherContext = NSObject()
        let otherContainer = NSObject()
        let activation = UUID()
        let session = UUID()
        func owner(id: String = "learner", createdAt: Int64 = 1, kind: ProfileKind = .adult,
                   settingsID: ObjectIdentifier? = nil, contextID: ObjectIdentifier? = nil,
                   containerID: ObjectIdentifier? = nil, epoch: UUID? = nil) -> WordGameMountedOwner {
            .init(settingsID: settingsID ?? ObjectIdentifier(settings),
                  profileID: id, createdAtMs: createdAt, kind: kind, activation: epoch ?? activation,
                  contextID: contextID ?? ObjectIdentifier(modelContext),
                  containerID: containerID ?? ObjectIdentifier(container))
        }
        let source = WordGameLaunchOrigin(owner: owner(), practiceSessionID: session, mode: .tjEn)
        func observed(_ owner: WordGameMountedOwner, sessionID: UUID? = nil,
                      mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
            .init(owner: owner, practiceSessionID: sessionID ?? session, mode: mode)
        }
        XCTAssertTrue(ProgressSummaryReceipt.matches(source, source))
        XCTAssertFalse(ProgressSummaryReceipt.matches(source, nil))
        for changed in [
            owner(id: "other"), owner(createdAt: 2), owner(kind: .child), owner(epoch: UUID()),
            owner(settingsID: ObjectIdentifier(otherSettings)),
            owner(contextID: ObjectIdentifier(otherContext)),
            owner(containerID: ObjectIdentifier(otherContainer)),
        ] {
            XCTAssertFalse(ProgressSummaryReceipt.matches(source, observed(changed)))
        }
        XCTAssertFalse(ProgressSummaryReceipt.matches(source, observed(owner(), sessionID: UUID())))
        XCTAssertFalse(ProgressSummaryReceipt.matches(source, observed(owner(), mode: .tjRu)))
        // Same mounted learner may form a new receipt after intentional mode selection,
        // but a previous summary can never adopt it.
        XCTAssertTrue(ProgressSummaryReceipt.sameOwner(source.owner, owner()))
        let child = observed(owner(kind: .child))
        XCTAssertTrue(ProgressSummaryReceipt.matches(child, child))
    }

    func testByteDistinctCanonicallyEquivalentProfileIDsNeverMatch() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let epoch = UUID()
        let session = UUID()
        func origin(_ id: String) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: ObjectIdentifier(settings), profileID: id, createdAtMs: 1,
                               kind: .adult, activation: epoch, contextID: ObjectIdentifier(context),
                               containerID: ObjectIdentifier(container)),
                  practiceSessionID: session, mode: .tjEn)
        }
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        XCTAssertEqual(composed, decomposed)
        XCTAssertFalse(composed.utf8.elementsEqual(decomposed.utf8))
        XCTAssertFalse(ProgressSummaryReceipt.sameOwner(origin(composed).owner, origin(decomposed).owner))
        XCTAssertFalse(ProgressSummaryReceipt.matches(origin(composed), origin(decomposed)))
    }

    func testUnknownStoreCannotCaptureOrEvenEvaluateSummaryClosures() throws {
        let suite = "ProgressReceipt-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let profile = settings.activeProfile
        let mounted = SavedWordProfileOrigin(profileID: profile.id, activation: settings.savedWordActivation,
                                              containerID: ObjectIdentifier(container))
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
        var reads = 0
        XCTAssertNil(ProgressSummaryReceipt.capture(settings: settings, context: context,
            mountedOrigin: mounted, summary: {
                reads += 1
                return WordGameEngine.computeSummary(progress: [], logs: [], dailyGoal: 5,
                    lexiconStats: .fallback, placementLevel: nil, placementBaselineWords: 0)
            }, vocabularyCount: {
                reads += 1
                return 0
            }))
        XCTAssertEqual(reads, 0)
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
    }
}
