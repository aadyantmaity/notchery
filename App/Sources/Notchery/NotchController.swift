import AppKit
import Core
import SwiftUI

/// Controls the panel on one screen. It opens and closes the panel and sets the size of the window.
@MainActor
final class NotchController {
    static let closeDelay = Duration.milliseconds(300)
    static let dragOpenDelay = Duration.milliseconds(200)
    static let closeAnimation = Duration.milliseconds(450)
    /// If the user opens the panel again in this time, the same tool and its contents show.
    var keepContent = Duration.seconds(90)

    let model: NotchModel
    let panel = NotchPanel()
    let container = NotchContainerView(frame: .zero)
    private let preferences: Preferences
    private let pointer: () -> CGPoint
    private let pressedButtons: () -> Int
    private let board: NSPasteboard

    private var opening: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var shrinking: Task<Void, Never>?
    private var forgetting: Task<Void, Never>?
    private var watchingClipboard: Task<Void, Never>?
    private var lastClipboard = ToolInput.none
    private var observers: [any NSObjectProtocol] = []
    private var hasTyped = false
    private var isKeyboardOnly = false
    private var isFileDragInside = false
    /// The dialogs and drags in progress.
    private var interactions: Set<String> = []
    /// Keys that the user types before the search field has focus.
    private var waitingKeys: [NSEvent] = []

