import Core
import SwiftUI

struct MergeView: View {
    @ViewState private var files: [PDFFile]
    @ViewState private var job = FileJob()

    init(input: [URL]) { _files = ViewState(initialValue: input.filter(Suggestion.isPDF).map(PDFFile.init)) }

    var body: some View {
        let infos = files.compactMap(\.info)
        ToolPage("Merge PDF") {
            if !files.isEmpty { MergeList(files: $files) }
            // One file at a time. Thus only one field asks for a password.
            if let locked = files.first(where: { if case .locked = $0.state { true } else { false } }) {
                StatusLine("\(locked.name) needs its password")
                PasswordField(file: locked).id(locked.id)
            }
            FileDropArea(files.isEmpty ? "Drop PDFs here" : "Add more PDFs", types: [.pdf], current: files.map(\.url)) { urls in
                files += urls.map(PDFFile.init)
            }
            if files.count > 1 {
                StatusLine("Drag to reorder, or click a file and press ↑ or ↓. Links, bookmarks and form fields are kept. Form fields with the same name get a number.")
            }
            if let warning = PDFFile.warning(infos) { StatusLine(warning) }
            if files.count > 1 { SaveRow(job, originals: [files[0].url]).disabled(job.isRunning) }
            FileJobStatus(job, title: "Merging \(counted(files.count, "file"))")
        } footer: {
            if !files.isEmpty {
                StatusLine(Self.summary(files: files.count, ready: infos))
                Button("Merge") { run() }
                    .buttonStyle(.notchPrimary)
                    .disabled(job.isRunning || files.count < 2 || infos.count < files.count)
            }
        }
    }

    static func summary(files: Int, ready: [PDFInfo]) -> String {
        if files == 1 { return "Add at least one more" }
        if ready.count < files { return "\(counted(files - ready.count, "file")) cannot be used yet" }
        return "\(counted(files, "file")), \(counted(ready.reduce(0) { $0 + $1.pageCount }, "page"))"
    }

    private func run() {
        let inputs = files.map(\.input)
        job.run { [try await PDFJobs.merge(inputs, context: $0)] }
    }
}

enum Reorder {
    /// The position of a row after the user drags it by `distance`.
    static func target(from index: Int, distance: CGFloat, rowHeight: CGFloat, count: Int) -> Int {
        min(max(index + Int((distance / rowHeight).rounded()), 0), max(count - 1, 0))
    }

    /// Moves one item to the position `target`. Does nothing if one of the positions does not exist.
    static func move<Item>(_ items: inout [Item], from index: Int, to target: Int) {
        guard index != target, items.indices.contains(index), items.indices.contains(target) else { return }
        items.insert(items.remove(at: index), at: target)
    }
}

/// The files in sequence. The user can drag a row, push an arrow key on it, or use its VoiceOver actions.
private struct MergeList: View {
    private static let rowHeight: CGFloat = 46
    private static let space = "merge-list"

    @Binding var files: [PDFFile]
    @ViewState private var dragged: (id: UUID, start: Int, distance: CGFloat)?
    @FocusState private var focused: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                row(file, at: index)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    private func row(_ file: PDFFile, at index: Int) -> some View {
        let isDragged = dragged?.id == file.id
        return HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal").font(Style.caption).foregroundStyle(Style.textSecondary)
                .padding(.leading, 6).accessibilityHidden(true)
            FileRow(name: file.name, detail: file.detail, state: file.rowState, actionTitle: "Remove") {
                files.removeAll { $0.id == file.id }
            }
        }
        .frame(height: Self.rowHeight)
        .background(isDragged || focused == file.id ? Style.fillSelected : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($focused, equals: file.id)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            move(file, by: press.key == .upArrow ? -1 : 1)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(file.name), \(index + 1) of \(files.count)")
        .accessibilityAction(named: "Move up") { move(file, by: -1) }
        .accessibilityAction(named: "Move down") { move(file, by: 1) }
        .offset(y: dragged.map { isDragged ? $0.distance - CGFloat(index - $0.start) * Self.rowHeight : 0 } ?? 0)
        .zIndex(isDragged ? 1 : 0)
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
                .onChanged { drag(file, by: $0.translation.height) }
                .onEnded { _ in animated { dragged = nil } })
    }

    private func drag(_ file: PDFFile, by distance: CGFloat) {
        guard let index = files.firstIndex(where: { $0.id == file.id }) else { return }
        let start = dragged?.id == file.id ? dragged?.start ?? index : index
        dragged = (file.id, start, distance)
        let target = Reorder.target(from: start, distance: distance, rowHeight: Self.rowHeight, count: files.count)
        if target != index { animated { Reorder.move(&files, from: index, to: target) } }
    }

    private func move(_ file: PDFFile, by step: Int) {
        guard let index = files.firstIndex(where: { $0.id == file.id }), files.indices.contains(index + step) else { return }
        animated { Reorder.move(&files, from: index, to: index + step) }
        AccessibilityNotification.Announcement("\(file.name), now \(index + step + 1) of \(files.count)").post()
    }

    private func animated(_ change: () -> Void) {
        if reduceMotion { change() } else { withAnimation(.easeOut(duration: 0.15), change) }
    }
}
