import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class HallOfChampionsAccessTests: XCTestCase {
    func testFixedPublicArchiveAndExactRenderedOwnership() throws {
        let settingsObject = NSObject()
        let contextObject = NSObject()
        let containerObject = NSObject()
        let otherSettings = NSObject()
        let otherContext = NSObject()
        let otherContainer = NSObject()
        let activation = UUID()
        let session = UUID()
        let mount = UUID()

        func owner(kind: ProfileKind = .adult, profileID: String = "adult", createdAt: Int64 = 1,
                   settingsID: ObjectIdentifier? = nil, contextID: ObjectIdentifier? = nil,
                   containerID: ObjectIdentifier? = nil, activationID: UUID? = nil) -> WordGameMountedOwner {
            .init(settingsID: settingsID ?? ObjectIdentifier(settingsObject), profileID: profileID,
                  createdAtMs: createdAt, kind: kind, activation: activationID ?? activation,
                  contextID: contextID ?? ObjectIdentifier(contextObject),
                  containerID: containerID ?? ObjectIdentifier(containerObject))
        }
        let rendered = WordGameLaunchOrigin(owner: owner(), practiceSessionID: session, mode: .tjEn)
        func observed(_ owner: WordGameMountedOwner, sessionID: UUID? = nil,
                      mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
            .init(owner: owner, practiceSessionID: sessionID ?? session, mode: mode)
        }
        func destination(_ current: WordGameLaunchOrigin?, renderedMount: UUID? = nil,
                         currentMount: UUID? = nil) -> URL? {
            HallOfChampionsAccess.destination(renderedOrigin: rendered, observedOrigin: current,
                renderedMount: renderedMount ?? mount, currentMount: currentMount ?? mount)
        }

        let url = try XCTUnwrap(destination(rendered))
        XCTAssertEqual(url.absoluteString, "https://jahon.web.app/champions")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertNil(components.query)
        XCTAssertNil(components.fragment)
        XCTAssertNil(components.user)
        XCTAssertNil(components.password)
        XCTAssertNil(destination(nil))
        XCTAssertNil(destination(rendered, currentMount: UUID()))
        XCTAssertNil(HallOfChampionsAccess.destination(renderedOrigin: rendered, observedOrigin: rendered,
                                                        renderedMount: mount, currentMount: nil))
        XCTAssertNil(HallOfChampionsAccess.destination(renderedOrigin: rendered, observedOrigin: rendered,
                                                        renderedMount: nil, currentMount: nil))
        for changed in [
            owner(kind: .child), owner(profileID: "different"), owner(createdAt: 2),
            owner(settingsID: ObjectIdentifier(otherSettings)), owner(contextID: ObjectIdentifier(otherContext)),
            owner(containerID: ObjectIdentifier(otherContainer)), owner(activationID: UUID())
        ] {
            XCTAssertNil(destination(observed(changed)))
        }
        XCTAssertNil(destination(observed(owner(), sessionID: UUID())))
        XCTAssertNil(destination(observed(owner(), mode: .tjRu)))
        let child = observed(owner(kind: .child))
        XCTAssertNil(HallOfChampionsAccess.destination(renderedOrigin: child, observedOrigin: child,
                                                        renderedMount: mount, currentMount: mount))
    }

    func testActualMountCaptureDeniesUnregisteredContextWithoutOpeningStore() throws {
        let suite = "HallArchive-\(UUID().uuidString)"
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
        let profile = settings.activeProfile
        let mounted = SavedWordProfileOrigin(profileID: profile.id, activation: settings.savedWordActivation,
                                              containerID: ObjectIdentifier(container))
        let forgedRendered = WordGameLaunchOrigin(owner: .init(settingsID: ObjectIdentifier(settings),
            profileID: profile.id, createdAtMs: profile.createdAtMs, kind: .adult, activation: mounted.activation,
            contextID: ObjectIdentifier(context), containerID: mounted.containerID),
            practiceSessionID: settings.practiceSessionID, mode: settings.studyMode)
        let mount = UUID()
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
        XCTAssertNil(HallOfChampionsAccess.destination(renderedOrigin: forgedRendered,
            settings: settings, context: context, mountedOrigin: mounted, renderedMount: mount, currentMount: mount))
        XCTAssertNil(HallOfChampionsAccess.destination(renderedOrigin: forgedRendered,
            settings: settings, context: context, mountedOrigin: nil, renderedMount: mount, currentMount: mount))
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
    }

    func testHallArchiveTransportBudgetRejectsHeadersAndActualOverflow() throws {
        let url = try XCTUnwrap(URL(string: ChampionsArchiveResponse.endpoint))
        let max = ChampionsArchiveResponse.maxBytes
        XCTAssertTrue(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: -1))
        XCTAssertTrue(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: Int64(max)))
        XCTAssertFalse(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: Int64(max + 1)))
        XCTAssertFalse(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: -2))
        XCTAssertFalse(HallArchiveBodyBudget.admits(statusCode: 302, responseURL: url, expectedLength: 0))
        XCTAssertFalse(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: URL(string: ChampionsArchiveResponse.endpoint + "?x=1"), expectedLength: 0))
        XCTAssertFalse(HallArchiveBodyBudget.admits(statusCode: 200, responseURL: nil, expectedLength: 0))
        var body = HallArchiveBodyBudget()
        for _ in 0..<max { guard body.append(65) else { XCTFail("rejected admitted byte"); return } }
        XCTAssertEqual(body.data.count, max)
        XCTAssertFalse(body.append(66))
        XCTAssertEqual(body.data, Data(repeating: 65, count: max))
    }
}
