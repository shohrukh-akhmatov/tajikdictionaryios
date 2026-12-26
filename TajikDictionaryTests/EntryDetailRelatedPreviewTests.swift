import XCTest
@testable import TajikDictionary

final class EntryDetailRelatedPreviewTests: XCTestCase {
    func testPreviewRequiresTranslationReveal() {
        XCTAssertNil(EntryDetailRelatedPreview.text("тарҷума", translationsVisible: false))
        XCTAssertEqual(EntryDetailRelatedPreview.text("  тарҷума  ", translationsVisible: true), "тарҷума")
    }

    func testMissingPreviewDoesNotCreateFallback() {
        XCTAssertNil(EntryDetailRelatedPreview.text("", translationsVisible: true))
        XCTAssertNil(EntryDetailRelatedPreview.text(" \n\t ", translationsVisible: true))
        XCTAssertEqual(EntryDetailRelatedPreview.text("one, two", translationsVisible: true), "one, two")
    }
}
