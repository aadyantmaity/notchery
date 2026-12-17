import Core
import AppKit

/// Draws an SVG with AppKit. AppKit does not load files that an SVG refers to.
///
/// AppKit crashes on an SVG with parts that refer to each other in a circle. It can also use hours for a small file
/// with many repeated parts. Thus this code reads the file first and refuses these two types.
struct SVGFile {
    private let data: Data
    /// In points, from the file.
    private let drawnSize: CGSize
    let hasMissingLinks: Bool

    static let fileSizeLimit = 20 << 20
    /// An SVG has no pixels. Thus this draws small icons larger than the size in the file.
    static let sensibleSide = 1024.0...4096.0

    static func isLikely(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "svg" { return true }
        guard let file = try? FileHandle(forReadingFrom: url), let start = try? file.read(upToCount: 4096) else { return false }
        return String(decoding: start, as: UTF8.self).contains("<svg")
    }

    init(_ url: URL) throws {
        guard let size = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.fileSizeLimit else {
            throw Problem("This SVG is too large to open safely.")
        }
        try self.init(data: Data(contentsOf: url))
    }

    init(data original: Data) throws {
        hasMissingLinks = try SVGCheck.run(original)
        let data = Self.withPlainGroups(original)
        guard let size = NSImage(data: data)?.size, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
            throw Problem("This SVG could not be read. It may be damaged.")
        }
        self.data = data
        drawnSize = size
    }

    /// AppKit does not draw the contents of links and of `switch`, which Illustrator writes. Thus they become usual groups.
    private static func withPlainGroups(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8), text.contains("</a>") || text.contains("</switch>") else { return data }
        return Data(text.replacing(/<(\/?)(a|switch)(?=[\s>\/])/) { "<\($0.1)g" }.utf8)
    }

    func size(longestSide: Double) -> PixelSize {
        let scale = longestSide / max(drawnSize.width, drawnSize.height)
        return PixelSize(width: max(Int((drawnSize.width * scale).rounded()), 1), height: max(Int((drawnSize.height * scale).rounded()), 1))
    }

    /// Two times the size in the file, with a limit.
    var defaultSize: PixelSize {
        let longest = max(drawnSize.width, drawnSize.height) * 2
        return size(longestSide: min(max(longest, Self.sensibleSide.lowerBound), Self.sensibleSide.upperBound))
    }

    func draw(_ size: PixelSize) throws -> CGImage {
        guard try estimatedTime(size) < Self.timeLimit else { throw Problem("This SVG is too complex to draw safely.") }
        return try picture(size)
    }

    /// A drawing cannot be cancelled. Thus the app refuses a drawing that would block the tool for long.
    static let timeLimit = 20.0

    /// Draws two small versions and calculates the time of the full version. Masks and filters need time for each pixel,
    /// and all other elements need almost the same time for all sizes.
    private func estimatedTime(_ size: PixelSize) throws -> Double {
        let side = 64.0, pixels = Double(size.width) * Double(size.height)
        guard Double(size.longest) > side * 4 else { return 0 }
        func time(_ longest: Double) throws -> (seconds: Double, pixels: Double) {
            let scale = longest / Double(size.longest)
            let small = PixelSize(width: max(Int(Double(size.width) * scale), 1), height: max(Int(Double(size.height) * scale), 1))
            let start = ContinuousClock.now
            _ = try picture(small)
            return ((ContinuousClock.now - start) / .seconds(1), Double(small.width * small.height))
        }
        _ = try time(side)
        let first = try time(side)
        guard first.seconds < Self.timeLimit / 4 else { return .infinity }
        let second = try time(side * 2)
        let perPixel = max(second.seconds - first.seconds, 0) / max(second.pixels - first.pixels, 1)
        // A short time is not exact. It must not refuse a usual file.
        guard second.seconds >= 0.05 else { return 0 }
        let estimate = first.seconds + perPixel * pixels
        guard estimate >= Self.timeLimit, Double(size.longest) > side * 16 else { return estimate }
        // Outlines become slower with the size, but not with the number of pixels. A larger test shows the difference.
        let third = try time(side * 8)
        let exact = max(third.seconds - second.seconds, 0) / max(third.pixels - second.pixels, 1)
        return third.seconds + exact * (pixels - third.pixels)
    }

    private func picture(_ size: PixelSize) throws -> CGImage {
        guard let image = NSImage(data: data), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Problem("This SVG could not be drawn.") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let result = context.makeImage() else { throw Problem("This SVG could not be drawn.") }
        return result
    }
}

