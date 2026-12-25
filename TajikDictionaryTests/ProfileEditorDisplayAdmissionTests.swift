import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class ProfileEditorDisplayAdmissionTests: XCTestCase {
    func testValidDraftPresentationCanResumeButOldVisitCannotAct() {
        let first = UUID()
        XCTAssertTrue(ProfileEditorDisplayAdmission.permits(receiptCurrent: true, visible: true,
            foreground: true, visit: first))
        XCTAssertTrue(ProfileEditorDisplayAdmission.permitsAction(rendered: first, current: first,
            presentationCurrent: true))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permits(receiptCurrent: true, visible: true,
            foreground: false, visit: first))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permits(receiptCurrent: true, visible: true,
            foreground: true, visit: nil))
        let resumed = UUID()
        XCTAssertTrue(ProfileEditorDisplayAdmission.permits(receiptCurrent: true, visible: true,
            foreground: true, visit: resumed))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permitsAction(rendered: first, current: resumed,
            presentationCurrent: true))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permits(receiptCurrent: true, visible: false,
            foreground: true, visit: resumed))
    }

    func testEntitlementABAInvalidatesOriginalReceiptAndPresentation() throws {
        let suite = "ProfileEditorDisplay-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let original = try XCTUnwrap(settings.captureProfileEditor(settings.activeProfile))
        let visit = UUID()
        XCTAssertTrue(settings.isCurrentProfileEditor(original))
        settings.studyPlan = .pro
        settings.studyPlan = .free
        XCTAssertFalse(settings.isCurrentProfileEditor(original))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permits(
            receiptCurrent: settings.isCurrentProfileEditor(original), visible: true,
            foreground: true, visit: visit))
        XCTAssertFalse(ProfileEditorDisplayAdmission.permitsAction(rendered: visit, current: visit,
            presentationCurrent: false))
    }
}
