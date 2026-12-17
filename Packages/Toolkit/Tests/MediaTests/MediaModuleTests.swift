import AVKit
import Core
import Foundation
import Testing
@testable import Media

@Test func fiveToolsWithTheirOwnIDs() {
    let tools = MediaModule.tools
    #expect(tools.count == 5)
    #expect(Set(tools.map(\.id)).count == 5)
    #expect(tools.allSatisfy { $0.category == .media })
}

/// The files do not exist. This also shows that the code does not read the disk.
private func suggestions(_ names: String...) -> [String] {
    ToolRegistry(tools: MediaModule.tools).suggestions(for: .files(names.map { URL(filePath: "/nowhere/\($0)") })).map(\.id)
}

@Test func suggestsToolsForMedia() {
    #expect(suggestions("Film.mp4") == ["video-converter", "mp4-to-mp3", "trim-media"])
    #expect(suggestions("IMG_1.MOV") == ["video-converter", "mp4-to-mp3", "trim-media"])
    #expect(suggestions("Memo.m4a") == ["mp4-to-mp3", "trim-media"])
    #expect(suggestions("Song.mp3") == ["trim-media"])
    #expect(suggestions("a.mov", "b.mp4") == ["video-converter", "mp4-to-mp3"])
}

@Test func ignoresEverythingElse() {
    #expect(suggestions("Report.pdf") == [])
    #expect(suggestions("Photo.jpg") == [])
    // TypeScript and not video.
    #expect(suggestions("index.ts") == [])
    #expect(suggestions("module.mts") == [])
    #expect(suggestions("list.m3u8") == [])
    #expect(suggestions("Film.mp4", "Report.pdf") == [])
    #expect(suggestions("README") == [])
    for input in [ToolInput.text("Film.mp4"), .none, .files([]), .files([URL(string: "https://example.com/a.mp4")!])] {
        #expect(MediaModule.tools.allSatisfy { $0.match(input) == 0 })
    }
}

/// The tool opens with the file and tells why it does not work. But the app never suggests it.
@Test func acceptsFilesMacOSCannotRead() {
    let input = ToolInput.files([URL(filePath: "/nowhere/Film.mkv")])
    #expect(suggestions("Film.mkv") == [])
    #expect(MediaFiles.converterScore(input) > 0)
    #expect(MediaFiles.mp3Score(input) > 0)
}

@Test func recordersAreNeverSuggested() {
    let recorders = MediaModule.tools.filter { $0.id.hasSuffix("recorder") }
    #expect(recorders.count == 2)
    #expect(recorders.allSatisfy { $0.match(.files([URL(filePath: "/nowhere/Film.mp4")])) == 0 && $0.match(.text("record")) == 0 })
}

/// The window of the closed panel is only as high as the notch. The tool in it stays in memory for some time.
@Test @MainActor func previewPausesWhenThePanelCloses() async throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let view = QuietPlayerView(frame: CGRect(x: 0, y: 100, width: 300, height: 150))
    view.autoresizingMask = []
    view.player = AVPlayer()
    window.contentView?.autoresizesSubviews = false
    window.contentView?.clipsToBounds = true
    window.contentView?.addSubview(view)
    view.player?.rate = 1
    window.setContentSize(CGSize(width: 400, height: 280))
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.player?.rate == 1)
    window.setContentSize(CGSize(width: 200, height: 40))
    for _ in 0..<100 where view.player?.rate != 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(view.player?.rate == 0, "visible: \(view.visibleRect)")
}
