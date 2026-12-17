import Core
import CoreGraphics
import Foundation
import ImageIO
import zlib

/// Stream data for a file, with the keys that tell how to read it.
struct EncodedStream {
    var data: Data
    var filter: String?
    var parameters: PDFDict?
}

/// Stream data from Core Graphics. It unpacks all data except JPEG and JPEG 2000.
struct DecodedStream {
    let data: Data
    let format: CGPDFDataFormat

    init(data: Data, format: CGPDFDataFormat = .raw) {
        self.data = data
        self.format = format
    }

    init(_ stream: CGPDFStreamRef) throws {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) else {
            throw Problem("Part of this PDF is damaged or packed in an unknown way, so it cannot be copied safely")
        }
        self.init(data: data as Data, format: format)
    }
}

enum StreamCoding {
    /// Packs a stream again but does not change its contents.
    static func encode(_ stream: DecodedStream, dict: PDFDict, in graph: PDFGraph) -> EncodedStream {
        let last = lastFilter(dict, in: graph)
        switch stream.format {
        case .jpegEncoded: return EncodedStream(data: stream.data, filter: "DCTDecode", parameters: last?.parameters)
        case .JPEG2000: return EncodedStream(data: stream.data, filter: "JPXDecode", parameters: last?.parameters)
        default: break
        }
        // A black and white scan. Fax compression is the best method here, and these scans usually have it already.
        if let width = dict["Width"]?.int, let height = dict["Height"]?.int,
           dict["ImageMask"]?.isTrue == true
               || dict["BitsPerComponent"]?.int == 1 && graph.samplesPerPixel(dict["ColorSpace"]) == 1,
           let fax = fax(stream.data, width: width, height: height) {
            let flat = deflate(stream.data)
            return fax.data.count < flat.data.count ? fax : flat
        }
        if let parameters = last?.parameters, let predictor = parameters["Predictor"]?.int, predictor > 1,
           parameters["BitsPerComponent"]?.int ?? 8 == 8 {
            let colors = parameters["Colors"]?.int ?? 1, columns = parameters["Columns"]?.int ?? 1
            return deflatePredicted(stream.data, columns: columns, colors: colors) ?? deflate(stream.data)
        }
        return deflate(stream.data)
    }

    private static func lastFilter(_ dict: PDFDict, in graph: PDFGraph) -> (name: String?, parameters: PDFDict?)? {
        guard let filter = dict["Filter"] else { return nil }
        let parameters = dict["DecodeParms"]
        if let filters = filter.array {
            let last = parameters?.array.flatMap { $0.count == filters.count ? $0.last : nil }
            return (filters.last?.name, graph.dict(last).flatMap(direct))
        }
        return (filter.name, graph.dict(parameters).flatMap(direct))
    }

    /// Only plain values such as numbers. Thus they can be in the dictionary of the stream.
    private static func direct(_ dict: PDFDict) -> PDFDict? {
        let plain = dict.filter { $0.value.ref == nil && $0.key != "Type" }
        return plain.isEmpty ? nil : plain
    }

    static func deflate(_ data: Data) -> EncodedStream {
        var count = compressBound(uLong(data.count))
        var output = Data(count: Int(count))
        let status = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compress2(target.bindMemory(to: Bytef.self).baseAddress, &count,
                          source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), 7)
            }
        }
        guard status == Z_OK, count < data.count else { return EncodedStream(data: data) }
        return EncodedStream(data: output.prefix(Int(count)), filter: "FlateDecode")
    }

    /// Stores each byte as its difference from an adjacent byte, as PNG does. This is much smaller for screenshots
    /// and drawings.
    static func deflatePredicted(_ data: Data, columns: Int, colors: Int) -> EncodedStream? {
        let row = columns.multipliedReportingOverflow(by: colors).partialValue
        guard columns > 0, (1...32).contains(colors), row > 0, data.count >= row, data.count % row == 0 else { return nil }
        let rows = data.count / row
        var output = [UInt8](repeating: 0, count: rows * (row + 1))
        data.withUnsafeBytes { input in
            for y in 0..<rows {
                let from = y * row, to = y * (row + 1) + 1
                var sumOfSub = 0, sumOfUp = 0
                for x in 0..<row {
                    let value = input[from + x]
                    sumOfSub += distance(value &- (x >= colors ? input[from + x - colors] : 0))
                    sumOfUp += distance(value &- (y > 0 ? input[from + x - row] : 0))
                }
                let isUp = sumOfUp <= sumOfSub
                output[to - 1] = isUp ? 2 : 1
                for x in 0..<row {
                    let neighbor = isUp ? (y > 0 ? input[from + x - row] : 0) : (x >= colors ? input[from + x - colors] : 0)
                    output[to + x] = input[from + x] &- neighbor
                }
            }
        }
        var packed = deflate(Data(output))
        guard packed.filter != nil else { return nil }
        packed.parameters = ["Predictor": .int(15), "Colors": .int(colors), "Columns": .int(columns)]
        return packed
    }

    private static func distance(_ difference: UInt8) -> Int { Int(min(difference, 0 &- difference)) }

    /// CCITT group 4. ImageIO makes a TIFF with it, and this code gets the fax data from the TIFF.
    static func fax(_ data: Data, width: Int, height: Int) -> EncodedStream? {
        guard width > 0, height > 0, width < 65_536, height < 65_536 else { return nil }
        let row = (width + 7) / 8
        // Less than one more row is padding. A larger quantity shows that the dictionary is not correct.
        guard (0..<row + 1).contains(data.count - row * height),
              let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let file = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(file, "public.tiff" as CFString, 1, nil) else { return nil }
        let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 4]]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), let strip = TIFFStrip(file as Data), strip.isBlackZero else { return nil }
        return EncodedStream(data: strip.data, filter: "CCITTFaxDecode", parameters: [
            "K": .int(-1), "Columns": .int(width), "Rows": .int(height), "BlackIs1": .bool(true),
        ])
    }

    /// The data of a TIFF that contains one group 4 strip. Nil for all other TIFFs.
    private struct TIFFStrip {
        let data: Data
        let isBlackZero: Bool

        init?(_ file: Data) {
            let bytes = [UInt8](file)
            guard bytes.count > 8, bytes[0] == bytes[1], bytes[0] == 0x4D || bytes[0] == 0x49 else { return nil }
            func number(at position: Int, size: Int) -> Int? {
                guard position >= 0, position + size <= bytes.count else { return nil }
                let part = bytes[position..<position + size]
                return (bytes[0] == 0x4D ? Array(part) : part.reversed()).reduce(0) { $0 << 8 | Int($1) }
            }
            guard let directory = number(at: 4, size: 4), let count = number(at: directory, size: 2) else { return nil }
            var tags: [Int: Int] = [:]
            for index in 0..<count {
                let entry = directory + 2 + index * 12
                guard let tag = number(at: entry, size: 2), let type = number(at: entry + 2, size: 2),
                      let value = number(at: entry + 8, size: type == 3 ? 2 : 4) else { return nil }
                if tag == 273, number(at: entry + 4, size: 4) != 1 { return nil }
                tags[tag] = value
            }
            guard tags[259] == 4, tags[266] ?? 1 == 1, let start = tags[273], let length = tags[279],
                  start + length <= bytes.count else { return nil }
            data = Data(bytes[start..<start + length])
            isBlackZero = tags[262] == 1
        }
    }
}
