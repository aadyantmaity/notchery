import AppKit

@main
enum Main {
    @MainActor static func main() {
        // Two copies of the app would write to the same clipboard history.
        let other = otherCopy
        let isReopened = AppReopener.takeRequest()
        if let other, !isReopened {
            other.activate()
            return
        }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }

    @MainActor static var otherCopy: NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != getpid() && !$0.isTerminated }
    }
}