/// Reads the structure of an SVG but does not draw it.
final class SVGCheck: NSObject, XMLParserDelegate {
    private final class Node {
        let name: String
        var references: [String]
        let tokens: [String]
        unowned let parent: Node?
        var weight = 1
        var children: [Node] = []
        init(name: String, references: [String], tokens: [String], parent: Node?) {
            self.parent = parent
            self.name = name
            self.references = references
            self.tokens = tokens
        }
    }

    /// This count includes copies.
    static let elementLimit = 200_000
    static let depthLimit = 100

    private var root: Node?
    private var stack: [Node] = []
    private var ids: [String: [Node]] = [:]
    private var styles = ""
    private var problem: Problem?
    private var hasMissingLinks = false
    private var costs: [String: Cost] = [:]
    private var open: Set<String> = []
    /// The references in a style sheet, by the class, id or element name that they apply to.
    private var styleReferences: [String: [StyleRule]] = [:]

    private struct StyleRule {
        let targets: [String]
        /// In `.photo rect`, the element must be in an element with the class `photo`.
        let ancestors: [String]

        func applies(to node: Node) -> Bool {
            ancestors.allSatisfy { token in sequence(first: node) { $0.parent }.dropFirst().contains { $0.tokens.contains(token) } }
        }
    }
    /// The size of the drawing in its own units.
    private var canvas = CGSize(width: 100, height: 100)

    private static let nested = Problem("This SVG contains a different drawing, so it cannot be drawn safely.")
    private static let tooComplex = Problem("This SVG is too complex to draw safely.")

    /// Tells if the SVG refers to pictures or parts in other files.
    static func run(_ data: Data) throws -> Bool {
        let check = SVGCheck()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = check
        let isValid = parser.parse()
        if let problem = check.problem { throw problem }
        guard isValid, let root = check.root, root.name == "svg" else {
            throw Problem("This SVG could not be read. It may be damaged.")
        }
        check.readStyles()
        _ = try check.cost(root, depth: 0)
        return check.hasMissingLinks
    }

    private func stop(_ parser: XMLParser, _ reason: Problem) {
        problem = problem ?? reason
        parser.abortParsing()
    }

