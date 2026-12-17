import Core
import CoreGraphics
import Foundation
import PDFKit
import Testing
import zlib
@testable import PDFs

// Rare and malicious PDFs. Each test protects the correction of an earlier error.

private let context = FileJobContext()

/// Stops the process if it uses more than `seconds` or 700 MB. Use it only in an exit test.
private func guardProcess(seconds: Double) {
    let end = Date.now + seconds
    Thread.detachNewThread {
        while true {
            usleep(20_000)
            var info = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            if info.ri_phys_footprint > 700 << 20 || .now > end { _exit(9) }
        }
    }
}

private enum Sample {
    /// Pages that share one resource list, as many PDF programs write them.
    static func pdf(pages: [String], resources: String = "/Font << /F1 5 0 R >>", catalog: String = "", firstPage: String = "",
                    size: String = "600 800", _ extra: (inout RawPDF) -> Void = { _ in }) -> Data {
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R \(catalog) >>")
        pdf.add(2, "<< /Type /Pages /Count \(pages.count) /Kids [\(pages.indices.map { "\(100 + $0 * 2) 0 R" }.joined(separator: " "))] "
            + "/MediaBox [0 0 \(size)] /Resources << \(resources) >> >>")
        pdf.add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        for (index, content) in pages.enumerated() {
            pdf.add(100 + index * 2, "<< /Type /Page /Parent 2 0 R /Contents \(101 + index * 2) 0 R \(index == 0 ? firstPage : "") >>")
            pdf.add(101 + index * 2, "", stream: Data(content.utf8))
        }
        extra(&pdf)
        return pdf.data
    }

    static let words = ["BT /F1 24 Tf 72 700 Td (public) Tj ET", "BT /F1 24 Tf 72 700 Td (two) Tj ET"]
    static let field = "/Type /Annot /Subtype /Widget /FT /Tx /Rect [72 200 300 220]"

    /// Keeps page 1, then returns all bytes of the result without compression.
    static func firstPage(of data: Data) async throws -> String {
        let folder = try Folder()
        let input = PDFInput(url: try folder.add("A.pdf", data))
        let made = try await PDFJobs.split(input, plan: SplitPlan(mode: .keep, ranges: [1...1]), context: context)
        var graph = PDFGraph()
        let source = try graph.load(PDFOpener.open(made[0]))
        defer { withExtendedLifetime(source) {} }
        var all = ""
        for object in graph.objects.values {
            func add(_ value: PDFValue) {
                switch value {
                case .string(let text): all += String(decoding: text, as: UTF8.self) + "\n"
                case .array(let values): values.forEach(add)
                default: break
                }
            }
            object.dict.values.forEach(add)
            if case .original(let stream) = object.body { all += String(decoding: try DecodedStream(stream).data, as: UTF8.self) + "\n" }
        }
        #expect(all.contains("public"))
        return all
    }

    /// A gray pattern of 1200 by 1200 pixels with fine detail.
    static let side = 1200
    static func detail() -> Data {
        var random: UInt32 = 1
        return Data((0..<side * side).map { index in
            random = random &* 1_664_525 &+ 1_013_904_223
            return ((index % side / 4 + index / side / 4) % 2 == 0 ? 0 : 240) ^ UInt8(random >> 29)
        })
    }
    static let image = "/Type /XObject /Subtype /Image /Width 1200 /Height 1200 /ColorSpace /DeviceGray /BitsPerComponent 8"
}

@Suite struct RemovedPagesTests {
    /// The pictures and drawings of a removed page stay in the file, because the pages share one resource list.
    @Test func sharedResourcesOfRemovedPages() async throws {
        let data = Sample.pdf(pages: [Sample.words[0], "/Secret Do"], resources: "/Font << /F1 5 0 R >> /XObject << /Secret 300 0 R >>") {
            $0.add(300, "/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Resources << /Font << /F1 5 0 R >> >>",
                   stream: Data("BT /F1 24 Tf 72 600 Td (TOPSECRET) Tj ET".utf8))
        }
        #expect(!(try await Sample.firstPage(of: data)).contains("TOPSECRET"))
    }

