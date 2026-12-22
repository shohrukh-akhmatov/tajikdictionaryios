import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class QualifiedStorePathAdmissionTests: XCTestCase {
    private let learnerID = "fixture-A"
    private let incarnation = "00000000-0000-4000-8000-000000000001"

    private func learner(_ id: String = "fixture-A", created: Int64 = 42,
                         role: ProfileKind = .adult) -> LearnerProfile {
        .init(id: id, name: "Fixture", avatar: "x", colorHex: "#000000", kind: role, createdAtMs: created)
    }

    private func registry(_ raw: Data?, active: String?, profiles: [LearnerProfile],
                          observedActive: String? = nil) -> QualifiedStoreRegistrationObservation {
        .init(settingsID: ObjectIdentifier(self), rawProfiles: raw, rawActiveID: active,
              observedProfiles: profiles, observedActiveID: observedActive ?? learnerID,
              activation: UUID(), applicationSupportRoot: nil, cached: [])
    }

    func testExactRawRegistryRejectsFallbackDuplicateUnsafeAndMalformedRequiredFields() throws {
        let valid = try JSONEncoder().encode([learner()])
        XCTAssertNotNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(valid, active: learnerID, profiles: [learner()])))
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(nil, active: learnerID, profiles: [learner()])))
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(valid, active: nil, profiles: [learner()])))
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(valid, active: "missing", profiles: [learner()])))
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(valid, active: learnerID, profiles: [learner(created: 43)])))
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
            registry(valid, active: learnerID, profiles: [learner(role: .child)])))
        for raw in [
            "[{\"id\":\"fixture-A\",\"kind\":\"adult\"}]",
            "[{\"id\":\"fixture-A\",\"createdAt\":42}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"unknown\",\"createdAt\":42}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"ADULT\",\"createdAt\":42}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"adult\",\"createdAt\":42.0}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"adult\",\"createdAt\":42e0}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"adult\",\"createdAt\":-1}]",
            "[{\"id\":\"fixture-A\",\"id\":\"fixture-A\",\"kind\":\"adult\",\"createdAt\":42}]",
            "[{\"id\":\"fixture-A\",\"kind\":\"adult\",\"createdAt\":42}] trailing",
        ] {
            XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
                registry(Data(raw.utf8), active: learnerID, profiles: [learner()])), raw)
        }
        for rows in [
            [learner(), learner()],
            [learner(), learner("fixture-a")],
            [learner(), learner("fixture/A")],
            [learner(), learner("fixture_A"), learner("fixture_А")], // Cyrillic A.
            [learner(), learner("b"), learner("c"), learner("d")],
        ] {
            XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(
                registry(try JSONEncoder().encode(rows), active: learnerID, profiles: rows)))
        }
    }

    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let learning = root.appendingPathComponent("TajikDictionary/learning", isDirectory: true)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root, learning)
    }

    private func stamp(_ url: URL, _ root: URL) throws -> QualifiedStorePathStamp {
        guard case .existing(let result) = QualifiedStorePathAdmission.inspectPath(url, under: root) else {
            throw NSError(domain: "QualifiedStorePathFixture", code: 1)
        }
        return result
    }

    func testMissingPathNotPristineAndCaseSymlinkHardlinkAndSidecarAliasDeny() throws {
        try fixture { root, learning in
            let url = learning.appendingPathComponent("learning_\(learnerID).store")
            guard case .absentWithoutProvenance = QualifiedStorePathAdmission.inspectPath(url, under: root) else {
                return XCTFail("absence must not be called an existing or proven pristine store")
            }
            let wal = URL(fileURLWithPath: url.path + "-wal")
            try Data([1]).write(to: wal)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(url, under: root), .unavailable)
            try FileManager.default.removeItem(at: wal)
            try Data([1,2,3]).write(to: url)
            _ = try stamp(url, root)
            let wrongCase = learning.appendingPathComponent("learning_fixture-a.store")
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(wrongCase, under: root), .unavailable)
            let alias = learning.appendingPathComponent("alias.store")
            try FileManager.default.linkItem(at: url, to: alias)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(url, under: root), .unavailable)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(alias, under: root), .unavailable)
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(alias, under: root), .unavailable)
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: wal, withDestinationURL: learning.appendingPathComponent("missing"))
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(url, under: root), .unavailable)
            try FileManager.default.removeItem(at: wal)
            try Data([4]).write(to: wal)
            _ = try stamp(url, root) // A legitimate regular WAL is not a symlink.
            let otherRoot = root.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
            let symlinkDir = otherRoot.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: learning)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(
                symlinkDir.appendingPathComponent(url.lastPathComponent), under: root), .unavailable)
        }
    }

    func testExplicitBindingAndExistingMetadataRejectReplacementOwnerAndCacheAliases() throws {
        try fixture { root, learning in
            let url = learning.appendingPathComponent("learning_\(learnerID).store")
            try Data([1]).write(to: url)
            let old = try stamp(url, root)
            let actualContainer = NSObject(), actualContext = NSObject(), otherContainer = NSObject()
            let raw = try JSONEncoder().encode([learner(), learner("other")])
            let origin = QualifiedFavoriteMountedStoreOrigin(settingsID: ObjectIdentifier(self),
                profileIDBytes: Data(learnerID.utf8), profileCreatedAtMs: 42, role: "adult",
                activation: UUID(), contextID: ObjectIdentifier(actualContext),
                containerID: ObjectIdentifier(actualContainer), dictionaryMode: .tjEn)
            let binding = QualifiedStoreOriginalOwnerBinding(
                scope: .init(profileIDBytes: Data(learnerID.utf8), profileCreatedAtMs: 42, incarnation: incarnation),
                path: old)
            let config = QualifiedStoreCachedConfiguration(profileID: learnerID,
                containerID: origin.containerID, url: url, persistent: true)
            func observe(cached: [QualifiedStoreCachedConfiguration] = [config],
                         activation: UUID? = nil) -> QualifiedStoreRegistrationObservation {
                .init(settingsID: ObjectIdentifier(self), rawProfiles: raw, rawActiveID: learnerID,
                      observedProfiles: [learner(), learner("other")], observedActiveID: learnerID,
                      activation: activation ?? origin.activation, applicationSupportRoot: root, cached: cached)
            }
            // The known non-default peer is absent and distinct: not a new
            // learner registration, but no present physical path collision.
            XCTAssertNotNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: binding))
            let uncachedPeer = learning.appendingPathComponent("learning_other.store")
            try FileManager.default.createSymbolicLink(at: uncachedPeer, withDestinationURL: url)
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: binding))
            try FileManager.default.removeItem(at: uncachedPeer)
            try FileManager.default.createSymbolicLink(at: uncachedPeer, withDestinationURL: learning.appendingPathComponent("missing"))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: binding))
            try FileManager.default.removeItem(at: uncachedPeer)
            try Data([3]).write(to: uncachedPeer)
            XCTAssertNotNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: binding))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: nil))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(cached: []), expectedOrigin: origin, binding: binding))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(activation: UUID()), expectedOrigin: origin, binding: binding))
            let wrong = QualifiedStoreOriginalOwnerBinding(scope: .init(profileIDBytes: Data(learnerID.utf8),
                profileCreatedAtMs: 43, incarnation: incarnation), path: old)
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: wrong))
            let alias = QualifiedStoreCachedConfiguration(profileID: "other",
                containerID: ObjectIdentifier(otherContainer), url: url, persistent: true)
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(cached: [config, alias]),
                   expectedOrigin: origin, binding: binding))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(cached: [
                .init(profileID: learnerID, containerID: origin.containerID, url: url, persistent: false)]),
                expectedOrigin: origin, binding: binding))
            try FileManager.default.moveItem(at: url, to: learning.appendingPathComponent("retired.store"))
            try Data([2]).write(to: url)
            XCTAssertNotEqual(try stamp(url, root), old)
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(), expectedOrigin: origin, binding: binding))
        }
    }

    func testExplicitDefaultStillRequiresIndependentBindingNoFallback() throws {
        try fixture { root, _ in
            let id = LearnerProfile.defaultProfileId
            let profile = learner(id, created: 0)
            let url = root.appendingPathComponent("default.store")
            try Data([1]).write(to: url)
            let ownedPath = try stamp(url, root)
            let container = NSObject(), context = NSObject()
            let origin = QualifiedFavoriteMountedStoreOrigin(settingsID: ObjectIdentifier(self),
                profileIDBytes: Data(id.utf8), profileCreatedAtMs: 0, role: "adult",
                activation: UUID(), contextID: ObjectIdentifier(context),
                containerID: ObjectIdentifier(container), dictionaryMode: .tjRu)
            let binding = QualifiedStoreOriginalOwnerBinding(scope: .init(profileIDBytes: Data(id.utf8),
                profileCreatedAtMs: 0, incarnation: incarnation), path: ownedPath)
            let raw = try JSONEncoder().encode([profile])
            func observe(_ raw: Data?) -> QualifiedStoreRegistrationObservation {
                .init(settingsID: ObjectIdentifier(self), rawProfiles: raw, rawActiveID: id,
                      observedProfiles: [profile], observedActiveID: id, activation: origin.activation,
                      applicationSupportRoot: root, cached: [
                        .init(profileID: id, containerID: origin.containerID, url: url, persistent: true)])
            }
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(nil), expectedOrigin: origin, binding: binding))
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe(raw), expectedOrigin: origin, binding: nil))
            // Synthetic independent binding; no producer/default path inference.
            XCTAssertNotNil(QualifiedStorePathAdmission.evaluate(observe(raw), expectedOrigin: origin, binding: binding))
        }
    }

    func testUncachedRegisteredDefaultOtherHasNoInferredPath() throws {
        try fixture { root, learning in
            let url = learning.appendingPathComponent("learning_\(learnerID).store")
            try Data([1]).write(to: url)
            let currentPath = try stamp(url, root)
            let currentContainer = NSObject(), context = NSObject(), otherContainer = NSObject()
            let defaultID = LearnerProfile.defaultProfileId
            let profiles = [learner(), learner(defaultID, created: 0)]
            let raw = try JSONEncoder().encode(profiles)
            let origin = QualifiedFavoriteMountedStoreOrigin(settingsID: ObjectIdentifier(self),
                profileIDBytes: Data(learnerID.utf8), profileCreatedAtMs: 42, role: "adult",
                activation: UUID(), contextID: ObjectIdentifier(context),
                containerID: ObjectIdentifier(currentContainer), dictionaryMode: .tjEn)
            let binding = QualifiedStoreOriginalOwnerBinding(scope: .init(profileIDBytes: Data(learnerID.utf8),
                profileCreatedAtMs: 42, incarnation: incarnation), path: currentPath)
            let current = QualifiedStoreCachedConfiguration(profileID: learnerID,
                containerID: origin.containerID, url: url, persistent: true)
            func observe(_ cached: [QualifiedStoreCachedConfiguration]) -> QualifiedStoreRegistrationObservation {
                .init(settingsID: origin.settingsID, rawProfiles: raw, rawActiveID: learnerID,
                      observedProfiles: profiles, observedActiveID: learnerID, activation: origin.activation,
                      applicationSupportRoot: root, cached: cached)
            }
            // Even if a guessed filename exists, an uncached implicit default
            // has no authoritative actual configuration URL.
            let guessedDefault = root.appendingPathComponent("default.store")
            try Data([2]).write(to: guessedDefault)
            XCTAssertNil(QualifiedStorePathAdmission.evaluate(observe([current]), expectedOrigin: origin, binding: binding))
            let cachedDefault = QualifiedStoreCachedConfiguration(profileID: defaultID,
                containerID: ObjectIdentifier(otherContainer), url: guessedDefault, persistent: true)
            XCTAssertNotNil(QualifiedStorePathAdmission.evaluate(observe([current, cachedDefault]),
                expectedOrigin: origin, binding: binding))
        }
    }

    @MainActor
    func testActualSettingsObservationDoesNotLazilyOpenOrRepairRawRegistry() throws {
        let name = "qualified-store-registry-fixture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let raw = Data("[{\"id\":\"fixture-A\",\"kind\":\"adult\"}]".utf8)
        defaults.set(raw, forKey: "profiles_json_v1")
        defaults.set(learnerID, forKey: "active_profile_id")
        let settings = SettingsStore(defaults: defaults)
        // The existing permissive Settings initializer can display a fallback;
        // the new adapter must neither repair it nor open an actual store.
        let before = defaults.data(forKey: "profiles_json_v1")
        let beforeActive = defaults.object(forKey: "active_profile_id") as? String
        let observed = settings.qualifiedStoreRegistrationObservation()
        XCTAssertEqual(observed.rawProfiles, before)
        XCTAssertEqual(observed.rawActiveID, beforeActive)
        XCTAssertTrue(observed.cached.isEmpty)
        XCTAssertNil(QualifiedStorePathAdmission.registeredIdentities(observed))
        XCTAssertEqual(defaults.data(forKey: "profiles_json_v1"), before)
        XCTAssertEqual(defaults.object(forKey: "active_profile_id") as? String, beforeActive)
    }
}
