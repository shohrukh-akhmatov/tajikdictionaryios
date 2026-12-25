import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import TajikDictionary

final class PhotoOCRRequestOwnerTests: XCTestCase {
    func testLatestSelectionWinsEvenForTheSameItem() throws {
        var owner = PhotoOCRRequestOwner()
        owner.present()
        let visit = try XCTUnwrap(owner.visit)
        let old = try XCTUnwrap(owner.select(in: visit))
        let current = try XCTUnwrap(owner.select(in: visit))
        XCTAssertNotEqual(old, current)
        XCTAssertFalse(owner.owns(old))
        XCTAssertTrue(owner.owns(current))
    }

    func testCloseDisallowsOldPickerCallbacksAndOldResultsAfterReopen() throws {
        var owner = PhotoOCRRequestOwner()
        owner.present()
        let closedVisit = try XCTUnwrap(owner.visit)
        let closedRequest = try XCTUnwrap(owner.select(in: closedVisit))
        owner.close()
        XCTAssertNil(owner.select(in: closedVisit))
        XCTAssertFalse(owner.owns(closedRequest))
        owner.present()
        XCTAssertNil(owner.select(in: closedVisit))
        XCTAssertFalse(owner.owns(closedRequest))
        let new = try XCTUnwrap(owner.select(in: owner.visit))
        XCTAssertTrue(owner.owns(new))
    }

    func testDuplicateAppearanceDoesNotInvalidateCurrentSelection() throws {
        var owner = PhotoOCRRequestOwner()
        owner.present()
        let visit = owner.visit
        let request = try XCTUnwrap(owner.select(in: visit))
        owner.present()
        XCTAssertEqual(owner.visit, visit)
        XCTAssertTrue(owner.owns(request))
    }

    func testDeferredAndMountedLookupRequireExactCurrentRequestAndSelection() throws {
        var owner = PhotoOCRRequestOwner()
        owner.present()
        let visit = try XCTUnwrap(owner.visit)
        let first = try XCTUnwrap(owner.select(in: visit))
        let firstWord = UUID()
        let replacementWord = UUID()
        XCTAssertTrue(owner.ownsLookup(first, selectionID: firstWord, currentSelectionID: firstWord))
        XCTAssertFalse(owner.ownsLookup(first, selectionID: firstWord, currentSelectionID: replacementWord))
        XCTAssertFalse(owner.ownsLookup(first, selectionID: firstWord, currentSelectionID: nil))

        let later = try XCTUnwrap(owner.select(in: visit))
        XCTAssertFalse(owner.ownsLookup(first, selectionID: firstWord, currentSelectionID: firstWord))
        XCTAssertTrue(owner.ownsLookup(later, selectionID: replacementWord, currentSelectionID: replacementWord))
        owner.close()
        XCTAssertFalse(owner.ownsLookup(later, selectionID: replacementWord, currentSelectionID: replacementWord))
        owner.present()
        _ = try XCTUnwrap(owner.select(in: owner.visit))
        XCTAssertFalse(owner.ownsLookup(later, selectionID: replacementWord, currentSelectionID: replacementWord))
    }

    @MainActor
    func testNativeOCRLeaseRequiresActualExactDrainAcrossDismissal() throws {
        let gate = PhotoOCRWorkGate()
        var oldView = PhotoOCRRequestOwner()
        oldView.present()
        let old = try XCTUnwrap(oldView.select(in: oldView.visit))
        XCTAssertTrue(gate.reserve(old))
        XCTAssertTrue(gate.isBusy)
        oldView.close()
        XCTAssertFalse(oldView.owns(old))
        var newView = PhotoOCRRequestOwner()
        newView.present()
        let new = try XCTUnwrap(newView.select(in: newView.visit))
        XCTAssertFalse(gate.reserve(new))
        gate.finish(UUID())
        XCTAssertEqual(gate.activeRequest, old)
        gate.finish(old)
        XCTAssertTrue(gate.reserve(new))
        gate.finish(old)
        XCTAssertEqual(gate.activeRequest, new)
        gate.finish(new)
        XCTAssertFalse(gate.isBusy)
    }

    func testPhotoOCRRejectsOversizeBeforeNativeDecode() {
        XCTAssertFalse(PhotoOCRImageBudget.admitsBytes(0))
        XCTAssertTrue(PhotoOCRImageBudget.admitsBytes(PhotoOCRImageBudget.maxEncodedBytes))
        XCTAssertFalse(PhotoOCRImageBudget.admitsBytes(PhotoOCRImageBudget.maxEncodedBytes + 1))
        XCTAssertTrue(PhotoOCRImageBudget.admitsDimensions(width: 8_000, height: 6_000))
        XCTAssertFalse(PhotoOCRImageBudget.admitsDimensions(width: 12_000, height: 12_000))
        XCTAssertFalse(PhotoOCRImageBudget.admitsDimensions(width: .max, height: 1))
        XCTAssertFalse(PhotoOCRImageBudget.admitsDimensions(width: 1, height: 0))
        XCTAssertNil(PhotoOCRImageBudget.thumbnail(Data("invalid-image".utf8)))
    }

