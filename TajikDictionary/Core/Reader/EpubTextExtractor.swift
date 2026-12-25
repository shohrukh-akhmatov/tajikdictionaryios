import zlib
import Darwin
import Foundation
import PDFKit

enum ReaderDocumentError: Error, LocalizedError {
    case drmProtected
    case invalidFormat
    case cannotReadFile
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .drmProtected:
            return "This document is DRM-protected and cannot be read."
        case .invalidFormat:
            return "This document format is invalid or not supported."
        case .cannotReadFile:
            return "Cannot read the file."
        case .tooLarge:
            return "This document is too large to read completely."
        }
    }
}

/// Offline extractor for TXT/MD, PDFKit, and bounded classic ZIP/EPUB.
/// A successful result is the supported document's text, never a silent prefix.
enum DocumentTextExtractor {
    private static let maxTextSourceBytes = 4 * 1024 * 1024
    private static let maxArchiveSourceBytes = 32 * 1024 * 1024
    private static let maxEpubFileBytes = 2 * 1024 * 1024
    private static let maxExpandedArchiveBytes = 128 * 1024 * 1024
    private static let maxEntries = 4096
    private static let maxPDFPages = 4096
    private static let maxNameBytes = 4096
    // Match Android's String length domain without returning a split surrogate.
    private static let maxExtractedChars = 500_000

