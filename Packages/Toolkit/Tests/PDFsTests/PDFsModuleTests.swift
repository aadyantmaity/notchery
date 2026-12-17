import AppKit
import Core
import SwiftUI
import Testing
@testable import PDFs

@Test func offersFiveTools() {
    let tools = PDFsModule.tools
    #expect(Set(tools.map(\.id)).count == 5)
    #expect(Set(ToolRegistry(tools: tools).search("pdf").map(\.name)) == ["Merge PDF", "Split PDF", "Rotate PDF", "Add page numbers", "Compress PDF"])
}

private func suggestions(_ paths: String...) -> [String] {
    ToolRegistry(tools: PDFsModule.tools).suggestions(for: .files(paths.map { URL(filePath: $0) })).map(\.name)
}

@Test func suggestsTheRightToolFirst() {
    // None of these files exist. Thus this also shows that the match does not read the files.
    #expect(suggestions("/nowhere/a.pdf").prefix(2) == ["Compress PDF", "Split PDF"])
    #expect(suggestions("/nowhere/a.pdf", "/nowhere/b.PDF").first == "Merge PDF")
    #expect(suggestions("/nowhere/a.png").isEmpty)
    for input in [ToolInput.none, .text("/nowhere/a.pdf"), .text("merge these pdf files"), .files([]), .files([URL(string: "https://example.com/a.pdf")!])] {
        #expect(PDFsModule.tools.allSatisfy { $0.match(input) == 0 })
    }
}

@Test func mixedFilesScoreLower() {
    let pdf = URL(filePath: "/nowhere/a.pdf"), picture = URL(filePath: "/nowhere/b.png")
    for tool in PDFsModule.tools {
        #expect(tool.match(.files([pdf, pdf, picture])) < tool.match(.files([pdf, pdf])))
        #expect(tool.match(.files([pdf, picture])) < tool.match(.files([pdf])))
        #expect(tool.match(.files([pdf, picture])) > 0)
    }
}

@Test func reordering() {
    #expect(Reorder.target(from: 1, distance: 50, rowHeight: 46, count: 4) == 2)
    #expect(Reorder.target(from: 1, distance: 20, rowHeight: 46, count: 4) == 1)
    #expect(Reorder.target(from: 1, distance: -900, rowHeight: 46, count: 4) == 0)
    #expect(Reorder.target(from: 1, distance: 900, rowHeight: 46, count: 4) == 3)
    var items = ["a", "b", "c", "d"]
    Reorder.move(&items, from: 0, to: 2)
    #expect(items == ["b", "c", "a", "d"])
    Reorder.move(&items, from: 3, to: 0)
    #expect(items == ["d", "b", "c", "a"])
    Reorder.move(&items, from: 3, to: 4)
    #expect(items == ["d", "b", "c", "a"])
}

@MainActor @Test func linesAboutTheResult() {
    let file = URL(filePath: "/nowhere/a.pdf")
    #expect(CompressView.summary(CompressionResult(before: 1_000_000, after: 250_000, file: file)).contains("75"))
    #expect(CompressView.summary(CompressionResult(before: 1_000_000, after: 990_000, file: nil)).contains("nothing was saved"))
    #expect(PageNumbersView.summary(PageNumbering(start: 5), pageCount: 3) == "Numbers run from 5 to 7")
    #expect(PageNumbersView.summary(PageNumbering(start: 1, skipsFirst: true), pageCount: 3) == "Page 1 stays blank, and page 2 gets 2")
    let info = PDFInfo(pageCount: 2, isProtected: true, isSigned: false, byteCount: 1)
    #expect(PDFFile.warning([info]) == "The new file will not have a password.")
    #expect(MergeView.summary(files: 2, ready: [info]) == "1 file cannot be used yet")
    #expect(MergeView.summary(files: 2, ready: [info, info]) == "2 files, 4 pages")
}

@MainActor @Test func passwordsUnlockAFile() async throws {
    let folder = try Folder()
    let url = folder.url.appending(path: "locked.pdf")
    Fixture.protect(Fixture.plain(pages: 2), user: "open", owner: "change", at: url)
    let file = PDFFile(url)
    func settle(_ expected: PDFFile.State) async throws {
        for _ in 0..<500 where file.state != expected { try await Task.sleep(for: .milliseconds(10)) }
        #expect(file.state == expected)
    }
    try await settle(.locked(.toOpen))
    #expect(file.info == nil)
    file.unlock("nope")
    try await settle(.locked(.wrong))
    #expect(file.input.password == nil)
    file.unlock("change")
    try await settle(.ready(try PDFOpener.info(url, password: "change")))
    #expect(file.input.password == "change")
    let picture = await PageImages(file.input).image(page: 1, fitting: CGSize(width: 60, height: 60))
    #expect(picture != nil)
}

/// Does the layout of tools in a window that never shows. It measures size, not appearance.
@MainActor @Test func everyToolFitsThePanel() async throws {
    let folder = try Folder()
    let paths = ToolkitPaths(support: folder.url)
    let context = ToolkitContext(paths: paths)
    let good = try folder.add("A long name for a file, as they often are when they come from the office.pdf", Fixture.plain(pages: 300))
    let rich = try folder.add("Rich.pdf", Fixture.rich("A")), bad = try folder.add("Bad.pdf", Data())
    let locked = folder.url.appending(path: "Locked.pdf")
    Fixture.protect(Fixture.plain(pages: 2), user: "open", owner: "change", at: locked)
    for tool in PDFsModule.tools {
        for files in [[], [good], [bad], [locked], [good, rich, bad, locked]] {
            // This measures inside the frame, because the frame always has the specified width.
            var widest: CGFloat = 0
            let view = tool.makeView(files.isEmpty ? .none : .files(files)).environment(context)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widest = max(widest, $0) }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 336, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view.frame(width: 336).fixedSize(horizontal: false, vertical: true))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            #expect(widest > 0 && widest <= 336, "\(tool.id) \(files.count): \(widest)")
            #expect(host.fittingSize.height > 60 && host.fittingSize.height < 480, "\(tool.id) \(files.count): \(host.fittingSize)")
        }
    }
}