    func testImageIOCreatesBoundedTransformedThumbnail() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3_200, height: 64,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let source = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let image = try XCTUnwrap(PhotoOCRImageBudget.thumbnail(png as Data))
        XCTAssertGreaterThan(image.width, 0)
        XCTAssertLessThan(image.width, source.width)
        XCTAssertLessThanOrEqual(image.width, PhotoOCRImageBudget.maxThumbnailDimension)
        XCTAssertGreaterThan(image.height, 0)
        XCTAssertLessThanOrEqual(image.height, PhotoOCRImageBudget.maxThumbnailDimension)
    }

    func testEmptyAndPunctuationOnlyRecognitionProduceNoLookupTokens() {
        for text in ["", "  \n\t", "... !? — «» •"] {
            XCTAssertTrue(PhotoOCRWordToken.extract(from: text).isEmpty)
        }
    }

    func testCombiningMarksWithoutLetterOrNumberProduceNoLookupTokens() {
        for text in ["\u{203C}\u{FE0F}", "\u{0301}", "\u{FE0F}", "«\u{0304}»"] {
            XCTAssertTrue(PhotoOCRWordToken.extract(from: text).isEmpty)
        }
    }

    func testLookupPreservesDecomposedTajikAndUnicodeNumbers() {
        let decomposedTajik = "ру\u{0304}з"
        let trailingMark = "у\u{0304}"
        let number = "\u{0664}\u{0662}"
        let tokens = PhotoOCRWordToken.extract(
            from: "«\(decomposedTajik)» \(trailingMark)! \u{203C}\u{FE0F} «\(number)»"
        )
        XCTAssertEqual(
            tokens.map { Array($0.query.utf8) },
            [Array(decomposedTajik.utf8), Array(trailingMark.utf8), Array(number.utf8)]
        )
    }

    func testMixedRecognitionKeepsTappableWordsAndTheirDisplayLabels() {
        XCTAssertEqual(
            PhotoOCRWordToken.extract(from: "(салом!) ... \nHello!  «42»"),
            [
                PhotoOCRWordToken(label: "(салом!)", query: "салом"),
                PhotoOCRWordToken(label: "Hello!", query: "Hello"),
                PhotoOCRWordToken(label: "«42»", query: "42"),
            ]
        )
    }

    @MainActor
    func testDictionaryDirectionEpochRotatesOnRealModeABA() throws {
        let suite = "PhotoOCRMode-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let initialMode = settings.mode
        let initialEpoch = settings.dictionaryModeActivation
        let practiceSession = settings.practiceSessionID
        settings.mode = initialMode
        XCTAssertEqual(settings.dictionaryModeActivation, initialEpoch)
        settings.mode = initialMode == .tjEn ? .tjRu : .tjEn
        let changedEpoch = settings.dictionaryModeActivation
        XCTAssertNotEqual(changedEpoch, initialEpoch)
        settings.mode = initialMode
        XCTAssertEqual(settings.mode, initialMode)
        XCTAssertNotEqual(settings.dictionaryModeActivation, changedEpoch)
        XCTAssertNotEqual(settings.dictionaryModeActivation, initialEpoch)
        XCTAssertEqual(settings.practiceSessionID, practiceSession)
    }

    @MainActor
    func testRouteReceiptRejectsReplacementOwnerModeRepositoryMountAndReceipt() throws {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let repository = NSObject()
        let changedRepository = NSObject()
        let activation = UUID()
        let session = UUID()
        let modeActivation = UUID()
        let mount = UUID()

        func owner(role: ProfileKind = .adult, profileID: String = "learner", incarnation: Int64 = 7,
                   activationID: UUID? = nil, sessionID: UUID? = nil) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: ObjectIdentifier(settings), profileID: profileID,
                               createdAtMs: incarnation, kind: role, activation: activationID ?? activation,
                               contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
                  practiceSessionID: sessionID ?? session, mode: .tjEn)
        }
        let selfOwner = owner()
        func route(owner: WordGameLaunchOrigin? = nil, epoch: UUID? = nil,
                   mode: DictionaryMode = .tjEn, repositoryID: ObjectIdentifier? = nil) -> PhotoOCRRouteOrigin {
            .init(owner: owner ?? selfOwner, dictionaryMode: mode, dictionaryModeActivation: epoch ?? modeActivation,
                  repositoryID: repositoryID ?? ObjectIdentifier(repository))
        }
        let original = route()
        let receipt = PhotoOCRRouteReceipt(origin: original, parentMount: mount)
        XCTAssertTrue(receipt.matches(observedOrigin: original, activeReceipt: receipt, currentMount: mount))
        XCTAssertFalse(receipt.matches(observedOrigin: nil, activeReceipt: receipt, currentMount: mount))
        XCTAssertFalse(receipt.matches(observedOrigin: original, activeReceipt: nil, currentMount: mount))
        XCTAssertFalse(receipt.matches(observedOrigin: original, activeReceipt: receipt, currentMount: nil))
        XCTAssertFalse(receipt.matches(observedOrigin: original, activeReceipt: receipt, currentMount: UUID()))
        let replacementReceipt = PhotoOCRRouteReceipt(origin: original, parentMount: mount)
        XCTAssertFalse(receipt.matches(observedOrigin: original, activeReceipt: replacementReceipt, currentMount: mount))
        for changed in [
            route(owner: owner(role: .child)), route(owner: owner(profileID: "other")),
            route(owner: owner(incarnation: 8)), route(owner: owner(activationID: UUID())),
            route(owner: owner(sessionID: UUID())), route(epoch: UUID()), route(mode: .tjRu),
            route(repositoryID: ObjectIdentifier(changedRepository))
        ] {
            XCTAssertFalse(receipt.matches(observedOrigin: changed, activeReceipt: receipt, currentMount: mount))
        }
    }
}
