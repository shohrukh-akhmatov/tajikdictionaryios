import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

/// Tiny synthetic classic ZIP fixtures; no device or user-document access.
final class BoundedEpubExtractorTests: XCTestCase {
    private enum Descriptor: Equatable { case none, bare, signed }

    private struct Entry {
        var name: String
        var bytes: Data
        var deflated = false
        var descriptor: Descriptor = .none
        var flags: UInt16 = 0
        var compressedOverride: Data? = nil
        var expandedOverride: UInt32? = nil
        var crcOverride: UInt32? = nil
        var descriptorCRC: UInt32? = nil
        var localName: String? = nil
        var localOffsetOverride: UInt32? = nil

        init(_ name: String, _ text: String, deflated: Bool = false, descriptor: Descriptor = .none) {
            self.name = name
            self.bytes = Data(text.utf8)
            self.deflated = deflated
            self.descriptor = descriptor
        }

        init(_ name: String, bytes: Data, deflated: Bool = false) {
            self.name = name
            self.bytes = bytes
            self.deflated = deflated
        }
    }

    private let container = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

    private let package = """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
      <manifest>
        <item id="first" href="first.xhtml" media-type="application/xhtml+xml"/>
        <item id="second" href="Text/Second%20Chapter.xhtml#part" media-type="application/xhtml+xml"/>
        <item id="image" href="cover.png" media-type="image/png"/>
      </manifest>
      <spine><itemref idref="second"/><itemref idref="first"/></spine>
    </package>
    """

    private var ordinary: [Entry] {
        [Entry("META-INF/container.xml", container),
         Entry("OPS/book.opf", package),
         Entry("OPS/first.xhtml", "<html><body><p>First chapter</p></body></html>"),
         Entry("OPS/Text/Second Chapter.xhtml",
               "<html><head><style>hide CSS</style></head><body><script>hide JS</script><p>Second &amp; chapter<br/>continued</p></body></html>"),
         Entry("OPS/cover.png", bytes: Data([0xff, 0, 0x81, 0x42]), deflated: true)]
    }

    func testValidStoredAndDeflatedDescriptorSpineOrderAndEntities() throws {
        let stored = try extract(zip(ordinary), fileExtension: "epub")
        try assertText(stored)
        var compressed = ordinary
        compressed[0].deflated = true
        compressed[0].descriptor = .signed
        compressed[1].deflated = true
        compressed[1].descriptor = .bare
        compressed[2].deflated = true
        compressed[2].descriptor = .signed
        compressed[3].deflated = true
        compressed[3].descriptor = .bare
        compressed[4].descriptor = .signed
        compressed.append(Entry("OPS/Text/", bytes: Data()))
        compressed.append(Entry("OPS/empty.bin", bytes: Data(), deflated: true))
        var fixed = Entry("OPS/fixed.bin", "hello", deflated: true)
        // Independent known raw fixed-Huffman DEFLATE stream for "hello".
        fixed.compressedOverride = Data([0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00])
        compressed.append(fixed)
        let result = try extract(zip(compressed), fileExtension: "epub")
        XCTAssertEqual(stored, result)
        try assertText(result)
    }

    private func assertText(_ text: String) throws {
        let second = try XCTUnwrap(text.range(of: "Second & chapter"))
        let first = try XCTUnwrap(text.range(of: "First chapter"))
        XCTAssertLessThan(second.lowerBound, first.lowerBound)
        XCTAssertTrue(text.contains("continued"))
        XCTAssertFalse(text.contains("hide CSS"))
        XCTAssertFalse(text.contains("hide JS"))
    }