    /// The calculation order of the form refers to a field on the removed page.
    @Test func calculationOrder() async throws {
        let data = Sample.pdf(pages: Sample.words, catalog: "/AcroForm << /Fields [300 0 R 301 0 R] /CO [300 0 R 301 0 R] >>", firstPage: "/Annots [300 0 R]") {
            $0.add(300, "<< \(Sample.field) /T (total) /V (1) /P 100 0 R >>")
            $0.add(301, "<< \(Sample.field) /T (salary) /V (TOPSECRET) /P 102 0 R >>")
            $0.add(102, "<< /Type /Page /Parent 2 0 R /Contents 103 0 R /Annots [301 0 R] >>")
        }
        #expect(!(try await Sample.firstPage(of: data)).contains("TOPSECRET"))
    }

    /// A "Reset" button on the kept page refers to a field on the removed page.
    @Test func resetButton() async throws {
        let data = Sample.pdf(pages: Sample.words, catalog: "/AcroForm << /Fields [300 0 R 301 0 R] >>", firstPage: "/Annots [300 0 R]") {
            $0.add(300, "<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /Rect [72 200 300 220] /T (reset) /A << /S /ResetForm /Fields [301 0 R] >> >>")
            $0.add(301, "<< \(Sample.field) /T (salary) /V (TOPSECRET) /P 102 0 R >>")
            $0.add(102, "<< /Type /Page /Parent 2 0 R /Contents 103 0 R /Annots [301 0 R] >>")
        }
        #expect(!(try await Sample.firstPage(of: data)).contains("TOPSECRET"))
    }

    /// A PDF 2.0 link to a tag (`SD`) keeps the full tag tree, with the description of a picture on the removed page.
    @Test func linkToATag() async throws {
        let data = Sample.pdf(pages: Sample.words, catalog: "/StructTreeRoot 400 0 R", firstPage: "/Annots [300 0 R]") {
            $0.add(300, "<< /Type /Annot /Subtype /Link /Rect [72 200 300 220] /A << /S /GoTo /D [100 0 R /Fit] /SD [401 0 R /Fit] >> >>")
            $0.add(400, "<< /Type /StructTreeRoot /K 403 0 R >>")
            $0.add(403, "<< /S /Document /P 400 0 R /K [401 0 R 402 0 R] >>")
            $0.add(401, "<< /S /P /P 403 0 R /Pg 100 0 R /K 0 >>")
            $0.add(402, "<< /S /Figure /P 403 0 R /Pg 102 0 R /Alt (TOPSECRET) /K 0 >>")
        }
        #expect(!(try await Sample.firstPage(of: data)).contains("TOPSECRET"))
    }
}

@Suite struct PrivateDataTests {
    /// Illustrator keeps a copy of its full document in the private data of a page.
    @Test func privateDataOfKeptPages() async throws {
        let data = Sample.pdf(pages: Sample.words, firstPage: "/PieceInfo << /Illustrator << /Private 300 0 R >> >>") {
            $0.add(300, "", stream: Data("TOPSECRET".utf8))
        }
        #expect(!(try await Sample.firstPage(of: data)).contains("TOPSECRET"))
    }

}

