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

    private func hostAndFindTextField<V: View>(_ root: V) -> (UIWindow, UITextField) {
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        window.layoutIfNeeded()
        func find(_ view: UIView) -> UITextField? {
            if let field = view as? UITextField { return field }
            for subview in view.subviews {
                if let found = find(subview) { return found }
            }
            return nil
        }
        guard let field = find(controller.view) else {
            XCTFail("Expected UITextField in hosted hierarchy")
            return (window, UITextField())
        }
        return (window, field)
    }

    private func duelLikeView(text: String, font: UIFont? = nil) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack {
                    Text("Row 1")
                }
            }
            HStack {
                NoSuggestionsTextField(
                    placeholder: "Word starting with 'A'",
                    text: .constant(text),
                    font: font
                )
                .frame(minHeight: 36)
                Button {} label: {
                    Image(systemName: "paperplane.fill")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    func testDuelInputFieldStaysCompactAndFlexible() {
        let (_, defaultField) = hostAndFindTextField(duelLikeView(text: ""))
        XCTAssertGreaterThanOrEqual(defaultField.bounds.height, 30)
        XCTAssertLessThanOrEqual(defaultField.bounds.height, 56)
        XCTAssertGreaterThan(defaultField.bounds.width, 250)
        XCTAssertLessThanOrEqual(defaultField.bounds.width, 390)

        let (_, largeFontField) = hostAndFindTextField(
            duelLikeView(text: "salom", font: .systemFont(ofSize: 32))
        )
        XCTAssertGreaterThan(largeFontField.bounds.height, defaultField.bounds.height)
        XCTAssertLessThan(largeFontField.bounds.height, 70)

        let oversized = String(repeating: "a", count: 5_000)
        let (_, oversizedField) = hostAndFindTextField(duelLikeView(text: oversized))
        XCTAssertGreaterThanOrEqual(oversizedField.bounds.height, 30)
        XCTAssertLessThanOrEqual(oversizedField.bounds.height, 56)
        XCTAssertLessThanOrEqual(oversizedField.bounds.width, 390)

        let flowView = FlowLayout(spacing: 4) {
            Text("Prefix")
            NoSuggestionsTextField(
                placeholder: "____",
                text: .constant("")
            )
            .frame(maxWidth: 130)
            Text("Suffix")
        }
        .padding(16)
        let (_, flowField) = hostAndFindTextField(flowView)
        XCTAssertLessThanOrEqual(flowField.bounds.width, 130.5)
        XCTAssertGreaterThanOrEqual(flowField.bounds.height, 24)
        XCTAssertLessThanOrEqual(flowField.bounds.height, 56)
    }
}