    @MainActor
    func testReaderImportRejectsRetiredVisitCollisionAndLostAck() throws {
        let container = try ModelContainer(for: ReaderDocumentRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        func save(_ content: String, _ current: () -> Bool) throws {
            try ReaderView.persistImport(in: container, id: "doc", title: "Sample", format: "txt",
                                         content: content, current: current)
        }
        let query = FetchDescriptor<ReaderDocumentRecord>()
        var calls = 0
        XCTAssertThrowsError(try save("stale") { calls += 1; return calls < 2 })
        XCTAssertEqual(try ModelContext(container).fetchCount(query), 0)
        calls = 0
        XCTAssertThrowsError(try save("китоб") { calls += 1; return calls < 3 })
        XCTAssertThrowsError(try save("overwrite") { true })
        let reader = ModelContext(container)
        XCTAssertEqual(try reader.fetch(query).map(\.bodyText), ["китоб"])
    }

    func testEmptyBinaryAndTruncatedUtf8AreRejected() {
        for data in [Data(), Data(" \n".utf8), Data([65, 0, 66]), Data([65, 0xc3])] {
            assertError(data, fileExtension: "txt", .cannotReadFile)
        }
    }

    func testTextMarkdownWholeOutputLimitAndActualSourceBound() throws {
        let boundary = String(repeating: "🙂", count: 250_000)
        XCTAssertEqual(try extract(Data(boundary.utf8), fileExtension: "txt"), boundary)
        XCTAssertEqual(try extract(Data("# Heading\nTajik: китоб".utf8), fileExtension: "md"), "# Heading\nTajik: китоб")
        assertError(Data((boundary + "x").utf8), fileExtension: "txt", .tooLarge)
        assertError(Data(repeating: 65, count: 4 * 1024 * 1024 + 1), fileExtension: "txt", .tooLarge)
        assertError(Data([0xff, 0xfe, 0xff]), fileExtension: "txt", .cannotReadFile)
    }

    func testCompleteOutputAndEntryAggregateLimitsRejectRatherThanPrefix() {
        var expanded = ordinary
        expanded[2] = Entry("OPS/first.xhtml", "<p>" + String(repeating: "a", count: 500_001) + "</p>", deflated: true)
        assertError(zip(expanded), fileExtension: "epub", .tooLarge)

        var entry = ordinary
        entry[2].deflated = true
        entry[2].expandedOverride = 2 * 1024 * 1024 + 1
        assertError(zip(entry), fileExtension: "epub", .tooLarge)

        var aggregate = ordinary
        aggregate[4].expandedOverride = 128 * 1024 * 1024 + 1
        assertError(zip(aggregate), fileExtension: "epub", .tooLarge)
    }

    func testSourceEntryCountAndNameByteBounds() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bounded-size-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try handle.close()
        XCTAssertThrowsError(try DocumentTextExtractor.extractText(from: url)) { error in
            guard let actual = error as? ReaderDocumentError, case .tooLarge = actual else {
                return XCTFail("Unexpected: \(error)")
            }
        }

        var tooMany = zip(ordinary)
        let eocd = tooMany.count - 22
        set16(4097, in: &tooMany, at: eocd + 8)
        set16(4097, in: &tooMany, at: eocd + 10)
        assertError(tooMany, fileExtension: "epub", .tooLarge)
        let oversized = ordinary + [Entry(String(repeating: "a", count: 4097), "not retained")]
        assertError(zip(oversized), fileExtension: "epub", .tooLarge)
    }

