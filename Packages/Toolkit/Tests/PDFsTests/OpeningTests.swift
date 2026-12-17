import Core
import Foundation
import PDFKit
import Testing
@testable import PDFs

private let context = FileJobContext()

@Suite struct OpeningTests {
    @Test func explainsBadFiles() throws {
        let folder = try Folder()
        let whole = Fixture.plain(pages: 3)
        let files: [(Data, String)] = [
            (Data(), "This file is empty"),
            (Data("Hello, this is text".utf8), "This is not a PDF, whatever its name says"),
            (Data("%PDF-1.7\nnothing more".utf8), "This PDF is damaged and cannot be opened"),
            (whole.prefix(whole.count / 2), "This PDF is damaged and cannot be opened"),
        ]
        for (data, message) in files {
            let file = try folder.add("a.pdf", data)
            #expect(throws: Problem(message)) { try PDFOpener.info(file) }
        }
        #expect(throws: Problem.self) { try PDFOpener.info(folder.url.appending(path: "missing.pdf")) }
        #expect(throws: Problem.self) { try PDFOpener.info(folder.url) }
    }

    @Test func asksForPasswords() throws {
        let folder = try Folder()
        let locked = folder.url.appending(path: "locked.pdf"), limited = folder.url.appending(path: "limited.pdf")
        Fixture.protect(Fixture.plain(pages: 2), user: "open", owner: "change", at: locked)
        Fixture.protect(Fixture.plain(pages: 2), user: nil, owner: "change", at: limited)
        #expect(throws: PasswordNeeded.toOpen) { try PDFOpener.info(locked) }
        #expect(throws: PasswordNeeded.wrong) { try PDFOpener.info(locked, password: "nope") }
        #expect(throws: PasswordNeeded.toChange) { try PDFOpener.info(locked, password: "open") }
        #expect(throws: PasswordNeeded.toChange) { try PDFOpener.info(limited) }
        for file in [locked, limited] {
            let info = try PDFOpener.info(file, password: "change")
            #expect(info.pageCount == 2 && info.isProtected)
        }
        #expect(try !PDFOpener.info(folder.add("plain.pdf", Fixture.plain(pages: 2))).isProtected)
    }

    /// The output of a protected file is readable and not protected. The tools tell the user this before the work.
    @Test func protectedFilesWorkInEveryTool() async throws {
        let folder = try Folder()
        let locked = folder.url.appending(path: "locked.pdf")
        Fixture.protect(Fixture.rich("A"), user: "open", owner: "change", at: locked)
        let input = PDFInput(url: locked, password: "change")
        let plain = PDFInput(url: try folder.add("plain.pdf", Fixture.plain(pages: 1)))
        var made = [try await PDFJobs.merge([input, plain], context: context)]
        made += try await PDFJobs.split(input, plan: SplitPlan(mode: .keep, ranges: [1...1]), context: context)
        made.append(try await PDFJobs.rotate(input, pages: nil, by: 90, context: context))
        made.append(try await PDFJobs.addPageNumbers(input, PageNumbering(), context: context))
        if let file = try await PDFJobs.compress(input, level: .balanced, context: context).file { made.append(file) }
        for file in made {
            let result = read(file)
            #expect(!result.isEncrypted && !result.isLocked)
            #expect(result.page(at: 0)?.string?.hasPrefix("A one") == true, "\(file.lastPathComponent)")
            #expect(fields(result, page: 1) == ["name=value of A"])
        }
        await #expect(throws: PasswordNeeded.toOpen) { try await PDFJobs.rotate(PDFInput(url: locked), pages: nil, by: 90, context: context) }
    }

