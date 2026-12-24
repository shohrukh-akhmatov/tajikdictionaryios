import Foundation
import XCTest
import UIKit
@testable import TajikDictionary

final class ReaderQuickLookupAdmissionTests: XCTestCase {
    func testPendingTapNeverAdoptsSuccessorTextRouteOrOwner() {
        let settings = NSObject(), context = NSObject(), repository = NSObject()
        let owner = WordGameLaunchOrigin(owner: .init(settingsID: ObjectIdentifier(settings),
            profileID: "fixture", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(context)),
            practiceSessionID: UUID(), mode: .tjEn)
        let original = BookProseTapScope(owner: owner, repositoryID: ObjectIdentifier(repository),
            visit: UUID(), generation: UUID(), mode: .tjEn, sourceLanguage: .english)
        var state = BookProseTapGeneration(scope: original, text: "old prose", fontScale: 1, proseSize: 18)
        let captured = state.revision
        XCTAssertTrue(state.admits(captured))
        XCTAssertFalse(state.update(scope: original, text: "old prose", fontScale: 1, proseSize: 18))
        XCTAssertTrue(state.admits(captured))
        XCTAssertTrue(state.update(scope: original, text: "new prose", fontScale: 1, proseSize: 18))
        XCTAssertFalse(state.admits(captured))
        XCTAssertTrue(state.update(scope: original, text: "old prose", fontScale: 1, proseSize: 18))
        XCTAssertFalse(state.admits(captured))
        let second = state.revision
        let successor = BookProseTapScope(owner: owner, repositoryID: original.repositoryID,
            visit: UUID(), generation: original.generation, mode: .tjRu)
        XCTAssertTrue(state.update(scope: successor, text: "old prose", fontScale: 1, proseSize: 18))
        XCTAssertFalse(state.admits(second))
        let third = state.revision
        XCTAssertTrue(state.update(scope: successor, text: "old prose", fontScale: 1.2, proseSize: 18))
        XCTAssertFalse(state.admits(third))
        let unknown = BookProseTapScope(owner: nil, repositoryID: original.repositoryID,
            visit: original.visit, generation: original.generation, mode: .tjEn)
        XCTAssertTrue(state.update(scope: unknown, text: "old prose", fontScale: 1, proseSize: 18))
        XCTAssertFalse(state.admits(state.revision))
    }

    @MainActor
    func testWordTapUsesActualGlyphNotNextInsertionPoint() throws {
        let text = "café мир"
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 24)])
        let key = NSAttributedString.Key("ReaderTokenIndex")
        attributed.addAttribute(key, value: 0, range: NSRange(location: 0, length: 4))
        attributed.addAttribute(key, value: 1, range: NSRange(location: 5, length: 3))
        let view = UITextView(usingTextLayoutManager: false)
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.attributedText = attributed
        view.layoutIfNeeded()
        let manager = view.layoutManager
        manager.ensureLayout(for: view.textContainer)
        func hitPoint(_ character: Int, fraction: CGFloat = 0.85) -> CGPoint {
            let glyph = manager.glyphIndexForCharacter(at: character)
            let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer)
            return CGPoint(x: rect.minX + rect.width * fraction, y: rect.midY)
        }
        let first = try XCTUnwrap(BookProseTextView.Coordinator.tokenHit(at: hitPoint(3), in: view, tokens: ["café", "мир"]))
        XCTAssertEqual(first.index, 0)
        XCTAssertEqual(first.word, "café")
        let second = try XCTUnwrap(BookProseTextView.Coordinator.tokenHit(at: hitPoint(7), in: view, tokens: ["café", "мир"]))
        XCTAssertEqual(second.index, 1)
        XCTAssertEqual(second.word, "мир")
        XCTAssertNil(BookProseTextView.Coordinator.tokenHit(at: hitPoint(4), in: view, tokens: ["café", "мир"]))
        XCTAssertNil(BookProseTextView.Coordinator.tokenHit(at: CGPoint(x: 295, y: 95), in: view, tokens: ["café", "мир"]))
        XCTAssertNil(BookProseTextView.Coordinator.tokenHit(at: hitPoint(3), in: view, tokens: ["cafe\u{301}", "мир"]))
    }

    func testScopedReadRequiresExactParentMountQueryDirectionAndRepository() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "synthetic",
            createdAtMs: 1, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container))
        let reused = WordGameMountedOwner(settingsID: owner.settingsID, profileID: owner.profileID,
            createdAtMs: owner.createdAtMs, kind: owner.kind, activation: UUID(), contextID: owner.contextID,
            containerID: owner.containerID)
        let repo = ObjectIdentifier(repository)
        let request = ReaderQuickLookupAdmission(id: UUID(), query: "café", mode: .tjEn, repositoryID: repo, owner: owner)
        XCTAssertTrue(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: false))
        XCTAssertFalse(request.matches(query: "cafe\u{301}", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjRu, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: nil, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: nil, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: reused, parentCurrent: true))
        let fresh = ReaderQuickLookupAdmission(id: UUID(), query: request.query, mode: request.mode, repositoryID: repo, owner: owner)
        XCTAssertNotEqual(request, fresh)
        let publicRequest = ReaderQuickLookupAdmission(id: UUID(), query: "café", mode: .tjEn,
            repositoryID: repo, owner: owner, sourceLanguage: .english, publicReadOnly: true)
        XCTAssertTrue(publicRequest.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner,
            parentCurrent: true, sourceLanguage: .english, publicReadOnly: true))
        XCTAssertFalse(publicRequest.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner,
            parentCurrent: true, sourceLanguage: .english))
        XCTAssertFalse(publicRequest.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner,
            parentCurrent: false, sourceLanguage: .english, publicReadOnly: true))
    }
}
