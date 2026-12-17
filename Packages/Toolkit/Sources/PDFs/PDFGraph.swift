import Core
import CoreGraphics
import Foundation

// PDFKit can do all of these edits, but it draws the pages again when it stamps or compresses them. That replaces
// fonts, changes the text that the user copies, and can make files ten times larger. A merge also loses form fields.
// Thus this code never draws pages again. Core Graphics reads the file, the edits change its objects, and `write`
// saves them.

typealias PDFDict = [String: PDFValue]

enum PDFValue: Equatable {
    case null, bool(Bool), int(Int), real(Double)
    /// One character for each byte. Thus all names stay the same.
    case name(String)
    case string(Data)
    case array([PDFValue])
    case dict(PDFDict)
    /// An object in the graph. This writes a missing object as null.
    case ref(Int)

    var array: [PDFValue]? { if case .array(let values) = self { values } else { nil } }
    var ref: Int? { if case .ref(let id) = self { id } else { nil } }
    var name: String? { if case .name(let name) = self { name } else { nil } }
    var string: Data? { if case .string(let data) = self { data } else { nil } }
    var int: Int? {
        switch self {
        case .int(let value): value
        case .real(let value): Int(exactly: value.rounded())
        default: nil
        }
    }
    var isTrue: Bool { self == .bool(true) }
}

struct PDFObject {
    enum Body {
        case original(CGPDFStreamRef)
        case data(Data)
    }
    var dict: PDFDict
    /// Only streams have this value.
    var body: Body?
}

/// The objects of one or more PDFs. Each dictionary has its own id. Arrays and plain values are in the dictionaries.
/// Only one task uses this object.
struct PDFGraph {
    struct Page {
        var id: Int
        /// The visible part, before rotation.
        let box: CGRect
        let rotation: Int
    }

    struct Source {
        /// Keeps the streams readable.
        let document: CGPDFDocument
        let catalog: Int
        let info: Int?
        var pages: [Page]
        let ids: [PDFPointer: Int]
    }

    var objects: [Int: PDFObject] = [:]
    private(set) var nextID = 1

    mutating func add(_ dict: PDFDict, body: PDFObject.Body? = nil) -> Int {
        defer { nextID += 1 }
        objects[nextID] = PDFObject(dict: dict, body: body)
        return nextID
    }

    func dict(_ value: PDFValue?) -> PDFDict? {
        switch value {
        case .ref(let id): objects[id]?.dict
        case .dict(let dict): dict
        default: nil
        }
    }

    /// Nil if this is not possible to know.
    func samplesPerPixel(_ colorSpace: PDFValue?) -> Int? {
        let parts = colorSpace?.array
        switch colorSpace?.name ?? parts?.first?.name {
        case "DeviceGray", "CalGray", "Indexed", "Separation": return 1
        case "DeviceRGB", "CalRGB", "Lab": return 3
        case "DeviceCMYK": return 4
        case "ICCBased": return parts?.count == 2 ? dict(parts?[1])?["N"]?.int : nil
        default: return nil
        }
    }

    // MARK: Reading

    mutating func load(_ document: CGPDFDocument, checkCancelled: () throws -> Void = {}) throws -> Source {
        guard let catalog = document.catalog else { throw Problem("This PDF is damaged and cannot be opened") }
        var reader = Reader(nextID: nextID)
        let catalogID = reader.id(of: catalog)
        let infoID = document.info.map { reader.id(of: $0) }
        let pageCount = document.numberOfPages
        let found = try (0..<pageCount).map { index in
            guard let page = document.page(at: index + 1), let dictionary = page.dictionary else {
                throw Problem("Page \(index + 1) is damaged, so this PDF cannot be used")
            }
            let media = page.getBoxRect(.mediaBox)
            let visible = page.getBoxRect(.cropBox).intersection(media)
            return Page(id: reader.id(of: dictionary), box: visible.isEmpty ? media : visible,
                        rotation: Self.quarterTurns(Int(page.rotationAngle)))
        }
        while let (id, dictionary, stream) = reader.waiting.popLast() {
            if id % 500 == 0 { try checkCancelled() }
            objects[id] = PDFObject(dict: reader.read(dictionary), body: stream.map { .original($0) })
            guard !reader.isTooLarge else { throw Problem("This PDF is too complex to open safely") }
        }
        nextID = reader.nextID

        // This writes inherited values into each page, because the pages get a new parent.
        var pages = found
        var used = Set<Int>()
        for index in pages.indices {
            var page = objects[pages[index].id]?.dict ?? [:]
            for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where page[key] == nil {
                page[key] = inherited(key, from: page["Parent"])
            }
            page["Type"] = .name("Page")
            // If the same page is in the list two times, it becomes two pages.
            if used.insert(pages[index].id).inserted { objects[pages[index].id]?.dict = page } else { pages[index].id = add(page) }
        }
        return Source(document: document, catalog: catalogID, info: infoID, pages: pages, ids: reader.ids)
    }

