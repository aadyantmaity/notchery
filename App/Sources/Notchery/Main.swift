import AppKit

@main
enum Main {
    @MainActor static func main() {
        // Two copies of the app would write to the same clipboard history.
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != getpid() }) {
            other.activate()
            return
        }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}
