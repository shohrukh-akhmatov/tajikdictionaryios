import XCTest
@testable import TajikDictionary

final class SettingsRoutineAnchorLabelTests: XCTestCase {
    func testSettingsUsesExistingLocalizedOnboardingLabelsForEveryAnchor() {
        XCTAssertEqual(RoutineAnchor.allCases.count, 4)
        XCTAssertEqual(SettingsRoutineAnchorLabel.display(.morningTea),
                       AppLanguage.localized("After morning tea"))
        XCTAssertEqual(SettingsRoutineAnchorLabel.display(.commute),
                       AppLanguage.localized("On the commute"))
        XCTAssertEqual(SettingsRoutineAnchorLabel.display(.lunch),
                       AppLanguage.localized("Lunch break"))
        XCTAssertEqual(SettingsRoutineAnchorLabel.display(.evening),
                       AppLanguage.localized("Before sleep"))
    }

    func testLabelsDoNotChangePersistedAnchorOrSchedulingValues() {
        XCTAssertEqual(RoutineAnchor.allCases.map(\.rawValue),
                       ["morning_tea", "commute", "lunch", "evening"])
        XCTAssertEqual(RoutineAnchor.allCases.map(\.defaultHour), [8, 9, 13, 20])
        XCTAssertEqual(RoutineAnchor.allCases.map(\.defaultMinute), [30, 0, 0, 0])
    }
}
