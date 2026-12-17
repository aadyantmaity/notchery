import Core
import CoreGraphics
import Foundation

/// The app cannot use the PDF without a password.
enum PasswordNeeded: Error, Equatable, LocalizedError {
    case toOpen
    /// The PDF opens, but its settings do not permit changes.
    case toChange
    case wrong

    var errorDescription: String? {
        switch self {
        case .toOpen: "Protected with a password"
        case .toChange: "Changes are locked. Type the owner password"
        case .wrong: "That password is not right"
        }
    }
}

struct PDFInfo: Sendable, Equatable {
    let pageCount: Int
    let isProtected: Bool
    let isSigned: Bool
    let byteCount: Int
}

enum PDFOpener {
    /// Opens a PDF to change it. The password is used here, and the app never keeps it.
    static func open(_ url: URL, password: String? = nil) throws -> CGPDFDocument {
        guard let file = try? FileHandle(forReadingFrom: url) else {
            throw Problem("This file could not be read. It may have been moved or deleted")
        }
        defer { try? file.close() }
        let start: Data?
        do { start = try file.read(upToCount: 1024) } catch { throw Problem("This file could not be read") }
        guard let start, !start.isEmpty else { throw Problem("This file is empty") }
        guard start.range(of: Data("%PDF-".utf8)) != nil else { throw Problem("This is not a PDF, whatever its name says") }
        guard let document = CGPDFDocument(url as CFURL) else {
            throw Problem("This PDF is damaged and cannot be opened")
        }
        if let password, document.isEncrypted {
            // The correct owner password also removes the limits of a file that opens without a password.
            guard document.unlockWithPassword(password) else { throw PasswordNeeded.wrong }
        }
        guard document.isUnlocked else { throw PasswordNeeded.toOpen }
        guard !document.isEncrypted || document.accessPermissions.contains(.allowsDocumentChanges) else {
            throw PasswordNeeded.toChange
        }
        guard document.numberOfPages > 0, document.catalog != nil else { throw Problem("This PDF has no pages, or is damaged") }
        return document
    }

    static func info(_ url: URL, password: String? = nil) throws -> PDFInfo {
        let document = try open(url, password: password)
        var form: CGPDFDictionaryRef?
        var flags = 0
        if let catalog = document.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form {
            CGPDFDictionaryGetInteger(form, "SigFlags", &flags)
        }
        return PDFInfo(
            pageCount: document.numberOfPages, isProtected: document.isEncrypted, isSigned: flags & 1 == 1,
            byteCount: byteCount(url))
    }

    static func byteCount(_ url: URL) -> Int {
        // Do not use URL resource values. The cache can contain values from before the file was written.
        ((try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? Int) ?? 0
    }
}
