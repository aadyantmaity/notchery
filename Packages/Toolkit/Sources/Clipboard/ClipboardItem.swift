import Core
import CryptoKit
import Foundation

struct SourceApp: Codable, Sendable, Hashable, Identifiable {
    var bundleID: String
    var name: String
    var id: String { bundleID }
}

/// One copied item. Long text and images are in a separate file. Refer to `HistoryFiles`.
struct ClipboardItem: Codable, Sendable, Equatable, Identifiable {
    enum Kind: String, Codable, Sendable { case text, link, image, files }

    /// The app reads text that is longer than this from the disk when necessary. Thus a long history uses little
    /// memory.
    static let headLength = 4_000

    var id = UUID()
    var kind: Kind
    /// The text or link, or only its start when `hasPayload` is true. Empty for images and files.
    var text = ""
    var paths: [String] = []
    /// The pasteboard type of the stored image.
    var imageType: String?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var hasPayload = false
    var byteCount: Int
    /// Equal content gives an equal digest. Thus a second copy of the same content does not make a second item.
    var digest: String
    /// The types on the clipboard at the time of the copy. The app can examine them again for private markers.
    var types: [String] = []
    /// The app that was in front. macOS does not guarantee that this app made the copy.
    var source: SourceApp?
    var copiedAt: Date
    var isPinned = false

    /// One line for a list.
    var title: String {
        switch kind {
        case .text, .link:
            let line = text.prefix(1_000).split(whereSeparator: \.isNewline)
                .first { $0.contains { !$0.isWhitespace } } ?? ""
            let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return words.isEmpty ? "Blank text" : String(words.prefix(200))
        case .image:
            guard let pixelWidth, let pixelHeight else { return "Image" }
            return "Image, \(pixelWidth) × \(pixelHeight)"
        case .files:
            let first = paths.first.map { URL(filePath: $0).lastPathComponent } ?? "File"
            return paths.count > 1 ? "\(first) and \(paths.count - 1) more" : first
        }
    }

    var symbol: String {
        switch kind {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .files: paths.count > 1 ? "doc.on.doc" : "doc"
        }
    }

    /// The text that a search examines, without long text on the disk.
    var searchText: String {
        let kindWords = switch kind {
        case .text: "text"
        case .link: "link"
        case .image: "image picture"
        case .files: "file"
        }
        return ([text, kindWords, source?.name ?? ""] + paths).joined(separator: "\n")
    }

    static func digest(_ kind: Kind, _ data: Data) -> String {
        var hash = SHA256()
        // For the user, a link and the same text are the same item.
        hash.update(data: Data((kind == .link ? Kind.text : kind).rawValue.utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct HistorySettings: Codable, Sendable, Equatable {
    static let counts = [50, 100, 200, 500, 1_000]
    static let ages: [Int?] = [1, 7, 30, 90, 365, nil]

    var maximumCount = 200
    /// Nil keeps items until the count limit removes them.
    var maximumDays: Int? = 30
    var isPaused = false
    /// Password managers mark their copies. This list is for a password manager that does not.
    var excluded = [
        SourceApp(bundleID: "com.1password.1password", name: "1Password"),
        SourceApp(bundleID: "com.bitwarden.desktop", name: "Bitwarden"),
        SourceApp(bundleID: "org.keepassxc.keepassxc", name: "KeePassXC"),
        SourceApp(bundleID: "com.apple.keychainaccess", name: "Keychain Access"),
        SourceApp(bundleID: "com.apple.Passwords", name: "Passwords"),
    ]

    func excludes(_ apps: [SourceApp]) -> Bool {
        apps.contains { app in excluded.contains { $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame } }
    }
}

/// The rules for which items to keep. They use no state, no disk and no clipboard.
enum HistoryRules {
    static let maximumTextBytes = 2 << 20
    static let maximumImageBytes = 20 << 20
    /// The size before conversion. A screenshot can arrive as TIFF without compression, which is much larger than
    /// the stored PNG.
    static let maximumRawImageBytes = 250 << 20
    static let maximumFiles = 1_000
    /// The limit for items without a pin. Items with a pin have an equal, separate limit.
    static let maximumTotalBytes = 200 << 20

    static func isPrivate(_ types: [String]) -> Bool { types.contains(where: Pasteboard.privateTypes.contains) }

    /// The items to delete. These are all private items, then items without a pin that are too old or over a limit.
    /// The newest item in `items` is first.
    static func expired(_ items: [ClipboardItem], settings: HistorySettings, now: Date) -> Set<UUID> {
        var removed: Set<UUID> = []
        var count = 0
        var bytes = 0
        for item in items {
            if isPrivate(item.types) { removed.insert(item.id); continue }
            if item.isPinned { continue }
            let isOld = settings.maximumDays.map { now.timeIntervalSince(item.copiedAt) > Double($0) * 86_400 } ?? false
            guard !isOld, count < settings.maximumCount, item.byteCount <= maximumTotalBytes - bytes else {
                removed.insert(item.id)
                continue
            }
            count += 1
            bytes += item.byteCount
        }
        return removed
    }

    static func canPin(_ item: ClipboardItem, in items: [ClipboardItem]) -> Bool {
        items.filter(\.isPinned).reduce(item.byteCount) { $0 + $1.byteCount } <= maximumTotalBytes
    }

    static func sorted(_ items: [ClipboardItem]) -> [ClipboardItem] { items.sorted { $0.copiedAt > $1.copiedAt } }

    /// All words must occur, in any sequence.
    static func matches(_ text: String, words: [String]) -> Bool {
        words.allSatisfy { text.localizedStandardContains($0) }
    }

    static func words(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Only when all of the text is one address. "See example.com" is text.
    static func isLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8_000).contains(trimmed.utf8.count), !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "mailto" { return trimmed.contains("@") }
        return ["http", "https", "ftp"].contains(scheme) && !(url.host() ?? "").isEmpty
    }
}
