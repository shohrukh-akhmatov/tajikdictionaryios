import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class GrammarInlineLookupAdmissionTests: XCTestCase {
    func testOnlyOriginalModalStepOwnerAndRepositoryCanPublish() throws {
        let suite = "GrammarInlineLookup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let context = NSObject()
        let store = NSObject()
        let grammar = NSObject()
        let dictionary = NSObject()
        let replacement = NSObject()
        let profile = settings.activeProfile
        let activation = UUID()
        let practice = UUID()
        func owner(activation changedActivation: UUID? = nil, practice changedPractice: UUID? = nil) -> GrammarLessonVisitOrigin {
            let mounted = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profile.id,
                createdAtMs: profile.createdAtMs, kind: profile.kind, activation: changedActivation ?? activation,
                contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(store))
            return .init(launch: .init(owner: mounted, practiceSessionID: changedPractice ?? practice, mode: .tjEn),
                         repositoryID: ObjectIdentifier(grammar), topicBytes: Data("topic".utf8))
        }
        let captured = GrammarInlineLookupAdmission(id: UUID(), word: "engineer", owner: owner(),
            parentVisit: UUID(), retryGeneration: UUID(), step: 1, stepNavigation: UUID(),
            dictionaryRepositoryID: ObjectIdentifier(dictionary))
        func matches(active: GrammarInlineLookupAdmission? = nil, missingActive: Bool = false,
                     observed: GrammarLessonVisitOrigin? = nil, missingOwner: Bool = false,
                     parentVisit: UUID? = nil, retry: UUID? = nil,
                     step: Int? = nil, navigation: UUID? = nil,
                     repositoryID: ObjectIdentifier? = nil, missingRepository: Bool = false,
                     foreground: Bool = true) -> Bool {
            captured.matches(active: missingActive ? nil : (active ?? captured),
                owner: missingOwner ? nil : (observed ?? captured.owner), parentVisit: parentVisit ?? captured.parentVisit,
                retryGeneration: retry ?? captured.retryGeneration, step: step ?? captured.step,
                stepNavigation: navigation ?? captured.stepNavigation,
                repositoryID: missingRepository ? nil : (repositoryID ?? captured.dictionaryRepositoryID), foreground: foreground)
        }
        XCTAssertTrue(matches())
        XCTAssertFalse(matches(missingActive: true))
        XCTAssertFalse(matches(missingOwner: true))
        XCTAssertFalse(matches(observed: owner(activation: UUID())))
        XCTAssertFalse(matches(observed: owner(practice: UUID())))
        XCTAssertFalse(matches(parentVisit: UUID()))
        XCTAssertFalse(matches(retry: UUID()))
        XCTAssertFalse(matches(step: 2))
        XCTAssertFalse(matches(navigation: UUID()))
        XCTAssertFalse(matches(missingRepository: true))
        XCTAssertFalse(matches(repositoryID: ObjectIdentifier(replacement)))
        XCTAssertFalse(matches(foreground: false))
        let newModal = GrammarInlineLookupAdmission(id: UUID(), word: captured.word, owner: captured.owner,
            parentVisit: captured.parentVisit, retryGeneration: captured.retryGeneration, step: captured.step,
            stepNavigation: captured.stepNavigation, dictionaryRepositoryID: captured.dictionaryRepositoryID)
        XCTAssertFalse(matches(active: newModal))
    }
}
