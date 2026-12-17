import CoreGraphics
import Foundation
import ImageIO

/// The limit for the reduction of pictures. Text, drawings and fonts do not change. The app only packs them better.
enum CompressionLevel: String, CaseIterable, Sendable {
    case balanced, smallest

    /// Sharp enough for a printer, or only for a screen.
    var pixelsPerInch: Double { self == .balanced ? 150 : 96 }
    var quality: Double { self == .balanced ? 0.6 : 0.4 }
}

extension PDFGraph {
    /// Data that no reader shows: private data of the program that made the PDF, and thumbnails.
    mutating func dropPrivateData() {
        for (id, object) in objects where object.dict["PieceInfo"] != nil || object.dict["Thumb"] != nil {
            objects[id]?.dict["PieceInfo"] = nil
            if object.dict["Type"]?.name == "Page" { objects[id]?.dict["Thumb"] = nil }
        }
    }

    /// Pictures in the resources of objects that are not in `scanned`. Their visible size is unknown.
    func pictures(outside scanned: Set<Int>) -> Set<Int> {
        func references(_ value: PDFValue) -> [Int] {
            switch value {
            case .ref(let id): [id]
            case .array(let values): values.flatMap(references)
            case .dict(let dict): dict.values.flatMap(references)
            default: []
            }
        }
        // The resource lists of scanned objects also belong to the scan.
        var known = scanned
        for id in scanned {
            guard let resources = objects[id]?.dict["Resources"] else { continue }
            known.formUnion(references(resources))
            for kind in (dict(resources) ?? [:]).values { if let list = kind.ref { known.insert(list) } }
        }
        // A stamp can use a drawing that a page also uses. Thus this follows the drawings of all other objects.
        var found = Set<Int>()
        var waiting = objects.keys.filter { !known.contains($0) && objects[$0]?.dict["Type"]?.name != "Pages" }
        var seen = Set(waiting)
        while let id = waiting.popLast() {
            guard let object = objects[id]?.dict else { continue }
            let lists = (dict(dict(object["Resources"])?["XObject"]) ?? [:]).values.flatMap(references)
            for next in object.values.flatMap(references) + lists {
                switch objects[next]?.dict["Subtype"]?.name {
                case "Image":
                    found.insert(next)
                    if let mask = objects[next]?.dict["SMask"]?.ref { found.insert(mask) }
                case "Form": if seen.insert(next).inserted { waiting.append(next) }
                default: break
                }
            }
        }
        return found
    }

