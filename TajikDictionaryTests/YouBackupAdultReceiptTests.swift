import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class YouBackupAdultReceiptTests: XCTestCase {
    func testOnlyExactCurrentAdultPlusReceiptCanCopyRenderedCode() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let otherSettings = NSObject()
        let otherContext = NSObject()
        let otherContainer = NSObject()
        let activation = UUID()
        let session = UUID()
        let mount = UUID()
        func origin(kind: ProfileKind = .adult, profileID: String = "adult", incarnation: Int64 = 1,
                    settingsID: ObjectIdentifier? = nil, contextID: ObjectIdentifier? = nil,
                    containerID: ObjectIdentifier? = nil, activationID: UUID? = nil,
                    sessionID: UUID? = nil, mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: settingsID ?? ObjectIdentifier(settings), profileID: profileID,
                               createdAtMs: incarnation, kind: kind, activation: activationID ?? activation,
                               contextID: contextID ?? ObjectIdentifier(context),
                               containerID: containerID ?? ObjectIdentifier(container)),
                  practiceSessionID: sessionID ?? session, mode: mode)
        }
        let original = origin()
        let receipt = YouBackupAdultReceipt(owner: original, mount: mount)
        let code = "ABCD-EFGH-IJKL"
        XCTAssertEqual(receipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: original, currentMount: mount, plusActive: true), code)
        XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: original, currentMount: mount, plusActive: false))
        XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: "NEW-CODE",
            observedOwner: original, currentMount: mount, plusActive: true))
        XCTAssertNil(receipt.copyableCode(renderedCode: "", currentCode: "",
            observedOwner: original, currentMount: mount, plusActive: true))
        XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: original, currentMount: UUID(), plusActive: true))
        XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: original, currentMount: nil, plusActive: true))
        XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: nil, currentMount: mount, plusActive: true))
        for changed in [
            origin(kind: .child), origin(profileID: "other"), origin(incarnation: 2),
            origin(settingsID: ObjectIdentifier(otherSettings)), origin(contextID: ObjectIdentifier(otherContext)),
            origin(containerID: ObjectIdentifier(otherContainer)), origin(activationID: UUID()),
            origin(sessionID: UUID()), origin(mode: .tjRu)
        ] {
            XCTAssertNil(receipt.copyableCode(renderedCode: code, currentCode: code,
                observedOwner: changed, currentMount: mount, plusActive: true))
        }
        // Canonically equivalent Unicode strings are not identical credential bytes.
        let composedCode = "CODE-\u{00e9}"
        let decomposedCode = "CODE-e\u{0301}"
        XCTAssertEqual(composedCode, decomposedCode)
        XCTAssertFalse(composedCode.utf8.elementsEqual(decomposedCode.utf8))
        XCTAssertNil(receipt.copyableCode(renderedCode: composedCode, currentCode: decomposedCode,
            observedOwner: original, currentMount: mount, plusActive: true))

        let composedOwner = origin(profileID: "caf\u{00e9}")
        let decomposedOwner = origin(profileID: "cafe\u{0301}")
        XCTAssertEqual(composedOwner, decomposedOwner)
        let rawReceipt = YouBackupAdultReceipt(owner: composedOwner, mount: mount)
        let alteredReceipt = YouBackupAdultReceipt(owner: decomposedOwner, mount: mount)
        XCTAssertNotEqual(rawReceipt, alteredReceipt)
        XCTAssertFalse(rawReceipt.matches(observedOwner: decomposedOwner, currentMount: mount))
        XCTAssertNil(rawReceipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: decomposedOwner, currentMount: mount, plusActive: true))

        let child = origin(kind: .child)
        let childReceipt = YouBackupAdultReceipt(owner: child, mount: mount)
        XCTAssertFalse(childReceipt.matches(observedOwner: child, currentMount: mount))
        XCTAssertNil(childReceipt.copyableCode(renderedCode: code, currentCode: code,
            observedOwner: child, currentMount: mount, plusActive: true))
    }

    func testActualCaptureDeniesUnregisteredOrMissingMountWithoutOpeningStore() throws {
        let suite = "YouBackup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let id = settings.activeProfileId
        let mounted = SavedWordProfileOrigin(profileID: id, activation: settings.savedWordActivation,
                                            containerID: ObjectIdentifier(container))
        XCTAssertNil(settings.registeredModelContainerID(for: id))
        XCTAssertNil(YouBackupAdultReceipt.capture(settings: settings, context: context,
                                                    mountedOrigin: mounted, mount: UUID()))
        XCTAssertNil(YouBackupAdultReceipt.capture(settings: settings, context: context,
                                                    mountedOrigin: nil, mount: UUID()))
        XCTAssertNil(YouBackupAdultReceipt.capture(settings: settings, context: context,
                                                    mountedOrigin: mounted, mount: nil))
        XCTAssertNil(settings.registeredModelContainerID(for: id))
    }
}
