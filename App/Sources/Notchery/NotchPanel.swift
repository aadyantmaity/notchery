import AppKit
import Core
import SwiftUI

/// This panel gets the keyboard but does not activate the app. Thus the front app stays in front.
final class NotchPanel: NSPanel {
    var allowsKey = false
    var onEscape: () -> Void = {}
    var onTyping: () -> Void = {}
    /// Keys that the user pushes when no text field has focus. Return true if the app used the key.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// Command-V. Return true if the app used files from the clipboard.
    var onPaste: () -> Bool = { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // This level is above the menu bar, and below system alerts and screen savers.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        // The panel is also dark in light mode, because the notch is always black.
        appearance = NSAppearance(named: .darkAqua)
        setAccessibilityLabel("Notchery")
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    /// Without this, AppKit moves the window below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Files have priority over a text field, because a text field can only paste their names.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           // Some layouts, such as Russian, give the Latin letter only together with Command.
           event.charactersIgnoringModifiers == "v" || event.characters == "v",
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, onPaste() { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let textView = firstResponder as? NSTextView
            let isComposing = textView?.hasMarkedText() ?? false
            if event.keyCode == 53, !isComposing { onEscape(); return }
            if textView?.isEditable == true {
                if event.modifierFlags.intersection([.command, .control]).isEmpty { onTyping() }
            } else if onKey(event) {
                return
            }
        }
        super.sendEvent(event)
    }
}

final class NotchHostingView: NSHostingView<AnyView> {
    /// The first click operates a button, although the app is not active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Holds the SwiftUI view. It monitors the pointer. It also accepts files on areas where no tool accepts them.
final class NotchContainerView: NSView {
    var onPointerChange: () -> Void = {}
    var onFileDrag: (_ isInside: Bool) -> Void = { _ in }
    var onFiles: ([URL]) -> Void = { _ in }
    var makeMenu: () -> NSMenu? = { nil }
    /// This view always has the size of the open window, with its center at the top. If its size changed with the
    /// window, the notch would move in the view. Then SwiftUI would animate a movement from the side.
    var content: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let content { addSubview(content) }
            placeContent()
        }
    }
    var contentSize = CGSize.zero { didSet { placeContent() } }
    /// The visible part, in the coordinates of this view.
    var activeRect = CGRect.zero { didSet { if activeRect != oldValue { updateTrackingAreas() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizesSubviews = false
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeContent()
    }

    private func placeContent() {
        content?.frame = CGRect(x: (bounds.width - contentSize.width) / 2, y: bounds.height - contentSize.height,
                                width: contentSize.width, height: contentSize.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: activeRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    /// Holds the focus when no text field has it. Without this, macOS gives the focus to the search field.
    override var acceptsFirstResponder: Bool { true }

    override func mouseEntered(with event: NSEvent) { onPointerChange() }
    override func mouseExited(with event: NSEvent) { onPointerChange() }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    private func files(_ info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onFileDrag(true)
        return .copy
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { onFileDrag(false) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = files(sender)
        onFileDrag(false)
        guard !urls.isEmpty else { return false }
        onFiles(urls)
        return true
    }
}