    func testCompleteDirectoryLocalHeadersAndDescriptorsRequired() {
        let valid = zip(ordinary)
        var partial = valid
        // Both EOCD entry count fields claim one extra row, absent from CD.
        let eocd = partial.count - 22
        set16(UInt16(ordinary.count + 1), in: &partial, at: eocd + 8)
        set16(UInt16(ordinary.count + 1), in: &partial, at: eocd + 10)
        assertError(partial, fileExtension: "epub", .invalidFormat)
        var multidisk = valid
        set16(1, in: &multidisk, at: eocd + 4)
        assertError(multidisk, fileExtension: "epub", .invalidFormat)
        var zip64 = valid
        set32(UInt32.max, in: &zip64, at: eocd + 12)
        assertError(zip64, fileExtension: "epub", .invalidFormat)
        assertError(valid + Data([0]), fileExtension: "epub", .invalidFormat)
        assertError(Data(valid.dropLast(6)), fileExtension: "epub", .invalidFormat)

        var local = ordinary
        local[2].localName = "OPS/not-first.xhtml"
        assertError(zip(local), fileExtension: "epub", .invalidFormat)

        var overlap = ordinary
        overlap[1].localOffsetOverride = 0
        assertError(zip(overlap), fileExtension: "epub", .invalidFormat)

        var descriptor = ordinary
        descriptor[2].descriptor = .signed
        descriptor[2].descriptorCRC = 1
        assertError(zip(descriptor), fileExtension: "epub", .invalidFormat)
    }

    func testStoredSizeAndExactDeflateLengthCRCAndUnusedBinaryAreValidated() {
        var stored = ordinary
        stored[2].expandedOverride = UInt32(stored[2].bytes.count - 1)
        assertError(zip(stored), fileExtension: "epub", .invalidFormat)

        var deflated = ordinary
        deflated[2].deflated = true
        deflated[2].expandedOverride = UInt32(deflated[2].bytes.count - 1)
        assertError(zip(deflated), fileExtension: "epub", .invalidFormat)
        deflated[2].expandedOverride = UInt32(deflated[2].bytes.count + 1)
        assertError(zip(deflated), fileExtension: "epub", .invalidFormat)
        deflated[2].expandedOverride = nil
        deflated[2].compressedOverride = rawDeflate(deflated[2].bytes) + Data([0])
        assertError(zip(deflated), fileExtension: "epub", .invalidFormat)
        deflated[2].compressedOverride = Data(rawDeflate(deflated[2].bytes).dropLast())
        assertError(zip(deflated), fileExtension: "epub", .invalidFormat)

        var badCRC = ordinary
        badCRC[4].crcOverride = crc32(badCRC[4].bytes) ^ 1
        assertError(zip(badCRC), fileExtension: "epub", .invalidFormat)
        var corruptBinary = ordinary
        corruptBinary[4].compressedOverride = Data([1, 2])
        assertError(zip(corruptBinary), fileExtension: "epub", .invalidFormat)
    }

    func testCanonicalDuplicateCaseAliasAndUnsafePathAreRejected() {
        for name in ["OPS/Text/../first.xhtml", "ops/FIRST.XHTML", "../root.xhtml",
                     "/OPS/escape.xhtml", "https://other.test/web.xhtml", "nul\u{0}.xhtml"] {
            let entries = ordinary + [Entry(name, "<p>untrusted</p>")]
            assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        }
        let unicodeAliases = ordinary + [Entry("OPS/café.xhtml", "one"), Entry("OPS/cafe\u{301}.xhtml", "two")]
        assertError(zip(unicodeAliases), fileExtension: "epub", .invalidFormat)
        let escaped = package.replacingOccurrences(of: "first.xhtml", with: "../../../first.xhtml")
        var entries = ordinary
        entries[1] = Entry("OPS/book.opf", escaped)
        assertError(zip(entries), fileExtension: "epub", .invalidFormat)
    }

