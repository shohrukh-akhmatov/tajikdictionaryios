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

class DocumentTextExtractor {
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
            }
            return fullText
        } else if ext == "epub" {
            // For a real iOS app, we would use ZIPFoundation here to extract META-INF/container.xml,
            // then content.opf, then parse XHTML via XMLParser.
            // Since we can't add external dependencies in this script easily, we'll return a placeholder
            // or attempt to read it as plain text just in case it's an uncompressed EPUB directory.
            throw ReaderDocumentError.invalidFormat // "EPUB extraction requires ZIP parser package"
        } else {
            // Assume plain text
            let data = try Data(contentsOf: url)
            if let string = String(data: data, encoding: .utf8) {
                return string
            } else if let string = String(data: data, encoding: .ascii) {
                return string
            }
            throw ReaderDocumentError.cannotReadFile
        }
    }
}