    static func extractText(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            let data = try readBounded(from: url, maxBytes: maxArchiveSourceBytes)
            guard let pdf = PDFDocument(data: data) else { throw ReaderDocumentError.cannotReadFile }
            if pdf.isEncrypted && pdf.isLocked { throw ReaderDocumentError.drmProtected }
            let pageCount = pdf.pageCount
            try validatePDFPageCount(pageCount)
            var parts: [String] = []
            var units = 0
            for i in 0..<pageCount {
                guard let page = pdf.page(at: i), let text = page.string else {
                    throw ReaderDocumentError.cannotReadFile
                }
                try appendWhole(text, separatorUnits: 1, to: &parts, units: &units)
            }
            let final = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !final.isEmpty else { throw ReaderDocumentError.cannotReadFile }
            return final
        } else if ext == "epub" {
            return try extractEpubText(from: url)
        } else {
            let data = try readBounded(from: url, maxBytes: maxTextSourceBytes)
            guard let string = String(data: data, encoding: .utf8), !string.utf8.contains(0),
                  !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReaderDocumentError.cannotReadFile
            }
            guard string.utf16.count <= maxExtractedChars else { throw ReaderDocumentError.tooLarge }
            return string
        }
    }

    /// Text length alone doesn't bound native extraction of blank PDF pages.
    /// Refuse an oversized page count before asking PDFKit for any page text.
    static func validatePDFPageCount(_ count: Int) throws {
        guard count > 0 else { throw ReaderDocumentError.cannotReadFile }
        guard count <= maxPDFPages else { throw ReaderDocumentError.tooLarge }
    }

    /// Read only a local regular file through the same descriptor. A pre-read size
    /// check is not a memory cap: enforce max+1 during the actual stream too.
    private static func readBounded(from url: URL, maxBytes: Int) throws -> Data {
        guard url.isFileURL else { throw ReaderDocumentError.cannotReadFile }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { throw ReaderDocumentError.cannotReadFile }
        defer { _ = Darwin.close(fd) }
        var first = stat()
        guard Darwin.fstat(fd, &first) == 0,
              first.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), first.st_size >= 0 else {
            throw ReaderDocumentError.cannotReadFile
        }
        guard first.st_size <= Int64(maxBytes) else { throw ReaderDocumentError.tooLarge }
        var data = Data()
        data.reserveCapacity(Int(first.st_size))
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let amount = min(chunk.count, maxBytes - data.count + 1)
            let read = chunk.withUnsafeMutableBytes { buffer in
                Darwin.read(fd, buffer.baseAddress, amount)
            }
            if read < 0 {
                if errno == EINTR { continue }
                throw ReaderDocumentError.cannotReadFile
            }
            if read == 0 { break }
            guard read <= maxBytes - data.count else { throw ReaderDocumentError.tooLarge }
            data.append(contentsOf: chunk.prefix(read))
        }
        var last = stat()
        guard Darwin.fstat(fd, &last) == 0, last.st_dev == first.st_dev, last.st_ino == first.st_ino,
              last.st_size == first.st_size, last.st_size == Int64(data.count),
              last.st_mtimespec.tv_sec == first.st_mtimespec.tv_sec,
              last.st_mtimespec.tv_nsec == first.st_mtimespec.tv_nsec,
              last.st_ctimespec.tv_sec == first.st_ctimespec.tv_sec,
              last.st_ctimespec.tv_nsec == first.st_ctimespec.tv_nsec else {
            throw ReaderDocumentError.cannotReadFile
        }
        return data
    }

    private static func appendWhole(
        _ text: String, separatorUnits: Int, to parts: inout [String], units: inout Int
    ) throws {
        let separator = parts.isEmpty ? 0 : separatorUnits
        let count = text.utf16.count
        guard separator <= maxExtractedChars - units,
              count <= maxExtractedChars - units - separator else { throw ReaderDocumentError.tooLarge }
        units += separator + count
        parts.append(text)
    }

    // MARK: - Classic ZIP (single disk, stored/deflate, no ZIP64)

    private struct CentralEntry {
        let path: String
        let rawName: Data
        let isDirectory: Bool
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    private struct ZipEntry {
        let central: CentralEntry
        let payload: Range<Int>
    }

    private static func extractEpubText(from url: URL) throws -> String {
        let zipData = try readBounded(from: url, maxBytes: maxArchiveSourceBytes)
        let entries = try parseZip(data: zipData)
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.central.path, $0) })
        if entries.contains(where: { $0.central.path.lowercased() == "meta-inf/encryption.xml" }) {
            throw ReaderDocumentError.drmProtected
        }

        var verified = Set<String>()
        func textEntry(_ path: String) throws -> Data {
            guard let entry = byPath[path], !entry.central.isDirectory,
                  !verified.contains(path) else { throw ReaderDocumentError.invalidFormat }
            let data = try processEntry(entry, from: zipData, retain: true)
            verified.insert(path)
            return data
        }

        let opfPath: String
        if byPath["META-INF/container.xml"] != nil {
            let data = try textEntry("META-INF/container.xml")
            let root = try OpfContainerParser.parseRootfilePath(data: data)
            opfPath = try normalizeZipPath(baseDir: "", relative: root)
        } else {
            // Legacy fallback only for a genuinely absent container, never for
            // malformed XML or a missing referenced package.
            let packages = entries.filter { !$0.central.isDirectory && $0.central.path.lowercased().hasSuffix(".opf") }
            guard packages.count == 1 else { throw ReaderDocumentError.invalidFormat }
            opfPath = packages[0].central.path
        }

        let opfData = try textEntry(opfPath)
        let opfDir = opfPath.split(separator: "/").dropLast().joined(separator: "/")
        let spineHrefs = try OpfPackageParser.parseSpineHrefs(data: opfData, maxItems: maxEntries)
        var chapterPaths = try spineHrefs.map { try normalizeZipPath(baseDir: opfDir, relative: $0) }
        if chapterPaths.isEmpty {
            // Preserve the existing HTML fallback for a syntactically valid
            // package with no spine references. Bad or dangling references fail.
            chapterPaths = entries.filter { !$0.central.isDirectory && isHtml($0.central.path) }
                .map { $0.central.path }.sorted()
        }
        guard !chapterPaths.isEmpty, chapterPaths.count <= maxEntries else { throw ReaderDocumentError.invalidFormat }

        var plainCache: [String: String] = [:]
        var parts: [String] = []
        var units = 0
        for path in chapterPaths {
            let plain: String
            if let existing = plainCache[path] {
                plain = existing
            } else {
                let raw = try textEntry(path)
                guard let html = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else {
                    throw ReaderDocumentError.invalidFormat
                }
                plain = try stripHtml(html)
                plainCache[path] = plain
            }
            if !plain.isEmpty { try appendWhole(plain, separatorUnits: 2, to: &parts, units: &units) }
        }

        // Validate every remaining entry, including binary/image entries, by
        // streaming exact size/CRC without retaining their expanded payload.
        for entry in entries where !verified.contains(entry.central.path) {
            _ = try processEntry(entry, from: zipData, retain: false)
        }
        let final = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !final.isEmpty else { throw ReaderDocumentError.invalidFormat }
        return final
    }

    private static func isHtml(_ path: String) -> Bool {
        let low = path.lowercased()
        return low.hasSuffix(".xhtml") || low.hasSuffix(".html") || low.hasSuffix(".htm")
    }

    /// Archive names are not URI-decoded. Normalize once, reject root escape,
    /// absolute/scheme paths and ambiguous normalized aliases.
    private static func canonicalPath(_ raw: String) throws -> String {
        let slashed = raw.replacingOccurrences(of: "\\", with: "/")
        guard !slashed.isEmpty, !slashed.hasPrefix("/"),
              !slashed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw ReaderDocumentError.invalidFormat
        }
        var stack: [Substring] = []
        for comp in slashed.split(separator: "/") {
            if comp == "." { continue }
            if comp == ".." {
                guard !stack.isEmpty else { throw ReaderDocumentError.invalidFormat }
                stack.removeLast()
            } else {
                if stack.isEmpty && comp.contains(":") { throw ReaderDocumentError.invalidFormat }
                stack.append(comp)
            }
        }
        guard !stack.isEmpty else { throw ReaderDocumentError.invalidFormat }
        return stack.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    private static func normalizeZipPath(baseDir: String, relative: String) throws -> String {
        let stripped = relative.components(separatedBy: "#")[0]
        guard !stripped.contains("?"), let decoded = stripped.removingPercentEncoding else {
            throw ReaderDocumentError.invalidFormat
        }
        let slashed = decoded.replacingOccurrences(of: "\\", with: "/")
        guard !slashed.isEmpty, !slashed.hasPrefix("/"), !slashed.contains("?"),
              !(slashed.split(separator: "/").first?.contains(":") ?? false) else {
            throw ReaderDocumentError.invalidFormat
        }
        return try canonicalPath(baseDir.isEmpty ? slashed : "\(baseDir)/\(slashed)")
    }

    /// Offset arithmetic always uses a checked upper bound before indexing Data.
    private static func checkedEnd(_ start: Int, _ length: Int, limit: Int) throws -> Int {
        guard start >= 0, length >= 0, start <= limit, length <= limit - start else {
            throw ReaderDocumentError.invalidFormat
        }
        return start + length
    }

    // Called only after the enclosing fixed header/field range has been checked.
    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func validateExtra(_ data: Data, start: Int, end: Int) throws {
        var cursor = start
        while cursor < end {
            let fields = try checkedEnd(cursor, 4, limit: end)
            let tag = readUInt16LE(data, at: cursor)
            let size = Int(readUInt16LE(data, at: cursor + 2))
            // No ZIP64: classic sizes/offsets are the only authority here.
            guard tag != 0x0001 else { throw ReaderDocumentError.invalidFormat }
            cursor = try checkedEnd(fields, size, limit: end)
        }
    }

    private static func parseZip(data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw ReaderDocumentError.invalidFormat }
        let searchStart = max(0, data.count - 65_557)
        var directoryEnd: Int?
        var i = data.count - 22
        while i >= searchStart {
            if readUInt32LE(data, at: i) == 0x06054b50,
               Int(readUInt16LE(data, at: i + 20)) == data.count - i - 22 {
                guard directoryEnd == nil else { throw ReaderDocumentError.invalidFormat }
                directoryEnd = i
            }
            i -= 1
        }
        guard let eocd = directoryEnd else { throw ReaderDocumentError.invalidFormat }
        let disk = readUInt16LE(data, at: eocd + 4)
        let cdDisk = readUInt16LE(data, at: eocd + 6)
        let diskEntries = readUInt16LE(data, at: eocd + 8)
        let totalEntries = readUInt16LE(data, at: eocd + 10)
        let directorySize = readUInt32LE(data, at: eocd + 12)
        let directoryOffset = readUInt32LE(data, at: eocd + 16)
        guard disk == 0, cdDisk == 0, diskEntries == totalEntries, totalEntries != 0,
              totalEntries != UInt16.max, directorySize != UInt32.max, directoryOffset != UInt32.max else {
            throw ReaderDocumentError.invalidFormat
        }
        guard Int(totalEntries) <= maxEntries else { throw ReaderDocumentError.tooLarge }
        let cdStart = Int(directoryOffset)
        guard try checkedEnd(cdStart, Int(directorySize), limit: eocd) == eocd else {
            throw ReaderDocumentError.invalidFormat
        }

        var cursor = cdStart
        var entries: [CentralEntry] = []
        entries.reserveCapacity(Int(totalEntries))
        var normalized = Set<String>()
        var expanded = 0
        for _ in 0..<totalEntries {
            let fields = try checkedEnd(cursor, 46, limit: eocd)
            guard readUInt32LE(data, at: cursor) == 0x02014b50 else {
                throw ReaderDocumentError.invalidFormat
            }
            let flags = readUInt16LE(data, at: cursor + 8)
            let method = readUInt16LE(data, at: cursor + 10)
            if flags & 0x2041 != 0 { throw ReaderDocumentError.drmProtected }
            guard flags & ~UInt16(0x080e) == 0, method == 0 || method == 8,
                  method != 0 || flags & 0x0006 == 0,
                  readUInt16LE(data, at: cursor + 34) == 0 else {
                throw ReaderDocumentError.invalidFormat
            }
            let crc = readUInt32LE(data, at: cursor + 16)
            let compressed = readUInt32LE(data, at: cursor + 20)
            let uncompressed = readUInt32LE(data, at: cursor + 24)
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let localOffset = readUInt32LE(data, at: cursor + 42)
            guard compressed != UInt32.max, uncompressed != UInt32.max, localOffset != UInt32.max,
                  nameLen > 0, method != 0 || compressed == uncompressed else {
                throw ReaderDocumentError.invalidFormat
            }
            guard nameLen <= maxNameBytes, Int(uncompressed) <= maxExpandedArchiveBytes - expanded else {
                throw ReaderDocumentError.tooLarge
            }
            expanded += Int(uncompressed)
            let nameEnd = try checkedEnd(fields, nameLen, limit: eocd)
            let extraEnd = try checkedEnd(nameEnd, extraLen, limit: eocd)
            let entryEnd = try checkedEnd(extraEnd, commentLen, limit: eocd)
            try validateExtra(data, start: nameEnd, end: extraEnd)
            let rawName = data.subdata(in: fields..<nameEnd)
            guard let name = String(data: rawName, encoding: .utf8), Data(name.utf8) == rawName else {
                throw ReaderDocumentError.invalidFormat
            }
            let path = try canonicalPath(name)
            let directory = name.hasSuffix("/") || name.hasSuffix("\\")
            guard normalized.insert(path.lowercased()).inserted, !directory || uncompressed == 0 else {
                throw ReaderDocumentError.invalidFormat
            }
            entries.append(CentralEntry(path: path, rawName: rawName, isDirectory: directory, flags: flags,
                method: method, crc: crc, compressedSize: Int(compressed), uncompressedSize: Int(uncompressed),
                localOffset: Int(localOffset)))
            cursor = entryEnd
        }
        guard cursor == eocd else { throw ReaderDocumentError.invalidFormat }

        // Bind every central entry to exactly one complete local record, in
        // sorted physical order. No overlaps, unexplained gaps or prefixes.
        let sorted = entries.sorted { $0.localOffset < $1.localOffset }
        guard sorted.first?.localOffset == 0 else { throw ReaderDocumentError.invalidFormat }
        var records: [ZipEntry] = []
        records.reserveCapacity(sorted.count)
        for index in sorted.indices {
            let boundary = index + 1 < sorted.count ? sorted[index + 1].localOffset : cdStart
            guard boundary <= cdStart else { throw ReaderDocumentError.invalidFormat }
            records.append(try bindLocal(sorted[index], data: data, limit: boundary))
        }
        return records
    }

    private static func bindLocal(_ entry: CentralEntry, data: Data, limit: Int) throws -> ZipEntry {
        let start = entry.localOffset
        let fields = try checkedEnd(start, 30, limit: limit)
        guard readUInt32LE(data, at: start) == 0x04034b50,
              readUInt16LE(data, at: start + 6) == entry.flags,
              readUInt16LE(data, at: start + 8) == entry.method else {
            throw ReaderDocumentError.invalidFormat
        }
        let localCRC = readUInt32LE(data, at: start + 14)
        let localCompressed = readUInt32LE(data, at: start + 18)
        let localExpanded = readUInt32LE(data, at: start + 22)
        let nameLen = Int(readUInt16LE(data, at: start + 26))
        let extraLen = Int(readUInt16LE(data, at: start + 28))
        let nameEnd = try checkedEnd(fields, nameLen, limit: limit)
        guard nameLen == entry.rawName.count, data.subdata(in: fields..<nameEnd) == entry.rawName else {
            throw ReaderDocumentError.invalidFormat
        }
        let payloadStart = try checkedEnd(nameEnd, extraLen, limit: limit)
        try validateExtra(data, start: nameEnd, end: payloadStart)
        let payloadEnd = try checkedEnd(payloadStart, entry.compressedSize, limit: limit)
        let compressed = UInt32(entry.compressedSize)
        let expanded = UInt32(entry.uncompressedSize)
        if entry.flags & 0x0008 == 0 {
            guard localCRC == entry.crc, localCompressed == compressed, localExpanded == expanded,
                  payloadEnd == limit else { throw ReaderDocumentError.invalidFormat }
        } else {
            // Some valid descriptor writers prepopulate local values; any
            // nonzero value must match the central directory exactly.
            guard localCRC == 0 || localCRC == entry.crc,
                  localCompressed == 0 || localCompressed == compressed,
                  localExpanded == 0 || localExpanded == expanded else {
                throw ReaderDocumentError.invalidFormat
            }
            let descriptorLength = limit - payloadEnd
            let fieldsOffset: Int
            if descriptorLength == 16 {
                guard readUInt32LE(data, at: payloadEnd) == 0x08074b50 else {
                    throw ReaderDocumentError.invalidFormat
                }
                fieldsOffset = payloadEnd + 4
            } else if descriptorLength == 12 {
                fieldsOffset = payloadEnd
            } else {
                throw ReaderDocumentError.invalidFormat
            }
            guard readUInt32LE(data, at: fieldsOffset) == entry.crc,
                  readUInt32LE(data, at: fieldsOffset + 4) == compressed,
                  readUInt32LE(data, at: fieldsOffset + 8) == expanded else {
                throw ReaderDocumentError.invalidFormat
            }
        }
        return ZipEntry(central: entry, payload: payloadStart..<payloadEnd)
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xedb88320 : value >> 1 }
        return value
    }

    private struct CRC32 {
        private var state: UInt32 = 0xffffffff
        mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
            for byte in bytes {
                state = (state >> 8) ^ DocumentTextExtractor.crcTable[Int((state ^ UInt32(byte)) & 0xff)]
            }
        }
        var result: UInt32 { state ^ 0xffffffff }
    }

    /// Validate the exact compressed stream and CRC even if its payload is not
    /// retained. Use raw zlib inflate so trailing bytes remain visible in avail_in.
    /// Compression.framework can read ahead beyond the end of the stream.
    private static func processEntry(_ entry: ZipEntry, from zip: Data, retain: Bool) throws -> Data {
        let expected = entry.central.uncompressedSize
        if retain && expected > maxEpubFileBytes { throw ReaderDocumentError.tooLarge }
        var crc = CRC32()
        if entry.central.method == 0 {
            guard entry.payload.count == expected else { throw ReaderDocumentError.invalidFormat }
            try zip.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    throw ReaderDocumentError.invalidFormat
                }
                crc.update(UnsafeBufferPointer(start: base.advanced(by: entry.payload.lowerBound), count: expected))
            }
            guard crc.result == entry.central.crc else { throw ReaderDocumentError.invalidFormat }
            return retain ? zip.subdata(in: entry.payload) : Data()
        }

        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ReaderDocumentError.invalidFormat
        }
        defer { inflateEnd(&stream) }
        var output = Data()
        if retain { output.reserveCapacity(expected) }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var total = 0
        try zip.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            guard let base = source.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw ReaderDocumentError.invalidFormat
            }
            stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: entry.payload.lowerBound))
            stream.avail_in = uInt(entry.payload.count)
            while true {
                let before = stream.avail_in
                let capacity = min(buffer.count, expected - total + 1)
                let status = buffer.withUnsafeMutableBufferPointer { destination in
                    stream.next_out = destination.baseAddress
                    stream.avail_out = uInt(capacity)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let count = capacity - Int(stream.avail_out)
                guard count <= expected - total else { throw ReaderDocumentError.invalidFormat }
                total += count
                buffer.withUnsafeBufferPointer { raw in
                    crc.update(UnsafeBufferPointer(start: raw.baseAddress, count: count))
                }
                if retain { output.append(contentsOf: buffer.prefix(count)) }
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0, total == expected else { throw ReaderDocumentError.invalidFormat }
                    break
                }
                guard status == Z_OK, count > 0 || stream.avail_in < before else {
                    throw ReaderDocumentError.invalidFormat
                }
            }
        }
        guard crc.result == entry.central.crc else { throw ReaderDocumentError.invalidFormat }
        return output
    }

    // MARK: - Bounded linear HTML text extraction (no web view or entity resolver)

    static func stripHtml(_ html: String) throws -> String {
        let input = Array(html.utf8)
        var plain: [UInt8] = []
        plain.reserveCapacity(input.count)
        var i = 0
        func lower(_ b: UInt8) -> UInt8 { (65...90).contains(b) ? b + 32 : b }
        func letter(_ b: UInt8) -> Bool { (97...122).contains(lower(b)) }
        func space(_ b: UInt8) -> Bool { b == 32 || (9...13).contains(b) }
        func starts(_ literal: [UInt8], at index: Int, insensitive: Bool = false) -> Bool {
            guard literal.count <= input.count - index else { return false }
            for j in literal.indices {
                if (insensitive ? lower(input[index + j]) : input[index + j]) != literal[j] { return false }
            }
            return true
        }
        func endOfTag(_ start: Int) throws -> Int {
            var quote: UInt8?
            var cursor = start
            while cursor < input.count {
                let byte = input[cursor]
                if let current = quote {
                    if byte == current { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 62 {
                    return cursor
                } else if byte == 60 {
                    throw ReaderDocumentError.invalidFormat
                }
                cursor += 1
            }
            throw ReaderDocumentError.invalidFormat
        }
        // Match the Android supported names, with exactly one decoding pass.
        // CDATA is appended literally below; neither decoded output nor text
        // from a different markup segment is scanned as a second reference.
        let namedReferences: [String: String] = [
            "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"",
            "apos": "'", "mdash": "—", "ndash": "–", "hellip": "...", "laquo": "«", "raquo": "»"
        ]
        func digit(_ byte: UInt8, radix: UInt32) -> UInt32? {
            let value: UInt32
            if (48...57).contains(byte) { value = UInt32(byte - 48) }
            else if (97...102).contains(lower(byte)) { value = UInt32(lower(byte) - 97) + 10 }
            else { return nil }
            return value < radix ? value : nil
        }
        func reference(at start: Int) throws -> (end: Int, replacement: String)? {
            let first = start + 1
            guard first < input.count else { return nil }
            if input[first] == 35 { // #
                var cursor = first + 1
                var radix: UInt32 = 10
                if cursor < input.count && lower(input[cursor]) == 120 { // x or X
                    radix = 16
                    cursor += 1
                }
                let digitsStart = cursor
                var value: UInt32 = 0
                var overflow = false
                while cursor < input.count, let next = digit(input[cursor], radix: radix) {
                    // Continue recognizing the syntax after overflow; only a
                    // complete numeric reference is an invalid scalar.
                    if value > (0x10ffff - next) / radix { overflow = true }
                    else if !overflow { value = value * radix + next }
                    cursor += 1
                }
                guard cursor > digitsStart, cursor < input.count, input[cursor] == 59 else { return nil }
                guard !overflow, value != 0, let scalar = UnicodeScalar(value) else {
                    throw ReaderDocumentError.invalidFormat
                }
                return (cursor + 1, String(scalar))
            }

            // Long/unknown names remain literal. No temporary allocation is
            // needed beyond the longest supported name ("hellip").
            var end = first
            while end < input.count, end - first < 6, letter(input[end]) { end += 1 }
            guard end > first, end < input.count, input[end] == 59,
                  let replacement = namedReferences[String(decoding: input[first..<end], as: UTF8.self)] else { return nil }
            return (end + 1, replacement)
        }

        let blockEnds: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr"]
        let comment = Array("<!--".utf8)
        let commentEnd = Array("-->".utf8)
        let cdata = Array("<![CDATA[".utf8)
        let cdataEnd = Array("]]>".utf8)
        while i < input.count {
            if input[i] == 38, let decoded = try reference(at: i) { // &
                plain.append(contentsOf: decoded.replacement.utf8)
                i = decoded.end
                continue
            }
            guard input[i] == 60, i + 1 < input.count else {
                plain.append(input[i]); i += 1; continue
            }
            if starts(comment, at: i) {
                var cursor = i + comment.count
                while cursor < input.count && !starts(commentEnd, at: cursor) { cursor += 1 }
                guard cursor < input.count else { throw ReaderDocumentError.invalidFormat }
                i = cursor + commentEnd.count
                plain.append(32)
                continue
            }
            if starts(cdata, at: i) {
                let begin = i + cdata.count
                var cursor = begin
                while cursor < input.count && !starts(cdataEnd, at: cursor) { cursor += 1 }
                guard cursor < input.count else { throw ReaderDocumentError.invalidFormat }
                plain.append(contentsOf: input[begin..<cursor])
                i = cursor + cdataEnd.count
                continue
            }
            var nameStart = i + 1
            let closing = input[nameStart] == 47
            if closing { nameStart += 1 }
            let declaration = input[i + 1] == 33 || input[i + 1] == 63
            guard declaration || (nameStart < input.count && letter(input[nameStart])) else {
                plain.append(input[i]); i += 1; continue
            }
            let end = try endOfTag(i + 1)
            if declaration {
                plain.append(32); i = end + 1; continue
            }
            var nameEnd = nameStart
            while nameEnd < end && (letter(input[nameEnd]) || (48...57).contains(input[nameEnd]) ||
                input[nameEnd] == 45 || input[nameEnd] == 58) { nameEnd += 1 }
            let name = String(decoding: input[nameStart..<nameEnd].map(lower), as: UTF8.self)
            var tail = end
            while tail > nameEnd && space(input[tail - 1]) { tail -= 1 }
            let selfClosing = tail > nameEnd && input[tail - 1] == 47

            if !closing && !selfClosing && (name == "script" || name == "style") {
                let stop = Array(("</" + name).utf8)
                var cursor = end + 1
                var found: Int?
                while cursor < input.count {
                    if starts(stop, at: cursor, insensitive: true) {
                        let after = cursor + stop.count
                        if after < input.count && (input[after] == 62 || space(input[after])) {
                            found = try endOfTag(after)
                            break
                        }
                    }
                    cursor += 1
                }
                guard let found else { throw ReaderDocumentError.invalidFormat }
                i = found + 1
                plain.append(32)
                continue
            }
            plain.append(name == "br" || (closing && blockEnds.contains(name)) ? 10 : 32)
            i = end + 1
        }

        guard !plain.contains(0), var text = String(bytes: plain, encoding: .utf8) else {
            throw ReaderDocumentError.invalidFormat
        }
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private let maxEpubXMLDepth = 128

/// Bounded OPF/container metadata. EPUB XML uses UTF-8 (or UTF-16 XML encoding);
/// lexically reject DTD/entity declarations before Foundation parses any bytes.
private func safeMetadataParser(data: Data, delegate: XMLParserDelegate) throws -> XMLParser {
    let prefix = Array(data.prefix(4))
    let encoding: String.Encoding
    if prefix.starts(with: [0xff, 0xfe, 0x00, 0x00]) || prefix.starts(with: [0x00, 0x00, 0xfe, 0xff]) {
        throw ReaderDocumentError.invalidFormat
    } else if prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0x3c, 0, 0x3f, 0]) {
        encoding = .utf16LittleEndian
    } else if prefix.starts(with: [0xfe, 0xff]) || prefix.starts(with: [0, 0x3c, 0, 0x3f]) {
        encoding = .utf16BigEndian
    } else {
        encoding = .utf8
    }
    guard let text = String(data: data, encoding: encoding),
          !text.unicodeScalars.contains(where: { $0.value == 0 }),
          text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
          text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else {
        throw ReaderDocumentError.invalidFormat
    }
    // Reject conflicting declared encodings; the original bytes (not modified
    // XML) are still parsed below. No arbitrary transcoding or external DTD.
    let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
    if trimmed.hasPrefix("<?xml"), let end = trimmed.range(of: "?>") {
        let declaration = String(trimmed[..<end.upperBound])
        guard declaration.utf16.count <= 1024 else { throw ReaderDocumentError.invalidFormat }
        let regex = try NSRegularExpression(pattern: #"(?i)\bencoding\s*=\s*(['"])([^'"]+)\1"#)
        if let match = regex.firstMatch(in: declaration, range: NSRange(declaration.startIndex..., in: declaration)),
           let labelRange = Range(match.range(at: 2), in: declaration) {
            let label = declaration[labelRange].lowercased()
            let allowed = encoding == .utf8 ? ["utf-8", "utf8"] :
                (encoding == .utf16LittleEndian ? ["utf-16", "utf-16le"] : ["utf-16", "utf-16be"])
            guard allowed.contains(label) else { throw ReaderDocumentError.invalidFormat }
        }
    }
    let parser = XMLParser(data: data)
    parser.delegate = delegate
    parser.shouldProcessNamespaces = true
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    guard parser.parse(), parser.parserError == nil else { throw ReaderDocumentError.invalidFormat }
    return parser
}

private final class OpfContainerParser: NSObject, XMLParserDelegate {
    private var rootPath: String?
    private var depth = 0
    private var rootNamespace: String?
    private var rootfilesDepth: Int?
    private var sawRootfiles = false
    private var invalid = false

    static func parseRootfilePath(data: Data) throws -> String {
        let delegate = OpfContainerParser()
        _ = try safeMetadataParser(data: data, delegate: delegate)
        guard !delegate.invalid, delegate.rootNamespace != nil, let path = delegate.rootPath, !path.isEmpty else {
            throw ReaderDocumentError.invalidFormat
        }
        return path
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        depth += 1
        guard depth <= maxEpubXMLDepth else { invalid = true; parser.abortParsing(); return }
        let name = elementName.lowercased()
        let namespace = namespaceURI ?? ""
        if depth == 1 {
            guard name == "container",
                namespace == "" || namespace == "urn:oasis:names:tc:opendocument:xmlns:container" else {
                invalid = true; parser.abortParsing(); return
            }
            rootNamespace = namespace
            return
        }
        guard namespace == rootNamespace else { return }
        if name == "container" { invalid = true; parser.abortParsing(); return }
        if name == "rootfiles" {
            guard depth == 2, !sawRootfiles else { invalid = true; parser.abortParsing(); return }
            sawRootfiles = true
            rootfilesDepth = depth
        } else if name == "rootfile" {
            guard rootfilesDepth.map({ depth == $0 + 1 }) == true,
                  let path = attributeDict["full-path"], !path.isEmpty else {
                invalid = true; parser.abortParsing(); return
            }
            // The first declared rootfile is the default rendition.
            if rootPath == nil { rootPath = path }
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if rootfilesDepth == depth { rootfilesDepth = nil }
        depth -= 1
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        invalid = true
        parser.abortParsing()
        return nil
    }
}

private final class OpfPackageParser: NSObject, XMLParserDelegate {
    private struct Item { let href: String; let mediaType: String }
    private let maxItems: Int
    private var manifest: [String: Item] = [:]
    private var spineIds: [String] = []
    private var rootNamespace: String?
    private var depth = 0
    private var manifestDepth: Int?
    private var spineDepth: Int?
    private var sawManifest = false
    private var sawSpine = false
    private var sawForeignSpineReference = false
    private var invalid = false

    private init(maxItems: Int) { self.maxItems = maxItems }

    static func parseSpineHrefs(data: Data, maxItems: Int) throws -> [String] {
        let delegate = OpfPackageParser(maxItems: maxItems)
        _ = try safeMetadataParser(data: data, delegate: delegate)
        guard !delegate.invalid, delegate.rootNamespace != nil, delegate.sawManifest, delegate.sawSpine,
              !delegate.spineIds.isEmpty || !delegate.sawForeignSpineReference else {
            throw ReaderDocumentError.invalidFormat
        }
        return try delegate.spineIds.map { id in
            guard let item = delegate.manifest[id],
                  item.mediaType.isEmpty || item.mediaType.lowercased().contains("html") else {
                throw ReaderDocumentError.invalidFormat
            }
            return item.href
        }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        depth += 1
        guard depth <= maxEpubXMLDepth else { invalid = true; parser.abortParsing(); return }
        let local = elementName.lowercased()
        let namespace = namespaceURI ?? ""
        if depth == 1 {
            guard local == "package", namespace == "" || namespace == "http://www.idpf.org/2007/opf" else {
                invalid = true; parser.abortParsing(); return
            }
            rootNamespace = namespace
            return
        }
        guard namespace == rootNamespace else {
            // A foreign itemref is not authoritative and cannot make a
            // nonempty attempted spine look like an explicitly empty spine.
            if local == "itemref", spineDepth != nil { sawForeignSpineReference = true }
            return
        }
        if local == "package" { invalid = true; parser.abortParsing(); return }
        if local == "manifest" {
            guard depth == 2, !sawManifest else { invalid = true; parser.abortParsing(); return }
            sawManifest = true
            manifestDepth = depth
        } else if local == "spine" {
            guard depth == 2, !sawSpine else { invalid = true; parser.abortParsing(); return }
            sawSpine = true
            spineDepth = depth
        } else if local == "item" {
            guard manifestDepth.map({ depth == $0 + 1 }) == true,
                  let id = attributeDict["id"], !id.isEmpty,
                  let href = attributeDict["href"], !href.isEmpty,
                  manifest[id] == nil, manifest.count < maxItems else {
                invalid = true; parser.abortParsing(); return
            }
            manifest[id] = Item(href: href, mediaType: attributeDict["media-type"] ?? "")
        } else if local == "itemref" {
            guard spineDepth.map({ depth == $0 + 1 }) == true,
                  let id = attributeDict["idref"], !id.isEmpty, spineIds.count < maxItems else {
                invalid = true; parser.abortParsing(); return
            }
            spineIds.append(id)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if manifestDepth == depth { manifestDepth = nil }
        if spineDepth == depth { spineDepth = nil }
        depth -= 1
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        invalid = true
        parser.abortParsing()
        return nil
    }
}
