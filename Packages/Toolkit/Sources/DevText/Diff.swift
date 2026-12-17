import Core
import Foundation

/// Compares two texts line by line. Then it marks the changes in each line.
enum Diff {
    /// A part of a line. It has a mark if it changed.
    struct Piece: Sendable, Equatable { var text: String; var isChanged: Bool }
    struct Line: Sendable, Equatable { let number: Int; let pieces: [Piece] }

    /// For the side-by-side layout. The two sides have a value for an equal line or a changed line.
    enum Row: Sendable, Equatable {
        case same(old: Line, new: Line)
        case changed(old: Line?, new: Line?)
        case skipped(Int)
    }

    struct Output: Sendable, Equatable {
        var rows: [Row] = []
        var added = 0
        var removed = 0
        var note = ""
        /// Changed or adjacent lines that do not show, because there are too many.
        var isCut = false
    }

    static let context = 3
    static let maximumRows = 4_000
    static let maximumLineLength = 1_000

    static func compare(_ old: String, _ new: String) -> Output {
        let a = Lines(old)
        let b = Lines(new)
        var ids: [Bytes: Int32] = [:]
        func number(_ lines: Lines) -> [Int32] {
            lines.ranges.map { range in
                let key = Bytes(lines.bytes[range])
                if let id = ids[key] { return id }
                ids[key] = Int32(ids.count)
                return Int32(ids.count - 1)
            }
        }
        let pairs = Matcher(number(a), number(b)).run()

        var output = Output()
        var aStart = 0
        var bStart = 0
        /// Equal lines that wait for a decision to show or hide them.
        var same: [(Int, Int)] = []
        var hasChange = false

        func add(_ row: Row) {
            if output.rows.count < maximumRows { output.rows.append(row) } else { output.isCut = true }
        }
        func flushSame(atEnd: Bool) {
            let head = hasChange ? min(context, same.count) : 0
            let tail = atEnd ? 0 : min(context, same.count - head)
            let hidden = same.count - head - tail
            func show(_ pair: (Int, Int)) { add(.same(old: a.line(pair.0), new: b.line(pair.1))) }
            // If there is only one hidden line, show it.
            if hidden <= 1 { same.forEach(show) } else {
                same.prefix(head).forEach(show)
                add(.skipped(hidden))
                same.suffix(tail).forEach(show)
            }
            same = []
        }
        func addChange(_ old: Range<Int>, _ new: Range<Int>) {
            guard !old.isEmpty || !new.isEmpty else { return }
            flushSame(atEnd: false)
            hasChange = true
            output.removed += old.count
            output.added += new.count
            guard output.rows.count < maximumRows else { output.isCut = true; return }
            changedRows(a, old, b, new).forEach(add)
        }
        for (i, j) in pairs {
            addChange(aStart..<i, bStart..<j)
            same.append((i, j))
            aStart = i + 1
            bStart = j + 1
        }
        addChange(aStart..<a.ranges.count, bStart..<b.ranges.count)

        let endings = a.usesCRLF != b.usesCRLF && !a.ranges.isEmpty && !b.ranges.isEmpty
        if hasChange {
            flushSame(atEnd: true)
            output.note = "\(counted(output.added, "line")) added, \(output.removed.formatted(.number.locale(Locale(identifier: "en_US")))) removed"
            if endings { output.note += ". The line endings differ too" }
            if output.isCut { output.note += ". Showing the first \(counted(maximumRows, "row"))" }
        } else if endings {
            output.note = "Only the line endings differ: one text uses Windows line breaks"
        } else if old.utf8.elementsEqual(new.utf8) {
            output.note = "The texts are the same"
        } else {
            output.note = "Only line breaks differ, such as one at the end"
        }
        return output
    }

    // MARK: Lines

    struct Bytes: Hashable {
        let value: ArraySlice<UInt8>
        init(_ value: ArraySlice<UInt8>) { self.value = value }
        static func == (a: Bytes, b: Bytes) -> Bool { a.value.elementsEqual(b.value) }
        func hash(into hasher: inout Hasher) { value.withUnsafeBytes { hasher.combine(bytes: $0) } }
    }

    /// This compares bytes, because Swift says that the two forms of é are equal.
    private struct Lines {
        let bytes: [UInt8]
        var ranges: [Range<Int>] = []
        var usesCRLF = false

        init(_ text: String) {
            bytes = Array(text.utf8)
            var start = 0
            for (index, byte) in bytes.enumerated() where byte == 0x0A {
                let hasReturn = index > start && bytes[index - 1] == 0x0D
                if hasReturn { usesCRLF = true }
                ranges.append(start..<(hasReturn ? index - 1 : index))
                start = index + 1
            }
            if start < bytes.count { ranges.append(start..<bytes.count) }
        }