    /// Makes one picture smaller. Returns nil if this does not help or would change how the picture looks.
    /// `size` is the largest visible size, in points.
    func shrink(_ dict: PDFDict, _ stream: DecodedStream, shownAt size: CGSize?, isMask: Bool, level: CompressionLevel)
        -> (PDFDict, EncodedStream)? {
        // Pictures with color keys, unusual value ranges or premultiplied masks need their exact values.
        guard dict["Subtype"]?.name == "Image", dict["ImageMask"]?.isTrue != true, dict["Decode"] == nil,
              dict["Mask"]?.array == nil, dict["Matte"] == nil, self.dict(dict["SMask"])?["Matte"] == nil,
              let width = dict["Width"]?.int, let height = dict["Height"]?.int, (1...200_000).contains(width), (1...200_000).contains(height),
              dict["BitsPerComponent"]?.int ?? 8 == 8,
              let samples = samplesPerPixel(dict["ColorSpace"]), samples == 1 || samples == 3,
              dict["ColorSpace"]?.array?.first?.name.map({ ["ICCBased", "CalRGB", "CalGray"].contains($0) }) ?? true
        else { return nil }

        // This keeps the values and only changes the scale, because the PDF gives the colors for the values.
        let space = samples == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let wasJPEG = stream.format == .jpegEncoded
        let picture: CGImage?
        if wasJPEG {
            guard dict["DecodeParms"] == nil, let file = CGImageSourceCreateWithData(stream.data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(file, 0, nil), image.colorSpace?.numberOfComponents == samples,
                  image.bitsPerComponent == 8 else { return nil }
            picture = image.copy(colorSpace: space)
        } else {
            guard stream.format == .raw, stream.data.count >= width * height * samples,
                  let provider = CGDataProvider(data: stream.data as CFData) else { return nil }
            picture = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * samples, bytesPerRow: width * samples,
                space: space, bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let picture else { return nil }

        let target = Self.reducedSize(width: width, height: height, shownAt: size, pixelsPerInch: level.pixelsPerInch)
        guard let context = CGContext(
            data: nil, width: target.width, height: target.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: samples == 1 ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))

        var best: EncodedStream?
        // JPEG causes marks around the edge of a mask. Lossless pictures stay lossless if the file is as small.
        if !isMask { best = Self.jpeg(context, quality: level.quality) }
        if !wasJPEG, let exact = Self.samples(of: context, perPixel: samples) {
            for packed in [StreamCoding.deflate(exact), StreamCoding.deflatePredicted(exact, columns: target.width, colors: samples)] {
                if let packed, packed.data.count <= best?.data.count ?? .max { best = packed }
            }
        }
        // A reduction of a few percent is not a good reason to lose quality.
        let unchanged = StreamCoding.encode(stream, dict: dict, in: self)
        guard let best, Double(best.data.count) < Double(unchanged.data.count) * 0.9 else { return nil }
        var result = dict
        result["Width"] = .int(target.width)
        result["Height"] = .int(target.height)
        result["BitsPerComponent"] = .int(8)
        return (result, best)
    }

    static func reducedSize(width: Int, height: Int, shownAt size: CGSize?, pixelsPerInch: Double) -> (width: Int, height: Int) {
        guard let size, size.width > 0, size.height > 0 else { return (width, height) }
        let scale = max(size.width / 72 * pixelsPerInch / Double(width), size.height / 72 * pixelsPerInch / Double(height))
        // A small reduction makes the picture less sharp but saves little space.
        guard scale < 0.8 else { return (width, height) }
        return (max(Int((Double(width) * scale).rounded(.up)), 1), max(Int((Double(height) * scale).rounded(.up)), 1))
    }

    private static func jpeg(_ context: CGContext, quality: Double) -> EncodedStream? {
        let file = NSMutableData()
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithData(file, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { return nil }
        return EncodedStream(data: file as Data, filter: "DCTDecode")
    }

    private static func samples(of context: CGContext, perPixel: Int) -> Data? {
        guard let start = context.data else { return nil }
        let bytes = start.assumingMemoryBound(to: UInt8.self)
        let stride = context.bitsPerPixel / 8
        var output = Data(capacity: context.width * context.height * perPixel)
        for y in 0..<context.height {
            let row = bytes + y * context.bytesPerRow
            if stride == perPixel { output.append(row, count: context.width * perPixel); continue }
            for x in 0..<context.width { output.append(row + x * stride, count: perPixel) }
        }
        return output
    }
}

/// Finds the visible size of each picture. It follows the drawing commands of each page.
struct PicturePlacements {
    private(set) var sizes: [PDFPointer: CGSize] = [:]
    /// Pictures that are the transparency mask of a different picture.
    private(set) var masks: Set<PDFPointer> = []
    /// Drawings that the scan followed.
    private(set) var forms: Set<PDFPointer> = []

    mutating func scan(_ page: CGPDFPage) {
        let scan = Scan()
        // Large posters have a unit that is larger than one point.
        var unit: CGPDFReal = 1
        if let dictionary = page.dictionary, CGPDFDictionaryGetNumber(dictionary, "UserUnit", &unit), unit > 0 {
            scan.move(CGAffineTransform(scaleX: unit, y: unit))
        }
        guard let table = CGPDFOperatorTableCreate() else { return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in Scan.from(info)?.save() }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in Scan.from(info)?.restore() }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let matrix = Scan.matrix(scanner) else { return }
            Scan.from(info)?.move(matrix)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            Scan.from(info)?.draw(name, in: CGPDFScannerGetContentStream(scanner))
        }
        scan.table = table
        let content = CGPDFContentStreamCreateWithPage(page)
        scan.run(content)
        CGPDFContentStreamRelease(content)
        for (picture, size) in scan.sizes {
            let known = sizes[picture] ?? .zero
            sizes[picture] = CGSize(width: max(known.width, size.width), height: max(known.height, size.height))
        }
        masks.formUnion(scan.masks)
        forms.formUnion(scan.forms)
    }