    /// Tests can replace `pointer`, `pressedButtons` and `board`. Thus they do not use a real mouse or clipboard.
    init(
        model: NotchModel, preferences: Preferences, makeMenu: @escaping () -> NSMenu?,
        pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation },
        pressedButtons: @escaping () -> Int = { NSEvent.pressedMouseButtons },
        board: NSPasteboard = .general
    ) {
        self.model = model
        self.preferences = preferences
        self.pointer = pointer
        self.pressedButtons = pressedButtons
        self.board = board

        let root = NotchView(model: model, open: { [weak self] in self?.open(fromKeyboard: true) },
                             close: { [weak self] in self?.close() })
        let hosting = NotchHostingView(rootView: AnyView(
            root.environment(model.context).environment(\.pasteTargets, model.pasteTargets)))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        container.content = hosting
        panel.contentView = container
        panel.makeFirstResponder(container)

        container.makeMenu = makeMenu
        container.onPointerChange = { [weak self] in self?.pointerChanged() }
        container.onFileDrag = { [weak self] in self?.fileDragChanged(isInside: $0) }
        container.onFiles = { [weak self] urls in
            guard let self else { return }
            // A quick drop can end before the panel opens.
            if !model.isOpen { open(fromKeyboard: false) }
            model.goHome()
            model.setInput(.files(urls), isGiven: true)
            PastedImage.markAsUsed(urls)
            pointerChanged()
        }
        panel.onEscape = { [weak self] in self?.close() }
        panel.onTyping = { [weak self] in self?.hasTyped = true }
        panel.onKey = { [weak self] in self?.handleKey($0) ?? false }
        panel.onPaste = { [weak self] in self?.paste() ?? false }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyChanged() }
            })
        }
        watchSize()
        watchHolds()
        applyFrame()
        panel.orderFrontRegardless()
    }

    func invalidate() {
        [opening, closing, shrinking, forgetting, watchingClipboard].forEach { $0?.cancel() }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        EscapeKey.stop(for: self)
        panel.orderOut(nil)
        panel.contentView = nil
    }

    func update(geometry: NotchGeometry) {
        guard geometry != model.geometry else { return }
        model.geometry = geometry
        applyFrame()
    }

    // MARK: Open and close

    func toggle() { model.isOpen ? close() : open(fromKeyboard: true) }

    func open(fromKeyboard: Bool) {
        opening?.cancel()
        opening = nil
        closing?.cancel()
        shrinking?.cancel()
        forgetting?.cancel()
        if !model.isOpen {
            hasTyped = false
            isKeyboardOnly = fromKeyboard
            refreshInput()
            watchClipboard()
            panel.allowsKey = true
            // The window becomes larger immediately. The visible part animates in the window.
            applyFrame(isOpen: true)
            model.isOpen = true
            // A change of the tool would stop its file work.
            if !FileJob.isAnyRunning, let id = model.context.notch.topActivity?.toolID, let tool = model.registry.tool(id: id), !model.isShowing(tool) {
                model.open(tool, input: ToolInput.none)
            }
        }
        // The front app always stays in front. Only the shortcut gives the keyboard to the panel.
        if fromKeyboard { panel.makeKeyAndOrderFront(nil) }
        updateEscape()
    }

    func close() {
        opening?.cancel()
        closing?.cancel()
        guard model.isOpen else { return }
        watchingClipboard?.cancel()
        model.isOpen = false
        hasTyped = false
        isKeyboardOnly = false
        panel.allowsKey = false
        waitingKeys = []
        panel.makeFirstResponder(container)
        EscapeKey.stop(for: self)
        if panel.isKeyWindow {
            // Only this procedure gives the keyboard back to the front app.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        returnToAppBeforeDialog()
        shrinking = after(Self.closeAnimation) { $0.applyFrame() }
        forgetSoon()
    }

    /// Removes the tool some time after the panel closes. A tool with work in progress stays. The time starts again when
    /// the work ends, thus the user can see the result.
    private func forgetSoon(after delay: Duration? = nil) {
        forgetting = after(delay ?? keepContent) { controller in
            let sinceWork = FileJob.lastEnd.map { .now - $0 } ?? controller.keepContent
            if FileJob.isAnyRunning {
                controller.forgetSoon()
            } else if sinceWork < controller.keepContent {
                controller.forgetSoon(after: controller.keepContent - sinceWork)
            } else {
                controller.model.goHome()
            }
        }
    }

    private func refreshInput() {
        // This compares the contents, because the clipboard history can read the change first.
        Pasteboard.refresh(model.context.clipboard, from: board)
        lastClipboard = model.context.clipboard.current
        if model.input != lastClipboard || model.isInputGiven { model.setInput(lastClipboard) }
    }

    /// The user can copy while the panel is open. Without a new copy, this only reads one number.
    private func watchClipboard() {
        watchingClipboard?.cancel()
        watchingClipboard = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                Pasteboard.refresh(model.context.clipboard, from: board)
                // Dropped files are also an input. Only a new copy can replace them.
                if model.context.clipboard.current != lastClipboard { refreshInput() }
            }
        }
    }

    /// Gives copied files to the open tool. On the other views, the files become the input for suggestions.
    private func paste() -> Bool {
        guard model.isOpen else { return false }
        let store = model.context.clipboard
        // The user asked for this read, thus macOS can show its question.
        // The history hides copies from excluded apps. But here the user gives the content.
        Pasteboard.refresh(store, from: board, force: Pasteboard.access(board) == .asks || store.current == .none)
        if store.current != lastClipboard { refreshInput() }
        guard case .files(let files) = store.current else { return false }
        if case .tool = model.route { return model.pasteTargets.paste(files) }
        model.goHome()
        model.setInput(.files(files), isGiven: true)
        PastedImage.markAsUsed(files)
        return true
    }

    // MARK: Pointer

    private var isPointerInside: Bool {
        // At the top of the screen, the pointer is exactly on the edge. The added points include that position.
        model.geometry.visibleFrame(model.visibleSize)
            .insetBy(dx: -2, dy: -2).contains(pointer())
    }

    func pointerChanged() {
        if model.isOpen {
            if isPointerInside {
                isKeyboardOnly = false
                closing?.cancel()
            } else {
                closeSoon()
            }
        } else if isPointerInside {
            opening?.cancel()
            opening = after(.seconds(preferences.hoverDelay)) { controller in
                // If a button is down, the user drags something across the notch. Other code controls file drags.
                guard controller.isPointerInside, controller.pressedButtons() == 0 else { return }
                controller.open(fromKeyboard: false)
            }
        } else if !isFileDragInside {
            opening?.cancel()
        }
    }

    private func fileDragChanged(isInside: Bool) {
        isFileDragInside = isInside
        if model.isOpen {
            if !isInside { closeSoon() }
        } else if isInside {
            opening?.cancel()
            opening = after(Self.dragOpenDelay) { controller in
                if controller.isFileDragInside { controller.open(fromKeyboard: false) }
            }
        } else {
            opening?.cancel()
        }
    }

    private func closeSoon() {
        closing?.cancel()
        closing = after(Self.closeDelay) { controller in
            guard controller.model.isOpen else { return }
            let conditions = CloseConditions(
                isPointerInside: controller.isPointerInside,
                isMouseDown: controller.pressedButtons() != 0,
                hasTyped: controller.hasTyped,
                isHeld: !controller.model.context.notch.holds.isEmpty,
                isKeyboardOnly: controller.isKeyboardOnly
            )
            if conditions.mayClose {
                controller.close()
            } else if conditions.isMouseDown {
                // The system does not tell us when a drag ends outside the window. Thus the app examines it again
                // after a short time.
                controller.closeSoon()
            }
        }
    }

    // MARK: Keyboard

    /// Keys on the home screen and in lists, where no text field has focus. A tool gets all of its keys.
    func handleKey(_ event: NSEvent) -> Bool {
        guard model.isOpen else { return false }
        if case .tool = model.route { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if modifiers == .command {
            guard let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }), digit > 0 else { return false }
            return model.openItem(at: digit - 1)
        }
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        switch event.keyCode {
        case 125: model.moveSelection(by: 1)
        case 126: model.moveSelection(by: -1)
        case 36, 76: model.openSelection()
        case 48: return false
        default:
            guard let character = event.characters?.unicodeScalars.first, character.value > 0x20, character.value != 0x7F,
                  !(0xF700...0xF8FF).contains(character.value) else { return false }
            search(startingWith: event)
        }
        return true
    }

    /// Text input always starts a search. The keys wait until the field has focus.
    private func search(startingWith event: NSEvent) {
        waitingKeys.append(event)
        guard waitingKeys.count == 1 else { return }
        if case .category = model.route { model.goHome() }
        model.requestSearchFocus()
        Task {
            for _ in 0..<50 where !(panel.firstResponder is NSTextView) { try? await Task.sleep(for: .milliseconds(5)) }
            let keys = waitingKeys
            waitingKeys = []
            guard model.isOpen, panel.firstResponder is NSTextView else { return }
            keys.forEach(panel.sendEvent)
        }
    }

    private func keyChanged() {
        model.hasKeyboard = panel.isKeyWindow
        updateEscape()
        guard model.isOpen, !panel.isKeyWindow, model.context.notch.holds.isEmpty else { return }
        // A click in a different app stops text input.
        hasTyped = false
        isKeyboardOnly = false
        if !isPointerInside { closeSoon() }
    }

    /// When the pointer opens the panel, the front app keeps the keyboard. Thus Escape must be a hot key.
    private func updateEscape() {
        let needsHotKey = model.isOpen && !panel.isKeyWindow && model.context.notch.holds.isEmpty
        if needsHotKey { EscapeKey.start(for: self) { [weak self] in self?.close() } } else { EscapeKey.stop(for: self) }
    }

    // MARK: Frame and observation

    private func applyFrame(isOpen: Bool? = nil) {
        let isOpen = isOpen ?? model.isOpen
        let size = model.size(isOpen: isOpen)
        let margin = isOpen ? NotchGeometry.openMargin : NotchGeometry.closedMargin
        let frame = model.geometry.windowFrame(size, margin: margin)
        container.contentSize = model.geometry.largestWindow.size
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        container.activeRect = panel.convertFromScreen(model.geometry.visibleFrame(size))
    }

    /// Follows the height of the content when the panel is open, and the activities when it is closed.
    private func watchSize() {
        let size = withObservationTracking { model.size(isOpen: model.isOpen) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.observers.isEmpty else { return }
                self.watchSize()
            }
        }
        // The window becomes larger before the animation and smaller after it. Thus the window does not cut the
        // contents.
        let window = model.geometry.windowFrame(size, margin: model.isOpen ? NotchGeometry.openMargin : NotchGeometry.closedMargin)
        if window.height >= panel.frame.height, window.width >= panel.frame.width {
            shrinking?.cancel()
            applyFrame()
        } else if panel.contentView != nil {
            shrinking?.cancel()
            // One side can become larger when the other becomes smaller.
            let both = panel.frame.union(window)
            if panel.frame != both { panel.setFrame(both, display: true) }
            shrinking = after(Self.closeAnimation) { $0.applyFrame() }
        }
    }

    private func watchHolds() {
        withObservationTracking { _ = model.context.notch.holds } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.observers.isEmpty else { return }
                let ended = self.interactions
                self.interactions = self.model.context.notch.holds.intersection([NotchStore.dialog, NotchStore.drag])
                if !ended.subtracting(self.interactions).isEmpty { self.stayOpen(hadDialog: ended.contains(NotchStore.dialog)) }
                self.updateEscape()
                if self.model.isOpen, !self.isPointerInside { self.closeSoon() }
                self.watchHolds()
            }
        }
    }

    /// The pointer can be far from the notch after a dialog or a drag. The user is not done, thus the panel stays open
    /// until the pointer comes and goes, or until a click in a different app.
    private func stayOpen(hadDialog: Bool) {
        guard model.isOpen, hadDialog || !isPointerInside else { return }
        if !isPointerInside { isKeyboardOnly = true }
        // The panel gets a message about a click in a different app only when it has the keyboard.
        panel.makeKeyAndOrderFront(nil)
    }

    /// The dialog made this app active. Without this, the keyboard would go to no app.
    private func returnToAppBeforeDialog() {
        guard let app = model.context.notch.appBeforeDialog else { return }
        model.context.notch.appBeforeDialog = nil
        let hasOtherWindow = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
        if NSWorkspace.shared.frontmostApplication == .current, !hasOtherWindow { app.activate() }
    }

    private func after(_ delay: Duration, _ action: @escaping @MainActor (NotchController) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }
}
