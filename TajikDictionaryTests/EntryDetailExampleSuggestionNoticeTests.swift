import Foundation
import XCTest
@testable import TajikDictionary

final class EntryDetailExampleSuggestionNoticeTests: XCTestCase {
    func testOnlyCurrentAdultWithoutExamplesSeesInformationalNotice() {
        let retained = (0..<4).map { _ in NSObject() }
        let activation = UUID(), modeActivation = UUID(), session = UUID(), visit = UUID()
        func receipt(role: ProfileKind = .adult, profile: String = "A", context: Int = 1,
                     routeEntry: Int64 = 42, routeVisit: UUID? = nil,
                     currentModeActivation: UUID? = nil) -> EntryDetailActionReceipt {
            EntryDetailActionReceipt(settingsID: ObjectIdentifier(retained[0]),
                profileIDBytes: Data(profile.utf8), profileCreatedAtMs: 1, role: role,
                activation: activation, contextID: ObjectIdentifier(retained[context]),
                containerID: ObjectIdentifier(retained[2]), dictionaryMode: .tjEn,
                dictionaryModeActivation: currentModeActivation ?? modeActivation,
                studyMode: .tjEn, practiceSessionID: session, routeEntryID: routeEntry,
                routeVisitID: routeVisit ?? visit)
        }
        let adult = receipt(), child = receipt(role: .child)
        func visible(_ loaded: EntryDetailActionReceipt?, _ current: EntryDetailActionReceipt?,
                     entry: Int64 = 42, examples: Bool = false, foreground: Bool = true) -> Bool {
            EntryDetailExampleSuggestionNotice.isVisible(loaded: loaded, current: current,
                entryID: entry, hasExamples: examples, foreground: foreground)
        }
        XCTAssertTrue(visible(adult, adult))
        XCTAssertFalse(visible(adult, adult, examples: true))
        XCTAssertFalse(visible(adult, adult, foreground: false))
        XCTAssertFalse(visible(adult, adult, entry: 43))
        XCTAssertFalse(visible(nil, adult))
        XCTAssertFalse(visible(adult, nil))
        XCTAssertFalse(visible(child, child))
        XCTAssertFalse(visible(adult, child))
        XCTAssertFalse(visible(adult, receipt(profile: "B")))
        XCTAssertFalse(visible(adult, receipt(context: 3)))
        XCTAssertFalse(visible(adult, receipt(routeEntry: 43)))
        XCTAssertFalse(visible(adult, receipt(routeVisit: UUID())))
        XCTAssertFalse(visible(adult, receipt(currentModeActivation: UUID())))
    }
}
