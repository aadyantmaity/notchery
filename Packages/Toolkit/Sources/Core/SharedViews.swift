import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Pages

/// The frame of each tool. It has the name with controls on the right, then the content, then a footer.
/// The height of the panel increases to approximately 300 points. After that, the content scrolls.
public struct ToolPage<Controls: View, Content: View, Footer: View>: View {
    private let title: String
    private let controls: Controls
    private let content: Content
    private let footer: Footer

    public init(
        _ title: String, @ViewBuilder content: () -> Content,
        @ViewBuilder controls: () -> Controls = { EmptyView() }, @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.title = title
        self.controls = controls()
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            HStack(spacing: 8) {
                Text(title).font(Style.headline).foregroundStyle(Style.textPrimary).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                controls
            }
            .padding(.leading, 6)
            .frame(minHeight: 24)
            content
            HStack(spacing: 6) { footer }
        }
    }
}

/// One short line about the result, for a footer.
public struct StatusLine: View {
    public enum Kind: Sendable { case plain, done, failed }
    private let text: String
    private let kind: Kind

    public init(_ text: String, _ kind: Kind = .plain) {
        self.text = text
        self.kind = kind
    }

    public var body: some View {
        HStack(spacing: 6) {
            switch kind {
            case .plain: EmptyView()
            case .done: Image(systemName: "checkmark").accessibilityHidden(true)
            case .failed: Image(systemName: "exclamationmark.triangle").accessibilityLabel("Error")
            }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .font(Style.caption)
        .foregroundStyle(kind == .done ? Style.textDone : kind == .failed ? Style.textFailed : Style.textSecondary)
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A separate error, outside a footer.
public struct ErrorRow: View {
    private let message: String
    public init(_ message: String) { self.message = message }
    public var body: some View { StatusLine(message, .failed) }
}

/// Tells why there is no content, and what to do.
public struct EmptyState: View {
    private let title: String
    private let detail: String?
    public init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Style.headline).foregroundStyle(Style.textPrimary)
            if let detail { Text(detail).font(Style.caption).foregroundStyle(Style.textSecondary) }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Text

/// Copies text and shows a check mark for a short time.
public struct CopyButton: View {
    private let title: String
    private let text: String
    private let isSecret: Bool
    private let isPrimary: Bool
    @ViewState private var copies = 0
    @ViewState private var isConfirming = false

    public init(_ title: String = "Copy", text: String, concealed: Bool = false, primary: Bool = true) {
        self.title = title
        self.text = text
        self.isSecret = concealed
        self.isPrimary = primary
    }

    public var body: some View {
        Button {
            Pasteboard.copy(text, concealed: isSecret)
            copies += 1
            isConfirming = true
        } label: {
            Label(isConfirming ? "Copied" : title, systemImage: isConfirming ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(NotchButtonStyle(isPrimary: isPrimary))
        .disabled(text.isEmpty)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isConfirming = false }
        }
    }
}

/// A text box with many lines. Its height increases with the content, then it scrolls.
public struct TextBox: View {
    static let lineHeight: CGFloat = 17
    /// TextEditor does the layout of all text at the same time. With 1 MB of text, this stops the app for seconds.
    nonisolated static let maximumShown = 100_000
    private let label: String
    @Binding private var text: String
    private let isMonospaced: Bool
    private let maxLines: Int
    private var isEditable = true

    /// VoiceOver reads `label`.
    public init(_ label: String, text: Binding<String>, monospaced: Bool = true, maxLines: Int = 9) {
        self.label = label
        _text = text
        self.isMonospaced = monospaced
        self.maxLines = maxLines
    }

    /// Text that the user can read and select but not change.
    public init(_ label: String, text: String, monospaced: Bool = true, maxLines: Int = 9) {
        self.init(label, text: .constant(text), monospaced: monospaced, maxLines: maxLines)
        isEditable = false
    }

    /// The number of lines, with wrapped lines included. This examines only the necessary part of the text.
    nonisolated static func lineCount(_ text: String, maxLines: Int, charactersPerLine: Int = 50) -> Int {
        var lines = 1
        var column = 0
        for character in text {
            if character.isNewline {
                lines += 1
                column = 0
            } else {
                column += 1
                if column > charactersPerLine { lines += 1; column = 1 }
            }
            if lines >= maxLines { return maxLines }
        }
        return lines
    }

    /// The start of a text that is too long to show, or nil if all of the text can show.
    nonisolated static func shortened(_ text: String) -> String? {
        text.utf8.count > maximumShown ? String(decoding: text.utf8.prefix(maximumShown), as: UTF8.self) : nil
    }

    public var body: some View {
        if let start = Self.shortened(text) {
            VStack(alignment: .leading, spacing: 6) {
                editor(.constant(start))
                HStack(spacing: 6) {
                    StatusLine(isEditable ? "Too long to edit here. Only the start is shown." : "Only the start is shown. Copy gives you all of it.")
                    if isEditable { Button("Clear") { text = "" }.buttonStyle(.notchSecondary) }
                }
            }
        } else {
            editor($text)
        }
    }

    private func editor(_ text: Binding<String>) -> some View {
        let lines = Self.lineCount(text.wrappedValue, maxLines: maxLines)
        return TextEditor(text: text)
            .font(isMonospaced ? Style.code : Style.body)
            .lineSpacing(isMonospaced ? 3 : 1)
            .foregroundStyle(Style.textPrimary)
            .scrollContentBackground(.hidden)
            .scrollIndicators(lines >= maxLines ? .automatic : .never)
            .padding(.horizontal, 7)
            .padding(.vertical, 8)
            .frame(height: CGFloat(max(lines, 2)) * Self.lineHeight + 18)
            .fieldBox()
            .accessibilityLabel(label)
    }
}

/// The result of a text tool.
public enum TextToolResult: Sendable, Equatable {
    /// `note` is a short line such as "Valid JSON, 3 keys".
    case success(String, note: String = "")
    /// The first `line` is 1. The input shows a mark on this line.
    case failure(String, line: Int? = nil)
}

/// A full tool that changes text into different text. It shows the result, or the input with a mark on the problem.
public struct TextTool<Controls: View>: View {
    private let title: String
    @Binding private var input: String
    private let result: TextToolResult
    private let isMonospaced: Bool
    private let controls: Controls
    @ViewState private var isEditing = false
    @FocusState private var isFocused: Bool

    public init(
        _ title: String, input: Binding<String>, result: TextToolResult, monospaced: Bool = true,
        @ViewBuilder controls: () -> Controls = { EmptyView() }
    ) {
        self.title = title
        _input = input
        self.result = result
        self.isMonospaced = monospaced
        self.controls = controls()
    }

    private var showsInput: Bool { isEditing || input.isEmpty }

    public var body: some View {
        ToolPage(title) {
            if showsInput {
                TextBox("Input", text: $input, monospaced: isMonospaced).focused($isFocused)
            } else {
                switch result {
                case .success(let output, _): TextBox("Result", text: output, monospaced: isMonospaced)
                case .failure(_, let line): MarkedLines(text: input, marked: line)
                }
            }
        } controls: {
            controls
        } footer: {
            footer
        }
        // When the user types in an empty tool, the view must not change to the result after one letter.
        .onChange(of: isFocused) { _, focused in if focused { isEditing = true } }
    }

    @ViewBuilder private var footer: some View {
        if showsInput {
            StatusLine("Type or paste text")
            Button("Show result") { isEditing = false }
                .buttonStyle(.notchPrimary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(input.isEmpty)
        } else {
            switch result {
            case .success(let output, let note):
                StatusLine(note, note.isEmpty ? .plain : .done)
                editButton
                CopyButton(text: output)
            case .failure(let message, _):
                StatusLine(message, .failed)
                editButton
            }
        }
    }

    private var editButton: some View {
        Button("Edit input") { isEditing = true; isFocused = true }.buttonStyle(.notchSecondary)
    }
}

/// Read-only text with a mark on one line. If the text is long, only the part around that line shows.
struct MarkedLines: View {
    struct Line: Identifiable { let id: Int; let text: String }
    let text: String
    let marked: Int?

    static func visible(_ text: String, around marked: Int?, reach: Int = 60) -> [Line] {
        let first = max((marked ?? 1) - reach, 1)
        let last = (marked ?? 1) + reach
        return text.split(maxSplits: last, omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            .prefix(last).enumerated().dropFirst(first - 1)
            .map { Line(id: $0.offset + 1, text: String($0.element.prefix(400))) }
    }

    var body: some View {
        let lines = Self.visible(text, around: marked)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(Style.code).foregroundStyle(Style.textPrimary).lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: TextBox.lineHeight, alignment: .leading)
                            .background { if line.id == marked { Rectangle().fill(Style.textFailed.opacity(0.25)) } }
                            .accessibilityValue(line.id == marked ? "Problem is on this line" : "")
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear { if let marked, marked > 8 { proxy.scrollTo(marked, anchor: .center) } }
        }
        .frame(height: CGFloat(min(max(lines.count, 2), 9)) * TextBox.lineHeight)
        .padding(.vertical, 9)
        .fieldBox()
        .accessibilityLabel("Input")
    }
}

// MARK: Files

/// Accepts files that the user drops. A click opens a file dialog.
public struct FileDropArea: View {
    @Environment(ToolkitContext.self) private var context
    private let prompt: String
    private let types: [UTType]
    private let pasteTypes: [UTType]
    private let current: [URL]
    private let allowsMultiple: Bool
    private let onFiles: ([URL]) -> Void
    @Environment(\.pasteTargets) private var pasteTargets
    @ViewState private var isTargeted = false
    @ViewState private var id = UUID()

    /// This ignores files that are not in `types`. An empty list accepts all files.
    /// The Paste button shows for files in `pasteTypes` that are not in `current`. Without `pasteTypes`, it uses `types`.
    public init(
        _ prompt: String = "Drop files here", types: [UTType] = [], pasteTypes: [UTType]? = nil, current: [URL] = [],
        allowsMultiple: Bool = true,
        onFiles: @escaping ([URL]) -> Void
    ) {
        self.prompt = prompt
        self.types = types
        self.pasteTypes = pasteTypes ?? types
        self.current = current
        self.allowsMultiple = allowsMultiple
        self.onFiles = onFiles
    }

    public var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.down").accessibilityHidden(true)
                Text(prompt)
            }
            .font(Style.body)
            .foregroundStyle(Style.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(isTargeted ? Style.fillSelected : Style.fillField, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isTargeted ? Style.textAccent : Style.textSecondary, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens a dialog to choose files")
        .overlay(alignment: .trailing) {
            if !pasteable.isEmpty {
                Button("Paste") { deliver(pasteable) }
                    .buttonStyle(.notchSecondary)
                    .help(pasteable.count == 1 ? pasteable[0].lastPathComponent : "\(pasteable.count) files")
                    .padding(.trailing, 9)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in deliver(urls) } isTargeted: { isTargeted = $0 }
        .onAppear { pasteTargets?.add(id) { deliver($0) } }
        .onDisappear { pasteTargets?.remove(id) }
    }

    private var pasteable: [URL] { Self.pasteable(context.clipboard.current, types: pasteTypes, current: current) }

    /// This uses only file names, because it runs each time the view changes.
    nonisolated static func pasteable(_ input: ToolInput, types: [UTType], current: [URL]) -> [URL] {
        guard !input.files.isEmpty else { return [] }
        let known = Set(current)
        return input.files.filter { file in
            guard !known.contains(file), !file.hasDirectoryPath else { return false }
            guard !types.isEmpty else { return true }
            guard let type = UTType(filenameExtension: file.pathExtension) else { return false }
            return types.contains { type.conforms(to: $0) }
        }
    }

    @discardableResult
    private func deliver(_ urls: [URL]) -> Bool {
        let accepted = Self.accepted(urls, types: types)
        guard !accepted.isEmpty else { return false }
        PastedImage.markAsUsed(accepted)
        onFiles(allowsMultiple ? accepted : [accepted[0]])
        return true
    }

    public nonisolated static func accepted(_ urls: [URL], types: [UTType]) -> [URL] {
        urls.filter { url in
            guard url.isFileURL else { return false }
            guard !types.isEmpty else { return true }
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension)
            return type.map { type in types.contains { type.conforms(to: $0) } } ?? false
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = allowsMultiple
        panel.canChooseDirectories = false
        panel.allowedContentTypes = types
        context.notch.show(panel) { deliver($0) }
    }
}

/// One file in a list, with its state, its name, one line of information and one button.
public struct FileRow: View {
    public enum State: Sendable, Equatable { case waiting, running(progress: Double), done, failed }
    private let name: String
    private let detail: String
    private let state: State
    private let actionTitle: String
    private let action: () -> Void

    public init(name: String, detail: String, state: State, actionTitle: String, action: @escaping () -> Void) {
        self.name = name
        self.detail = detail
        self.state = state
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 10) {
            Group {
                switch state {
                case .waiting: Image(systemName: "doc").foregroundStyle(Style.textSecondary)
                case .running: Spinner()
                case .done: Image(systemName: "checkmark").foregroundStyle(Style.textDone)
                case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Style.textFailed)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Style.headline).foregroundStyle(Style.textPrimary).lineLimit(1).truncationMode(.middle)
                Text(detail).font(Style.caption).lineLimit(2)
                    .foregroundStyle(state == .failed ? Style.textFailed : Style.textSecondary)
                if case .running(let progress) = state { ProgressBar(value: progress) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(actionTitle, action: action).buttonStyle(.notchSecondary)
        }
        .padding(.leading, 6)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The system spinner in the blue color of the design. Remove it from the view when it is hidden, because it
/// continues to use the processor.
public struct Spinner: View {
    private let isSmall: Bool
    public init(isSmall: Bool = false) { self.isSmall = isSmall }
    public var body: some View {
        ProgressView().controlSize(isSmall ? .mini : .small).brightness(0.6).colorMultiply(Style.textAccent)
    }
}

public struct ProgressBar: View {
    private let value: Double
    public init(value: Double) { self.value = min(max(value, 0), 1) }
    public var body: some View {
        Capsule().fill(Style.fillControl).frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { Capsule().fill(Style.textAccent).frame(width: $0.size.width * value) }
            }
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// The progress, result and error of a `FileJob`.
public struct FileJobStatus: View {
    private let job: FileJob
    private let title: String
    /// `title` is the name of the work, such as "Merging 3 files".
    public init(_ job: FileJob, title: String) {
        self.job = job
        self.title = title
    }

    static func savedText(_ files: [URL]) -> String {
        let folders = Set(files.map { $0.deletingLastPathComponent().path })
        guard folders.count == 1, let folder = folders.first else { return "Saved" }
        return "Saved in \(FileManager.default.displayName(atPath: folder))"
    }

    public var body: some View {
        switch job.state {
        case .idle: EmptyView()
        case .running(let progress):
            FileRow(name: title, detail: progress.formatted(.percent.precision(.fractionLength(0))),
                    state: .running(progress: progress), actionTitle: "Cancel") { job.cancel() }
        case .finished(let files):
            FileRow(name: files.count == 1 ? files[0].lastPathComponent : "\(files.count) files", detail: Self.savedText(files),
                    state: .done, actionTitle: "Show") { NSWorkspace.shared.activateFileViewerSelecting(files) }
        case .failed(let message):
            FileRow(name: title, detail: message, state: .failed, actionTitle: "Dismiss") { job.reset() }
        case .cancelled:
            FileRow(name: title, detail: "Cancelled", state: .waiting, actionTitle: "Dismiss") { job.reset() }
        }
    }
}
