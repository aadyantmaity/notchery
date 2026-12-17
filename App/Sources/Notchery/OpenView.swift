import Core
import SwiftUI

struct OpenView: View {
    @Bindable var model: NotchModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            strip
            ScrollViewReader { proxy in
                ScrollView {
                    page
                        .padding(.horizontal, 12)
                        .padding(.top, Style.sectionSpacing)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.contentHeight = $0 }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selectedID) { _, id in if let id { proxy.scrollTo(id) } }
            }
            .frame(height: max(model.geometry.openSize(contentHeight: model.contentHeight, model.panel).height - model.geometry.stripHeight, 0))
        }
    }

    @ViewBuilder private var page: some View {
        switch model.route {
        case .home: HomeView(model: model)
        case .category(let category): CategoryView(model: model, category: category)
        case .tool(let tool, let input): tool.makeView(input).id(model.routeID)
        }
    }

    /// This strip has the height of the notch. Do not put content behind the notch.
    private var strip: some View {
        HStack(spacing: 0) {
            Group {
                if case .home = model.route {
                    if let label = model.inputLabel {
                        Text(label).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    }
                } else {
                    Button { model.goHome() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").frame(width: 14)
                            Text("Tools")
                        }
                        .frame(height: model.geometry.stripHeight)
                        .contentShape(.rect)
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityLabel("Back to tools")
                    .help("Back (⌘[)")
                }
            }
            .frame(maxWidth: model.geometry.besideNotch(model.panel) - 24, alignment: .leading)
            Spacer(minLength: 0)
            Button { close(); model.openSettings() } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 26, height: model.geometry.stripHeight).contentShape(.rect)
            }
            .keyboardShortcut(",", modifiers: .command)
            .accessibilityLabel("Settings")
            .help("Settings (⌘,)")
        }
        .font(Style.captionStrong)
        .foregroundStyle(Style.textPrimary)
        .buttonStyle(.plain)
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .frame(height: model.geometry.stripHeight)
    }
}

private struct HomeView: View {
    @Bindable var model: NotchModel
    @FocusState private var isFocused: Bool

    var body: some View {
        // The search field keeps its position in this list. Thus it keeps the focus when it moves to the top.
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            if !model.isSearchMode {
                suggestions
            }
            searchField
            if model.isSearching { results } else { CategoryGrid(model: model) }
        }
        .onChange(of: model.focusRequests) { isFocused = true }
        .onChange(of: isFocused) { _, focused in model.isSearchFocused = focused }
        .onChange(of: model.isSearchFocused) { _, focused in if !focused { isFocused = false } }
    }

    @ViewBuilder private var suggestions: some View {
        if model.input.isEmpty, model.context.clipboard.access != .allowed {
            ClipboardNotice(model: model)
        } else if !model.suggestions.isEmpty {
            ToolList(model: model, tools: model.suggestions)
        }
    }

    @ViewBuilder private var results: some View {
        let results = model.results
        if results.isEmpty {
            EmptyState("No tools match “\(model.query)”", detail: "Try a shorter word, or clear the search to browse.")
        } else {
            ToolList(model: model, tools: results)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Style.textSecondary).frame(width: 16).accessibilityHidden(true)
            TextField("Search all tools", text: $model.query,
                      prompt: Text(model.isSearchFocused ? "" : "Search all tools").foregroundStyle(Style.textSecondary))
                .textFieldStyle(.plain)
                .foregroundStyle(Style.textPrimary)
                .focused($isFocused)
                .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
                .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                    guard press.modifiers == .command, let digit = Int(press.characters), digit > 0 else { return .ignored }
                    return model.openItem(at: digit - 1) ? .handled : .ignored
                }
                .onSubmit { model.openSelection() }
            if !model.query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { model.query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Style.textSecondary)
            }
        }
        .font(Style.body)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Style.fillField, in: .capsule)
        .overlay {
            Capsule().strokeBorder(model.isSearchFocused ? Style.textAccent : Style.separator, lineWidth: model.isSearchFocused ? 2 : 1)
        }
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
    }
}

/// Tells why there are no suggestions when macOS does not let the app read the clipboard.
private struct ClipboardNotice: View {
    let model: NotchModel

