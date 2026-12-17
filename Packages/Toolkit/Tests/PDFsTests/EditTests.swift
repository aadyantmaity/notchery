import Core
import Foundation
import PDFKit
import Testing
@testable import PDFs

private let context = FileJobContext()

/// Loads a file into a graph, to examine its objects.
private func graph(_ url: URL) throws -> (PDFGraph, PDFGraph.Source) {
    var graph = PDFGraph()
    let source = try graph.load(PDFOpener.open(url))
    return (graph, source)
}

@Suite struct MergeTests {
    @Test func keepsTextSizesAndRotation() async throws {
        let folder = try Folder()
        let first = try folder.add("First.pdf", Fixture.rich("A")), second = try folder.add("Second.pdf", Fixture.plain("B", pages: 2))
        let original = try Data(contentsOf: first)
        let merged = try await PDFJobs.merge([PDFInput(url: first), PDFInput(url: second)], context: context)
        #expect(merged.lastPathComponent == "First merged.pdf")
        #expect(folder.names == ["First merged.pdf", "First.pdf", "Second.pdf"])
        #expect(try Data(contentsOf: first) == original)
        let result = read(merged)
        #expect(texts(result) == ["A one", "A two secret", "A three", "B page 1", "B page 2"])
        #expect((0..<5).map { result.page(at: $0)!.rotation } == [90, 0, 180, 0, 0])
        #expect(result.page(at: 0)!.bounds(for: .cropBox) == CGRect(x: 100, y: 50, width: 500, height: 800))
        #expect(result.page(at: 1)!.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 842, height: 595))
        for page in 1...3 { #expect(difference(read(first), result, page: page) == 0) }
    }

    @Test func linksGoToTheRightPages() async throws {
        let folder = try Folder()
        let inputs = try ["A", "B"].map { PDFInput(url: try folder.add("\($0).pdf", Fixture.rich($0))) }
        let result = read(try await PDFJobs.merge(inputs, context: context))
        #expect(links(result, page: 1) == ["page 3", "https://example.com/A", "page 3", "page 2"])
        #expect(links(result, page: 4) == ["page 6", "https://example.com/B", "page 6", "page 5"])
    }

    @Test func eachFileBecomesABookmark() async throws {
        let folder = try Folder()
        let inputs = [PDFInput(url: try folder.add("Résumé.pdf", Fixture.plain(pages: 1))), PDFInput(url: try folder.add("B.pdf", Fixture.rich("B")))]
        let result = read(try await PDFJobs.merge(inputs, context: context))
        #expect(bookmarks(result) == ["Résumé 1", "B 2", "-B start 2", "-B middle 3", "--B end 4"])
    }

    /// The two files have a field with the name "name". PDFKit would give them one shared value.
    @Test func formsStaySeparateAndFillable() async throws {
        let folder = try Folder()
        let inputs = try ["A", "B"].map { PDFInput(url: try folder.add("\($0).pdf", Fixture.rich($0))) }
        let merged = try await PDFJobs.merge(inputs, context: context)
        let result = read(merged)
        #expect(fields(result, page: 1) == ["name=value of A"])
        #expect(fields(result, page: 2) == ["city=city of A"])
        #expect(fields(result, page: 4) == ["name 2=value of B"])
        #expect(fields(result, page: 5) == ["city 2=city of B"])
        let (graph, source) = try graph(merged)
        let form = try #require(graph.dict(graph.objects[source.catalog]?.dict["AcroForm"]))
        #expect(form["Fields"]?.array?.count == 4)
        #expect(graph.dict(graph.dict(form["DR"])?["Font"])?["F1"] != nil)
    }

    @Test func layersAndAttachmentsSurvive() async throws {
        let folder = try Folder()
        let inputs = try ["A", "B"].map { PDFInput(url: try folder.add("\($0).pdf", Fixture.rich($0))) }
        let (graph, source) = try graph(await PDFJobs.merge(inputs, context: context))
        let catalog = try #require(graph.objects[source.catalog]?.dict)
        let layers = try #require(graph.dict(catalog["OCProperties"]))
        #expect(layers["OCGs"]?.array?.count == 2)
        #expect(graph.dict(layers["D"])?["OFF"]?.array?.count == 2)
        let files = graph.dict(graph.dict(catalog["Names"])?["EmbeddedFiles"])?["Names"]?.array?.compactMap(\.string)
        #expect(files == [Data("notes.txt".utf8), Data("notes.txt 2".utf8)])
    }

    @Test func theSameFileTwice() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("A.pdf", Fixture.rich("A")))
        let result = read(try await PDFJobs.merge([file, file], context: context))
        #expect(result.pageCount == 6)
        #expect(links(result, page: 4).first == "page 6")
    }

    @Test func saysWhichFileIsWrong() async throws {
        let folder = try Folder()
        let good = PDFInput(url: try folder.add("Good.pdf", Fixture.plain(pages: 1))), bad = PDFInput(url: try folder.add("Bad.pdf", Data()))
        await #expect(throws: Problem("Bad.pdf: This file is empty")) { try await PDFJobs.merge([good, bad], context: context) }
        #expect(folder.names == ["Bad.pdf", "Good.pdf"])
    }
}

