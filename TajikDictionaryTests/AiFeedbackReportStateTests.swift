import XCTest
@testable import TajikDictionary

final class AiFeedbackReportStateTests: XCTestCase {
    private func context(action: String = "explain", activation: UUID = UUID(),
                         entryID: Int64 = 1, responseID: UUID = UUID()) -> AiFeedbackReportContext {
        AiFeedbackReportContext(activation: activation, responseID: responseID, entryID: entryID, action: action)
    }

    func testChildAndConcurrentReportsDenied() {
        var state = AiFeedbackReportState()
        let first = context()
        let other = context()
        XCTAssertFalse(state.begin(first, isChild: true))
        XCTAssertEqual(state.status(for: first), .ready)
        XCTAssertTrue(state.begin(first, isChild: false))
        XCTAssertEqual(state.status(for: first), .sending)
        XCTAssertFalse(state.begin(first, isChild: false))
        XCTAssertFalse(state.begin(other, isChild: false))
    }

    func testOnlySuccessfulAcknowledgmentIsSentAndFailureCanRetry() {
        var state = AiFeedbackReportState()
        let first = context()
        XCTAssertTrue(state.begin(first, isChild: false))
        state.finish(first, success: false, current: first, isChild: false)
        XCTAssertEqual(state.status(for: first), .failed)
        XCTAssertTrue(state.begin(first, isChild: false))
        state.finish(first, success: true, current: first, isChild: false)
        XCTAssertEqual(state.status(for: first), .sent)
        XCTAssertFalse(state.begin(first, isChild: false))
    }

    func testStaleResponseActionOrActivationCannotApplyAcknowledgment() {
        let first = context()
        for changed in [context(activation: first.activation),
                        context(action: "compare", activation: first.activation, responseID: first.responseID),
                        context(activation: first.activation, entryID: 2, responseID: first.responseID),
                        context(responseID: first.responseID), nil] as [AiFeedbackReportContext?] {
            var state = AiFeedbackReportState()
            XCTAssertTrue(state.begin(first, isChild: false))
            state.finish(first, success: true, current: changed, isChild: false)
            XCTAssertEqual(state.status(for: first), .ready)
            if let changed {
                XCTAssertEqual(state.status(for: changed), .ready)
                XCTAssertTrue(state.begin(changed, isChild: false))
            }
        }
        var state = AiFeedbackReportState()
        XCTAssertTrue(state.begin(first, isChild: false))
        state.finish(first, success: true, current: first, isChild: true)
        XCTAssertEqual(state.status(for: first), .ready)
    }

    @MainActor
    func testActiveRoleChangeRevokesActivationEvenWhenReturningToSameRole() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let primary = settings.activeProfile
        settings.updateProfile(id: primary.id, name: primary.name, avatar: primary.avatar,
                               colorHex: primary.colorHex, kind: .adult)
        let first = settings.savedWordActivation
        settings.updateProfile(id: primary.id, name: "Renamed", avatar: primary.avatar,
                               colorHex: primary.colorHex, kind: .adult)
        XCTAssertEqual(settings.savedWordActivation, first)
        settings.studyPlan = .pro
        let other = try XCTUnwrap(settings.addProfile(name: "Other", avatar: "", colorHex: "",
                                                      kind: .adult, switchToNew: false))
        settings.updateProfile(id: other.id, name: other.name, avatar: other.avatar,
                               colorHex: other.colorHex, kind: .child)
        XCTAssertEqual(settings.savedWordActivation, first)

        settings.updateProfile(id: primary.id, name: primary.name, avatar: primary.avatar,
                               colorHex: primary.colorHex, kind: .child)
        let childEpoch = settings.savedWordActivation
        XCTAssertNotEqual(childEpoch, first)
        XCTAssertTrue(settings.activeProfile.isChild)
        settings.updateProfile(id: primary.id, name: primary.name, avatar: primary.avatar,
                               colorHex: primary.colorHex, kind: .adult)
        XCTAssertFalse(settings.activeProfile.isChild)
        XCTAssertEqual(settings.activeProfile.id, primary.id)
        XCTAssertNotEqual(settings.savedWordActivation, childEpoch)
        XCTAssertNotEqual(settings.savedWordActivation, first)
    }

    func testUnownedCompletionCannotReleasePendingReport() {
        var state = AiFeedbackReportState()
        let first = context()
        XCTAssertTrue(state.begin(first, isChild: false))
        state.finish(context(), success: true, current: first, isChild: false)
        XCTAssertEqual(state.status(for: first), .sending)
        state.finish(first, success: true, current: first, isChild: false)
        XCTAssertEqual(state.status(for: first), .sent)
    }
}
