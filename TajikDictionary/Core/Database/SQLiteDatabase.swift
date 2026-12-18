import Foundation
import SQLite3
#if DEBUG
import CryptoKit
#endif

enum SQLiteError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin read-only SQLite3 wrapper. Used inside `DictionaryRepository` actor.
final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db { sqlite3_close(db) }
            throw SQLiteError.openFailed(msg)
        }
        self.handle = db
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func query<T>(_ sql: String, bindings: [SQLiteValue] = [], map: (SQLiteRow) -> T) throws -> [T] {
        guard let handle else { return [] }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) != SQLITE_OK {
            throw SQLiteError.prepareFailed(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(stmt) }

        for (index, value) in bindings.enumerated() {
            let col = Int32(index + 1)
            switch value {
            case .text(let s):
                sqlite3_bind_text(stmt, col, s, -1, sqliteTransient)
            case .int64(let n):
                sqlite3_bind_int64(stmt, col, n)
            }
        }

        var rows: [T] = []
        let row = SQLiteRow(stmt: stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                rows.append(map(row))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(handle)))
            }
        }
        return rows
    }
}

enum SQLiteValue {
    case text(String)
    case int64(Int64)
}

struct SQLiteRow {
    fileprivate let stmt: OpaquePointer?

    func int64(_ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    func int(_ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    func string(_ index: Int32) -> String {
        stringOrNil(index) ?? ""
    }

    func intOrNil(_ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    func stringOrNil(_ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }
}

#if DEBUG
extension SQLiteDatabase {
    enum BundledWitnessError: Error, Equatable {
        case invalidExpectation, unsupportedRuntime, invalidBundledFile
        case readFailure, lengthMismatch, digestMismatch
    }

    struct BundledWitness {
        let database: SQLiteDatabase
        let sha256: String

        fileprivate init(database: SQLiteDatabase, sha256: String) {
            self.database = database
            self.sha256 = sha256
        }
    }

    /// Explicit staging only. Supply the digest and length from reviewed package evidence.
    static func openWitnessedBundledDictionary(expectedSHA256: String, expectedBytes: Int64) throws -> BundledWitness {
        guard (100...(64 * 1024 * 1024)).contains(expectedBytes),
              expectedSHA256.utf8.count == 64, expectedSHA256.utf8.allSatisfy({
                  (48...57).contains($0) || (97...102).contains($0)
              }) else { throw BundledWitnessError.invalidExpectation }

        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let bundle = Bundle.main
        guard let resource = bundle.url(forResource: "dictionary", withExtension: "sqlite"),
              let resources = bundle.resourceURL else { throw BundledWitnessError.invalidBundledFile }
        let root = resources.resolvingSymlinksInPath().standardizedFileURL
        let path = root.appendingPathComponent("dictionary.sqlite")
        let values = try resource.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard resource.resolvingSymlinksInPath().standardizedFileURL.path == path.path,
              values.isRegularFile == true, values.isSymbolicLink == false else {
            throw BundledWitnessError.invalidBundledFile
        }
        let fm = FileManager.default
        guard ["-wal", "-shm", "-journal"].allSatisfy({ suffix in
            let sidecar = path.path + suffix
            return !fm.fileExists(atPath: sidecar) &&
                (try? fm.destinationOfSymbolicLink(atPath: sidecar)) == nil
        }) else { throw BundledWitnessError.invalidBundledFile }

        let database = try SQLiteDatabase(path: path.path)
        try database.verifyOpenMainFile(expectedSHA256: expectedSHA256, expectedBytes: expectedBytes)
        return BundledWitness(database: database, sha256: expectedSHA256)
        #else
        throw BundledWitnessError.unsupportedRuntime
        #endif
    }

    /// The connection is still exclusively owned. Hash through its file object, not a reopened path.
    private func verifyOpenMainFile(expectedSHA256: String, expectedBytes: Int64) throws {
        guard let handle, sqlite3_db_readonly(handle, "main") == 1 else {
            throw BundledWitnessError.readFailure
        }
        var rawFile: UnsafeMutablePointer<sqlite3_file>?
        guard sqlite3_file_control(handle, "main", SQLITE_FCNTL_FILE_POINTER, &rawFile) == SQLITE_OK,
              let file = rawFile else { throw BundledWitnessError.readFailure }

        func fileSize() throws -> Int64 {
            var size: Int64 = 0
            guard let sizeOf = file.pointee.pMethods?.pointee.xFileSize,
                  sizeOf(file, &size) == SQLITE_OK else { throw BundledWitnessError.readFailure }
            return size
        }
        guard try fileSize() == expectedBytes else { throw BundledWitnessError.lengthMismatch }

        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var offset: Int64 = 0
        while offset < expectedBytes {
            let count = Int(min(Int64(buffer.count), expectedBytes - offset))
            guard let read = file.pointee.pMethods?.pointee.xRead else {
                throw BundledWitnessError.readFailure
            }
            let status = buffer.withUnsafeMutableBytes {
                read(file, $0.baseAddress, Int32(count), offset)
            }
            guard status == SQLITE_OK else { throw BundledWitnessError.readFailure }
            if offset == 0 {
                guard buffer.prefix(16).elementsEqual("SQLite format 3\u{0}".utf8),
                      buffer[18] == 1, buffer[19] == 1 else {
                    throw BundledWitnessError.invalidBundledFile
                }
            }
            buffer.withUnsafeBytes {
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: $0.baseAddress, count: count))
            }
            offset += Int64(count)
        }
        guard try fileSize() == expectedBytes else { throw BundledWitnessError.lengthMismatch }
        let actual = hash.finalize().map { String(format: "%02x", Int($0)) }.joined()
        guard actual == expectedSHA256 else { throw BundledWitnessError.digestMismatch }
    }
}
#endif