@Suite struct SplitTests {
    @Test func keepsTheChosenPages() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("A.pdf", Fixture.rich("A")))
        let made = try await PDFJobs.split(file, plan: SplitPlan(mode: .keep, ranges: [3...3, 1...1]), context: context)
        #expect(made.map(\.lastPathComponent) == ["A pages 1, 3.pdf"])
        let result = read(made[0])
        #expect(texts(result) == ["A one", "A three"])
        #expect(result.page(at: 1)!.rotation == 180)
        // The link to page 2 is gone, and the other links follow their pages.
        #expect(links(result, page: 1) == ["page 2", "https://example.com/A", "page 2"])
        #expect(bookmarks(result) == ["A start 1", "A middle none", "-A end 2"])
        #expect(fields(result, page: 1) == ["name=value of A"])
        #expect(result.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Title of A")
    }

    /// Users remove pages to keep them private.
    @Test func removedPagesLeaveNoTrace() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("A.pdf", Fixture.rich("A")))
        let made = try await PDFJobs.split(file, plan: SplitPlan(mode: .remove, ranges: [2...2]), context: context)
        #expect(made.map(\.lastPathComponent) == ["A without page 2.pdf"])
        let (graph, source) = try graph(made[0])
        #expect(source.pages.count == 2)
        for object in graph.objects.values {
            #expect(!"\(object.dict)".contains("city of A"))
            #expect(object.dict["V"]?.string != Data("city of A".utf8))
            #expect(object.dict["T"]?.string != Data("city".utf8))
            if case .original(let stream) = object.body {
                #expect(!String(decoding: try DecodedStream(stream).data, as: UTF8.self).contains("secret"))
            }
        }
        #expect(graph.dict(graph.objects[source.catalog]?.dict["AcroForm"])?["Fields"]?.array?.count == 1)
    }

    @Test func oneFilePerRange() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("Book.PDF", Fixture.plain(pages: 8)))
        let ranges = try PageRanges.parse("1-3, 5, 7-", pageCount: 8)
        let made = try await PDFJobs.split(file, plan: SplitPlan(mode: .separate, ranges: ranges), context: context)
        #expect(made.map(\.lastPathComponent) == ["Book pages 1-3.pdf", "Book page 5.pdf", "Book pages 7-8.pdf"])
        #expect(made.map { texts(read($0)) } == [
            ["Alpha page 1", "Alpha page 2", "Alpha page 3"], ["Alpha page 5"], ["Alpha page 7", "Alpha page 8"],
        ])
    }

    @Test func refusesToRemoveEverything() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("A.pdf", Fixture.plain(pages: 2)))
        await #expect(throws: Problem.self) { try await PDFJobs.split(file, plan: SplitPlan(mode: .remove, ranges: [1...2]), context: context) }
        #expect(folder.names == ["A.pdf"])
    }

    @Test func fileNamesStayShort() throws {
        let many = stride(from: 1, to: 99, by: 2).map { $0...$0 }
        #expect(try SplitPlan(mode: .keep, ranges: many).outputs(pageCount: 100)[0].suffix == "selected pages")
        #expect(try SplitPlan(mode: .remove, ranges: many).outputs(pageCount: 100)[0].suffix == "with pages removed")
    }
}

