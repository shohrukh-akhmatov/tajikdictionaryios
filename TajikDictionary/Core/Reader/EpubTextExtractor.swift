import Compression
import Foundation
import PDFKit

enum ReaderDocumentError: Error, LocalizedError {
    case drmProtected
    case invalidFormat
    case cannotReadFile

    var errorDescription: String? {
        switch self {
        case .drmProtected:
            return "This document is DRM-protected and cannot be read."
        case .invalidFormat:
            return "This document format is invalid or not supported."
        case .cannotReadFile:
            return "Cannot read the file."
        }
    }
}

/// Offline extractor for `.txt`, `.md`, `.pdf` (via Apple PDFKit), and `.epub` (ZIP + Compression + XHTML parser).
enum DocumentTextExtractor {
    private static let maxEpubFileBytes = 2 * 1024 * 1024
    private static let maxExtractedChars = 500_000

    static func extractText(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()

        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else {
                throw ReaderDocumentError.cannotReadFile
            }
            if pdf.isEncrypted && !pdf.isUnlocked {
                throw ReaderDocumentError.drmProtected
            }
            var fullText = ""
            for i in 0..<pdf.pageCount {
                if let page = pdf.page(at: i), let text = page.string {
                    fullText += text + "\n"
                }
                if fullText.count >= maxExtractedChars { break }
            }
            let trimmed = String(fullText.prefix(maxExtractedChars)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw ReaderDocumentError.cannotReadFile }
            return trimmed
        } else if ext == "epub" {
            return try extractEpubText(from: url)
        } else {
            let data = try Data(contentsOf: url)
            if let string = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) {
                return String(string.prefix(maxExtractedChars))
            }
            throw ReaderDocumentError.cannotReadFile
        }
    }

    // MARK: - Native Pure-Swift EPUB Extractor

    private struct ZipEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static func extractEpubText(from url: URL) throws -> String {
        let zipData = try Data(contentsOf: url)
        let entries = try parseCentralDirectory(data: zipData)
        guard !entries.isEmpty else { throw ReaderDocumentError.invalidFormat }

        let byNormalizedPath = Dictionary(
            entries.map { ($0.name.replacingOccurrences(of: "\\", with: "/"), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        if byNormalizedPath["META-INF/encryption.xml"] != nil {
            throw ReaderDocumentError.drmProtected
        }

        let opfPath: String
        if let containerEntry = byNormalizedPath["META-INF/container.xml"],
           let containerData = try? extractZipEntry(containerEntry, from: zipData),
           let parsedOpf = OpfContainerParser.parseRootfilePath(data: containerData),
           !parsedOpf.isEmpty {
            opfPath = parsedOpf
        } else if let fallback = entries.first(where: { $0.name.lowercased().hasSuffix(".opf") })?.name {
            opfPath = fallback
        } else {
            throw ReaderDocumentError.invalidFormat
        }

        var chapterPaths: [String] = []
        if let opfEntry = byNormalizedPath[opfPath],
           let opfData = try? extractZipEntry(opfEntry, from: zipData) {
            let opfDir = (opfPath as NSString).deletingLastPathComponent
            let spineHrefs = OpfPackageParser.parseSpineHrefs(data: opfData)
            chapterPaths = spineHrefs.map { normalizeZipPath(baseDir: opfDir, relative: $0) }
        }

        if chapterPaths.isEmpty {
            chapterPaths = entries
                .map(\.name)
                .filter {
                    let low = $0.lowercased()
                    return low.hasSuffix(".xhtml") || low.hasSuffix(".html") || low.hasSuffix(".htm")
                }
                .sorted()
        }

        var output = ""
        for path in chapterPaths {
            guard output.count < maxExtractedChars else { break }
            let cleanPath = path.components(separatedBy: "#").first ?? path
            guard let entry = byNormalizedPath[cleanPath] else { continue }
            guard let raw = try? extractZipEntry(entry, from: zipData),
                  let html = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else {
                continue
            }
            let plain = stripHtml(html)
            if !plain.isEmpty {
                if !output.isEmpty { output += "\n\n" }
                output += plain
            }
        }

        let final = String(output.prefix(maxExtractedChars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !final.isEmpty else { throw ReaderDocumentError.invalidFormat }
        return final
    }

    private static func normalizeZipPath(baseDir: String, relative: String) -> String {
        let stripped = relative
            .components(separatedBy: "#").first ?? relative
        let decoded = stripped.removingPercentEncoding ?? stripped
        let combined = baseDir.isEmpty ? decoded : "\(baseDir)/\(decoded)"
        var stack: [String] = []
        for comp in combined.split(separator: "/").map(String.init) {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(comp)
            }
        }
        return stack.joined(separator: "/")
    }

    private static func stripHtml(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</(p|div|h1|h2|h3|h4|h5|h6|li|br|tr)>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func parseCentralDirectory(data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw ReaderDocumentError.invalidFormat }
        let searchStart = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var i = data.count - 22
        while i >= searchStart {
            if readUInt32LE(data, at: i) == 0x06054b50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else { throw ReaderDocumentError.invalidFormat }
        let totalEntries = Int(readUInt16LE(data, at: eocd + 10))
        let cdOffset = Int(readUInt32LE(data, at: eocd + 16))
        guard cdOffset >= 0 && cdOffset < data.count else { throw ReaderDocumentError.invalidFormat }

        var cursor = cdOffset
        var entries: [ZipEntry] = []
        entries.reserveCapacity(totalEntries)

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count,
                  readUInt32LE(data, at: cursor) == 0x02014b50 else { break }
            let method = readUInt16LE(data, at: cursor + 10)
            let compSize = Int(readUInt32LE(data, at: cursor + 20))
            let uncompSize = Int(readUInt32LE(data, at: cursor + 24))
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let localOffset = Int(readUInt32LE(data, at: cursor + 42))
            guard cursor + 46 + nameLen <= data.count else { break }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            entries.append(ZipEntry(
                name: name,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            ))
            cursor += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func extractZipEntry(_ entry: ZipEntry, from zipData: Data) throws -> Data {
        guard entry.uncompressedSize <= maxEpubFileBytes,
              entry.localHeaderOffset + 30 <= zipData.count,
              readUInt32LE(zipData, at: entry.localHeaderOffset) == 0x04034b50 else {
            throw ReaderDocumentError.cannotReadFile
        }
        let nameLen = Int(readUInt16LE(zipData, at: entry.localHeaderOffset + 26))
        let extraLen = Int(readUInt16LE(zipData, at: entry.localHeaderOffset + 28))
        let payloadStart = entry.localHeaderOffset + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + entry.compressedSize
        guard payloadEnd <= zipData.count else { throw ReaderDocumentError.cannotReadFile }
        let slice = zipData.subdata(in: payloadStart..<payloadEnd)

        if entry.compressionMethod == 0 {
            return slice
        } else if entry.compressionMethod == 8 {
            let cap = max(64, entry.uncompressedSize + 64)
            var out = Data(count: cap)
            let decodedCount = slice.withUnsafeBytes { srcBuf -> Int in
                guard let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return out.withUnsafeMutableBytes { dstBuf in
                    guard let dstPtr = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                    return compression_decode_buffer(dstPtr, cap, srcPtr, slice.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard decodedCount > 0 else { throw ReaderDocumentError.cannotReadFile }
            return out.prefix(decodedCount)
        }
        throw ReaderDocumentError.invalidFormat
    }
}

private final class OpfContainerParser: NSObject, XMLParserDelegate {
    private var rootPath: String?

    static func parseRootfilePath(data: Data) -> String? {
        let parserDelegate = OpfContainerParser()
        let parser = XMLParser(data: data)
        parser.delegate = parserDelegate
        parser.parse()
        return parserDelegate.rootPath
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName.lowercased() == "rootfile", rootPath == nil {
            rootPath = attributeDict["full-path"]
        }
    }
}

private final class OpfPackageParser: NSObject, XMLParserDelegate {
    private var manifest: [String: String] = [:]
    private var spineIds: [String] = []

    static func parseSpineHrefs(data: Data) -> [String] {
        let delegate = OpfPackageParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.spineIds.compactMap { delegate.manifest[$0] }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = elementName.lowercased()
        if local == "item", let id = attributeDict["id"], let href = attributeDict["href"] {
            let mediaType = attributeDict["media-type"] ?? ""
            if mediaType.contains("html") || mediaType.isEmpty {
                manifest[id] = href
            }
        } else if local == "itemref", let idref = attributeDict["idref"] {
            spineIds.append(idref)
        }
    }
}
