import AppKit

/// A stop button in the menu bar. It shows only during a recording. The notch can only open the panel, and the user
/// can have a different tool open.
@MainActor
final class StopButton: NSObject {
    private var item: NSStatusItem?
    private let stop: () -> Void

    init(stop: @escaping () -> Void) { self.stop = stop }

    func update(_ phase: Recorder.Phase) {
        guard case .recording(let kind, _) = phase else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: "Stop recording")
        item.button?.toolTip = "\(kind.label). Click to stop."
        item.button?.target = self
        item.button?.action = #selector(pressed)
        self.item = item
    }

    @objc private func pressed() { stop() }
}
