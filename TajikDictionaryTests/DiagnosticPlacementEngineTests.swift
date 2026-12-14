import XCTest
@testable import TajikDictionary

final class DiagnosticPlacementEngineTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testMatchesAllSharedGoldenVectors() throws {
        let diagURL = Self.repoRootURL.appendingPathComponent("shared/dist/placement_diagnostic.json")
        let payload = try DiagnosticLoader.load(from: diagURL)
        XCTAssertEqual(payload.grammarFields.count, 12)
        XCTAssertEqual(Set(payload.grammarFields.flatMap(\.units)).count, 58)

        let vecURL = Self.repoRootURL.appendingPathComponent("shared/spec/placement_vectors.json")
        let vecData = try Data(contentsOf: vecURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: vecData) as? [String: Any])
        let vectors = try XCTUnwrap(root["vectors"] as? [[String: Any]])
        XCTAssertEqual(vectors.count, 5)

        for vec in vectors {
            let id = vec["id"] as? String ?? ""
            let mode = (vec["mode"] as? String) == "QUICK" ? DiagnosticMode.quick : DiagnosticMode.full
            let skipListening = vec["skip_listening"] as? Bool ?? false
            let responses = (vec["responses"] as? [[String: Any]] ?? []).map { r in
                DiagnosticRecordedResponse(
                    itemId: r["item_id"] as? String ?? "",
                    singleInput: r["input"] as? String ?? "",
                    blankInputs: r["blanks"] as? [String] ?? []
                )
            }
            let report = DiagnosticPlacementEngine.evaluate(
                payload: payload,
                mode: mode,
                responses: responses,
                skipListening: skipListening
            )
            let exp = vec["expected"] as? [String: Any] ?? [:]
            if let g = exp["grammarLevel"] as? String {
                XCTAssertEqual(report.grammarLevel.rawValue, g, "\(id) grammarLevel")
            }
            if let gIn = exp["grammarLevelIn"] as? [String] {
                XCTAssertTrue(gIn.contains(report.grammarLevel.rawValue), "\(id) grammarLevel")
            }
            if let v = exp["vocabLevel"] as? String {
                XCTAssertEqual(report.vocabLevel.rawValue, v, "\(id) vocabLevel")
            }
            if let vIn = exp["vocabLevelIn"] as? [String] {
                XCTAssertTrue(vIn.contains(report.vocabLevel.rawValue), "\(id) vocabLevel")
            }
            if exp.keys.contains("listeningLevel") {
                XCTAssertEqual(report.listeningLevel?.rawValue, exp["listeningLevel"] as? String, "\(id) listeningLevel")
            }
            if let skipped = exp["listeningSkipped"] as? Bool {
                XCTAssertEqual(report.listeningSkipped, skipped, "\(id) listeningSkipped")
            }
            if let ielts = exp["ieltsHigh"] as? Bool {
                XCTAssertEqual(report.ieltsHigh, ielts, "\(id) ieltsHigh")
            }
            if let ceiling = exp["highCeilingReached"] as? Bool {
                XCTAssertEqual(report.highCeilingReached, ceiling, "\(id) highCeilingReached")
            }
            for wf in exp["mustIncludeWeakFields"] as? [String] ?? [] {
                XCTAssertTrue(report.weakFields.contains(wf), "\(id) weak field \(wf)")
            }
        }
    }
}