        func text(_ index: Int) -> String {
            let range = ranges[index]
            return String(decoding: bytes[range.prefix(maximumLineLength * 4)], as: UTF8.self)
        }

        func line(_ index: Int) -> Line { Line(number: index + 1, pieces: [Piece(text: Diff.visible(bytes[ranges[index]]), isChanged: false)]) }
    }

    /// The parts of two lines to show. If the first change is after the limit, the parts start a little before it.
    /// This uses the full lines, because a minified file can have one very long line.
    private static func visibleParts(_ old: ArraySlice<UInt8>, _ new: ArraySlice<UInt8>) -> (String, String) {
        let short = (visible(old), visible(new))
        // Swift says that the two forms of é are equal. Thus this compares bytes.
        guard short.0.utf8.elementsEqual(short.1.utf8), !old.elementsEqual(new) else { return short }
        var start = max(0, zip(old, new).prefix { $0 == $1 }.count - 60)
        // Do not start in the middle of a character.
        while start > 0, old[old.startIndex + start] & 0xC0 == 0x80 { start -= 1 }
        return (visible(old, from: start), visible(new, from: start))
    }

    /// The part of a line from `start`, with a mark where the line is cut.
    private static func visible(_ line: ArraySlice<UInt8>, from start: Int = 0) -> String {
        let rest = line.dropFirst(start), limit = maximumLineLength * 4
        let text = shortened((start > 0 ? "…" : "") + String(decoding: rest.prefix(limit), as: UTF8.self))
        return rest.count > limit && !text.hasSuffix("…") ? text + "…" : text
    }

    static func shortened(_ text: String) -> String {
        text.count > maximumLineLength ? text.prefix(maximumLineLength) + "…" : text
    }

    // MARK: Changed lines

    private static func changedRows(_ a: Lines, _ old: Range<Int>, _ b: Lines, _ new: Range<Int>) -> [Row] {
        let oldTexts = old.prefix(maximumRows + 1).map(a.text)
        let newTexts = new.prefix(maximumRows + 1).map(b.text)
        var rows: [Row] = []
        var i = 0
        var j = 0
        for (x, y) in alignment(oldTexts, newTexts) {
            // Lines without a pair share rows. This uses less space.
            while i < x || j < y {
                rows.append(.changed(old: i < x ? a.line(old.lowerBound + i) : nil, new: j < y ? b.line(new.lowerBound + j) : nil))
                i = min(i + 1, x)
                j = min(j + 1, y)
            }
            if x < oldTexts.count, y < newTexts.count {
                let (left, right) = pieces(a.bytes[a.ranges[old.lowerBound + x]], b.bytes[b.ranges[new.lowerBound + y]])
                rows.append(.changed(old: Line(number: old.lowerBound + x + 1, pieces: left), new: Line(number: new.lowerBound + y + 1, pieces: right)))
                i = x + 1
                j = y + 1
            }
        }
        return rows
    }