    func testMalformedOrExternalXmlNeverFallsBackToPartialHtml() {
        for xml in [
            "<container><rootfiles><rootfile full-path=\"OPS/book.opf\"/></rootfiles>",
            "<!DOCTYPE container SYSTEM \"https://never-fetch.test/invalid.dtd\"><container><rootfiles><rootfile full-path=\"OPS/book.opf\"/></rootfiles></container>",
            "<!DOCTYPE container [<!ENTITY file SYSTEM \"file:///tmp/private\">]><container><rootfiles><rootfile full-path=\"&file;\"/></rootfiles></container>",
            container.replacingOccurrences(of: "OPS/book.opf", with: "OPS/missing.opf"),
        ] {
            var entries = ordinary
            entries[0] = Entry("META-INF/container.xml", xml)
            assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        }
        for xml in [
            package.replacingOccurrences(of: "</package>", with: ""),
            package.replacingOccurrences(of: "idref=\"first\"", with: "idref=\"missing\""),
            package.replacingOccurrences(of: "id=\"image\"", with: "id=\"first\""),
            package.replacingOccurrences(of: "first.xhtml", with: "https://never-fetch.test/word.xhtml"),
        ] {
            var entries = ordinary
            entries[1] = Entry("OPS/book.opf", xml)
            assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        }
    }

    func testLegacyMissingContainerUniquePackageAndUtf16XmlStillReadSafely() throws {
        let absent = ordinary.filter { $0.name != "META-INF/container.xml" }
        try assertText(extract(zip(absent), fileExtension: "epub"))
        var noSpine = ordinary
        noSpine[1] = Entry("OPS/book.opf", package.replacingOccurrences(
            of: "<spine><itemref idref=\"second\"/><itemref idref=\"first\"/></spine>", with: "<spine/>"))
        try assertText(extract(zip(noSpine), fileExtension: "epub"))
        var utf16 = ordinary
        let text = container.replacingOccurrences(of: "UTF-8", with: "UTF-16")
        let little = try XCTUnwrap(text.data(using: .utf16LittleEndian))
        utf16[0] = Entry("META-INF/container.xml", bytes: Data([0xff, 0xfe]) + little)
        try assertText(extract(zip(utf16), fileExtension: "epub"))
        let dtd = "<!DOCTYPE container [<!ENTITY dangerous \"x\">]><container><rootfiles><rootfile full-path=\"OPS/book.opf\"/></rootfiles></container>"
        let badLittle = try XCTUnwrap(dtd.data(using: .utf16LittleEndian))
        utf16[0] = Entry("META-INF/container.xml", bytes: Data([0xff, 0xfe]) + badLittle)
        assertError(zip(utf16), fileExtension: "epub", .invalidFormat)
    }

