import AppKit
import Core
import Testing
@testable import Clipboard

/// This uses real pasteboards with private names. It never uses the general pasteboard.
@MainActor @Suite struct BoardTests {
    private func withBoard(_ body: (NSPasteboard, SystemBoard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try body(pasteboard, SystemBoard(board: pasteboard))
    }

    private func content(_ result: CaptureResult) -> Capture.Content? {
        if case .content(let content, _) = result { content } else { nil }
    }

    @Test func emptyAndUnknown() {
        withBoard { pasteboard, board in
            pasteboard.clearContents()
            #expect(board.read() == .nothing)
            pasteboard.setData(Data([1]), forType: .init("com.example.private"))
            #expect(board.read() == .nothing)
        }
    }

    @Test func eachKindComesBackAsItWasWritten() throws {
        let png = testImage(width: 8, height: 8)
        try withBoard { _, board in
            for value in [Capture.Content.text("héllo\n"), .image(png, type: "public.png"),
                          .files([URL(filePath: "/System/Library/CoreServices"), URL(filePath: "/private/etc/hosts")])] {
                let before = board.changeCount
                board.write(value)
                #expect(board.changeCount != before)
                let read = try #require(content(board.read()))
                if case .files(let urls) = read, case .files(let expected) = value {
                    #expect(urls.map(\.path) == expected.map(\.path))
                } else {
                    #expect(read == value)
                }
            }
        }
    }

    @Test(arguments: Pasteboard.privateTypes.sorted()) func markedContentIsPrivate(type: String) {
        withBoard { pasteboard, board in
            pasteboard.clearContents()
            pasteboard.setString("hunter2", forType: .string)
            pasteboard.setString("", forType: .init(type))
            #expect(board.read() == .isPrivate)
        }
    }

    @Test func coreMarksCopiedPasswords() {
        withBoard { pasteboard, board in
            Pasteboard.copy("hunter2", concealed: true, to: pasteboard)
            #expect(board.read() == .isPrivate)
        }
    }

    @Test func textWinsOverAPictureOfIt() {
        withBoard { pasteboard, board in
            pasteboard.clearContents()
            pasteboard.setString("cells", forType: .string)
            pasteboard.setData(testImage(width: 4, height: 4), forType: .png)
            #expect(content(board.read()) == .text("cells"))
        }
    }

    @Test func pictureWinsOverItsAddress() {
        let png = testImage(width: 4, height: 4)
        withBoard { pasteboard, board in
            pasteboard.clearContents()
            pasteboard.setString("https://example.com/a.png", forType: .string)
            pasteboard.setString("https://example.com/a.png", forType: .URL)
            pasteboard.setData(png, forType: .png)
            #expect(content(board.read()) == .image(png, type: "public.png"))
        }
    }

    @Test func addressWithoutText() {
        withBoard { pasteboard, board in
            pasteboard.clearContents()
            pasteboard.setString("https://example.com", forType: .URL)
            #expect(content(board.read()) == .text("https://example.com"))
        }
    }
}
