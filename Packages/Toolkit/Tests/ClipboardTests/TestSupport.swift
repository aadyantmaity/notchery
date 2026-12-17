import AppKit
import Core
import ImageIO
import UniformTypeIdentifiers
@testable import Clipboard

/// Replaces the clipboard and counts each read.
@MainActor
final class FakeBoard: ClipboardBoard {
    var changeCount = 1
    var access = ClipboardStore.Access.allowed
    var isUndecided = false
    var types: [String] = []
    var result = CaptureResult.nothing
    var reads = 0
    var written: [Capture.Content] = []
    /// Runs in the middle of a read.
    var whileReading: (FakeBoard) -> Void = { _ in }

    func put(_ content: Capture.Content, types: [String] = ["public.utf8-plain-text"]) {
        changeCount += 1
        self.types = types
        result = HistoryRules.isPrivate(types) ? .isPrivate : .content(content, types: types)
    }

    func put(_ text: String) { put(.text(text)) }

    func read() -> CaptureResult {
        reads += 1
        defer { whileReading(self) }
        return result
    }

    func write(_ content: Capture.Content) {
        written.append(content)
        put(content)
    }
}

@MainActor
final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now += seconds }
}

/// A history in a temporary folder, with a simulated clipboard and clock. The folder goes away with this object.
@MainActor
final class Rig {
    let folder: URL
    let board = FakeBoard()
    let store = ClipboardStore()
    let clock = Clock()
    private(set) var history: ClipboardHistory

    static let notes = SourceApp(bundleID: "com.example.notes", name: "Notes")
    static let vault = SourceApp(bundleID: "com.example.vault", name: "Vault")

    init() async {
        folder = temporaryFolder()
        history = Self.make(folder, board, store, clock)
        await history.load()
    }

    private static func make(_ folder: URL, _ board: FakeBoard, _ store: ClipboardStore, _ clock: Clock) -> ClipboardHistory {
        ClipboardHistory(files: HistoryFiles(folder: folder), store: store, board: board, frontApp: notes, now: { clock.now })
    }

    /// Simulates that the app quits and opens again.
    func relaunch() async {
        await history.settle()
        history.stop()
        history = Self.make(folder, board, store, clock)
        await history.load()
    }

    func copy(_ text: String) async {
        clock.advance(1)
        board.put(text)
        history.check()
        await history.settle()
    }

    var texts: [String] { history.items.map(\.text) }
    var fileNames: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: items.path)) ?? []).sorted() }
    var items: URL { folder.appending(path: "items") }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "ClipboardTests-\(UUID().uuidString)", directoryHint: .isDirectory)
}

/// Random data, which does not compress.
func testImage(width: Int, height: Int, type: UTType = .png) -> Data {
    var generator = SystemRandomNumberGenerator()
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for index in pixels.indices { pixels[index] = index % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &generator) }
    let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}