    func testMetadataRootNamespaceOwnsOnlyItsDirectCoreHierarchy() throws {
        // Real namespaces and original unnamespaced legacy metadata both work.
        try assertText(extract(zip(ordinary), fileExtension: "epub"))
        var entries = ordinary
        entries[0] = Entry("META-INF/container.xml", container.replacingOccurrences(
            of: " xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"", with: ""))
        entries[1] = Entry("OPS/book.opf", package.replacingOccurrences(
            of: " xmlns=\"http://www.idpf.org/2007/opf\"", with: ""))
        try assertText(extract(zip(entries), fileExtension: "epub"))

        // Foreign metadata can coexist with authoritative elements, but cannot
        // inject a different default rendition, manifest item or spine reference.
        entries = ordinary
        entries[0] = Entry("META-INF/container.xml", container.replacingOccurrences(
            of: "<rootfiles>", with: "<rootfiles><x:rootfile xmlns:x=\"urn:foreign\" full-path=\"missing.opf\"/>"))
        entries[1] = Entry("OPS/book.opf", package
            .replacingOccurrences(of: "<manifest>", with:
                "<manifest><x:item xmlns:x=\"urn:foreign\" id=\"first\" href=\"missing.xhtml\"/>")
            .replacingOccurrences(of: "<spine>", with: "<spine><x:itemref xmlns:x=\"urn:foreign\" idref=\"missing\"/>"))
        try assertText(extract(zip(entries), fileExtension: "epub"))

        for xml in [
            container.replacingOccurrences(of: "<rootfiles>", with: "<rootfiles xmlns=\"\">"),
            container.replacingOccurrences(of: "<rootfile ", with: "<rootfile xmlns=\"urn:foreign\" "),
            container.replacingOccurrences(of: "urn:oasis:names:tc:opendocument:xmlns:container", with: "urn:foreign"),
            "<container><rootfiles xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfile full-path=\"OPS/book.opf\"/></rootfiles></container>",
            "<container><rootfiles><extra><rootfile full-path=\"OPS/book.opf\"/></extra></rootfiles></container>",
        ] {
            entries = ordinary
            entries[0] = Entry("META-INF/container.xml", xml)
            assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        }

        let spine = "<spine><itemref idref=\"second\"/><itemref idref=\"first\"/></spine>"
        for xml in [
            package.replacingOccurrences(of: "http://www.idpf.org/2007/opf", with: "urn:foreign"),
            package.replacingOccurrences(of: "<manifest>", with: "<manifest xmlns=\"\">"),
            package.replacingOccurrences(of: "<spine>", with: "<spine xmlns=\"\">"),
            package.replacingOccurrences(of: spine, with: ""),
            package.replacingOccurrences(of: spine, with: "<spine xmlns=\"urn:foreign\"/>"),
            package.replacingOccurrences(of: spine, with: "<spine><x:itemref xmlns:x=\"urn:foreign\" idref=\"second\"/></spine>"),
            package.replacingOccurrences(of: spine, with: "<spine><itemref xmlns=\"\" idref=\"second\"/></spine>"),
            package.replacingOccurrences(of: spine, with: "<spine><itemref idref=\"second\"/><extra><itemref idref=\"first\"/></extra></spine>"),
            package.replacingOccurrences(of: "<item id=\"first\"", with: "<extra><item id=\"first\"")
                .replacingOccurrences(of: "href=\"first.xhtml\" media-type=\"application/xhtml+xml\"/>", with:
                    "href=\"first.xhtml\" media-type=\"application/xhtml+xml\"/></extra>"),
            "<package><manifest xmlns=\"http://www.idpf.org/2007/opf\"><item id=\"first\" href=\"first.xhtml\"/></manifest><spine><itemref idref=\"first\"/></spine></package>",
        ] {
            entries = ordinary
            entries[1] = Entry("OPS/book.opf", xml)
            assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        }

        // The explicit same-namespace empty spine fallback remains supported.
        entries = ordinary
        entries[1] = Entry("OPS/book.opf", package.replacingOccurrences(of: spine, with: "<spine/>"))
        try assertText(extract(zip(entries), fileExtension: "epub"))
    }

    func testXmlNestingBoundRejectsDeepMetadataInsteadOfPartialText() {
        let open = String(repeating: "<extra>", count: 128)
        let close = String(repeating: "</extra>", count: 128)
        var entries = ordinary
        let deepContainer = container.replacingOccurrences(of: "</container>", with: open + close + "</container>")
        entries[0] = Entry("META-INF/container.xml", deepContainer)
        assertError(zip(entries), fileExtension: "epub", .invalidFormat)
        entries = ordinary
        let deepPackage = package.replacingOccurrences(of: "</package>", with: open + close + "</package>")
        entries[1] = Entry("OPS/book.opf", deepPackage)
        assertError(zip(entries), fileExtension: "epub", .invalidFormat)
    }

    func testDrmMarkerAndZipEncryptionFlagAlwaysFailClosed() {
        assertError(zip(ordinary + [Entry("META-INF/encryption.xml", "<encryption/>")]),
                    fileExtension: "epub", .drmProtected)
        var encrypted = ordinary
        encrypted[4].flags = 1
        assertError(zip(encrypted), fileExtension: "epub", .drmProtected)
    }

    private func assertError(
        _ data: Data, fileExtension ext: String, _ expected: ReaderDocumentError,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try extract(data, fileExtension: ext), file: file, line: line) { error in
            guard let actual = error as? ReaderDocumentError else {
                return XCTFail("Unexpected error type: \(error)", file: file, line: line)
            }
            switch (expected, actual) {
            case (.invalidFormat, .invalidFormat), (.tooLarge, .tooLarge),
                 (.cannotReadFile, .cannotReadFile), (.drmProtected, .drmProtected):
                break
            default: XCTFail("Unexpected error: \(actual)", file: file, line: line)
            }
        }
    }

    private func extract(_ data: Data, fileExtension ext: String) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bounded-reader-\(UUID().uuidString)").appendingPathExtension(ext)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return try DocumentTextExtractor.extractText(from: url)
    }