    var body: some View {
        let isDenied = model.context.clipboard.access == .denied
        HStack(spacing: 8) {
            Text(isDenied ? "Clipboard access is off, so nothing is suggested. Turn it on in Privacy & Security."
                : "macOS asks before apps read what you copied.")
                .font(Style.caption).foregroundStyle(Style.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(isDenied ? "Open Settings" : "Use Clipboard") { isDenied ? openSettings() : useClipboard() }
                .buttonStyle(.notchSecondary)
        }
        .padding(.leading, 6)
    }

    private func useClipboard() {
        Pasteboard.refresh(model.context.clipboard, force: true)
        model.setInput(model.context.clipboard.current)
    }

    private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct CategoryView: View {
    let model: NotchModel
    let category: ToolCategory

    var body: some View {
        let tools = model.registry.tools(in: category)
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            Text(category.name).font(Style.headline).foregroundStyle(Style.textPrimary).padding(.leading, 6)
                .accessibilityAddTraits(.isHeader)
            if tools.isEmpty {
                Text("No tools here yet.").font(Style.caption).foregroundStyle(Style.textSecondary).padding(.leading, 6)
            } else {
                ToolList(model: model, tools: tools)
            }
        }
    }
}

// MARK: Rows

private struct RowStyle: ButtonStyle {
    let isSelected: Bool
    @ViewState private var isHovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(height: Style.rowHeight)
            .contentShape(.rect)
            .background(isSelected ? Style.fillSelected : .white.opacity(configuration.isPressed ? 0.12 : isHovering ? 0.07 : 0),
                        in: .rect(cornerRadius: 10))
            .onHover { isHovering = $0 }
    }
}

private struct ToolList: View {
    let model: NotchModel
    let tools: [Tool]
    var body: some View {
        VStack(spacing: 2) { ForEach(tools) { ToolRow(model: model, tool: $0) } }
    }
}

private struct ToolRow: View {
    let model: NotchModel
    let tool: Tool

    var body: some View {
        let item = NotchModel.Item.tool(tool)
        let isSelected = model.selectedID == item.id
        Button { model.open(item) } label: {
            HStack(spacing: 8) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Style.textPrimary)
                    .frame(width: 24, height: 24)
                    .background(Style.fillControl, in: .rect(cornerRadius: 6))
                    .accessibilityHidden(true)
                RowText(name: tool.name, detail: tool.summary)
                if let hint = model.hint(for: item) {
                    Text(hint).font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
        }
        .buttonStyle(RowStyle(isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .id(item.id)
    }
}

private struct RowText: View {
    let name: String
    let detail: String
    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(Style.headline).foregroundStyle(Style.textPrimary).lineLimit(1).layoutPriority(1)
            Text(detail).font(Style.caption).foregroundStyle(Style.textSecondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct CategoryGrid: View {
    let model: NotchModel

    var body: some View {
        // Rows with different numbers of tiles have the same width.
        VStack(spacing: 6) {
            ForEach(Self.rows(model.categories), id: \.first) { row in
                HStack(spacing: 6) { ForEach(row) { tile($0) } }
            }
        }
    }

    /// Each row has four tiles. It has three tiles if that makes all rows equal.
    nonisolated static func rows(_ categories: [ToolCategory]) -> [[ToolCategory]] {
        let length = categories.count % 4 != 0 && categories.count % 3 == 0 ? 3 : 4
        return stride(from: 0, to: categories.count, by: length).map { Array(categories[$0..<min($0 + length, categories.count)]) }
    }

    private func tile(_ category: ToolCategory) -> some View {
        let item = NotchModel.Item.category(category)
        return Button { model.open(item) } label: {
            VStack(spacing: 6) {
                Image(systemName: category.symbol).font(.system(size: 14, weight: .medium)).frame(height: 18)
                Text(category.name).font(Style.caption).lineLimit(1)
            }
            .foregroundStyle(Style.textPrimary)
        }
        .buttonStyle(TileStyle(isSelected: model.selectedID == item.id))
        .accessibilityValue("\(model.registry.tools(in: category).count) tools")
        .accessibilityAddTraits(model.selectedID == item.id ? .isSelected : [])
        .id(item.id)
    }
}

private struct TileStyle: ButtonStyle {
    let isSelected: Bool
    @ViewState private var isHovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 57)
            .background(isSelected ? Style.fillSelected : Style.fillControl, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).fill(.white.opacity(configuration.isPressed ? 0.1 : isHovering ? 0.05 : 0)) }
            .contentShape(.rect)
            .onHover { isHovering = $0 }
    }
}
