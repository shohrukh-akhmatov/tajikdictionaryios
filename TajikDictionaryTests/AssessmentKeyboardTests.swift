import SwiftUI
import UIKit
import XCTest
@testable import TajikDictionary

@MainActor
final class AssessmentKeyboardTests: XCTestCase {
    func testCommittedInputBeforeReturnAndRetiredDelegateCannotEdit() {
        var value = ""
        var submissions: [String] = []
        let wrapper = NoSuggestionsTextField(placeholder: "Answer", text: Binding(get: { value }, set: { value = $0 }),
            returnKeyType: .done, onSubmit: { submissions.append(value) })
        let coordinator = wrapper.makeCoordinator()
        let field = UITextField()
        field.text = ""
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertTrue(submissions.isEmpty)
        field.text = "меҳнат"
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(submissions, ["меҳнат"])
        field.text = "oʻqish"
        coordinator.textFieldDidChangeSelection(field)
        XCTAssertEqual(value, "oʻqish")
        coordinator.mounted = false
        field.text = "stale"
        coordinator.textDidChange(field)
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(value, "oʻqish")
        XCTAssertEqual(submissions.count, 1)
    }

    func testDisabledAndProgrammaticDelegatesCannotCommitAndEmptyNextAllowed() {
        var value = ""
        var nextCount = 0
        let binding = Binding(get: { value }, set: { value = $0 })
        let wrapper = NoSuggestionsTextField(placeholder: "Blank", text: binding,
            returnKeyType: .next, allowEmptyReturn: true, onSubmit: { nextCount += 1 })
        let coordinator = wrapper.makeCoordinator()
        let field = UITextField()
        field.text = ""
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(nextCount, 1)
        coordinator.updating = true
        field.text = "programmatic"
        coordinator.textFieldDidChangeSelection(field)
        coordinator.updating = false
        XCTAssertEqual(value, "")
        var disabled = wrapper
        disabled.isEnabled = false
        coordinator.parent = disabled
        field.text = "disabled"
        coordinator.textDidChange(field)
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(value, "")
        XCTAssertEqual(nextCount, 1)
    }
}
