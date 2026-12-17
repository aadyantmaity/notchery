import CoreGraphics
import Foundation

// Pages frequently share one list of resources. Without this code, a file with only page 1 would also contain the
// pictures, drawings and fonts of the removed pages.

extension PDFGraph {
    /// Removes the resources that the kept pages do not use. It also does this for the drawings, patterns, fonts and stamps
    /// on these pages. Returns all objects that the kept pages use.
    mutating func dropUnusedResources(_ source: Source, kept: [Int]) -> Set<Int> {
        let reader = ContentReader(source)
        var waiting = kept
        var reached = Set(kept)
        while let id = waiting.popLast() {
            if let resources = dict(objects[id]?.dict["Resources"]) {
                let names = kept.contains(id) ? reader.names(ofPage: id) : names(of: id, reader)
                let left = used(resources, by: names, reader)
                objects[id]?.dict["Resources"] = .dict(left)
            }
            func follow(_ value: PDFValue) {
                switch value {
                case .ref(let next): if reached.insert(next).inserted { waiting.append(next) }
                case .array(let values): values.forEach(follow)
                case .dict(let dict): dict.values.forEach(follow)
                default: break
                }
            }
            var dict = objects[id]?.dict ?? [:]
            // A button that shows or hides layers does not use them.
            if dict["S"]?.name == "SetOCGState" { dict["State"] = nil }
            dict.values.forEach(follow)
        }
        return reached
    }

    /// The names that a drawing, a pattern or a font uses.
    private func names(of id: Int, _ reader: ContentReader) -> ResourceNames {
        guard let object = objects[id], object.dict["Subtype"]?.name != "Image" else { return ResourceNames() }
        if case .original(let stream)? = object.body { return reader.names(of: stream) }
        // The glyphs of a Type 3 font are drawings.
        var names = ResourceNames()
        for glyph in (dict(object.dict["CharProcs"]) ?? [:]).values {
            if let id = glyph.ref, case .original(let stream)? = objects[id]?.body { names.add(reader.names(of: stream)) }
        }
        return names
    }

    private func used(_ resources: PDFDict, by first: ResourceNames, _ reader: ContentReader) -> PDFDict {
        var names = first
        // Drawings, patterns, masks and fonts without their own resources use the resources of the page.
        var seen = Set<Int>()
        var hasNew = true
        while hasNew {
            hasNew = false
            for kind in ["XObject", "Pattern", "Font", "ExtGState"] {
                guard let entries = dict(resources[kind]) else { continue }
                for name in names.all[kind] ?? [] {
                    let value = entries[name]
                    let part = kind == "ExtGState" ? dict(dict(value)?["SMask"])?["G"]?.ref : value?.ref
                    guard let part, let object = objects[part], object.dict["Resources"] == nil, seen.insert(part).inserted else { continue }
                    names.add(self.names(of: part, reader))
                    hasNew = true
                }
            }
        }

        // Entries of an unknown kind do not stay.
        var result = PDFDict()
        result["ProcSet"] = resources["ProcSet"]
        for kind in ResourceNames.kinds {
            guard let entries = dict(resources[kind]) else { continue }
            let left = entries.filter { entry in
                names.all[kind]?.contains(entry.key) == true
                    // An inline picture names its color space in a way that the scanner does not report.
                    || kind == "ColorSpace" && (names.hasInlineImages || entry.key.hasPrefix("Default"))
            }
            if !left.isEmpty { result[kind] = .dict(left) }
        }
        return result
    }
}

/// Reads the commands of pages and drawings with Core Graphics. It reads damaged commands in the same way as it draws
/// them. Thus a name that this does not find also has no effect on the look of the page.
private final class ContentReader {
    private var pages: [Int: CGPDFContentStreamRef] = [:]

    init(_ source: PDFGraph.Source) {
        for (index, page) in source.pages.enumerated() {
            // This is nil for a blank page.
            let content: CGPDFContentStreamRef? = source.document.page(at: index + 1).flatMap { CGPDFContentStreamCreateWithPage($0) }
            pages[page.id] = content
        }
    }

    deinit { pages.values.forEach(CGPDFContentStreamRelease) }

    func names(ofPage id: Int) -> ResourceNames { pages[id].map(ResourceNames.init) ?? ResourceNames() }

    func names(of stream: CGPDFStreamRef) -> ResourceNames {
        // A drawing needs some page as its parent.
        guard let parent = pages.values.first, let dictionary = CGPDFStreamGetDictionary(stream) else { return ResourceNames() }
        let content = CGPDFContentStreamCreateWithStream(stream, dictionary, parent)
        defer { CGPDFContentStreamRelease(content) }
        return ResourceNames(content)
    }
}

/// The names of the resources that the commands of one page or drawing use.
private struct ResourceNames {
    static let kinds = ["XObject", "Font", "ExtGState", "Pattern", "Shading", "Properties", "ColorSpace"]
    private(set) var all: [String: Set<String>] = [:]
    private(set) var hasInlineImages = false

    private final class Found {
        var all: [String: Set<String>] = [:]
        var hasInlineImages = false

        static func from(_ info: UnsafeMutableRawPointer?) -> Found? { info.map { Unmanaged<Found>.fromOpaque($0).takeUnretainedValue() } }
    }

    init() {}

    init(_ content: CGPDFContentStreamRef) {
        guard let table = CGPDFOperatorTableCreate() else { return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "Do") { ResourceNames.note($0, $1, "XObject") }
        CGPDFOperatorTableSetCallback(table, "gs") { ResourceNames.note($0, $1, "ExtGState") }
        CGPDFOperatorTableSetCallback(table, "sh") { ResourceNames.note($0, $1, "Shading") }
        CGPDFOperatorTableSetCallback(table, "scn") { ResourceNames.note($0, $1, "Pattern") }
        CGPDFOperatorTableSetCallback(table, "SCN") { ResourceNames.note($0, $1, "Pattern") }
        CGPDFOperatorTableSetCallback(table, "BDC") { ResourceNames.note($0, $1, "Properties") }
        CGPDFOperatorTableSetCallback(table, "DP") { ResourceNames.note($0, $1, "Properties") }
        CGPDFOperatorTableSetCallback(table, "cs") { ResourceNames.note($0, $1, "ColorSpace") }
        CGPDFOperatorTableSetCallback(table, "CS") { ResourceNames.note($0, $1, "ColorSpace") }
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in Found.from(info)?.hasInlineImages = true }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            var size: CGPDFReal = 0
            _ = CGPDFScannerPopNumber(scanner, &size)
            ResourceNames.note(scanner, info, "Font")
        }
        let found = Found()
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(found).toOpaque())
        withExtendedLifetime(found) { _ = CGPDFScannerScan(scanner) }
        CGPDFScannerRelease(scanner)
        all = found.all
        hasInlineImages = found.hasInlineImages
    }

    mutating func add(_ other: ResourceNames) {
        all.merge(other.all) { $0.union($1) }
        if other.hasInlineImages { hasInlineImages = true }
    }

    private static func note(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, _ kind: String) {
        var name: UnsafePointer<CChar>?
        guard let found = Found.from(info), CGPDFScannerPopName(scanner, &name), let name else { return }
        let text = String(bytes: UnsafeRawBufferPointer(start: name, count: strlen(name)), encoding: .isoLatin1) ?? ""
        found.all[kind, default: []].insert(text)
    }
}