    private final class Scan {
        var table: CGPDFOperatorTableRef?
        var sizes: [PDFPointer: CGSize] = [:]
        var masks: Set<PDFPointer> = []
        private var matrix = CGAffineTransform.identity
        private var saved: [CGAffineTransform] = []
        private(set) var forms: Set<PDFPointer> = []
        private struct Visit: Hashable { let form: PDFPointer, a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat }
        /// A drawing that shows again with the same scale gives the same sizes.
        private var visits: Set<Visit> = []
        private var depth = 0
        /// In a malicious file, drawings in drawings can multiply without a limit.
        private var formsLeft = 20_000

        static func from(_ info: UnsafeMutableRawPointer?) -> Scan? {
            info.map { Unmanaged<Scan>.fromOpaque($0).takeUnretainedValue() }
        }

        static func matrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
            var values = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() {
                guard CGPDFScannerPopNumber(scanner, &values[index]) else { return nil }
            }
            return CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
        }

        func run(_ content: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
            withExtendedLifetime(self) { _ = CGPDFScannerScan(scanner) }
            CGPDFScannerRelease(scanner)
        }

        func save() { saved.append(matrix) }
        func restore() { if let last = saved.popLast() { matrix = last } }
        func move(_ change: CGAffineTransform) { matrix = change.concatenating(matrix) }

        func draw(_ name: UnsafePointer<CChar>, in content: CGPDFContentStreamRef) {
            var found: CGPDFStreamRef?
            guard let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &found), let found,
                  let dictionary = CGPDFStreamGetDictionary(found) else { return }
            var kind: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &kind), let kind else { return }
            switch String(cString: kind) {
            case "Image":
                let size = CGSize(width: hypot(matrix.a, matrix.b), height: hypot(matrix.c, matrix.d))
                note(found, size)
                var mask: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(dictionary, "SMask", &mask), let mask {
                    note(mask, size)
                    masks.insert(PDFPointer(mask))
                }
            case "Form":
                let visit = Visit(form: PDFPointer(found), a: matrix.a, b: matrix.b, c: matrix.c, d: matrix.d)
                guard depth < 12, formsLeft > 0, !Task.isCancelled, visits.insert(visit).inserted else { return }
                forms.insert(PDFPointer(found))
                formsLeft -= 1
                depth += 1
                let before = (matrix, saved)
                var values: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dictionary, "Matrix", &values), let values, CGPDFArrayGetCount(values) == 6 {
                    let numbers = (0..<6).map { index in
                        var number: CGPDFReal = 0
                        CGPDFArrayGetNumber(values, index, &number)
                        return number
                    }
                    move(CGAffineTransform(a: numbers[0], b: numbers[1], c: numbers[2], d: numbers[3], tx: numbers[4], ty: numbers[5]))
                }
                var resources: CGPDFDictionaryRef?
                CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
                let inner = CGPDFContentStreamCreateWithStream(found, resources ?? dictionary, content)
                run(inner)
                CGPDFContentStreamRelease(inner)
                (matrix, saved) = before
                depth -= 1
            default: break
            }
        }

        private func note(_ picture: CGPDFStreamRef, _ size: CGSize) {
            let known = sizes[PDFPointer(picture)] ?? .zero
            sizes[PDFPointer(picture)] = CGSize(width: max(known.width, size.width), height: max(known.height, size.height))
        }
    }
}