@Suite struct RotateTests {
    @Test func addsToWhatIsThere() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("A.pdf", Fixture.rich("A")))
        let all = read(try await PDFJobs.rotate(file, pages: nil, by: 90, context: context))
        #expect((0..<3).map { all.page(at: $0)!.rotation } == [180, 90, 270])
        let some = read(try await PDFJobs.rotate(file, pages: [1...1, 3...3], by: -90, context: context))
        #expect((0..<3).map { some.page(at: $0)!.rotation } == [0, 0, 90])
        #expect(texts(some) == ["A one", "A two secret", "A three"])
        #expect(links(some, page: 1) == ["page 3", "https://example.com/A", "page 3", "page 2"])
        #expect(fields(some, page: 1) == ["name=value of A"])
        #expect(bookmarks(some) == ["A start 1", "A middle 2", "-A end 3"])
        #expect(folder.names == ["A rotated 2.pdf", "A rotated.pdf", "A.pdf"])
    }

    @Test func turnsStayInRange() {
        #expect([0, 90, 360, 450, -90, -270, 270].map(PDFGraph.quarterTurns) == [0, 90, 0, 90, 270, 90, 270])
    }
}

@Suite struct PageNumberTests {
    /// The location of the only dark marks in the image, from the top left, as fractions of its size.
    private func marks(_ before: PDFDocument, _ after: PDFDocument, page: Int) -> (x: ClosedRange<Double>, y: ClosedRange<Double>)? {
        let first = render(before, page: page), second = render(after, page: page)
        var xs: [Int] = [], ys: [Int] = []
        for y in 0..<first.height {
            for x in 0..<first.width where first.pixels[(y * first.width + x) * 4] != second.pixels[(y * first.width + x) * 4] {
                xs.append(x)
                ys.append(y)
            }
        }
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
        return (Double(left)...Double(right), Double(top)...Double(bottom))
    }

    @Test(arguments: PageNumbering.Edge.allCases, PageNumbering.Side.allCases)
    func landInTheRightPlaceUpright(edge: PageNumbering.Edge, side: PageNumbering.Side) async throws {
        let folder = try Folder()
        // All four rotations, each with a crop box that does not start at zero.
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        pdf.add(2, "<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /MediaBox [-50 -20 700 900] /CropBox [100 50 600 850] >>")
        for (index, rotation) in [0, 90, 180, 270].enumerated() { pdf.add(3 + index, "<< /Type /Page /Parent 2 0 R /Rotate \(rotation) >>") }
        let file = try folder.add("A.pdf", pdf.data)
        let numbering = PageNumbering(edge: edge, side: side, start: 1111)
        let result = read(try await PDFJobs.addPageNumbers(PDFInput(url: file), numbering, context: context))
        for page in 1...4 {
            let size = page % 2 == 1 ? CGSize(width: 500, height: 800) : CGSize(width: 800, height: 500)
            let found = try #require(marks(read(file), result, page: page))
            let x: Double = switch side {
            case .left: found.x.lowerBound - 28
            case .center: (found.x.lowerBound + found.x.upperBound) / 2 - size.width / 2
            case .right: size.width - 28 - found.x.upperBound
            }
            #expect(abs(x) < 4, "page \(page): \(found)")
            let y = edge == .top ? found.y.lowerBound - 28 : size.height - 28 - found.y.upperBound
            #expect(abs(y) < 3, "page \(page): \(found)")
            // Four digits are wider than they are high only if they are upright.
            #expect(found.x.upperBound - found.x.lowerBound > 18 && found.y.upperBound - found.y.lowerBound < 12, "page \(page): \(found)")
            #expect(result.page(at: page - 1)!.string == String(1110 + page))
        }
    }