    /// Makes pairs of similar lines, in sequence. The last pair is immediately after the two ends.
    private static func alignment(_ old: [String], _ new: [String]) -> [(Int, Int)] {
        let end = (old.count, new.count)
        guard !old.isEmpty, !new.isEmpty else { return [end] }
        guard old.count * new.count <= 2_500 else {
            return (0..<min(old.count, new.count)).filter { likeness(old[$0], new[$0]) >= 0.4 }.map { ($0, $0) } + [end]
        }
        let width = new.count + 1
        var best = [Double](repeating: 0, count: (old.count + 1) * width)
        var scores = [Double](repeating: 0, count: old.count * new.count)
        let oldWords = old.map(wordCounts)
        let newWords = new.map(wordCounts)
        for i in old.indices.reversed() {
            for j in new.indices.reversed() {
                let score = likeness(oldWords[i], newWords[j])
                scores[i * new.count + j] = score >= 0.4 ? score : -1
                best[i * width + j] = max(best[(i + 1) * width + j], best[i * width + j + 1], scores[i * new.count + j] + best[(i + 1) * width + j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < old.count, j < new.count {
            let score = scores[i * new.count + j]
            if score > 0, best[i * width + j] == score + best[(i + 1) * width + j + 1] {
                pairs.append((i, j)); i += 1; j += 1
            } else if best[i * width + j] == best[(i + 1) * width + j] { i += 1 } else { j += 1 }
        }
        return pairs + [end]
    }

    private static func wordCounts(_ text: String) -> [Substring: Int] {
        var counts: [Substring: Int] = [:]
        for word in words(text[...].prefix(400)) where word != " " { counts[word, default: 0] += 1 }
        return counts
    }

    private static func likeness(_ a: String, _ b: String) -> Double { likeness(wordCounts(a), wordCounts(b)) }

    /// The fraction of equal words, from 0 to 1.
    private static func likeness(_ a: [Substring: Int], _ b: [Substring: Int]) -> Double {
        let total = a.values.reduce(0, +) + b.values.reduce(0, +)
        guard total > 0 else { return 1 }
        return Double(a.reduce(0) { $0 + min($1.value, b[$1.key] ?? 0) } * 2) / Double(total)
    }

    /// Marks the words that are different between two versions of a line.
    static func pieces(_ old: String, _ new: String) -> ([Piece], [Piece]) {
        pieces(Array(old.utf8)[...], Array(new.utf8)[...])
    }

    private static func pieces(_ oldLine: ArraySlice<UInt8>, _ newLine: ArraySlice<UInt8>) -> ([Piece], [Piece]) {
        let (old, new) = visibleParts(oldLine, newLine)
        let a = words(old[...])
        let b = words(new[...])
        var ids: [Bytes: Int32] = [:]
        func number(_ words: [Substring]) -> [Int32] {
            words.map { word in
                let key = Bytes(Array(word.utf8)[...])
                if let id = ids[key] { return id }
                ids[key] = Int32(ids.count)
                return Int32(ids.count - 1)
            }
        }
        let pairs = Matcher(number(a), number(b)).run()
        let sharesText = pairs.contains { !a[$0.0].allSatisfy(\.isWhitespace) }
        // There are no equal words, thus the full line changed. A mark on all of it gives no information.
        guard sharesText || old.allSatisfy(\.isWhitespace) || new.allSatisfy(\.isWhitespace) else {
            return ([Piece(text: old, isChanged: false)], [Piece(text: new, isChanged: false)])
        }
        func marked(_ words: [Substring], kept: Set<Int>) -> [Piece] {
            var pieces: [Piece] = []
            for (index, word) in words.enumerated() {
                let isChanged = !kept.contains(index)
                if pieces.last?.isChanged == isChanged { pieces[pieces.count - 1].text += word } else { pieces.append(Piece(text: String(word), isChanged: isChanged)) }
            }
            return pieces.isEmpty ? [Piece(text: "", isChanged: false)] : pieces
        }
        return (marked(a, kept: Set(pairs.map(\.0))), marked(b, kept: Set(pairs.map(\.1))))
    }

    /// Groups of letters and digits. Each other character is separate.
    static func words(_ text: Substring) -> [Substring] {
        var words: [Substring] = []
        var index = text.startIndex
        while index < text.endIndex {
            let start = index
            if text[index].isLetter || text[index].isNumber {
                while index < text.endIndex, text[index].isLetter || text[index].isNumber { index = text.index(after: index) }
            } else {
                index = text.index(after: index)
            }
            words.append(text[start..<index])
        }
        return words
    }

    // MARK: Inline rows

    struct InlineRow: Sendable, Equatable {
        enum Kind: Sendable { case same, removed, added, skipped }
        let kind: Kind
        let line: Line
    }

    /// The same rows for one column. In each group of changes, the removed lines come first and then the added
    /// lines.
    static func inline(_ rows: [Row]) -> [InlineRow] {
        var output: [InlineRow] = []
        var added: [InlineRow] = []
        for row in rows {
            if case .changed(let old, let new) = row {
                if let old { output.append(InlineRow(kind: .removed, line: old)) }
                if let new { added.append(InlineRow(kind: .added, line: new)) }
                continue
            }
            output += added
            added = []
            switch row {
            case .same(_, let new): output.append(InlineRow(kind: .same, line: new))
            case .skipped(let count): output.append(InlineRow(kind: .skipped, line: Line(number: count, pieces: [])))
            case .changed: break
            }
        }
        return output + added
    }
}

/// Finds the equal lines of two lists, in sequence.
///
/// It uses the method of Myers. This method gives the shortest result, but many differences make it slow. Above a
/// limit, it first divides the lists at lines that occur exactly one time in each list. If too many differences
/// stay, it handles those lines as replaced. Thus the time always has a limit.
struct Matcher {
    private static let firstLimit = 600
    private static let laterLimit = 200
    private let a: [Int32]
    private let b: [Int32]
    private var pairs: [(Int, Int)] = []

    init(_ a: [Int32], _ b: [Int32]) {
        self.a = a
        self.b = b
    }

    func run() -> [(Int, Int)] {
        var copy = self
        copy.match(a.startIndex..<a.endIndex, b.startIndex..<b.endIndex, level: 0)
        return copy.pairs
    }

    /// Adds pairs in sequence.
    private mutating func match(_ aRange: Range<Int>, _ bRange: Range<Int>, level: Int) {
        var (aStart, bStart, aEnd, bEnd) = (aRange.lowerBound, bRange.lowerBound, aRange.upperBound, bRange.upperBound)
        while aStart < aEnd, bStart < bEnd, a[aStart] == b[bStart] {
            pairs.append((aStart, bStart))
            aStart += 1
            bStart += 1
        }
        while aStart < aEnd, bStart < bEnd, a[aEnd - 1] == b[bEnd - 1] { aEnd -= 1; bEnd -= 1 }
        let tail = zip(aEnd..<aRange.upperBound, bEnd..<bRange.upperBound)

        if aStart < aEnd, bStart < bEnd {
            if let found = shortest(aStart..<aEnd, bStart..<bEnd, limit: level == 0 ? Self.firstLimit : Self.laterLimit) {
                pairs += found
            } else if level < 12 {
                let anchors = anchors(aStart..<aEnd, bStart..<bEnd)
                if !anchors.isEmpty {
                    var (i, j) = (aStart, bStart)
                    for (x, y) in anchors {
                        match(i..<x, j..<y, level: level + 1)
                        pairs.append((x, y))
                        (i, j) = (x + 1, y + 1)
                    }
                    match(i..<aEnd, j..<bEnd, level: level + 1)
                }
            }
        }
        pairs += tail.map { ($0, $1) }
    }

    private func shortest(_ aRange: Range<Int>, _ bRange: Range<Int>, limit: Int) -> [(Int, Int)]? {
        let (n, m) = (aRange.count, bRange.count)
        let most = min(n + m, limit)
        guard abs(n - m) <= most else { return nil }
        var ends = [Int32](repeating: 0, count: 2 * most + 3)
        let middle = most + 1
        /// For each number of edits, the farthest point on each diagonal before that step.
        var history: [[Int32]] = []
        var isFound = false
        search: for edits in 0...most {
            history.append(Array(ends[(middle - edits - 1)...(middle + edits + 1)]))
            for k in stride(from: -edits, through: edits, by: 2) {
                var x = k == -edits || k != edits && ends[middle + k - 1] < ends[middle + k + 1] ? Int(ends[middle + k + 1]) : Int(ends[middle + k - 1]) + 1
                // This is after the end of the first list. There is nothing to follow.
                if x > n { x = n + 1 }
                while x < n, x - k >= 0, x - k < m, a[aRange.lowerBound + x] == b[bRange.lowerBound + x - k] { x += 1 }
                ends[middle + k] = Int32(x)
                if x == n, x - k == m { isFound = true; break search }
            }
        }
        guard isFound else { return nil }

        var found: [(Int, Int)] = []
        var (x, y) = (n, m)
        for edits in stride(from: history.count - 1, through: 0, by: -1) {
            let row = history[edits]
            let centre = edits + 1
            let k = x - y
            let previousK = k == -edits || k != edits && row[centre + k - 1] < row[centre + k + 1] ? k + 1 : k - 1
            let previousX = edits == 0 ? 0 : Int(row[centre + previousK])
            let previousY = edits == 0 ? 0 : previousX - previousK
            while x > previousX, y > previousY {
                x -= 1
                y -= 1
                found.append((aRange.lowerBound + x, bRange.lowerBound + y))
            }
            (x, y) = (previousX, previousY)
        }
        return found.reversed()
    }

    /// Lines that occur one time in each list, and in the same sequence in the two lists.
    private func anchors(_ aRange: Range<Int>, _ bRange: Range<Int>) -> [(Int, Int)] {
        var counts: [Int32: (inA: Int, inB: Int, position: Int)] = [:]
        for index in aRange { counts[a[index], default: (0, 0, 0)].inA += 1 }
        for index in bRange {
            counts[b[index], default: (0, 0, 0)].inB += 1
            counts[b[index]]?.position = index
        }
        let candidates = aRange.compactMap { index -> (Int, Int)? in
            guard let count = counts[a[index]], count.inA == 1, count.inB == 1 else { return nil }
            return (index, count.position)
        }
        // The longest sequence that also increases in the second list.
        var tops: [Int] = []
        var before = [Int?](repeating: nil, count: candidates.count)
        for (index, candidate) in candidates.enumerated() {
            var (low, high) = (0, tops.count)
            while low < high {
                let middle = (low + high) / 2
                if candidates[tops[middle]].1 < candidate.1 { low = middle + 1 } else { high = middle }
            }
            before[index] = low > 0 ? tops[low - 1] : nil
            if low == tops.count { tops.append(index) } else { tops[low] = index }
        }
        var chain: [(Int, Int)] = []
        var current = tops.last
        while let index = current {
            chain.append(candidates[index])
            current = before[index]
        }
        return chain.reversed()
    }
}