    @Test func hugeFilesReportProgressAndCancel() async throws {
        let folder = try Folder()
        let file = PDFInput(url: try folder.add("Big.pdf", Fixture.plain(pages: 4000)))
        let clock = ContinuousClock()
        let start = clock.now
        let seen = Seen()
        let made = try await PDFJobs.rotate(file, pages: nil, by: 90, context: FileJobContext { seen.add($0) })
        #expect(read(made).pageCount == 4000)
        #expect(seen.values.count > 20 && seen.values.last == 1)
        #expect(seen.values == seen.values.sorted())
        #expect(clock.now - start < .seconds(20))
        let before = folder.names

        // Stops in the middle of the work and leaves no files.
        for run in 0..<3 {
            let task = Task.detached {
                let context = FileJobContext { if $0 > 0.5 { withUnsafeCurrentTask { $0?.cancel() } } }
                switch run {
                case 0: _ = try await PDFJobs.merge([file, file], context: context)
                case 1: _ = try await PDFJobs.compress(file, level: .smallest, context: context)
                default: _ = try await PDFJobs.addPageNumbers(file, PageNumbering(), context: context)
                }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(folder.names == before)
        }
    }

    @Test func oddFilesDoNotCrash() async throws {
        let folder = try Folder()
        var pdf = RawPDF()
        // The same page two times, bookmarks in a circle, a field in itself, and links without a target.
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R /AcroForm << /Fields [7 0 R] >> /Names << /Dests 8 0 R >> >>")
        pdf.add(2, "<< /Type /Pages /Count 2 /Kids [3 0 R 3 0 R] /MediaBox [0 0 99 99] >>")
        pdf.add(3, "<< /Type /Page /Parent 2 0 R /Annots [4 0 R 99 0 R] >>")
        pdf.add(4, "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /Dest (missing) >>")
        pdf.add(5, "<< /First 6 0 R /Last 6 0 R >>")
        pdf.add(6, "<< /Title (Loop) /Next 6 0 R /First 6 0 R /Dest [98 0 R /Fit] >>")
        pdf.add(7, "<< /T (f) /Kids [7 0 R] >>")
        pdf.add(8, "<< /Kids [8 0 R] >>")
        let file = PDFInput(url: try folder.add("Odd.pdf", pdf.data))
        let merged = try await PDFJobs.merge([file, file], context: context)
        #expect(read(merged).pageCount == 4)
        let one = try await PDFJobs.split(file, plan: SplitPlan(mode: .keep, ranges: [2...2]), context: context)
        #expect(read(one[0]).pageCount == 1)
        #expect(read(try await PDFJobs.addPageNumbers(file, PageNumbering(), context: context)).string == "1\n2")
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    func add(_ value: Double) { lock.withLock { all.append(value) } }
    var values: [Double] { lock.withLock { all } }
}

@Suite struct PageRangeTests {
    @Test(arguments: [
        ("1-3, 5, 8-", [1...3, 5...5, 8...10]), ("7", [7...7]), ("-2", [1...2]), (" 2 – 4 ; 9 ", [2...4, 9...9]),
        ("3,1", [3...3, 1...1]), ("10-", [10...10]), ("1,,2,", [1...1, 2...2]),
    ]) func reads(text: String, expected: [ClosedRange<Int>]) throws {
        #expect(try PageRanges.parse(text, pageCount: 10) == expected)
    }

    @Test(arguments: [
        ("", "Type the pages, such as 1-3, 5, 8-"), (" , ", "Type the pages, such as 1-3, 5, 8-"),
        ("0", "Pages start at 1, so there is no page 0"), ("11", "There is no page 11. The last page is 10"),
        ("12-", "There is no page 12. The last page is 10"), ("2-40", "There is no page 40. The last page is 10"),
        ("5-2", "“5-2” runs backwards. Write 2-5"), ("1, two", "“two” is not a page or a range. Write 4, 1-3 or 8-"),
        ("1-2-3", "“1-2-3” is not a page or a range. Write 4, 1-3 or 8-"), ("-", "“-” is not a page or a range. Write 4, 1-3 or 8-"),
        ("99999999999999999999999", "There is no page that high. The last page is 10"),
    ]) func explains(text: String, message: String) {
        #expect(throws: Problem(message)) { try PageRanges.parse(text, pageCount: 10) }
    }

    @Test func clickingPagesEditsTheText() {
        #expect(PageRanges.text(PageRanges.toggling(4, in: [1...3, 6...6], joining: true)) == "1-4, 6")
        #expect(PageRanges.text(PageRanges.toggling(2, in: [1...3], joining: true)) == "1, 3")
        #expect(PageRanges.text(PageRanges.toggling(4, in: [1...3], joining: false)) == "1-3, 4")
        #expect(PageRanges.toggling(5, in: [5...5], joining: true).isEmpty)
    }
}