    /// A number with a rotation of 180 degrees would pass the test above. Thus this compares it with an upright
    /// page.
    @Test func looksTheSameOnEveryRotation() async throws {
        let folder = try Folder()
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        pdf.add(2, "<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /MediaBox [30 40 530 540] >>")
        for (index, rotation) in [0, 90, 180, 270].enumerated() { pdf.add(3 + index, "<< /Type /Page /Parent 2 0 R /Rotate \(rotation) >>") }
        let file = PDFInput(url: try folder.add("A.pdf", pdf.data))
        for page in 2...4 {
            // The start number makes this page and the first page show 7.
            let upright = read(try await PDFJobs.addPageNumbers(file, PageNumbering(side: .left, start: 7), context: context))
            let turned = read(try await PDFJobs.addPageNumbers(file, PageNumbering(side: .left, start: 8 - page), context: context))
            let first = render(upright, page: 1).pixels, second = render(turned, page: page).pixels
            let off = zip(first, second).count { abs(Int($0) - Int($1)) > 60 }
            #expect(off < 40, "page \(page)")
        }
    }

    @Test func textAndLinksSurvive() async throws {
        let folder = try Folder()
        let file = try folder.add("A.pdf", Fixture.rich("A"))
        let result = read(try await PDFJobs.addPageNumbers(PDFInput(url: file), PageNumbering(start: 5, skipsFirst: true), context: context))
        #expect(texts(result) == ["A one", "A two secret\n6", "7\nA three"] || texts(result) == ["A one", "A two secret\n6", "A three\n7"])
        #expect(links(result, page: 1) == ["page 3", "https://example.com/A", "page 3", "page 2"])
        #expect(fields(result, page: 2) == ["city=city of A"])
        // The user can select the number at its visible position.
        let page = result.page(at: 1)!
        #expect(page.selection(for: CGRect(x: 400, y: 20, width: 42, height: 25))?.string == "6")
    }

    /// Page 1 of the fixture ends with a scale and an open drawing state.
    @Test func ignoresWhatThePageLeftBehind() async throws {
        let folder = try Folder()
        let file = try folder.add("A.pdf", Fixture.rich("A"))
        let result = read(try await PDFJobs.addPageNumbers(PDFInput(url: file), PageNumbering(start: 8), context: context))
        let found = try #require(marks(read(file), result, page: 1))
        #expect(abs((found.x.lowerBound + found.x.upperBound) / 2 - 400) < 3)
        #expect(abs(found.y.upperBound - (500 - 28)) < 3)
        #expect(difference(read(file), result, page: 1) < 0.05)
    }

    @Test func countsUnfinishedStates() throws {
        for (content, opening, closing) in [("", 1, 1), ("q Q", 1, 1), ("q q Q", 1, 2), ("Q Q q", 3, 2), ("q Q Q", 2, 1)] {
            var pdf = RawPDF()
            pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
            pdf.add(2, "<< /Type /Pages /Count 1 /Kids [3 0 R] /MediaBox [0 0 99 99] >>")
            pdf.add(3, "<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>")
            pdf.add(4, "", stream: Data(content.utf8))
            let document = try #require(CGPDFDocument(CGDataProvider(data: pdf.data as CFData)!))
            let states = SavedStates(document.page(at: 1)!)
            #expect(states.opening == opening && states.closing == closing, "\(content)")
        }
    }
}
