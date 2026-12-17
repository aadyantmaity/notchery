import CoreGraphics
import Foundation

struct PageNumbering: Equatable, Sendable {
    enum Edge: Hashable, CaseIterable, Sendable { case top, bottom }
    enum Side: Hashable, CaseIterable, Sendable { case left, center, right }

    var edge = Edge.bottom
    var side = Side.center
    /// The number of the first page, also if that page does not show it.
    var start = 1
    var skipsFirst = false

    static let fontSize = 11.0
    static let margin = 28.0

    /// The number for a page. The first page is 0.
    func number(forPage index: Int) -> Int? { skipsFirst && index == 0 ? nil : start + index }

    /// Drawing commands that put the number in position. `box` is the visible part of the page before rotation.
    func drawing(_ number: Int, box: CGRect, rotation: Int) -> String {
        let text = String(number)
        let isSideways = rotation % 180 != 0
        // The page as the user sees it, from its bottom left corner.
        let seen = isSideways ? CGSize(width: box.height, height: box.width) : box.size
        let margin = min(Self.margin, seen.width / 8, seen.height / 8)
        // In Helvetica, each digit has a width of 0.556 and a height of approximately 0.72. The minus sign does not
        // occur.
        let width = Double(text.utf8.count) * 0.556 * Self.fontSize
        let x = switch side {
        case .left: margin
        case .center: (seen.width - width) / 2
        case .right: seen.width - margin - width
        }
        let y = edge == .bottom ? margin : seen.height - margin - 0.72 * Self.fontSize
        // This changes the position to the directions of the page. It also turns the text, thus the text is upright.
        let matrix = switch rotation {
        case 90: (0, 1, -1, 0, box.maxX - y, box.minY + x)
        case 180: (-1, 0, 0, -1, box.maxX - x, box.maxY - y)
        case 270: (0, -1, 1, 0, box.minX + y, box.maxY - x)
        default: (1, 0, 0, 1, box.minX + x, box.minY + y)
        }
        return "/Artifact BMC BT /\(Self.fontName) \(PDFGraph.number(Self.fontSize)) Tf 0 g "
            + "\(matrix.0) \(matrix.1) \(matrix.2) \(matrix.3) \(PDFGraph.number(matrix.4)) \(PDFGraph.number(matrix.5)) Tm "
            + "(\(text)) Tj ET EMC"
    }

    static let fontName = "NotcheryNumber"
}

extension PDFGraph {
    mutating func addPageNumbers(_ numbering: PageNumbering, to source: Source, report: (Double) throws -> Void = { _ in }) throws {
        let font = add([
            "Type": .name("Font"), "Subtype": .name("Type1"), "BaseFont": .name("Helvetica"), "Encoding": .name("WinAnsiEncoding"),
        ])
        for (index, page) in source.pages.enumerated() {
            try report(Double(index) / Double(source.pages.count))
            guard let number = numbering.number(forPage: index), var dict = objects[page.id]?.dict else { continue }
            let depth = source.document.page(at: index + 1).map(SavedStates.init) ?? SavedStates()
            let before = add([:], body: .data(Data(String(repeating: "q ", count: depth.opening).utf8)))
            let drawing = "\n" + String(repeating: "Q ", count: depth.closing) + numbering.drawing(number, box: page.box, rotation: page.rotation)
            let after = add([:], body: .data(Data(drawing.utf8)))
            let contents: [PDFValue] = dict["Contents"]?.array ?? dict["Contents"].map { [$0] } ?? []
            dict["Contents"] = .array([.ref(before)] + contents.filter { $0.ref != nil } + [.ref(after)])
            // Pages frequently share their resources. Thus this page gets its own copy.
            var resources = self.dict(dict["Resources"]) ?? [:]
            var fonts = self.dict(resources["Font"]) ?? [:]
            fonts[PageNumbering.fontName] = .ref(font)
            resources["Font"] = .dict(fonts)
            dict["Resources"] = .dict(resources)
            objects[page.id]?.dict = dict
        }
    }

    /// Adds to the current rotation. The first page is 0.
    mutating func rotate(_ source: Source, pages: Set<Int>, by degrees: Int) {
        for index in pages where source.pages.indices.contains(index) {
            let page = source.pages[index]
            objects[page.id]?.dict["Rotate"] = .int(Self.quarterTurns(page.rotation + degrees))
        }
    }
}

/// The drawing settings at the end of a page can have a movement or a scale. They would also apply to content that
/// we add after it.
/// This counts the necessary saves (`q`) before the page and restores (`Q`) after it, to get the first settings
/// back.
struct SavedStates: Equatable {
    var opening = 1
    var closing = 1

    init() {}

    init(_ page: CGPDFPage) {
        final class Counter { var depth = 0, lowest = 0 }
        let counter = Counter()
        guard let table = CGPDFOperatorTableCreate() else { return }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            Unmanaged<Counter>.fromOpaque(info).takeUnretainedValue().depth += 1
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let counter = Unmanaged<Counter>.fromOpaque(info).takeUnretainedValue()
            counter.depth -= 1
            counter.lowest = min(counter.lowest, counter.depth)
        }
        let content = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(counter).toOpaque())
        withExtendedLifetime(counter) { _ = CGPDFScannerScan(scanner) }
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(content)
        CGPDFOperatorTableRelease(table)
        opening = 1 - counter.lowest
        closing = counter.depth - counter.lowest + 1
    }
}