    // MARK: Reading

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        // The app cannot examine elements in an entity.
        if value?.contains(where: { $0 == "<" || $0 == "&" }) == true { stop(parser, Self.tooComplex) }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let name = Self.local(elementName)
        guard stack.count < Self.depthLimit else { return stop(parser, Self.tooComplex) }
        var references: [String] = []
        var tokens = [name]
        var id: String?
        for (key, value) in attributes {
            switch Self.local(key) {
            case "href":
                let link = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if link.lowercased().hasPrefix("data:"), !Self.isPicture(link) { return stop(parser, Self.nested) }
                if link.hasPrefix("#") {
                    if name != "a" { references.append(String(link.dropFirst())) }
                } else if !link.hasPrefix("data:"), ["image", "use", "feImage"].contains(name) {
                    hasMissingLinks = true
                }
            case "id":
                id = value
                tokens.append("#\(value)")
            case "class": tokens += value.split(whereSeparator: \.isWhitespace).map { ".\($0)" }
            default: references += Self.targets(in: value)
            }
        }
        if root == nil { readCanvas(attributes) }
        let node = Node(name: name, references: references, tokens: tokens, parent: stack.last)
        if name == "filter" {
            guard let area = filterArea(attributes) else { return stop(parser, Self.tooComplex) }
            // All filters together also have a limit, because each one keeps its picture.
            node.weight = max(Int(area * 10), 1)
        }
        if let id { ids[id, default: []].append(node) }
        stack.last?.children.append(node)
        if root == nil { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        stack.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if stack.last?.name == "style" { styles += string } }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if stack.last?.name == "style" { styles += String(decoding: block, as: UTF8.self) }
    }

    /// The size of a filter region, in multiples of its shape or of the full drawing. Nil if it needs too much memory.
    private func filterArea(_ attributes: [String: String]) -> Double? {
        let isAbsolute = attributes["filterUnits"] == "userSpaceOnUse"
        func number(_ key: String, _ usual: Double, per length: Double) -> Double? {
            guard let text = attributes[key]?.trimmingCharacters(in: .whitespaces) else { return usual }
            if text.hasSuffix("%") { return Double(text.dropLast()).map { abs($0) / 100 } }
            return Double(text.prefix { "+-.eE0123456789".contains($0) }).map { abs($0) / (isAbsolute ? length : 1) }
        }
        guard let x = number("x", 0.1, per: canvas.width), let y = number("y", 0.1, per: canvas.height),
              let width = number("width", 1.2, per: canvas.width), let height = number("height", 1.2, per: canvas.height) else { return nil }
        // The region of a thin line can be much higher than the line, but then it is not much wider.
        let area = (x + width) * (y + height)
        return area <= (isAbsolute ? 25 : 400) ? area : nil
    }

    /// The check cannot examine an SVG in a data link. Thus only links to pictures with pixels are safe.
    private static func isPicture(_ link: String) -> Bool {
        guard let comma = link.firstIndex(of: ",") else { return false }
        let kind = link[..<comma].lowercased()
        guard ["data:image/png", "data:image/jpeg", "data:image/jpg", "data:image/gif", "data:image/webp"].contains(where: kind.hasPrefix),
              kind.contains(";base64") else { return false }
        let start = String(link[link.index(after: comma)...].filter { !$0.isWhitespace }.prefix(16))
        guard let bytes = Data(base64Encoded: start.padding(toLength: 16, withPad: "=", startingAt: 0)) ?? Data(base64Encoded: start) else { return false }
        return bytes.starts(with: [0x89, 0x50]) || bytes.starts(with: [0xFF, 0xD8]) || bytes.starts(with: Array("GIF8".utf8)) || bytes.starts(with: Array("RIFF".utf8))
    }

    private static func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    /// The ids in values such as `url(#shadow)`.
    static func targets(in value: String) -> [String] {
        // Most values with # are colors. This is much faster than the search.
        guard value.contains("#"), value.contains("(") else { return [] }
        return value.matches(of: /url\(\s*["']?\s*#([^"')\s]+)/.ignoresCase()).map { String($0.1) }
    }

    /// An id or a class is more exact than the name of an element.
    private static func exactName(_ part: Substring) -> String? {
        let names = part.matches(of: /[.#]?[\w-]+|\*/).map { String($0.0) }
        return names.first { $0.hasPrefix("#") } ?? names.first { $0.hasPrefix(".") } ?? names.first
    }

    private func readCanvas(_ attributes: [String: String]) {
        let box = (attributes["viewBox"] ?? "").split { $0 == " " || $0 == "," }.compactMap { Double($0) }
        func length(_ key: String) -> Double? { attributes[key].flatMap { Double($0.prefix { "+-.0123456789".contains($0) }) } }
        let size = box.count == 4 ? CGSize(width: box[2], height: box[3]) : CGSize(width: length("width") ?? 100, height: length("height") ?? 100)
        if size.width > 0, size.height > 0 { canvas = size }
    }

    private func readStyles() {
        for rule in styles.split(separator: "}") {
            guard let brace = rule.lastIndex(of: "{") else { continue }
            let targets = Self.targets(in: String(rule[brace...]))
            guard !targets.isEmpty else { continue }
            for selector in rule[..<brace].split(separator: ",") {
                // The last part is the element that gets the style.
                let parts = selector.split { " >\n\t\r".contains($0) }.compactMap(Self.exactName)
                guard let subject = parts.last else { continue }
                // `+` and `~` are for adjacent elements, which this check does not examine.
                let ancestors = selector.contains { "+~".contains($0) } ? [] : parts.dropLast().filter { $0 != "*" }
                styleReferences[subject, default: []].append(StyleRule(targets: targets, ancestors: ancestors))
            }
        }
    }

    // MARK: Counting

    /// The number of elements to draw and the depth of their nesting, after the app follows all references.
    private struct Cost {
        var elements = 0
        var depth = 0

        mutating func add(_ other: Cost) throws {
            elements += other.elements
            depth = max(depth, other.depth + 1)
            guard elements <= SVGCheck.elementLimit, depth <= SVGCheck.depthLimit else { throw SVGCheck.tooComplex }
        }
    }

    /// `depth` is the number of open calls. The limit must come before the next call, because the stack of a background
    /// thread is small.
    private func cost(_ node: Node, depth: Int) throws -> Cost {
        guard depth <= Self.depthLimit else { throw Self.tooComplex }
        var total = Cost(elements: node.weight)
        for child in node.children { try total.add(cost(child, depth: depth + 1)) }
        var references = node.references
        // Frequently, the same style rules apply to a gradient, its stops, and the shapes that use them.
        if !styleReferences.isEmpty, !["stop", "linearGradient", "radialGradient", "style", "defs"].contains(node.name) {
            references += (node.tokens + ["*"]).flatMap { styleReferences[$0] ?? [] }.filter { $0.applies(to: node) }.flatMap(\.targets)
        }
        for id in Set(references) { try total.add(cost(id: id, depth: depth + 1)) }
        return total
    }

    private func cost(id: String, depth: Int) throws -> Cost {
        if let known = costs[id] { return known }
        guard let nodes = ids[id] else { return Cost() }
        guard open.insert(id).inserted else { throw Problem("This SVG refers to itself in a circle, so it cannot be drawn.") }
        defer { open.remove(id) }
        var total = Cost()
        for node in nodes { try total.add(cost(node, depth: depth)) }
        costs[id] = total
        return total
    }
}
