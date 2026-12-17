import Core
import CoreGraphics
import Foundation

struct PDFInput: Sendable {
    let url: URL
    /// This is only in memory, and only while the tool is open.
    var password: String?
}

struct SplitPlan: Equatable, Sendable {
    enum Mode: Hashable, Sendable { case keep, remove, separate }
    var mode: Mode
    var ranges: [ClosedRange<Int>]

    struct Output: Equatable {
        /// The text after the name of the original.
        let suffix: String
        /// The first page is 0. The pages are in sequence.
        let pages: [Int]
    }

    func outputs(pageCount: Int) throws -> [Output] {
        let pages = { (ranges: [ClosedRange<Int>]) in PageRanges.joined(ranges).flatMap { $0.map { $0 - 1 } } }
        // Long lists are too long for a file name.
        let named = { (word: String, ranges: [ClosedRange<Int>], long: String) in
            let text = PageRanges.text(PageRanges.joined(ranges))
            return text.count > 30 ? long : "\(word) \(text.contains { !$0.isNumber } ? "pages" : "page") \(text)".trimmingCharacters(in: .whitespaces)
        }
        switch mode {
        case .keep: return [Output(suffix: named("", ranges, "selected pages"), pages: pages(ranges))]
        case .remove:
            let left = (1...pageCount).filter { !PageRanges.contains(ranges, $0) }.map { $0 - 1 }
            guard !left.isEmpty else { throw Problem("That would remove every page. Leave at least one") }
            return [Output(suffix: named("without", ranges, "with pages removed"), pages: left)]
        case .separate: return ranges.map { Output(suffix: named("", [$0], ""), pages: pages([$0])) }
        }
    }
}

struct CompressionResult: Equatable, Sendable {
    let before: Int
    let after: Int
    /// Nil if the file did not become smaller. Then the app saves nothing.
    let file: URL?
}

/// The five tools without their views. Each tool writes new files and does not change the originals.
enum PDFJobs {
    private struct NotSmaller: Error { let size: Int }

    static func merge(_ inputs: [PDFInput], context: FileJobContext) async throws -> URL {
        guard let first = inputs.first else { throw Problem("Add some PDFs first") }
        return try await context.write(nextTo: first.url, suffix: "merged", extension: "pdf") { target in
            var graph = PDFGraph()
            var parts: [PDFPart] = []
            // Core Graphics must have all originals open until the end.
            var sources: [PDFGraph.Source] = []
            for (index, input) in inputs.enumerated() {
                context.report(0.2 * Double(index) / Double(inputs.count))
                do {
                    let source = try graph.load(PDFOpener.open(input.url, password: input.password), checkCancelled: context.checkCancelled)
                    parts.append(graph.takePart(source, keeping: Array(source.pages.indices)))
                    sources.append(source)
                } catch let problem where !(problem is CancellationError) {
                    throw Problem("\(input.url.lastPathComponent): \(problem.localizedDescription)")
                }
            }
            let catalog = graph.assemble(parts, titles: inputs.map { $0.url.deletingPathExtension().lastPathComponent })
            try save(graph, catalog: catalog, to: target, pages: parts.reduce(0) { $0 + $1.pages.count },
                     progress: 0.2...1, context: context)
            withExtendedLifetime(sources) {}
        }
    }

    /// Files that are complete before a cancel stay.
    static func split(_ input: PDFInput, plan: SplitPlan, context: FileJobContext) async throws -> [URL] {
        let document = try PDFOpener.open(input.url, password: input.password)
        let outputs = try plan.outputs(pageCount: document.numberOfPages)
        var whole = PDFGraph()
        let source = try whole.load(document, checkCancelled: context.checkCancelled)
        var files: [URL] = []
        for (index, output) in outputs.enumerated() {
            let share = 1 / Double(outputs.count)
            var graph = whole
            let part = graph.takePart(source, keeping: output.pages)
            let catalog = graph.assemble([part])
            let file = try await context.write(nextTo: input.url, suffix: output.suffix, extension: "pdf") { target in
                try save(graph, catalog: catalog, info: source.info, to: target, pages: output.pages.count,
                         progress: Double(index) * share...Double(index + 1) * share, context: context)
            }
            files.append(file)
        }
        withExtendedLifetime(source) {}
        return files
    }