@Suite struct HostilePDFTests {
    /// 45 lists, each with the next list two times: 2^45 values from 7 KB. A cancel does not stop it.
    @Test func listsThatDouble() async {
        await #expect(processExitsWith: .success) {
            guardProcess(seconds: 20)
            let data = Sample.pdf(pages: Sample.words, catalog: "/Lol 200 0 R") { pdf in
                for index in 200..<245 { pdf.add(index, "[\(index + 1) 0 R \(index + 1) 0 R]") }
                pdf.add(245, "[1]")
            }
            let folder = try Folder()
            let input = PDFInput(url: try folder.add("A.pdf", data))
            _ = try? await PDFJobs.rotate(input, pages: nil, by: 90, context: context)
        }
    }

    /// An impossible width must not cause an overflow. All five tools use this code.
    @Test func widthOverflowInEveryTool() async {
        await #expect(processExitsWith: .success) {
            let data = Sample.pdf(pages: ["/I Do"], resources: "/XObject << /I 300 0 R >>") {
                $0.add(300, "/Type /XObject /Subtype /Image /Width 9223372036854775807 /Height 1 /ImageMask true", stream: Data("abc".utf8))
            }
            let folder = try Folder()
            let input = PDFInput(url: try folder.add("A.pdf", data))
            _ = try? await PDFJobs.merge([input, input], context: context)
        }
    }

    /// `width * height * samples` overflows in `shrink`.
    @Test func sizeOverflowInCompress() async {
        await #expect(processExitsWith: .success) {
            let data = Sample.pdf(pages: ["/I Do"], resources: "/XObject << /I 300 0 R >>") {
                $0.add(300, "/Type /XObject /Subtype /Image /Width 9999999999 /Height 9999999999 /ColorSpace /DeviceGray /BitsPerComponent 8",
                       stream: Data("abc".utf8))
            }
            let folder = try Folder()
            let input = PDFInput(url: try folder.add("A.pdf", data))
            _ = try? await PDFJobs.compress(input, level: .balanced, context: context)
        }
    }

    /// One drawing that a page uses 20,000 times. The scan reads it again each time, and only looks for a cancel between pages.
    @Test func cancelDuringTheScan() async {
        await #expect(processExitsWith: .success) {
            guardProcess(seconds: 20)
            let drawing = Data(String(repeating: "q 1 0 0 1 0 0 cm Q\n", count: 100_000).utf8)
            let data = Sample.pdf(pages: [String(repeating: "/X Do ", count: 20_000)], resources: "/XObject << /X 300 0 R >>") {
                $0.add(300, "/Type /XObject /Subtype /Form /BBox [0 0 9 9]", stream: drawing)
            }
            let folder = try Folder()
            let input = PDFInput(url: try folder.add("A.pdf", data))
            let task = Task { try await PDFJobs.compress(input, level: .balanced, context: context) }
            try await Task.sleep(for: .seconds(1))
            task.cancel()
            _ = await task.result
        }
    }
}

@Suite struct UnusualContentTests {
    private func compressedWidth(_ data: Data) async throws -> Int? {
        let folder = try Folder()
        let input = PDFInput(url: try folder.add("A.pdf", data))
        let file = try #require(try await PDFJobs.compress(input, level: .balanced, context: context).file)
        var graph = PDFGraph()
        let source = try graph.load(PDFOpener.open(file))
        defer { withExtendedLifetime(source) {} }
        return graph.objects.values.first { $0.dict["Subtype"]?.name == "Image" }?.dict["Width"]?.int
    }

    /// The page shows the picture at 40 points and a stamp shows it at 560 points. 150 dpi needs 1167 pixels.
    @Test func pictureThatAStampShowsLarger() async throws {
        let data = Sample.pdf(pages: ["q 40 0 0 40 10 10 cm /I Do Q"], resources: "/XObject << /I 300 0 R >>", firstPage: "/Annots [303 0 R]") {
            $0.add(300, Sample.image, stream: Sample.detail())
            $0.add(302, "/Type /XObject /Subtype /Form /BBox [0 0 560 560] /Resources << /XObject << /I 300 0 R >> >>",
                   stream: Data("q 560 0 0 560 0 0 cm /I Do Q".utf8))
            $0.add(303, "<< /Type /Annot /Subtype /Stamp /Rect [20 200 580 760] /F 4 /AP << /N 302 0 R >> >>")
        }
        #expect(try await compressedWidth(data) ?? 0 >= 1100)
    }

    /// The same for a picture in a pattern.
    @Test func pictureThatAPatternShowsLarger() async throws {
        let data = Sample.pdf(pages: ["q 40 0 0 40 10 10 cm /I Do Q /Pattern cs /P scn 0 100 600 700 re f"],
                              resources: "/XObject << /I 300 0 R >> /Pattern << /P 301 0 R >>") {
            $0.add(300, Sample.image, stream: Sample.detail())
            $0.add(301, "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 600 800] /XStep 600 /YStep 800 "
                + "/Resources << /XObject << /I 300 0 R >> >>", stream: Data("q 560 0 0 560 20 200 cm /I Do Q".utf8))
        }
        #expect(try await compressedWidth(data) ?? 0 >= 1100)
    }

