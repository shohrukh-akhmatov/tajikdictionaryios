import Foundation
import XCTest
@testable import TajikDictionary

final class AiFeedbackUnavailableReceiptTests: XCTestCase {
    func testNoticeRequiresExactCurrentAdultAndCompletedLocalResponse() {
        let retained = (0..<4).map { _ in NSObject() }
        let activation = UUID(), modeActivation = UUID(), session = UUID(), visit = UUID()
        func owner(kind: ProfileKind = .adult, profile: String = "fixture",
                   context: Int = 1, routeVisit: UUID? = nil, epoch: UUID? = nil,
                   modeEpoch: UUID? = nil, entry: Int64 = 42) -> EntryDetailActionReceipt {
            .init(settingsID: ObjectIdentifier(retained[0]), profileIDBytes: Data(profile.utf8),
                  profileCreatedAtMs: 1, role: kind, activation: epoch ?? activation,
                  contextID: ObjectIdentifier(retained[context]), containerID: ObjectIdentifier(retained[2]),
                  dictionaryMode: .tjEn, dictionaryModeActivation: modeEpoch ?? modeActivation,
                  studyMode: .tjEn, practiceSessionID: session, routeEntryID: entry, routeVisitID: routeVisit ?? visit)
        }
        let adult = owner(), notice = AiFeedbackUnavailableReceipt(owner: adult, action: "explain")
        XCTAssertTrue(notice.isVisible(current: adult, action: "explain", hasResponse: true, foreground: true))
        for changed in [nil, owner(kind: .child), owner(profile: "other"), owner(context: 3),
                        owner(routeVisit: UUID()), owner(epoch: UUID()), owner(modeEpoch: UUID()), owner(entry: 43)]
            as [EntryDetailActionReceipt?] {
            XCTAssertFalse(notice.isVisible(current: changed, action: "explain", hasResponse: true, foreground: true))
        }
        let child = owner(kind: .child)
        XCTAssertFalse(AiFeedbackUnavailableReceipt(owner: child, action: "explain")
            .isVisible(current: child, action: "explain", hasResponse: true, foreground: true))
        XCTAssertFalse(notice.isVisible(current: adult, action: "explain", hasResponse: false, foreground: true))
        XCTAssertFalse(notice.isVisible(current: adult, action: "explain", hasResponse: true, foreground: false))
        XCTAssertFalse(notice.isVisible(current: adult, action: "compare", hasResponse: true, foreground: true))
        XCTAssertTrue(AiFeedbackUnavailableReceipt(owner: adult, action: "compare")
            .isVisible(current: adult, action: "compare", hasResponse: true, foreground: true))
        XCTAssertFalse(AiFeedbackUnavailableReceipt(owner: adult, action: "roleplay")
            .isVisible(current: adult, action: "roleplay", hasResponse: true, foreground: true))
    }
}
