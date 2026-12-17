import Foundation
import SwiftUI

public enum ToolInput: Sendable, Equatable {
    case text(String)
    case files([URL])
    case none

    public var isEmpty: Bool {
        switch self {
        // The limit keeps this fast. Text with this many spaces at its start is not useful for suggestions.
        case .text(let text): text.unicodeScalars.prefix(10_000).allSatisfy(\.properties.isWhitespace)
        case .files(let urls): urls.isEmpty
        case .none: true
        }
    }

    public var text: String? { if case .text(let text) = self { text } else { nil } }
    public var files: [URL] { if case .files(let urls) = self { urls } else { [] } }
}

public enum ToolCategory: String, CaseIterable, Identifiable, Sendable {
    // These cases are in the sequence on the screen.
    case clipboard, devText, everyday, images, pdfs, media

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .clipboard: "Clipboard"
        case .devText: "Code"
        case .everyday: "Everyday"
        case .images: "Images"
        case .pdfs: "PDFs"
        case .media: "Media"
        }
    }

    public var symbol: String {
        switch self {
        case .clipboard: "clipboard"
        case .devText: "chevron.left.forwardslash.chevron.right"
        case .everyday: "plus.forwardslash.minus"
        case .images: "photo"
        case .pdfs: "doc.text"
        case .media: "film"
        }
    }
}

/// The size of the open panel. Most tools use the regular size.
public enum PanelSize: Sendable {
    case regular
    /// For tools where the user works on a picture.
    case large
}

public struct Tool: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// A short description after the name, such as "Tidy or find the error".
    public let summary: String
    /// The name of the input, such as "JSON". When this tool is the best match, the app shows this adjacent to the notch.
    public let inputLabel: String?
    /// The SF Symbol name.
    public let symbol: String
    public let category: ToolCategory
    /// More words that find this tool in a search.
    public let keywords: [String]
    public let panel: PanelSize
    /// 0 = not relevant, 1 = certain. This must be fast and have no side effects. It runs off the main thread.
    public let match: @Sendable (ToolInput) -> Double
    public let makeView: @MainActor @Sendable (ToolInput) -> AnyView

    public init(
        id: String,
        name: String,
        summary: String,
        inputLabel: String? = nil,
        symbol: String,
        category: ToolCategory,
        keywords: [String] = [],
        panel: PanelSize = .regular,
        match: @escaping @Sendable (ToolInput) -> Double = { _ in 0 },
        makeView: @escaping @MainActor @Sendable (ToolInput) -> AnyView
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.inputLabel = inputLabel
        self.symbol = symbol
        self.category = category
        self.keywords = keywords
        self.panel = panel
        self.match = match
        self.makeView = makeView
    }
}

/// The interface of a module. Only `tools` is mandatory.
public protocol ToolModule: SendableMetatype {
    static var tools: [Tool] { get }

    /// The app calls this one time when it starts. Start observers and keep `context` here.
    /// This must return quickly. Do not use the processor while the app is idle.
    @MainActor static func start(_ context: ToolkitContext)

    /// The app calls this when it quits. Release all objects that the system would keep.
    @MainActor static func stop()

    /// An optional section in the settings window. Its title is `settingsTitle`.
    @MainActor static var settingsView: AnyView? { get }
    static var settingsTitle: String { get }

    /// The macOS permissions that the tools need. The settings window shows them.
    @MainActor static var permissions: [Permission] { get }
}

extension ToolModule {
    @MainActor public static func start(_ context: ToolkitContext) {}
    @MainActor public static func stop() {}
    @MainActor public static var settingsView: AnyView? { nil }
    public static var settingsTitle: String { "" }
    @MainActor public static var permissions: [Permission] { [] }
}