    /// The first page in `pages` is 1. Nil means all pages.
    static func rotate(_ input: PDFInput, pages: [ClosedRange<Int>]?, by degrees: Int, context: FileJobContext) async throws -> URL {
        try await change(input, suffix: "rotated", context: context) { graph, source in
            let chosen = source.pages.indices.filter { index in pages.map { PageRanges.contains($0, index + 1) } ?? true }
            graph.rotate(source, pages: Set(chosen), by: degrees)
        }
    }

    static func addPageNumbers(_ input: PDFInput, _ numbering: PageNumbering, context: FileJobContext) async throws -> URL {
        try await change(input, suffix: "numbered", context: context) { graph, source in
            try graph.addPageNumbers(numbering, to: source) { context.report(0.4 * $0); try context.checkCancelled() }
        }
    }

    private static func change(
        _ input: PDFInput, suffix: String, context: FileJobContext, _ edit: (inout PDFGraph, PDFGraph.Source) throws -> Void
    ) async throws -> URL {
        try await context.write(nextTo: input.url, suffix: suffix, extension: "pdf") { target in
            var graph = PDFGraph()
            let source = try graph.load(PDFOpener.open(input.url, password: input.password), checkCancelled: context.checkCancelled)
            try edit(&graph, source)
            graph.setPages(source.pages.map(\.id), in: source.catalog)
            try save(graph, catalog: source.catalog, info: source.info, to: target, pages: source.pages.count,
                     progress: 0.4...1, context: context)
            withExtendedLifetime(source) {}
        }
    }

    static func compress(_ input: PDFInput, level: CompressionLevel, context: FileJobContext) async throws -> CompressionResult {
        let before = PDFOpener.byteCount(input.url)
        do {
            let file = try await context.write(nextTo: input.url, suffix: "compressed", extension: "pdf") { target in
                var graph = PDFGraph()
                let source = try graph.load(PDFOpener.open(input.url, password: input.password), checkCancelled: context.checkCancelled)
                graph.dropPrivateData()
                graph.setPages(source.pages.map(\.id), in: source.catalog)

                var placements = PicturePlacements()
                for index in source.pages.indices {
                    context.report(0.2 * Double(index) / Double(source.pages.count))
                    try context.checkCancelled()
                    autoreleasepool { if let page = source.document.page(at: index + 1) { placements.scan(page) } }
                }
                try context.checkCancelled()
                var shown: [Int: CGSize] = [:]
                for (picture, size) in placements.sizes { if let id = source.ids[picture] { shown[id] = size } }
                // Stamps, patterns and masks can show a picture larger than the page does.
                let scanned = Set(placements.forms.compactMap { source.ids[$0] }).union(source.pages.map(\.id))
                for id in graph.pictures(outside: scanned) { shown[id] = nil }
                let masks = Set(placements.masks.compactMap { source.ids[$0] })
                let original = graph
                try save(graph, catalog: source.catalog, info: source.info, to: target, pages: source.pages.count, progress: 0.2...1,
                         context: context) { id, object, stream in
                    original.shrink(object.dict, stream, shownAt: shown[id], isMask: masks.contains(id), level: level)
                }
                withExtendedLifetime(source) {}
                // A copy with almost the same size is not useful.
                let after = PDFOpener.byteCount(target)
                guard Double(after) < Double(before) * 0.98 else { throw NotSmaller(size: after) }
            }
            return CompressionResult(before: before, after: PDFOpener.byteCount(file), file: file)
        } catch let problem as NotSmaller {
            return CompressionResult(before: before, after: problem.size, file: nil)
        }
    }

    private static func save(
        _ graph: PDFGraph, catalog: Int, info: Int? = nil, to target: URL, pages: Int, progress: ClosedRange<Double>,
        context: FileJobContext, recode: PDFGraph.Recode? = nil
    ) throws {
        try graph.write(to: target, catalog: catalog, info: info, recode: recode) { done in
            try context.checkCancelled()
            context.report(progress.lowerBound + done * (progress.upperBound - progress.lowerBound))
        }
        // The last check. Never give the user a file that does not open.
        guard let check = CGPDFDocument(target as CFURL), check.numberOfPages == pages, check.page(at: pages) != nil else {
            throw Problem("The new PDF did not come out right, so it was not saved")
        }
    }
}
