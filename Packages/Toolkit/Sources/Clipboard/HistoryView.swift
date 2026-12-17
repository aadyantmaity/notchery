import AppKit
import Core
import SwiftUI

/// Opens the part of System Settings that controls access to the clipboard.
@MainActor
func openClipboardPrivacySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
        NSWorkspace.shared.open(url)
    }
}

struct HistoryView: View {
    let history: ClipboardHistory
    @Environment(ToolkitContext.self) private var context
    @ViewState private var query = ""
    @ViewState private var showsPinned = false
    /// Nil when there is no search.
    @ViewState private var found: Set<UUID>?
    @ViewState private var selection: UUID?
    @ViewState private var viewing: UUID?
    @ViewState private var isClearing = false
    @ViewState private var copied: UUID?
    @FocusState private var isSearchFocused: Bool

    private struct SearchKey: Equatable { var query: String; var count: Int; var newest: UUID? }

    nonisolated static func visible(_ items: [ClipboardItem], found: Set<UUID>?, pinnedOnly: Bool) -> [ClipboardItem] {
        items.filter { (!pinnedOnly || $0.isPinned) && (found?.contains($0.id) ?? true) }
    }

    var body: some View {
        Group {
            if let item = history.items.first(where: { $0.id == viewing }) {
                ItemView(history: history, item: item, isCopied: copied == item.id, copy: { copy(item.id) }, back: { viewing = nil })
            } else if isClearing {
                ClearView(history: history) { isClearing = false }
            } else {
                list
            }
        }
        .onAppear {
            history.refreshAccess()
            history.removeExpired()
        }
        .task(id: SearchKey(query: query, count: history.items.count, newest: history.items.first?.id)) {
            guard !HistoryRules.words(query).isEmpty else { found = nil; return }
            // Waits until the user stops typing.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let result = await history.files.search(history.items, for: query)
            if !Task.isCancelled { found = result }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func copy(_ id: UUID, thenClose: Bool = false) {
        Task {
            guard await history.copy(id) else { return }
            copied = id
            // Gives the keyboard back to the front app. Then the user can paste.
            if thenClose { context.notch.close() }
        }
    }

    // MARK: List

    private var list: some View {
        let visible = Self.visible(history.items, found: found, pinnedOnly: showsPinned)
        return ToolPage("Clipboard") {
            HistoryNotice(history: history)
            if visible.isEmpty { empty } else { rows(visible) }
        } controls: {
            searchField(visible)
        } footer: {
            StatusLine(status(visible.count))
            SegmentedChoice("Show", selection: $showsPinned, options: [(false, "All"), (true, "Pinned")])
            Button(history.isOff ? "Turn on" : history.settings.isPaused ? "Resume" : "Pause") { history.change { $0.isPaused.toggle() } }
                .buttonStyle(.notchSecondary)
                .accessibilityHint(history.settings.isPaused ? "Saves what you copy again" : "Stops saving what you copy")
                .disabled(!history.isLoaded)
            Button("Clear…") { isClearing = true }.buttonStyle(.notchSecondary).disabled(history.items.isEmpty)
        }
        .onChange(of: query) { selection = nil }
        .onChange(of: showsPinned) { selection = nil }
        .onAppear {
            // Only when the panel has the keyboard. If not, the front app gets the keys.
            if NSApp.keyWindow is NSPanel { isSearchFocused = true }
        }
    }

    private func status(_ count: Int) -> String { count == 1 ? "1 item" : "\(count.formatted()) items" }

    private func searchField(_ visible: [ClipboardItem]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Style.textSecondary).accessibilityHidden(true)
            TextField("Search clipboard history", text: $query, prompt: Text("Search").foregroundStyle(Style.textSecondary))
                .textFieldStyle(.plain)
                .foregroundStyle(Style.textPrimary)
                .focused($isSearchFocused)
                .onKeyPress(.downArrow) { move(1, in: visible) }
                .onKeyPress(.upArrow) { move(-1, in: visible) }
                .onSubmit {
                    if let item = visible.first(where: { $0.id == selection }) ?? visible.first { copy(item.id, thenClose: true) }
                }
                .accessibilityHint("Arrow keys choose an item. Return copies it.")
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Style.textSecondary)
            }
        }
        .font(Style.body)
        .padding(.horizontal, 8)
        .frame(width: 230, height: 24)
        .background(Style.fillField, in: .capsule)
        .overlay { Capsule().strokeBorder(isSearchFocused ? Style.textAccent : Style.separator) }
    }

    private func move(_ step: Int, in visible: [ClipboardItem]) -> KeyPress.Result {
        guard !visible.isEmpty else { return .ignored }
        let index = visible.firstIndex { $0.id == selection }
        selection = visible[index.map { min(max($0 + step, 0), visible.count - 1) } ?? 0].id
        return .handled
    }

    @ViewBuilder private var empty: some View {
        if !history.isLoaded {
            if history.problem == nil { EmptyState("Opening the history") }
        } else if history.isOff {
            EmptyState("Clipboard history is off", detail: "Turn it on to find what you copied later. It stays on this Mac.")
        } else if found != nil {
            EmptyState("Nothing matches “\(query)”", detail: "Try a shorter word, or the name of the app you copied from.")
        } else if showsPinned {
            EmptyState("Nothing pinned", detail: "Pinned items stay when older ones are deleted.")
        } else {
            EmptyState("Nothing here yet", detail: "Text, links, images and files you copy show up here.")
        }
    }

    private func rows(_ visible: [ClipboardItem]) -> some View {
        // The panel has space for five rows, or three rows below a notice.
        let rowsShown = min(visible.count, HistoryNotice.isNeeded(history) ? 3 : 5)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visible) { item in
                        ItemRow(history: history, item: item, isSelected: selection == item.id, isCopied: copied == item.id,
                                copy: { copy(item.id) }, show: { viewing = item.id })
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .frame(height: CGFloat(rowsShown) * (Style.rowHeight + 2) - 2)
    }
}

