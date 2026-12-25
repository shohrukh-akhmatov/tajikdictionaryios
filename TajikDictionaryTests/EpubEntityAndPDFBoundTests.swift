import Foundation
import XCTest
@testable import TajikDictionary

final class EpubEntityAndPDFBoundTests: XCTestCase {
    // Tiny synthetic, stored classic ZIPs with one OPF and one HTML chapter.
    // The normal fixture contains escaped/numeric references; the second
    // contains a retained numeric NUL. No user document is read.
    private let validBook = "UEsDBBQAAAgAAAAAAAD1yH+pbgAAAG4AAAAIAAAAYm9vay5vcGY8cGFja2FnZT48bWFuaWZlc3Q+PGl0ZW0gaWQ9ImMiIGhyZWY9ImNoYXB0ZXIueGh0bWwiLz48L21hbmlmZXN0PjxzcGluZT48aXRlbXJlZiBpZHJlZj0iYyIvPjwvc3BpbmU+PC9wYWNrYWdlPlBLAwQUAAAIAAAAAAAAJcCKN3MAAABzAAAADQAAAGNoYXB0ZXIueGh0bWw8aHRtbD48Ym9keT48cD4mYW1wO2x0OyAmYW1wOyM2NTsgJmFtcDthbXA7ICZsdDt0YWcmZ3Q7ICYjNjU7ICYjeDFGNjQyOyAmdW5rbm93bjsgJiN4R0c7ICZhbXA7IzA7PC9wPjwvYm9keT48L2h0bWw+UEsBAhQAFAAACAAAAAAAAPXIf6luAAAAbgAAAAgAAAAAAAAAAAAAAAAAAAAAAGJvb2sub3BmUEsBAhQAFAAACAAAAAAAACXAijdzAAAAcwAAAA0AAAAAAAAAAAAAAAAAlAAAAGNoYXB0ZXIueGh0bWxQSwUGAAAAAAIAAgBxAAAAMgEAAAAA"
    private let invalidBook = "UEsDBBQAAAgAAAAAAAD1yH+pbgAAAG4AAAAIAAAAYm9vay5vcGY8cGFja2FnZT48bWFuaWZlc3Q+PGl0ZW0gaWQ9ImMiIGhyZWY9ImNoYXB0ZXIueGh0bWwiLz48L21hbmlmZXN0PjxzcGluZT48aXRlbXJlZiBpZHJlZj0iYyIvPjwvc3BpbmU+PC9wYWNrYWdlPlBLAwQUAAAIAAAAAAAAf3At+BgAAAAYAAAADQAAAGNoYXB0ZXIueGh0bWw8cD5iZWZvcmUgJiMwOyBhZnRlcjwvcD5QSwECFAAUAAAIAAAAAAAA9ch/qW4AAABuAAAACAAAAAAAAAAAAAAAAAAAAAAAYm9vay5vcGZQSwECFAAUAAAIAAAAAAAAf3At+BgAAAAYAAAADQAAAAAAAAAAAAAAAACUAAAAY2hhcHRlci54aHRtbFBLBQYAAAAAAgACAHEAAADXAAAAAAA="

    private func extract(_ encoded: String) throws -> String {
        let data = try XCTUnwrap(Data(base64Encoded: encoded))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("entity-integrity-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return try DocumentTextExtractor.extractText(from: url)
    }

    func testWholeEpubDecodesOnlyOnceAndPreservesUnknownReferences() throws {
        let result = try extract(validBook)
        XCTAssertEqual(result, "&lt; &#65; &amp; <tag> A 🙂 &unknown; &#xGG; &#0;")
        XCTAssertThrowsError(try extract(invalidBook)) { error in
            guard let actual = error as? ReaderDocumentError, case .invalidFormat = actual else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testSupportedNamedEntitiesAndCdataLiteralParity() throws {
        XCTAssertEqual(try DocumentTextExtractor.stripHtml("Tom &amp; Jerry&#39;s tea &mdash; &quot; &copy; &hellip;"),
                       "Tom & Jerry's tea — \" &copy; ...")
        XCTAssertEqual(try DocumentTextExtractor.stripHtml("<p><![CDATA[&amp; &#65; &lt;]]></p>"),
                       "&amp; &#65; &lt;")
        XCTAssertEqual(try DocumentTextExtractor.stripHtml("&nbsp;&laquo;x&raquo; &ndash; &#x41; &#X42;"),
                       "«x» – A B")
        XCTAssertEqual(try DocumentTextExtractor.stripHtml("&amp;lt; &amp;#65; &amp;#x0; &longunknown; &#xGG;"),
                       "&lt; &#65; &#x0; &longunknown; &#xGG;")
    }

    func testInvalidScalarsAndRetainedNulRejectWholeChapter() {
        for invalid in ["&#0;", "&#x0;", "&#55296;", "&#xDFFF;", "&#1114112;", "&#x110000;",
                        "&#999999999999999999999999999;", "a\u{0}b", "<![CDATA[a\u{0}b]]>"] {
            XCTAssertThrowsError(try DocumentTextExtractor.stripHtml("<p>before \(invalid) after</p>")) { error in
                guard let actual = error as? ReaderDocumentError, case .invalidFormat = actual else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testPDFPageCountCheckedBeforeNativePageExtractionWithoutTruncation() throws {
        try DocumentTextExtractor.validatePDFPageCount(1)
        try DocumentTextExtractor.validatePDFPageCount(4_096)
        XCTAssertThrowsError(try DocumentTextExtractor.validatePDFPageCount(4_097)) { error in
            guard let actual = error as? ReaderDocumentError, case .tooLarge = actual else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        for invalid in [0, -1] {
            XCTAssertThrowsError(try DocumentTextExtractor.validatePDFPageCount(invalid)) { error in
                guard let actual = error as? ReaderDocumentError, case .cannotReadFile = actual else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }
}
