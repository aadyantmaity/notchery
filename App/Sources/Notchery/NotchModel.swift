import Core
import Observation
import SwiftUI

/// Tells if the panel can close automatically now.
struct CloseConditions {
    var isPointerInside = false
    /// This is true when the user drags files, selects text or moves a slider.
    var isMouseDown = false
    var hasTyped = false
    var isHeld = false
    /// The user opened the panel with the keyboard, and the pointer was not in the panel after that.
    var isKeyboardOnly = false

    var mayClose: Bool { !(isPointerInside || isMouseDown || hasTyped || isHeld || isKeyboardOnly) }
}

/// The contents of one panel. Each screen has its own model.
@MainActor @Observable
final class NotchModel {
    nonisolated static let maximumSuggestions = 2

    enum Route {
        case home
        case category(ToolCategory)
        case tool(Tool, ToolInput)
    }

    enum Item: Identifiable {
        case tool(Tool)
        case category(ToolCategory)
        var id: String {
            switch self {
            case .tool(let tool): "tool." + tool.id
            case .category(let category): "category." + category.rawValue
            }
        }
    }

    let registry: ToolRegistry
    let context: ToolkitContext
    let pasteTargets = PasteTargets()

    var geometry: NotchGeometry
    var isOpen = false
    /// Tells if the panel gets the keys. Shortcut hints show only when this is true.
    var hasKeyboard = false
    /// The height of all content below the strip. The view supplies this value.
    var contentHeight: CGFloat = 150
    private(set) var route = Route.home
    /// This changes each time a tool opens. Thus the tool always starts with a new view.
    private(set) var routeID = 0
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            results = isSearching ? registry.search(query) : []
            selection = isSearching ? 0 : nil
        }
    }
    var isSearchFocused = false { didSet { if isSearchFocused != oldValue { selection = startingSelection } } }
    var selection: Int?
    private(set) var input = ToolInput.none
    /// True when the user dropped or pasted the input. Copied content is only for suggestions, and tools do not get it.
    private(set) var isInputGiven = false
    private(set) var suggestions: [Tool] = []
    /// This increases when the search field must get focus.
    private(set) var focusRequests = 0

    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored private var suggesting: Task<Void, Never>?
    @ObservationIgnored private var suggestionID = 0

    init(geometry: NotchGeometry, registry: ToolRegistry, context: ToolkitContext) {
        self.geometry = geometry
        self.registry = registry
        self.context = context
    }

    // MARK: Size

    var panel: PanelSize { if case .tool(let tool, _) = route { tool.panel } else { .regular } }

    var visibleSize: CGSize { size(isOpen: isOpen) }

    func size(isOpen: Bool) -> CGSize {
        isOpen ? geometry.openSize(contentHeight: contentHeight, panel)
            : geometry.closedSize(showsActivity: context.notch.topActivity != nil)
    }

    // MARK: Contents

    /// The tools for `query`. The search runs one time for each change and not for each row.
    private(set) var results: [Tool] = []
    var isSearching: Bool { query.contains { !$0.isWhitespace } }
    /// The search field is at the top, with categories or results below it.
    var isSearchMode: Bool { isSearchFocused || isSearching }

    /// Only the categories that contain tools.
    var categories: [ToolCategory] { ToolCategory.allCases.filter { !registry.tools(in: $0).isEmpty } }

    /// "JSON" for copied JSON, or nil when there is no useful information.
    var inputLabel: String? {
        guard case .home = route, !isSearchMode, let best = suggestions.first else { return nil }
        switch input {
        case .files(let urls) where urls.allSatisfy(PastedImage.contains): return "Image"
        // File names do not fit adjacent to the notch.
        case .files: return nil
        case .text: return best.inputLabel ?? "Text"
        case .none: return nil
        }
    }

    /// All items that the arrow keys select, in the sequence on the screen.
    var items: [Item] {
        switch route {
        case .home where isSearching: results.map(Item.tool)
        case .home where isSearchFocused: categories.map(Item.category)
        case .home: suggestions.map(Item.tool) + categories.map(Item.category)
        case .category(let category): registry.tools(in: category).map(Item.tool)
        case .tool: []
        }
    }

    /// Return opens the best match. The user must push an arrow key to select a category.
    private var startingSelection: Int? {
        if case .home = route, !isSearching, isSearchFocused || suggestions.isEmpty { return nil }
        return items.isEmpty ? nil : 0
    }

    /// Nil without the keyboard, because Return would go to a different app.
    var selectedID: String? {
        guard hasKeyboard, let selection, items.indices.contains(selection) else { return nil }
        return items[selection].id
    }

    /// "↩" for the selected tool, and "⌘2" and higher for the other tools.
    func hint(for item: Item) -> String? {
        guard hasKeyboard, let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        if selectedID == item.id { return "↩" }
        return index < 9 ? "⌘\(index + 1)" : nil
    }

    // MARK: Actions

    func moveSelection(by step: Int) {
        let count = items.count
        guard count > 0 else { selection = nil; return }
        guard let selection else { self.selection = step > 0 ? 0 : count - 1; return }
        self.selection = min(max(selection + step, 0), count - 1)
    }

    func openSelection() {
        if let selection { openItem(at: selection) }
    }

    @discardableResult
    func openItem(at index: Int) -> Bool {
        let items = items
        guard items.indices.contains(index) else { return false }
        open(items[index])
        return true
    }

    func open(_ item: Item) {
        switch item {
        case .tool(let tool): open(tool)
        case .category(let category):
            // A list with one tool only adds a click.
            let tools = registry.tools(in: category)
            if tools.count == 1 { return open(tools[0]) }
            route = .category(category)
            selection = startingSelection
        }
    }

    /// Gives the tool the content that the user dropped or pasted, if the tool can use it. In other cases, the tool is empty.
    func open(_ tool: Tool, input: ToolInput? = nil) {
        let offered = input ?? (isInputGiven ? self.input : .none)
        route = .tool(tool, input != nil || tool.match(offered) > 0 ? offered : .none)
        routeID += 1
        selection = nil
    }

    func isShowing(_ tool: Tool) -> Bool {
        if case .tool(let current, _) = route { current.id == tool.id } else { false }
    }

    func goHome() {
        route = .home
        query = ""
        isSearchFocused = false
        selection = startingSelection
    }

    func requestSearchFocus() { focusRequests += 1 }

    func setInput(_ input: ToolInput, isGiven: Bool = false) {
        self.input = input
        isInputGiven = isGiven
        suggesting?.cancel()
        guard !input.isEmpty else { setSuggestions([]); return }
        let registry = registry
        suggestionID += 1
        let id = suggestionID
        suggesting = Task {
            // The old suggestions are not for this input. They go away if the new ones are slow.
            let clearing = Task {
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled, self.suggestionID == id { setSuggestions([]) }
            }
            defer { clearing.cancel() }
            let found = await Task.detached(priority: .userInitiated) {
                registry.suggestions(for: input, limit: Self.maximumSuggestions)
            }.value
            if !Task.isCancelled { setSuggestions(found) }
        }
    }

    private func setSuggestions(_ tools: [Tool]) {
        suggestions = tools
        if case .home = route, !isSearchMode { selection = startingSelection }
    }
}
