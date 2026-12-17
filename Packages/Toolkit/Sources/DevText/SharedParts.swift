import Core
import SwiftUI

/// The system text view does the layout of all text before it shows the text. For 1 MB this takes seconds, and for
/// 10 MB approximately twenty seconds. During this time the app does not operate. Thus only a part of longer text
/// shows.
enum TextLimit {
    static let editable = 100_000
    static let preview = 8_000
    /// Up to this size, the work takes some milliseconds. Thus the app can do it immediately.
    static let immediate = 20_000

    static func preview(of text: String) -> String {
        guard text.utf8.count > editable else { return text }
        return String(decoding: text.utf8.prefix(preview), as: UTF8.self) + "…"
    }

    /// The lines around a problem. Each line shows only the part around the column, because JSON frequently has one
    /// very long line.
    static func excerpt(of text: String, line: Int, reach: Int = 2) -> String {
        let bytes = text.utf8
        var current = 1
        var start = bytes.startIndex
        while current < max(line - reach, 1), let newline = bytes[start...].firstIndex(of: 0x0A) {
            start = bytes.index(after: newline)
            current += 1
        }
        let lines = bytes[start...].prefix(preview).split(separator: 0x0A, maxSplits: reach * 2 + 1, omittingEmptySubsequences: false)
        return lines.prefix(reach * 2 + 1).map { String(decoding: $0.prefix(400), as: UTF8.self) }.joined(separator: "\n")
    }

    static func size(of text: String) -> String {
        Int64(text.utf8.count).formatted(.byteCount(style: .file))
    }
}

/// A `TextTool` that never blocks the app and that accepts very long text.
struct ConvertTool<Mode: Hashable & Sendable, Controls: View>: View {
    private struct Request: Equatable { let text: String; let mode: Mode }

    let title: String
    @Binding var text: String
    let mode: Mode
    /// For work where the size of the text does not show the necessary time.
    var alwaysInBackground = false
    let convert: @Sendable (String, Mode) -> TextToolResult
    @ViewBuilder let controls: Controls

    @ViewState private var latest = LatestResult<TextToolResult>()

    private var isImmediate: Bool { !alwaysInBackground && text.utf8.count <= TextLimit.immediate }

    private var isLarge: Bool {
        if text.utf8.count > TextLimit.editable { return true }
        if case .success(let output, _)? = latest.value { return output.utf8.count > TextLimit.editable }
        return false
    }

    var body: some View {
        Group {
            if isLarge {
                LargeResult(title: title, text: $text, result: latest.value) { allControls }
            } else {
                TextTool(title, input: $text, result: latest.value ?? .success("")) { allControls }
            }
        }
        .onChange(of: Request(text: text, mode: mode), initial: true) { _, request in
            guard !request.text.isEmpty else { latest.reset(); return }
            let (text, mode, convert) = (request.text, request.mode, convert)
            latest.update(immediately: isImmediate) { convert(text, mode) }
        }
    }

    @ViewBuilder private var allControls: some View {
        if latest.isWorking { Spinner(isSmall: true) }
        controls
    }
}

/// A result that is too long to show or change in full. The copy button copies all of it.
private struct LargeResult<Controls: View>: View {
    let title: String
    @Binding var text: String
    let result: TextToolResult?
    @ViewBuilder let controls: Controls

    var body: some View {
        ToolPage(title) {
            switch result {
            case nil: TextBox("Input", text: TextLimit.preview(of: text))
            case .success(let output, _): TextBox("Start of the result", text: TextLimit.preview(of: output))
            case .failure(_, let line): TextBox("Input near the problem", text: TextLimit.excerpt(of: text, line: line ?? 1))
            }
        } controls: {
            controls
        } footer: {
            switch result {
            case nil: StatusLine("Working on \(TextLimit.size(of: text))")
            case .success(let output, let note):
                StatusLine(output.utf8.count > TextLimit.editable ? note + ". Only the start is shown. Copy gives all of it" : note, .done)
            case .failure(let message, _): StatusLine(message, .failed)
            }
            Button("Clear") { text = "" }.buttonStyle(.notchSecondary)
            if case .success(let output, _)? = result { CopyButton(text: output) }
        }
    }
}
