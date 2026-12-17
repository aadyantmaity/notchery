import CoreGraphics
import Foundation

extension PDFGraph {
    /// The change that a tool can make to a stream before the write. Returns nil to keep the stream.
    typealias Recode = (_ id: Int, _ object: PDFObject, _ stream: DecodedStream) throws -> (PDFDict, EncodedStream)?

    /// Saves all objects that the catalog refers to. It does not save other objects, such as removed pages.
    /// `report` gets a value from 0 to 1. It throws an error to stop the work.
    func write(
        to url: URL, catalog: Int, info: Int? = nil, recode: Recode? = nil, report: (Double) throws -> Void = { _ in }
    ) throws {
        let order = try reachable(from: [catalog] + (info.map { [$0] } ?? []), report: report)
        var numbers: [Int: Int] = [:]
        for (index, id) in order.enumerated() { numbers[id] = index + 1 }
        // Streams are almost all of the work. Thus the progress counts streams.
        let streamCount = order.count { objects[$0]?.body != nil }

        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        var output = Output(file: try FileHandle(forWritingTo: url))
        defer { try? output.file.close() }
        // The second line tells old programs that the file is binary.
        try output.append(Data("%PDF-1.7\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))

        var places: [Int: Place] = [:]
        var nextNumber = order.count + 1
        var small: [(number: Int, text: Data)] = []

        /// Puts a maximum of 200 small objects in one packed stream.
        func flush() throws {
            guard !small.isEmpty else { return }
            var index = Data(), content = Data()
            for (position, object) in small.enumerated() {
                index.append(Data("\(object.number) \(content.count) ".utf8))
                content.append(object.text)
                content.append(0x0A)
                places[object.number] = .packed(in: nextNumber, position: position)
            }
            let packed = StreamCoding.deflate(index + content)
            let dict: PDFDict = ["Type": .name("ObjStm"), "N": .int(small.count), "First": .int(index.count)]
            places[nextNumber] = .offset(output.count)
            try output.append(Self.streamObject(nextNumber, dict, packed, numbers: numbers))
            nextNumber += 1
            small.removeAll(keepingCapacity: true)
        }

        var streamsDone = 0
        for (index, id) in order.enumerated() {
            guard let object = objects[id] else { continue }
            let number = index + 1
            guard let body = object.body else {
                var text = Data()
                Self.append(.dict(object.dict), to: &text, numbers: numbers)
                small.append((number, text))
                if small.count == 200 { try flush() }
                continue
            }
            try report(Double(streamsDone) / Double(max(streamCount, 1)))
            streamsDone += 1
            try autoreleasepool {
                let stream = switch body {
                case .original(let original): try DecodedStream(original)
                case .data(let data): DecodedStream(data: data)
                }
                let (dict, encoded) = try recode?(id, object, stream)
                    ?? (object.dict, StreamCoding.encode(stream, dict: object.dict, in: self))
                places[number] = .offset(output.count)
                try output.append(Self.streamObject(number, dict, encoded, numbers: numbers))
            }
        }
        try flush()

        let start = output.count
        places[nextNumber] = .offset(start)
        var table = Data([0] + [UInt8](repeating: 0, count: 8) + [0xFF, 0xFF])
        for number in 1...nextNumber { table.append((places[number] ?? .free).entry) }
        var trailer: PDFDict = [
            "Type": .name("XRef"), "Size": .int(nextNumber + 1), "Root": .ref(catalog),
            "W": .array([.int(1), .int(8), .int(2)]),
        ]
        if let info { trailer["Info"] = .ref(info) }
        let fileID = PDFValue.string(withUnsafeBytes(of: UUID().uuid) { Data($0) })
        trailer["ID"] = .array([fileID, fileID])
        try output.append(Self.streamObject(nextNumber, trailer, StreamCoding.deflate(table), numbers: numbers))
        try output.append(Data("startxref\n\(start)\n%%EOF\n".utf8))
        try report(1)
    }

    private enum Place {
        case free, offset(Int), packed(in: Int, position: Int)

        var entry: Data {
            let (kind, first, second): (UInt8, Int, Int) = switch self {
            case .free: (0, 0, 0xFFFF)
            case .offset(let offset): (1, offset, 0)
            case .packed(let stream, let position): (2, stream, position)
            }
            return Data([kind]) + withUnsafeBytes(of: UInt64(first).bigEndian) { Data($0) }
                + withUnsafeBytes(of: UInt16(second).bigEndian) { Data($0) }
        }
    }

    private struct Output {
        let file: FileHandle
        private(set) var count = 0
        init(file: FileHandle) { self.file = file }
        mutating func append(_ data: Data) throws {
            try file.write(contentsOf: data)
            count += data.count
        }
    }

    private func reachable(from roots: [Int], report: (Double) throws -> Void) throws -> [Int] {
        var seen = Set<Int>(), order: [Int] = [], waiting = Array(roots.reversed())
        func visit(_ value: PDFValue) {
            switch value {
            case .ref(let id): waiting.append(id)
            case .array(let values): values.forEach(visit)
            case .dict(let dict): dict.values.forEach(visit)
            default: break
            }
        }
        while let id = waiting.popLast() {
            guard let object = objects[id], seen.insert(id).inserted else { continue }
            if order.count % 1000 == 0 { try report(0) }
            order.append(id)
            for (key, value) in object.dict where object.body == nil || !Self.codingKeys.contains(key) { visit(value) }
        }
        return order
    }

    /// These keys describe how the original was packed. Thus the code writes new keys.
    private static let codingKeys: Set<String> = ["Length", "Filter", "DecodeParms", "DL"]

    // MARK: Text form

    private static func streamObject(_ number: Int, _ dict: PDFDict, _ stream: EncodedStream, numbers: [Int: Int]) -> Data {
        var dict = dict.filter { !codingKeys.contains($0.key) }
        dict["Length"] = .int(stream.data.count)
        if let filter = stream.filter {
            dict["Filter"] = .name(filter)
            if let parameters = stream.parameters { dict["DecodeParms"] = .dict(parameters) }
        }
        var result = Data("\(number) 0 obj\n".utf8)
        append(.dict(dict), to: &result, numbers: numbers)
        result.append(Data("\nstream\n".utf8))
        result.append(stream.data)
        result.append(Data("\nendstream\nendobj\n".utf8))
        return result
    }

    static func append(_ value: PDFValue, to output: inout Data, numbers: [Int: Int]) {
        switch value {
        case .null: output.append(contentsOf: "null".utf8)
        case .bool(let value): output.append(contentsOf: (value ? "true" : "false").utf8)
        case .int(let value): output.append(contentsOf: String(value).utf8)
        case .real(let value): output.append(contentsOf: number(value).utf8)
        case .name(let name): append(name: name, to: &output)
        case .string(let string):
            output.append(0x28)
            for byte in string {
                switch byte {
                case 0x28, 0x29, 0x5C: output.append(contentsOf: [0x5C, byte])
                case 0x0D: output.append(contentsOf: "\\r".utf8)
                default: output.append(byte)
                }
            }
            output.append(0x29)
        case .array(let values):
            output.append(0x5B)
            for (index, value) in values.enumerated() {
                if index > 0 { output.append(0x20) }
                append(value, to: &output, numbers: numbers)
            }
            output.append(0x5D)
        case .dict(let dict):
            output.append(contentsOf: "<<".utf8)
            for (key, value) in dict.sorted(by: { $0.key < $1.key }) where value != .null {
                append(name: key, to: &output)
                output.append(0x20)
                append(value, to: &output, numbers: numbers)
            }
            output.append(contentsOf: ">>".utf8)
        case .ref(let id): output.append(contentsOf: (numbers[id].map { "\($0) 0 R" } ?? "null").utf8)
        }
    }

    private static func append(name: String, to output: inout Data) {
        output.append(0x2F)
        for scalar in name.unicodeScalars {
            let byte = UInt8(truncatingIfNeeded: scalar.value)
            if (33...126).contains(byte), !"()<>[]{}/%#".utf8.contains(byte) {
                output.append(byte)
            } else {
                output.append(contentsOf: String(format: "#%02X", byte).utf8)
            }
        }
    }

    /// PDF does not permit exponents.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let short = value.description
        if !short.contains("e"), short.utf8.count <= 12 { return short.hasSuffix(".0") ? String(short.dropLast(2)) : short }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}
