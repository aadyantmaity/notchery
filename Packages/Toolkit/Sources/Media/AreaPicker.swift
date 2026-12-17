import AppKit

/// Makes all screens dim and lets the user drag across the area to record. It does not read the screen, thus it
/// needs no permission.
@MainActor
final class AreaPicker {
    private var panels: [NSPanel] = []
    private var continuation: CheckedContinuation<(display: CGDirectDisplayID, area: CGRect)?, Never>?

    /// Nil if the user cancels.
    func pick() async -> (display: CGDirectDisplayID, area: CGRect)? {
        guard continuation == nil else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            show()
            if panels.isEmpty { finish(nil) }
        }
    }

    private func show() {
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let panel = AreaPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.animationBehavior = .none
            let view = AreaView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onDone = { [weak self] selection in
                guard let selection else { self?.finish(nil); return }
                let global = selection.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
                self?.finish((number.uint32Value, ScreenGeometry.area(global, onScreen: screen.frame)))
            }
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(NSEvent.mouseLocation) || panels.count == 1 { panel.makeKeyAndOrderFront(nil) }
            panel.makeFirstResponder(view)
        }
    }

    private func finish(_ result: (display: CGDirectDisplayID, area: CGRect)?) {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        continuation?.resume(returning: result)
        continuation = nil
    }
}

private final class AreaPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class AreaView: NSView {
    /// The selection in the coordinates of this view, or nil after a cancel.
    var onDone: (CGRect?) -> Void = { _ in }
    private var origin: CGPoint?
    private var selection = CGRect.zero { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        origin = convert(event.locationInWindow, from: nil)
        selection = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            .intersection(bounds)
    }

    override func mouseUp(with event: NSEvent) {
        origin = nil
        // A click or a very small movement is not a selection. The user can try again.
        guard min(selection.width, selection.height) >= ScreenGeometry.smallestArea else { selection = .zero; return }
        onDone(selection)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone(nil) } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if !selection.isEmpty {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
        }
        let text = selection.isEmpty ? "Drag over the part to record. Press Escape to cancel."
            : "\(Int(selection.width)) × \(Int(selection.height))"
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        let center = selection.isEmpty ? CGPoint(x: bounds.midX, y: bounds.midY) : CGPoint(x: selection.midX, y: selection.midY)
        let box = CGRect(x: center.x - size.width / 2 - 12, y: center.y - size.height / 2 - 6, width: size.width + 24, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        text.draw(at: CGPoint(x: box.minX + 12, y: box.minY + 6), withAttributes: attributes)
    }
}
