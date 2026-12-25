import Dispatch
import Foundation
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import TajikDictionary

final class GrammarDecodedRootCacheTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0

        func increment() {
            lock.lock()
            stored += 1
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private static let payload = Data(#"{"course":{"title":"Synthetic course"},"units":[{"id":"fixture-unit"}]}"#.utf8)

    func testConcurrentColdMissLoadsOnlyOneImmutableRoot() {
        let cache = GrammarDecodedRootCache()
        let reads = Counter(), failures = Counter()
        let bytes = Self.payload
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            do {
                let root = try cache.load { reads.increment(); return bytes }
                let title = (root["course"] as? [String: Any])?["title"] as? String
                if title != "Synthetic course" { failures.increment() }
            } catch { failures.increment() }
        }
        XCTAssertEqual(reads.value, 1)
        XCTAssertEqual(failures.value, 0)
    }

    func testEvictionReloadsOneRootAndFailuresRemainRetriable() throws {
        let cache = GrammarDecodedRootCache()
        let reads = Counter()
        func valid() throws -> [String: Any] {
            try cache.load { reads.increment(); return Self.payload }
        }
        XCTAssertThrowsError(try cache.load { reads.increment(); return Data("[]".utf8) })
        XCTAssertEqual(reads.value, 1)
        let first = try valid()
        XCTAssertEqual((first["units"] as? [[String: Any]])?.first?["id"] as? String, "fixture-unit")
        _ = try valid()
        XCTAssertEqual(reads.value, 2)
        cache.evict()
        let second = try valid()
        XCTAssertEqual((second["course"] as? [String: Any])?["title"] as? String, "Synthetic course")
        _ = try valid()
        XCTAssertEqual(reads.value, 3)
    }

    func testEvictionDoesNotWaitForInFlightReadAndOldDecodeCannotRecache() throws {
        let cache = GrammarDecodedRootCache()
        let reads = Counter(), failures = Counter()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0), evicted = DispatchSemaphore(value: 0)
        let bytes = Self.payload

        DispatchQueue.global().async {
            defer { finished.signal() }
            do {
                let root = try cache.load {
                    reads.increment()
                    entered.signal()
                    guard release.wait(timeout: .now() + 10) == .success else {
                        throw NSError(domain: "FixtureTimeout", code: 1)
                    }
                    return bytes
                }
                if (root["course"] as? [String: Any])?["title"] as? String != "Synthetic course" {
                    failures.increment()
                }
            } catch { failures.increment() }
        }

        guard entered.wait(timeout: .now() + 3) == .success else {
            release.signal()
            XCTFail("Fixture decode did not start")
            return
        }
        DispatchQueue.global().async {
            cache.evict()
            evicted.signal()
        }
        let evictionWhileBlocked = evicted.wait(timeout: .now() + 3)
        release.signal()
        XCTAssertEqual(evictionWhileBlocked, .success,
                       "Memory warning must not wait for the file/decode lock")
        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(failures.value, 0)
        XCTAssertEqual(reads.value, 1)

        _ = try cache.load { reads.increment(); return bytes }
        _ = try cache.load { reads.increment(); return bytes }
        XCTAssertEqual(reads.value, 2, "Old in-flight decode cannot repopulate after eviction")
    }

    #if canImport(UIKit)
    func testRepositoryKeepsTypedContentAcrossWarningAndDoesNotRetainOwner() throws {
        let center = NotificationCenter()
        let fixture = Data(#"{"schema_version":1,"course":{"title":"Synthetic course"},"units":[{"id":"fixture-unit","level":"A1","title":"Unit","topics":[{"id":"fixture-topic","unit":"fixture-unit","level":"A1","title":"Topic","sections":{"meaning":"Fixture text"}}]}],"level_tests":{"A1":{"id":"test-a1","level":"A1"}}}"#.utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fixture.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        weak var weakRepository: GrammarRepository?
        do {
            let repository = GrammarRepository(courseURL: url, memoryWarningCenter: center)
            weakRepository = repository
            XCTAssertEqual(try repository.loadIndex().title, "Synthetic course")
            XCTAssertEqual(try repository.loadTopic(id: "fixture-topic")?.sections["meaning"], "Fixture text")
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            XCTAssertEqual(try repository.loadIndex().title, "Synthetic course")
            XCTAssertEqual(try repository.loadTopic(id: "fixture-topic")?.sections["meaning"], "Fixture text")
            XCTAssertEqual(try repository.loadLevelTest(level: "A1")?.id, "test-a1")
        }
        XCTAssertNil(weakRepository, "The observer must not retain the repository")
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }
    #endif
}
