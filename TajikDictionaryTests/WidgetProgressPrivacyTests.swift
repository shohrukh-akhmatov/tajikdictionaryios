import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class WidgetProgressPrivacyTests: XCTestCase {
    private let completed = "widget_weekly_completed"
    private let goal = "widget_weekly_goal"
    private let unrelated = "fixture-unrelated-widget-setting"

    private func seed(_ store: UserDefaults) {
        store.set(2, forKey: completed)
        store.set(3, forKey: goal)
        store.set("keep", forKey: unrelated)
    }

    private func assertNeutral(_ store: UserDefaults, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(store.object(forKey: completed), file: file, line: line)
        XCTAssertNil(store.object(forKey: goal), file: file, line: line)
        XCTAssertEqual(store.string(forKey: unrelated), "keep", file: file, line: line)
    }

    private var pristineInventory: PreOpenStorageInventory {
        .init(classification: .pristine, scannedAt: Date(timeIntervalSince1970: 1),
              appSupportPath: nil, documentsPath: nil, backupPaths: [],
              legacyStores: [], sidecars: [], orphanSidecars: [],
              opaqueLegacyBackupFiles: [], qualifiedBackupFiles: [], freshRegistrationMarkers: [],
              ambiguousEntries: [], unreadablePaths: [])
    }

    func testStartupAndOldCallerNeverExposeProgress() throws {
        let appSuite = "WidgetPrivacy-App-\(UUID().uuidString)"
        let widgetSuite = "WidgetPrivacy-Widget-\(UUID().uuidString)"
        let app = try XCTUnwrap(UserDefaults(suiteName: appSuite))
        let widget = try XCTUnwrap(UserDefaults(suiteName: widgetSuite))
        defer {
            app.removePersistentDomain(forName: appSuite)
            widget.removePersistentDomain(forName: widgetSuite)
        }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }

        seed(app)
        seed(widget)
        let settings = SettingsStore(defaults: app, preOpenInventory: pristineInventory,
                                     legacyWidgetDefaults: widget)
        assertNeutral(app)
        assertNeutral(widget)

        // Even a still-mounted, stale caller cannot re-publish private counts.
        settings.syncWidgetWeeklyProgress(completedDays: 17, goalDays: 50)
        assertNeutral(app)
        assertNeutral(widget)
    }

    func testOwnerSwitchRoleChangeAndRestoreRevocationClearLegacyKeys() throws {
        let appSuite = "WidgetTransition-App-\(UUID().uuidString)"
        let widgetSuite = "WidgetTransition-Widget-\(UUID().uuidString)"
        let app = try XCTUnwrap(UserDefaults(suiteName: appSuite))
        let widget = try XCTUnwrap(UserDefaults(suiteName: widgetSuite))
        defer {
            app.removePersistentDomain(forName: appSuite)
            widget.removePersistentDomain(forName: widgetSuite)
        }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: app, preOpenInventory: pristineInventory,
                                     legacyWidgetDefaults: widget)
        let original = settings.activeProfile
        let peer = LearnerProfile(id: "widget-fixture-peer", name: "Peer", avatar: original.avatar,
                                  colorHex: original.colorHex, kind: .adult, createdAtMs: 2)
        settings.profiles = [original, peer]

        seed(app)
        seed(widget)
        // Exercise the actual synchronous active-ID observer (no account/store open).
        settings.activeProfileId = peer.id
        assertNeutral(app)
        assertNeutral(widget)

        seed(app)
        seed(widget)
        settings.updateProfile(id: peer.id, name: peer.name, avatar: peer.avatar,
                               colorHex: peer.colorHex, kind: .child)
        assertNeutral(app)
        assertNeutral(widget)

        seed(app)
        seed(widget)
        settings.invalidateSavedWordRoutes() // Existing same-ID restore invalidation.
        assertNeutral(app)
        assertNeutral(widget)
        settings.syncWidgetWeeklyProgress(completedDays: 1, goalDays: 3)
        assertNeutral(app)
        assertNeutral(widget)
    }

    func testUnavailableGroupStillRemovesOldAppFallbackValues() throws {
        let suite = "WidgetPrivacy-NoGroup-\(UUID().uuidString)"
        let app = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { app.removePersistentDomain(forName: suite) }
        seed(app)
        SettingsStore.clearLegacyWidgetWeeklyProgress(appDefaults: app, widgetDefaults: nil)
        assertNeutral(app)
    }
}