    private func inherited(_ key: String, from parent: PDFValue?) -> PDFValue? {
        var parent = parent
        for _ in 0..<100 {
            guard let node = dict(parent) else { return nil }
            if let value = node[key] { return value }
            parent = node["Parent"]
        }
        return nil
    }

    /// 0, 90, 180 or 270.
    static func quarterTurns(_ degrees: Int) -> Int { (((degrees / 90) % 4 + 4) % 4) * 90 }

    /// Copies Core Graphics objects. It uses a list and does not call itself. A long chain, such as thousands of
    /// bookmarks, would use all of the stack.
    private struct Reader {
        var nextID: Int
        var ids: [PDFPointer: Int] = [:]
        var waiting: [(Int, CGPDFDictionaryRef, CGPDFStreamRef?)] = []
        /// In a malicious file, lists in lists can multiply without a limit.
        static let maximumListed = 10_000_000
        private var listed = 0
        var isTooLarge: Bool { listed > Self.maximumListed }

        init(nextID: Int) { self.nextID = nextID }

        mutating func id(of dictionary: CGPDFDictionaryRef) -> Int {
            if let id = ids[PDFPointer(dictionary)] { return id }
            defer { nextID += 1 }
            ids[PDFPointer(dictionary)] = nextID
            waiting.append((nextID, dictionary, nil))
            return nextID
        }

        mutating func id(of stream: CGPDFStreamRef) -> Int? {
            if let id = ids[PDFPointer(stream)] { return id }
            guard let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
            defer { nextID += 1 }
            ids[PDFPointer(stream)] = nextID
            waiting.append((nextID, dictionary, stream))
            return nextID
        }

        mutating func read(_ dictionary: CGPDFDictionaryRef) -> PDFDict {
            var entries: [(String, CGPDFObjectRef)] = []
            CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
                entries.append((Self.text(key), value))
                return true
            }, nil)
            var result = PDFDict(minimumCapacity: entries.count)
            for (key, object) in entries { result[key] = value(object, depth: 0) }
            return result
        }

        private static func text(_ name: UnsafePointer<CChar>) -> String {
            String(bytes: UnsafeRawBufferPointer(start: name, count: strlen(name)), encoding: .isoLatin1) ?? ""
        }

        private mutating func value(_ object: CGPDFObjectRef, depth: Int) -> PDFValue {
            switch CGPDFObjectGetType(object) {
            case .boolean:
                var value: CGPDFBoolean = 0
                return CGPDFObjectGetValue(object, .boolean, &value) ? .bool(value != 0) : .null
            case .integer:
                var value: CGPDFInteger = 0
                return CGPDFObjectGetValue(object, .integer, &value) ? .int(value) : .null
            case .real:
                var value: CGPDFReal = 0
                return CGPDFObjectGetValue(object, .real, &value) ? .real(value) : .null
            case .name:
                var value: UnsafePointer<CChar>?
                return CGPDFObjectGetValue(object, .name, &value) ? value.map { .name(Self.text($0)) } ?? .null : .null
            case .string:
                var value: CGPDFStringRef?
                guard CGPDFObjectGetValue(object, .string, &value), let value else { return .null }
                guard let bytes = CGPDFStringGetBytePtr(value) else { return .string(Data()) }
                return .string(Data(bytes: bytes, count: CGPDFStringGetLength(value)))
            case .array:
                var value: CGPDFArrayRef?
                // An array that contains itself would never end.
                guard depth < 50, CGPDFObjectGetValue(object, .array, &value), let value else { return .null }
                listed += CGPDFArrayGetCount(value)
                guard !isTooLarge else { return .null }
                return .array((0..<CGPDFArrayGetCount(value)).map { index in
                    var item: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(value, index, &item), let item else { return .null }
                    return self.value(item, depth: depth + 1)
                })
            case .dictionary:
                var value: CGPDFDictionaryRef?
                return CGPDFObjectGetValue(object, .dictionary, &value) ? value.map { .ref(id(of: $0)) } ?? .null : .null
            case .stream:
                var value: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &value), let value, let id = id(of: value) else { return .null }
                return .ref(id)
            default:
                return .null
            }
        }
    }

    // MARK: Pages

    /// Makes a new page list and puts it in the catalog.
    mutating func setPages(_ ids: [Int], in catalog: Int) {
        let root = add(["Type": .name("Pages"), "Count": .int(ids.count), "Kids": .array(ids.map(PDFValue.ref))])
        for id in ids { objects[id]?.dict["Parent"] = .ref(root) }
        objects[catalog]?.dict["Pages"] = .ref(root)
        objects[catalog]?.dict["Type"] = .name("Catalog")
    }
}

/// The target object of a Core Graphics reference. The same object has the same pointer while the document is open.
struct PDFPointer: Hashable {
    private let bits: Int
    init(_ dictionary: CGPDFDictionaryRef) { bits = unsafeBitCast(dictionary, to: Int.self) }
    init(_ stream: CGPDFStreamRef) { bits = unsafeBitCast(stream, to: Int.self) }
}
