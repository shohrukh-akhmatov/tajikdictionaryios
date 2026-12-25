import Foundation
import XCTest
@testable import TajikDictionary

final class SettingsExternalLinkGateTests: XCTestCase {
    private let settings = NSObject()
    private let context = NSObject()
    private let otherContext = NSObject()
    private let container = NSObject()
    private let activation = UUID()
    private let visit = UUID()
    private let localeRevision = UUID()

    private func scope(kind: ProfileKind = .child, profile: String = "learner", created: Int64 = 1,
                       activation: UUID? = nil, visit: UUID? = nil, localeRevision: UUID? = nil,
                       otherContext: Bool = false) -> SettingsExternalLinkScope {
        .init(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profile,
                                         createdAtMs: created, kind: kind, activation: activation ?? self.activation,
                                         contextID: ObjectIdentifier(otherContext ? self.otherContext : context),
                                         containerID: ObjectIdentifier(container)),
              visit: visit ?? self.visit, localeRevision: localeRevision ?? self.localeRevision)
    }

    private func request(_ scope: SettingsExternalLinkScope, target: SettingsExternalDestination = .privacyPolicy,
                         language: AppLanguage = .english, url: URL? = nil) -> SettingsExternalLinkRequest {
        .init(id: UUID(), scope: scope, target: target, language: language,
              url: url ?? target.url(language: language))
    }

    func testCanonicalURLsAndAdultOnlyDirectAdmission() {
        let expected = [
            ("https://jahon.web.app/en/", "https://jahon.web.app/ru/"),
            ("https://shohrukh-akhmatov.github.io/support/", "https://shohrukh-akhmatov.github.io/support/?lang=ru"),
            ("https://jahon.web.app/en/privacy.html", "https://jahon.web.app/ru/privacy.html"),
            ("https://jahon.web.app/en/terms.html", "https://jahon.web.app/ru/terms.html"),
        ]
        XCTAssertEqual(SettingsExternalDestination.website.url(language: .tajik).absoluteString, "https://jahon.web.app/tg/")
        XCTAssertEqual(SettingsExternalDestination.website.url(language: .uzbek).absoluteString, "https://jahon.web.app/uz/")
        for language in [AppLanguage.tajik, .uzbek] {
            for target in [SettingsExternalDestination.privacyPolicy, .termsOfUse] {
                XCTAssertEqual(target.url(language: language), target.url(language: .russian))
            }
        }
        let adult = scope(kind: .adult)
        for (target, pair) in zip(SettingsExternalDestination.allCases, expected) {
            XCTAssertEqual(target.url(language: .english).absoluteString, pair.0)
            XCTAssertEqual(target.url(language: .russian).absoluteString, pair.1)
            let action = request(adult, target: target)
            XCTAssertEqual(SettingsExternalLinkGate.adultURL(action, current: adult, language: .english), action.url)
            XCTAssertNil(SettingsExternalLinkGate.adultURL(action, current: nil, language: .english))
            XCTAssertNil(SettingsExternalLinkGate.adultURL(action, current: adult, language: .russian))
            XCTAssertNil(SettingsExternalLinkGate.adultURL(request(scope(), target: target), current: scope(), language: .english))
        }
        let wrong = request(adult, url: URL(string: "https://example.invalid/")!)
        XCTAssertNil(SettingsExternalLinkGate.adultURL(wrong, current: adult, language: .english))
        let legacy = request(adult, url: URL(string: "https://shohrukh-akhmatov.github.io/tajikdictionary/en/privacy.html")!)
        XCTAssertNil(SettingsExternalLinkGate.adultURL(legacy, current: adult, language: .english))
    }

    func testChildChallengeOnlyExactOneUseAndCancellation() {
        let child = scope(), first = request(child), second = request(child, target: .support)
        var gate = SettingsExternalLinkGate()
        XCTAssertFalse(gate.beginChild(first, current: nil, language: .english))
        XCTAssertTrue(gate.beginChild(first, current: child, language: .english))
        XCTAssertFalse(gate.beginChild(second, current: child, language: .english))
        XCTAssertNil(gate.consumeChild(second, current: child, language: .english))
        XCTAssertEqual(gate.consumeChild(first, current: child, language: .english), first.url)
        XCTAssertNil(gate.consumeChild(first, current: child, language: .english))
        XCTAssertFalse(gate.beginChild(second, current: child, language: .english))
        gate.finishDismissal(first.id)
        XCTAssertTrue(gate.beginChild(second, current: child, language: .english))
        gate.finishDismissal(first.id) // An old dismissal cannot clear the successor.
        XCTAssertEqual(gate.pending, second)
        gate.retire()
        XCTAssertNil(gate.consumeChild(second, current: child, language: .english))
    }

    func testSameURLDifferentLocaleAndLocaleABARequireNewParentChallenge() {
        let child = scope(), requestRU = request(child, language: .russian)
        XCTAssertEqual(requestRU.url, requestRU.target.url(language: .tajik))
        XCTAssertEqual(requestRU.url, requestRU.target.url(language: .uzbek))
        var gate = SettingsExternalLinkGate()
        XCTAssertTrue(gate.beginChild(requestRU, current: child, language: .russian))
        XCTAssertNil(gate.consumeChild(requestRU, current: child, language: .tajik))
        XCTAssertFalse(gate.beginChild(requestRU, current: child, language: .russian))
        gate.finishDismissal(requestRU.id)
        let freshRU = request(child, language: .russian)
        XCTAssertTrue(gate.beginChild(freshRU, current: child, language: .russian))
        XCTAssertNil(gate.consumeChild(freshRU, current: scope(localeRevision: UUID()), language: .russian))
        gate.finishDismissal(freshRU.id)
        let adult = scope(kind: .adult)
        let directRU = request(adult, language: .russian)
        XCTAssertNil(SettingsExternalLinkGate.adultURL(directRU, current: adult, language: .uzbek))
        XCTAssertNil(SettingsExternalLinkGate.adultURL(directRU, current: scope(kind: .adult, localeRevision: UUID()), language: .russian))
    }

    func testAdsPrivacyAdmissionIsAdultOnlyEvenBeforeConsentRefresh() {
        let adult = scope(kind: .adult), child = scope()
        XCTAssertTrue(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: adult, sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(child, current: child, sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: child, sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: nil, sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: adult, sdkChild: true))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: scope(kind: .adult, visit: UUID()), sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: scope(kind: .adult, activation: UUID()), sdkChild: false))
        XCTAssertFalse(SettingsExternalLinkGate.permitsAdsPrivacy(adult, current: scope(kind: .adult, localeRevision: UUID()), sdkChild: false))
    }

    func testPrivacyActionCannotReturnAfterRetirementOrModalABA() {
        let adult = scope(kind: .adult)
        let original = UUID(), successor = UUID()
        func permits(_ active: UUID?, ready: Bool = true, mounted: Bool = true,
                     current: SettingsExternalLinkScope?) -> Bool {
            SettingsExternalLinkGate.permitsPrivacyAction(original, activeAction: active,
                rendered: adult, current: current, presentationReady: ready,
                mountedAuthority: mounted, sdkChild: false)
        }
        XCTAssertTrue(permits(original, current: adult))
        XCTAssertFalse(permits(original, ready: false, current: adult))
        XCTAssertFalse(permits(nil, current: adult))
        XCTAssertFalse(permits(successor, current: adult))
        XCTAssertFalse(permits(original, mounted: false, current: adult))
        XCTAssertFalse(permits(original, current: scope(kind: .adult, visit: UUID())))
    }

    func testRoleProfileRestoreVisitContextAndLanguageCannotTransferApproval() {
        let child = scope(), action = request(child)
        let stale: [SettingsExternalLinkScope?] = [
            nil, scope(kind: .adult), scope(profile: "another"), scope(created: 2),
            scope(activation: UUID()), scope(visit: UUID()), scope(localeRevision: UUID()), scope(otherContext: true)
        ]
        for current in stale {
            var gate = SettingsExternalLinkGate()
            XCTAssertTrue(gate.beginChild(action, current: child, language: .english))
            XCTAssertNil(gate.consumeChild(action, current: current, language: .english))
            XCTAssertNil(gate.consumeChild(action, current: child, language: .english))
        }
        var gate = SettingsExternalLinkGate()
        XCTAssertTrue(gate.beginChild(action, current: child, language: .english))
        XCTAssertNil(gate.consumeChild(action, current: child, language: .russian))
        let wrong = request(child, url: URL(string: "https://example.invalid/")!)
        XCTAssertFalse(gate.beginChild(wrong, current: child, language: .english))
        let adult = scope(kind: .adult)
        XCTAssertFalse(gate.beginChild(request(adult), current: adult, language: .english))
    }
}