    // Independent RFC 1951 stored blocks inside method-8 raw DEFLATE.
    private func rawDeflate(_ data: Data) -> Data {
        var out = Data()
        var offset = 0
        repeat {
            let count = min(65_535, data.count - offset)
            let final = offset + count == data.count
            out.append(final ? 1 : 0)
            let len = UInt16(count)
            append16(len, to: &out)
            append16(~len, to: &out)
            out.append(data.subdata(in: offset..<(offset + count)))
            offset += count
        } while offset < data.count
        return out
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
        }
        return crc ^ 0xffffffff
    }

    private func zip(_ entries: [Entry]) -> Data {
        var local = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let localName = Data((entry.localName ?? entry.name).utf8)
            let compressed = entry.compressedOverride ?? (entry.deflated ? rawDeflate(entry.bytes) : entry.bytes)
            let expanded = entry.expandedOverride ?? UInt32(entry.bytes.count)
            let crc = entry.crcOverride ?? crc32(entry.bytes)
            let descriptor = entry.descriptor != .none
            let flags = UInt16(0x0800) | entry.flags | (descriptor ? 0x0008 : 0)
            let method: UInt16 = entry.deflated ? 8 : 0
            let localOffset = entry.localOffsetOverride ?? UInt32(local.count)

            append32(0x04034b50, to: &local)
            append16(20, to: &local)
            append16(flags, to: &local)
            append16(method, to: &local)
            append16(0, to: &local); append16(0, to: &local)
            append32(descriptor ? 0 : crc, to: &local)
            append32(descriptor ? 0 : UInt32(compressed.count), to: &local)
            append32(descriptor ? 0 : expanded, to: &local)
            append16(UInt16(localName.count), to: &local); append16(0, to: &local)
            local.append(localName); local.append(compressed)
            if descriptor {
                if entry.descriptor == .signed { append32(0x08074b50, to: &local) }
                append32(entry.descriptorCRC ?? crc, to: &local)
                append32(UInt32(compressed.count), to: &local)
                append32(expanded, to: &local)
            }

            append32(0x02014b50, to: &central)
            append16(20, to: &central); append16(20, to: &central)
            append16(flags, to: &central); append16(method, to: &central)
            append16(0, to: &central); append16(0, to: &central)
            append32(crc, to: &central)
            append32(UInt32(compressed.count), to: &central)
            append32(expanded, to: &central)
            append16(UInt16(name.count), to: &central)
            append16(0, to: &central); append16(0, to: &central)
            append16(0, to: &central); append16(0, to: &central)
            append32(0, to: &central); append32(localOffset, to: &central)
            central.append(name)
        }
        let offset = UInt32(local.count)
        let size = UInt32(central.count)
        local.append(central)
        append32(0x06054b50, to: &local)
        append16(0, to: &local); append16(0, to: &local)
        append16(UInt16(entries.count), to: &local); append16(UInt16(entries.count), to: &local)
        append32(size, to: &local); append32(offset, to: &local)
        append16(0, to: &local)
        return local
    }

    private func append16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private func append32(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    private func set32(_ value: UInt32, in data: inout Data, at offset: Int) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data[offset + shift / 8] = UInt8(truncatingIfNeeded: value >> shift)
        }
    }

    private func set16(_ value: UInt16, in data: inout Data, at offset: Int) {
        data[offset] = UInt8(truncatingIfNeeded: value)
        data[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
}
