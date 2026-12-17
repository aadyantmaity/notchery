import Core
import Foundation

/// The score of each tool for the copied text. The app never suggests a score below 0.5.
enum Suggestion {
    static func qrCode(_ input: ToolInput) -> Double { input.trimmedText(limit: QRCode.mostBytes).map(isWebLink) == true ? 0.55 : 0 }

    static func isWebLink(_ text: String) -> Bool {
        let lowercased = text.prefix(8).lowercased()
        guard lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://"),
              !text.contains(where: \.isWhitespace), let host = URL(string: text)?.host() else { return false }
        return !host.isEmpty
    }
}
