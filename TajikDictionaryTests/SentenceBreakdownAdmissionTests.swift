import Foundation
import XCTest
@testable import TajikDictionary

final class SentenceBreakdownAdmissionTests: XCTestCase {
    func testUTF8BudgetRejectsWholeOversizedSentenceBeforeTokenization() {
        XCTAssertTrue(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "a", count: 4_000)))
        XCTAssertFalse(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "a", count: 4_001)))
        XCTAssertTrue(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "я", count: 2_000)))
        XCTAssertFalse(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "я", count: 2_001)))
        XCTAssertTrue(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "🙂", count: 1_000)))
        XCTAssertFalse(SentenceBreakdownAdmission.permitsAnalysis(String(repeating: "🙂", count: 1_001)))
    }

    func testReaderUsesOnlyFrozenSourceAndExampleUsesExplicitExampleLanguage() {
        XCTAssertEqual(SentenceBreakdownAdmission.sourceLanguage(readerRoute: true,
            readerSource: .tajik, exampleSource: .english), .tajik)
        XCTAssertNil(SentenceBreakdownAdmission.sourceLanguage(readerRoute: true,
            readerSource: nil, exampleSource: .english))
        XCTAssertEqual(SentenceBreakdownAdmission.sourceLanguage(readerRoute: false,
            readerSource: .russian, exampleSource: .english), .english)
        XCTAssertEqual(SentenceBreakdownAdmission.sourceLanguage(readerRoute: false,
            readerSource: nil, exampleSource: .uzbek), .uzbek)
        XCTAssertNil(SentenceBreakdownAdmission.sourceLanguage(readerRoute: false,
            readerSource: .russian, exampleSource: nil))
    }

    func testSpeechLocaleNeverGuessesSourceOrFallsBackToAnotherLanguage() {
        XCTAssertNil(SentenceBreakdownAdmission.speechLocale(nil))
        XCTAssertEqual(SentenceBreakdownAdmission.speechLocale(.english), "en-US")
        XCTAssertEqual(SentenceBreakdownAdmission.speechLocale(.russian), "ru-RU")
        XCTAssertEqual(SentenceBreakdownAdmission.speechLocale(.tajik), "tg-TJ")
        XCTAssertEqual(SentenceBreakdownAdmission.speechLocale(.uzbek), "uz-UZ")
    }
    func testExactKnownBundledAssetWinsEvenWithoutSyntheticVoice() {
        XCTAssertEqual(SentenceBreakdownAdmission.audioChoice(language: .tajik,
            bundledAsset: "audio/tg/example.mp3", exactVoiceAvailable: false), .bundled("audio/tg/example.mp3"))
        XCTAssertEqual(SentenceBreakdownAdmission.audioChoice(language: .uzbek,
            bundledAsset: "audio/uz/example.mp3", exactVoiceAvailable: true), .bundled("audio/uz/example.mp3"))
        XCTAssertEqual(SentenceBreakdownAdmission.audioChoice(language: .english,
            bundledAsset: nil, exactVoiceAvailable: true), .synthesized("en-US"))
        XCTAssertEqual(SentenceBreakdownAdmission.audioChoice(language: .uzbek,
            bundledAsset: nil, exactVoiceAvailable: false), .unavailable)
        XCTAssertEqual(SentenceBreakdownAdmission.audioChoice(language: nil,
            bundledAsset: "unexpected.mp3", exactVoiceAvailable: true), .unavailable)
    }
}