// MARK: Notice

/// The reason why the app saves nothing, and the solution. Empty when there is no problem.
private struct HistoryNotice: View {
    let history: ClipboardHistory

    static func isNeeded(_ history: ClipboardHistory) -> Bool {
        history.problem != nil || history.settings.isPaused || history.access != .allowed
    }

    var body: some View {
        if let problem = history.problem {
            HStack(spacing: 8) {
                ErrorRow(problem)
                Button("Dismiss") { history.dismissProblem() }.buttonStyle(.notchSecondary)
            }
        } else if history.isOff {
            EmptyView()
        } else if history.settings.isPaused {
            StatusLine("Paused. Nothing you copy is saved until you resume.")
        } else if history.access == .denied {
            HStack(spacing: 8) {
                StatusLine("Nothing is saved, because clipboard access is off. Allow Notchery under Paste from Other Apps.")
                settingsButton
            }
        } else if history.access == .asks {
            HStack(spacing: 8) {
                StatusLine("macOS asks before each read, so copies are not saved by themselves. To change that, allow Notchery under Paste from Other Apps.")
                VStack(alignment: .trailing, spacing: 4) {
                    settingsButton
                    Button("Save last copy") { history.saveCurrentCopy() }.buttonStyle(.notchSecondary)
                }
            }
        }
    }

    private var settingsButton: some View {
        Button("Open Settings") { openClipboardPrivacySettings() }.buttonStyle(.notchSecondary)
    }
}

// MARK: Row

private struct ItemRow: View {
    let history: ClipboardHistory
    let item: ClipboardItem
    let isSelected: Bool
    let isCopied: Bool
    let copy: () -> Void
    let show: () -> Void
    @ViewState private var isHovering = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: copy) {
                HStack(spacing: 8) {
                    ItemIcon(history: history, item: item)
                    Text(item.title).font(Style.body).foregroundStyle(Style.textPrimary).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isCopied {
                        Label("Copied", systemImage: "checkmark").font(Style.captionStrong).foregroundStyle(Style.textDone)
                    } else if !showsButtons {
                        Text(detail).font(Style.caption).foregroundStyle(Style.textSecondary).lineLimit(1).fixedSize()
                        if item.isPinned { Image(systemName: "pin.fill").font(Style.caption).foregroundStyle(Style.textSecondary) }
                    }
                }
                .frame(height: Style.rowHeight)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.title), \(detail)\(item.isPinned ? ", pinned" : "")")
            .accessibilityHint("Copies it again")
            if showsButtons {
                icon("Show all of it", "eye", action: show)
                icon(item.isPinned ? "Unpin" : "Pin", item.isPinned ? "pin.slash" : "pin") { history.togglePin(item.id) }
                icon("Delete", "trash") { history.delete(item.id) }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, showsButtons ? 4 : 10)
        .background(isSelected ? Style.fillSelected : .white.opacity(isHovering ? 0.07 : 0), in: .rect(cornerRadius: 10))
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Copy", action: copy)
            Button("Show All of It", action: show)
            Button(item.isPinned ? "Unpin" : "Pin") { history.togglePin(item.id) }
            if let source = item.source, !history.settings.excludes([source]) {
                Button("Never Save from \(source.name)") { history.exclude(source) }
            }
            Divider()
            Button("Delete", role: .destructive) { history.delete(item.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show all of it", show)
        .accessibilityAction(named: item.isPinned ? "Unpin" : "Pin") { history.togglePin(item.id) }
        .accessibilityAction(named: "Delete") { history.delete(item.id) }
        .id(item.id)
    }

    private var showsButtons: Bool { isHovering || isSelected }

    private var detail: String {
        let age = age(of: item.copiedAt, at: .now)
        return item.source.map { "\($0.name.prefix(18)), \(age)" } ?? age
    }

    private func icon(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Style.textPrimary)
        .help(label)
        .accessibilityLabel(label)
    }
}

