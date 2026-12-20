import Foundation

/// Only the latest request may leave Loading, and results never cross topic IDs.
struct GrammarLessonLoad<Value> {
    struct Mount: Equatable {
        fileprivate let identity: UUID
    }

    struct Request: Equatable {
        let topicID: String
        fileprivate let mount: Mount
        fileprivate let identity: UUID
    }

    enum Outcome {
        case loading
        case loaded(Value)
        case unavailable
    }

    private(set) var mount: Mount?
    private var current: Request?
    private var result: Outcome = .loading

    @discardableResult
    mutating func activate() -> Mount {
        let next = Mount(identity: UUID())
        mount = next
        current = nil
        result = .loading
        return next
    }

    func isMounted(_ expected: Mount?) -> Bool {
        guard let expected else { return false }
        return mount == expected
    }

    @discardableResult
    mutating func revoke(_ expected: Mount?) -> Bool {
        guard isMounted(expected) else { return false }
        mount = nil
        current = nil
        result = .loading
        return true
    }

    mutating func begin(topicID: String, mount expected: Mount?) -> Request? {
        guard let expected, isMounted(expected), current?.topicID != topicID else { return nil }
        let next = Request(topicID: topicID, mount: expected, identity: UUID())
        current = next
        result = .loading
        return next
    }

    func outcome(for topicID: String) -> Outcome {
        guard let current, current.topicID == topicID, isMounted(current.mount) else { return .loading }
        return result
    }

    func failedRequest(for topicID: String, mount expected: Mount?) -> Request? {
        guard isMounted(expected), let current, current.mount == expected,
              current.topicID == topicID, case .unavailable = result else { return nil }
        return current
    }

    /// Consume exactly the displayed failure before starting a fresh request.
    mutating func prepareRetry(for request: Request, topicID: String, mount expected: Mount?) -> Bool {
        guard let failed = failedRequest(for: topicID, mount: expected), failed == request else { return false }
        current = nil
        result = .loading
        return true
    }

    @discardableResult
    mutating func finish(_ request: Request, value: Value?, isCancelled: Bool) -> Bool {
        guard !isCancelled, isMounted(request.mount), current == request,
              case .loading = result else { return false }
        if let value {
            result = .loaded(value)
        } else {
            result = .unavailable
        }
        return true
    }
}