    /// A poster of 10 by 10 inches in units of 10 points. Its picture gets 15 dpi and not 150.
    @Test func posterWithLargeUnits() async throws {
        let data = Sample.pdf(pages: ["q 72 0 0 72 0 0 cm /I Do Q"], resources: "/XObject << /I 300 0 R >>", firstPage: "/UserUnit 10", size: "72 72") {
            $0.add(300, Sample.image, stream: Sample.detail())
        }
        #expect(try await compressedWidth(data) ?? 0 >= 1100)
    }

    /// Core Graphics and PDFKit accept a page number as a target. After a merge, the number is for the wrong file.
    @Test func linksWithAPageNumber() async throws {
        let folder = try Folder()
        let data = Sample.pdf(pages: Sample.words, firstPage: "/Annots [300 0 R]") {
            $0.add(300, "<< /Type /Annot /Subtype /Link /Rect [72 200 300 220] /Dest [1 /Fit] >>")
        }
        let input = PDFInput(url: try folder.add("A.pdf", data))
        #expect(links(read(input.url), page: 1) == ["page 2"])
        #expect(links(read(try await PDFJobs.merge([input, input], context: context)), page: 3) == ["page 4"])
    }
}

@Suite struct UnusualFileTests {
    /// The size of the link is used and not the size of its target. Thus the tool always says that it does not help.
    @Test func symbolicLink() async throws {
        let folder = try Folder()
        let pixels = Fixture.pixels(900, 900)
        let file = try folder.add("A.pdf", Fixture.picture("/Width 900 /Height 900 /ColorSpace /DeviceRGB /BitsPerComponent 8", pixels))
        let link = folder.url.appending(path: "link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try PDFOpener.info(link).byteCount == PDFOpener.info(file).byteCount)
        #expect(try await PDFJobs.compress(PDFInput(url: link), level: .balanced, context: context).file != nil)
    }

    /// The image tools explain this, but the PDF tools show "The operation couldn't be completed. Permission denied".
    @Test func readOnlyFolder() async throws {
        let folder = try Folder()
        let input = PDFInput(url: try folder.add("A.pdf", Fixture.plain(pages: 1)))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.url.path) }
        let error = await #expect(throws: (any Error).self) { try await PDFJobs.rotate(input, pages: nil, by: 90, context: context) }
        #expect(error?.localizedDescription.contains("read-only") == true)
    }

    /// 250 bytes are a valid name, but not with " rotated" after them.
    @Test func longName() async throws {
        let folder = try Folder()
        let input = PDFInput(url: try folder.add(String(repeating: "n", count: 250) + ".pdf", Fixture.plain(pages: 1)))
        await #expect(throws: Never.self) { try await PDFJobs.rotate(input, pages: nil, by: 90, context: context) }
    }
}

/// Set NOTCH_PDFS to a text file with the paths of real PDFs. Each page alone must look the same as in the
/// original. The sequence of its text can change, because the tags are gone.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_PDFS"] != nil), .timeLimit(.minutes(9)))
func realPagesLookTheSameAlone() async throws {
    let list = try String(contentsOfFile: ProcessInfo.processInfo.environment["NOTCH_PDFS"]!, encoding: .utf8).split(separator: "\n").map(String.init)
    var pages = 0, refused = 0
    for path in list {
        let folder = try Folder()
        let copy = try folder.add("A.pdf", Data(contentsOf: URL(filePath: path)))
        guard let original = PDFDocument(url: copy), !original.isLocked else { continue }
        for page in 1...max(1, min(original.pageCount, 12)) {
            do {
                let made = try await PDFJobs.split(PDFInput(url: copy), plan: SplitPlan(mode: .keep, ranges: [page...page]), context: context)
                let alone = try #require(PDFDocument(url: made[0]))
                let first = render(original, page: page), second = render(alone, page: 1)
                #expect(first.width == second.width && first.height == second.height && first.pixels == second.pixels, "\(path) page \(page)")
                #expect(original.page(at: page - 1)?.string?.sorted() == alone.page(at: 0)?.string?.sorted(), "\(path) page \(page)")
                pages += 1
            } catch { refused += 1; print("REFUSED", path, page, error.localizedDescription) }
        }
    }
    print("REALPDF pages \(pages) refused \(refused)")
}
