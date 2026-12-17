import Core
import Foundation

/// Pages as people write them: "1-3, 5, 8-". The first page is 1.
enum PageRanges {
    /// Throws a `Problem` that tells which part is incorrect.
    static func parse(_ text: String, pageCount: Int) throws -> [ClosedRange<Int>] {
        let parts = text.split { $0 == "," || $0 == ";" || $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw Problem("Type the pages, such as 1-3, 5, 8-") }
        return try parts.map { try range($0, pageCount: pageCount) }
    }

    private static func range(_ part: String, pageCount: Int) throws -> ClosedRange<Int> {
        let unreadable = Problem("“\(part.prefix(20))” is not a page or a range. Write 4, 1-3 or 8-")
        let dashes: Set<Character> = ["-", "–", "—", "−"]
        let ends = part.split(omittingEmptySubsequences: false) { dashes.contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count <= 2, ends.contains(where: { !$0.isEmpty }) else { throw unreadable }
        let numbers = try ends.map { end -> Int? in
            if end.isEmpty { return nil }
            guard end.utf8.allSatisfy({ (48...57).contains($0) }) else { throw unreadable }
            return Int(end) ?? .max
        }
        let first = numbers[0] ?? 1
        let last = numbers.count == 1 ? first : numbers[1] ?? max(pageCount, first)
        for page in [first, last] {
            guard page >= 1 else { throw Problem("Pages start at 1, so there is no page 0") }
            guard page <= pageCount else {
                throw Problem("There is no page \(page == .max ? "that high" : String(page)). The last page is \(pageCount)")
            }
        }
        guard first <= last else { throw Problem("“\(part)” runs backwards. Write \(last)-\(first)") }
        return first...last
    }

    static func text(_ ranges: [ClosedRange<Int>]) -> String {
        ranges.map { $0.count == 1 ? String($0.lowerBound) : "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ", ")
    }

    /// In page sequence, with adjacent pages together and without repeated pages.
    static func joined(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound + 1 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    static func contains(_ ranges: [ClosedRange<Int>], _ page: Int) -> Bool { ranges.contains { $0.contains(page) } }

    /// Removes a page from all ranges, or adds it. If `joining` is off, the ranges stay separate, because each range
    /// is one file.
    static func toggling(_ page: Int, in ranges: [ClosedRange<Int>], joining: Bool) -> [ClosedRange<Int>] {
        var result = ranges
        if contains(ranges, page) {
            result = ranges.flatMap { range -> [ClosedRange<Int>] in
                guard range.contains(page) else { return [range] }
                var pieces: [ClosedRange<Int>] = []
                if range.lowerBound < page { pieces.append(range.lowerBound...(page - 1)) }
                if page < range.upperBound { pieces.append((page + 1)...range.upperBound) }
                return pieces
            }
        } else {
            result.append(page...page)
        }
        return joining ? joined(result) : result
    }
}
