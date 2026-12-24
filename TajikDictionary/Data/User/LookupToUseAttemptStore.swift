import CryptoKit
import Foundation

/// One immutable local file per owner, store incarnation, lesson and attempt.
/// Callers must supply a private profile directory. This does not admit editorial content.
final class LookupToUseAttemptStore: LookupToUsePersistencePort {
    private let directory: URL
    private let limit = 64 * 1024

    init(directory: URL) {
        self.directory = directory
    }

    private func url(_ owner: LookupToUseOwnerScope, _ key: LookupToUseLessonKey, day7: Bool) -> URL? {
        guard directory.isFileURL, owner.isValid, key.isValid else { return nil }
        let parts = [owner.ownerID, owner.storeIncarnation, key.direction, key.sense, key.lessonVersion, key.phraseID]
        // All components exclude NUL. Preserve exact UTF-8, including distinct Unicode spellings.
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\0").utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + (day7 ? ".day7" : ".first"))
    }

    private func read(_ owner: LookupToUseOwnerScope, _ key: LookupToUseLessonKey, day7: Bool) -> LookupToUseAttemptRecord? {
        guard let file = url(owner, key, day7: day7),
              let attributes = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, (1...limit).contains(size),
              let data = try? Data(contentsOf: file), data.count == size,
              let record = try? JSONDecoder().decode(LookupToUseAttemptRecord.self, from: data),
              record.scope.exactMatches(owner), record.lessonKey.exactEquals(key),
              record.isDay7Transfer == day7, !day7 || !record.hintsShownBeforeAttempt,
              !record.responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return record
    }

    func loadFirstAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord? {
        read(owner, lessonKey, day7: false)
    }

    func loadDay7Schedule(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseDay7Schedule? {
        // Derive the fixed schedule from the commit so the two can never diverge.
        loadFirstAttempt(owner: owner, lessonKey: lessonKey).map(LookupToUseDay7Schedule.make)
    }

    func loadDay7TransferAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord? {
        guard let due = loadDay7Schedule(owner: owner, lessonKey: lessonKey)?.dueAt,
              let record = read(owner, lessonKey, day7: true), record.submittedAt >= due else { return nil }
        return record
    }

    func persistFirstAttempt(_ record: LookupToUseAttemptRecord, day7Schedule: LookupToUseDay7Schedule) -> LookupToUsePersistAck {
        guard !record.isDay7Transfer, day7Schedule.matches(owner: record.scope, lessonKey: record.lessonKey),
              day7Schedule == .make(from: record) else { return .failed("invalid_first_attempt") }
        return commit(record)
    }

    func persistDay7TransferAttempt(_ record: LookupToUseAttemptRecord) -> LookupToUsePersistAck {
        guard record.isDay7Transfer, !record.hintsShownBeforeAttempt,
              let due = loadDay7Schedule(owner: record.scope, lessonKey: record.lessonKey)?.dueAt,
              record.submittedAt >= due else { return .failed("invalid_transfer") }
        return commit(record)
    }

    private func commit(_ record: LookupToUseAttemptRecord) -> LookupToUsePersistAck {
        guard let file = url(record.scope, record.lessonKey, day7: record.isDay7Transfer),
              !record.responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = try? JSONEncoder().encode(record), data.count <= limit else { return .failed("invalid_attempt") }
        let pending = directory.appendingPathComponent(UUID().uuidString + ".pending")
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: pending, options: [.withoutOverwriting, .completeFileProtection])
            defer { try? manager.removeItem(at: pending) }
            // Publish a complete record atomically without replacing a concurrent winner or corrupt evidence.
            try manager.linkItem(at: pending, to: file)
        } catch {
            if let previous = read(record.scope, record.lessonKey, day7: record.isDay7Transfer) {
                return .alreadyRecorded(previous)
            }
            return .unconfirmed
        }
        return read(record.scope, record.lessonKey, day7: record.isDay7Transfer) == record ? .confirmed : .unconfirmed
    }
}
