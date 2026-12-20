import Foundation
import HarperBridgeFFI

public struct HarperIssue: Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let snippet: String
    public let suggestion: String
    public let explanation: String
    public let topicId: String
    public let start: Int
    public let end: Int

    enum CodingKeys: String, CodingKey {
        case id, kind, snippet, suggestion, explanation, start, end
        case topicId = "topic_id"
    }
}

/// Runs all offline Harper checks on a single lazy OS thread so:
/// - the main thread never blocks on cold dictionary load (especially on older phones), and
/// - Rust's thread_local LintGroup is allocated only once in RAM.
private final class SingleThreadRunner: @unchecked Sendable {
    static let shared = SingleThreadRunner()

    private let condition = NSCondition()
    private var queue: [@Sendable () -> Void] = []
    private var started = false

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        condition.lock()
        if !started {
            started = true
            let thread = Thread { [weak self] in
                self?.loop()
            }
            thread.name = "jahon-harper-grammar"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        queue.append(work)
        condition.signal()
        condition.unlock()
    }

    private func loop() {
        while true {
            condition.lock()
            while queue.isEmpty {
                condition.wait()
            }
            let job = queue.removeFirst()
            condition.unlock()
            job()
        }
    }
}

public enum HarperGrammarChecker {
    public static func check(_ text: String) -> [HarperIssue] {
        guard !text.isEmpty else { return [] }
        return text.withCString { cStr in
            guard let rawPtr = harper_check_english(cStr) else { return [] }
            defer { harper_free_string(rawPtr) }
            let json = String(cString: rawPtr)
            guard let data = json.data(using: .utf8) else { return [] }
            return (try? JSONDecoder().decode([HarperIssue].self, from: data)) ?? []
        }
    }

    public static func runOnGrammarThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            SingleThreadRunner.shared.enqueue {
                continuation.resume(returning: work())
            }
        }
    }

    public static func checkAsync(_ text: String) async -> [HarperIssue] {
        await runOnGrammarThread {
            check(text)
        }
    }
}
