import XCTest
@testable import TajikDictionary

final class UnaidedRecallEvidenceTests: XCTestCase {
    func testBlankInputReturnsNilAcrossAllAttemptModes() {
        for mode in RecallAttemptMode.allCases {
            XCTAssertNil(
                RecallEvidenceClassifier.classify(
                    mode: mode,
                    usedHint: false,
                    isRetry: false,
                    isBlankInput: true
                ),
                "Blank input must return nil for mode \(mode.rawValue)"
            )
        }
    }

    func testUnaidedTypedFirstAttemptProducesUnaidedProduction() {
        let classification = RecallEvidenceClassifier.classify(
            mode: .typedFirstAttemptUnaided,
            usedHint: false,
            isRetry: false,
            isBlankInput: false
        )

        XCTAssertEqual(
            classification,
            RecallEvidenceClassification(mode: .typedFirstAttemptUnaided, kind: .unaidedProduction)
        )
        XCTAssertTrue(classification?.countsAsUnaidedRecall ?? false)
    }

    func testHintedAndRetryFlagsDowngradeTypedFirstAttemptToAssistedProduction() {
        let hinted = RecallEvidenceClassifier.classify(
            mode: .typedFirstAttemptUnaided,
            usedHint: true,
            isRetry: false,
            isBlankInput: false
        )
        XCTAssertEqual(hinted?.kind, .assistedProduction)
        XCTAssertFalse(hinted?.countsAsUnaidedRecall ?? true)

        let retried = RecallEvidenceClassifier.classify(
            mode: .typedFirstAttemptUnaided,
            usedHint: false,
            isRetry: true,
            isBlankInput: false
        )
        XCTAssertEqual(retried?.kind, .assistedProduction)
        XCTAssertFalse(retried?.countsAsUnaidedRecall ?? true)
    }

    func testAssistedProductionModesAreNeverClassifiedAsUnaided() {
        for mode in [RecallAttemptMode.typedWithHint, .wordBuilder, .typedRetry] {
            let classification = RecallEvidenceClassifier.classify(
                mode: mode,
                usedHint: false,
                isRetry: false,
                isBlankInput: false
            )
            XCTAssertEqual(classification?.kind, .assistedProduction, "Expected assistedProduction for \(mode.rawValue)")
            XCTAssertFalse(classification?.countsAsUnaidedRecall ?? true)
        }
    }

    func testRecognitionModesRemainRecognitionOnlyEvenWithoutHints() {
        for mode in [RecallAttemptMode.multipleChoice, .flashcardRecognition] {
            let classification = RecallEvidenceClassifier.classify(
                mode: mode,
                usedHint: false,
                isRetry: false,
                isBlankInput: false
            )
            XCTAssertEqual(classification?.kind, .recognitionOnly, "Expected recognitionOnly for \(mode.rawValue)")
            XCTAssertFalse(classification?.countsAsUnaidedRecall ?? true)
        }
    }

    func testCanSatisfyUnaidedMasteryRequiresAtLeastOneUnaidedProduction() {
        XCTAssertFalse(RecallEvidenceClassifier.canSatisfyUnaidedMastery([]))

        let recognitionOnly = [
            RecallEvidenceClassifier.classify(mode: .multipleChoice),
            RecallEvidenceClassifier.classify(mode: .flashcardRecognition),
        ].compactMap { $0 }
        XCTAssertFalse(RecallEvidenceClassifier.canSatisfyUnaidedMastery(recognitionOnly))

        let assistedOnly = [
            RecallEvidenceClassifier.classify(mode: .typedWithHint),
            RecallEvidenceClassifier.classify(mode: .wordBuilder),
            RecallEvidenceClassifier.classify(mode: .typedRetry),
            RecallEvidenceClassifier.classify(mode: .typedFirstAttemptUnaided, usedHint: true),
            RecallEvidenceClassifier.classify(mode: .typedFirstAttemptUnaided, isRetry: true),
        ].compactMap { $0 }
        XCTAssertFalse(RecallEvidenceClassifier.canSatisfyUnaidedMastery(assistedOnly))

        let withBlankIgnored = [
            RecallEvidenceClassifier.classify(mode: .typedFirstAttemptUnaided, isBlankInput: true),
            RecallEvidenceClassifier.classify(mode: .multipleChoice),
        ].compactMap { $0 }
        XCTAssertFalse(RecallEvidenceClassifier.canSatisfyUnaidedMastery(withBlankIgnored))

        let mixedWithUnaided = recognitionOnly + assistedOnly + [
            RecallEvidenceClassifier.classify(mode: .typedFirstAttemptUnaided),
        ].compactMap { $0 }
        XCTAssertTrue(RecallEvidenceClassifier.canSatisfyUnaidedMastery(mixedWithUnaided))
    }
}
