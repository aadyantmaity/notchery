import AppKit
import Core
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// The app that was in front before the settings.
    private var previous: NSRunningApplication?
    private let makeView: () -> AnyView

    init(makeView: @escaping () -> AnyView) { self.makeView = makeView }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front != .current { previous = front }
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: makeView()))
            window.title = "Notchery Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// A closed window must not continue to look for changes.
    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        // This app has no other windows. Without this, the keyboard would go to no app.
        if NSWorkspace.shared.frontmostApplication == .current { previous?.activate() }
        previous = nil
    }
}

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let sections: [(title: String, view: AnyView)]
    let permissions: PermissionSetup
    @Bindable var loginItem: LoginItem
    /// The space below the menu bar, without the title bar.
    var maximumHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 40

    var body: some View {
        Form {
            Section("Notch") {
                Toggle("Open at login", isOn: $loginItem.isOn)
                if loginItem.needsApproval {
                    LabeledContent("Turn on Notchery in System Settings, under Login Items.") {
                        Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let problem = loginItem.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $preferences.shortcut) }
                if preferences.isShortcutTaken { ErrorRow("Another app already uses this shortcut. Choose a different one.") }
                Slider(value: $preferences.hoverDelay, in: Preferences.hoverDelayRange) {
                    Text("Open after resting on the notch for")
                } minimumValueLabel: { Text("0 s") } maximumValueLabel: { Text("0.6 s") }
                .accessibilityValue("\(preferences.hoverDelay.formatted(.number.precision(.fractionLength(2)))) seconds")
            }
            Section("New files") { SaveLocationSetting() }
            PermissionsSection(setup: permissions)
            ForEach(sections.indices, id: \.self) { index in
                Section(sections[index].title) { sections[index].view }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .modifier(LimitedHeight(maximum: maximumHeight))
        .task {
            // The user can also change these in System Settings while this window is open.
            loginItem.refresh()
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        // This call is slow. Thus it runs only when the user comes back, for example from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
    }
}

/// The view has the height of its content. If that is more than the maximum, the form scrolls.
private struct LimitedHeight: ViewModifier {
    let maximum: CGFloat

    private struct Limit: Layout {
        let maximum: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let ideal = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
            return CGSize(width: ideal.width, height: min(ideal.height, maximum))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    func body(content: Content) -> some View { Limit(maximum: maximum) { content } }
}

private struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    @ViewState private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? shortcut.label : "Press new shortcut…") { monitor == nil ? record() : stop() }
            .accessibilityLabel("Shortcut \(shortcut.label). Press to change.")
            .onDisappear(perform: stop)
    }

    private func record() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            let new = Shortcut(keyCode: UInt32(event.keyCode), modifiers: event.modifierFlags)
            if new.isAllowed {
                shortcut = new
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