func age(of date: Date, at now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes) min ago" }
    if minutes < 24 * 60 { return "\(minutes / 60) h ago" }
    let days = minutes / (24 * 60)
    return days == 1 ? "1 day ago" : "\(days) days ago"
}

private struct ItemIcon: View {
    let history: ClipboardHistory
    let item: ClipboardItem
    @ViewState private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2).resizable().scaledToFill()
            } else {
                Image(systemName: item.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Style.textPrimary)
            }
        }
        .frame(width: 24, height: 24)
        .background(Style.fillControl)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: item.id) {
            if item.kind == .image, thumbnail == nil { thumbnail = await history.files.image(item) }
        }
    }
}

// MARK: One item

private struct ItemView: View {
    /// A text editor is slow with millions of characters. Thus the other text shows only when the user asks for it.
    private static let step = 50_000

    let history: ClipboardHistory
    let item: ClipboardItem
    let isCopied: Bool
    let copy: () -> Void
    let back: () -> Void
    @ViewState private var text: String?
    @ViewState private var image: CGImage?
    @ViewState private var isMissing = false
    @ViewState private var limit = ItemView.step

    var body: some View {
        ToolPage(heading) {
            if let problem = history.problem { ErrorRow(problem) }
            content
        } controls: {
            Button("Back to list", action: back).buttonStyle(.notchSecondary)
        } footer: {
            StatusLine(summary)
            Button("Delete") { history.delete(item.id); back() }.buttonStyle(.notchSecondary)
            Button(item.isPinned ? "Unpin" : "Pin") { history.togglePin(item.id) }.buttonStyle(.notchSecondary)
            Button(action: copy) {
                Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.notchPrimary)
        }
        .task(id: item.id) {
            switch item.kind {
            case .text, .link:
                text = await history.files.fullText(item)
                isMissing = text == nil
            case .image:
                image = await history.files.image(item, maximumPixels: 752)
                isMissing = image == nil
            case .files: text = item.paths.joined(separator: "\n")
            }
        }
    }

    private var heading: String {
        switch item.kind {
        case .text: "Text"
        case .link: "Link"
        case .image: item.title
        case .files: item.paths.count == 1 ? "File" : "\(item.paths.count) files"
        }
    }

    private var summary: String {
        var parts = [ClipboardHistory.size(item.byteCount), age(of: item.copiedAt, at: .now)]
        if item.kind == .files { parts.removeFirst() }
        if let source = item.source { parts.append("\(source.name) was in front") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var content: some View {
        if isMissing {
            ErrorRow("This item is missing or damaged on disk. Delete it, and copy it again where it came from.")
        } else if let image {
            Image(decorative: image, scale: 2).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 160)
                .accessibilityHidden(false)
                .accessibilityLabel(item.title)
        } else if let text {
            // Links and paths are one long word. They are easier to read in a font with variable widths.
            let shown = text.prefix(limit)
            let isCut = shown.endIndex < text.endIndex
            // Fewer lines give space for the note. Thus the page does not scroll.
            TextBox(heading, text: String(shown), monospaced: item.kind == .text, maxLines: isCut ? 6 : 8)
            if isCut {
                HStack(spacing: 8) {
                    StatusLine("Showing the first \(limit.formatted()) characters. Copy takes all of it.")
                    Button("Show more") { limit *= 4 }.buttonStyle(.notchSecondary)
                }
            }
        }
    }
}

// MARK: Clear

private struct ClearView: View {
    let history: ClipboardHistory
    let done: () -> Void

    var body: some View {
        let pinned = history.items.count(where: \.isPinned)
        let others = history.items.count - pinned
        ToolPage("Clear history") {
            EmptyState(
                others == 0 ? "Only pinned items are left" : others == 1 ? "Delete 1 item?" : "Delete \(others.formatted()) items?",
                detail: pinned == 0 ? "This cannot be undone." : "\(pinned) pinned \(pinned == 1 ? "item stays" : "items stay") unless you delete everything. This cannot be undone."
            )
        } footer: {
            Spacer(minLength: 0)
            Button("Cancel", action: done).buttonStyle(.notchSecondary)
            if pinned > 0 {
                Button("Delete everything") { history.clear(includingPinned: true); done() }.buttonStyle(.notchSecondary)
            }
            if others > 0 {
                Button(pinned > 0 ? "Delete unpinned" : "Delete all") { history.clear(includingPinned: false); done() }
                    .buttonStyle(.notchPrimary)
            }
        }
    }
}
