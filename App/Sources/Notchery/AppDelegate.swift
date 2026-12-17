import AppKit
import Core
import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "io.github.aadyantmaity.notchery", category: "app")
    private let paths = ToolkitPaths.live
    private let preferences = Preferences()
    private lazy var context = ToolkitContext(paths: paths)
    private lazy var registry = ToolRegistry(tools: Modules.all.flatMap { $0.tools })
    private var controllers: [CGDirectDisplayID: NotchController] = [:]
    private var hotKey: HotKey?
    private var rearranging: Task<Void, Never>?
    private lazy var permissions = PermissionSetup(
        PermissionSetup.ordered(Modules.all.flatMap { $0.permissions } + (AppSandbox.isOn ? [] : [FolderPermission.permission])))
    private lazy var loginItem = LoginItem()
    private lazy var settings = SettingsWindow { [unowned self] in
        let sections = Modules.all.compactMap { module in
            module.settingsView.map { (title: module.settingsTitle, view: AnyView($0.environment(self.context))) }
        }
        return AnyView(SettingsView(preferences: preferences, sections: sections, permissions: permissions,
                                    loginItem: loginItem))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Main.otherCopy != nil else { return start() }
        // macOS tells the first copy to continue only after this function returns. Thus this must not wait here.
        Task {
            if await AppReopener.waitForEnd(isRunning: { Main.otherCopy != nil }) { start() } else { exit(0) }
        }
    }

    private var hasStarted = false

    private func start() {
        hasStarted = true
        PastedImage.removeAll()
        NSApp.mainMenu = makeMainMenu()
        context.notch.openHandler = { [weak self] id, input in self?.open(toolID: id, input: input) }
        context.notch.closeHandler = { [weak self] in self?.controllers.values.forEach { $0.close() } }
        Modules.all.forEach { $0.start(context) }
        rebuildPanels()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        watchShortcut()
        // The closed panel looks like the notch. Thus a new user must see that the app runs, what it saves, and what it needs.
        if preferences.isFirstStart {
            preferences.isFirstStart = false
            showSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Before the start, the files belong to the first copy.
        guard hasStarted else { return }
        Modules.all.forEach { $0.stop() }
        PastedImage.removeAll()
    }

    /// The user opens the app again while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if hasStarted { showSettings() }
        return false
    }

    // MARK: Panels

    /// A display sends several change reports when the user connects it.
    @objc private func screensChanged() {
        rearranging?.cancel()
        rearranging = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { rebuildPanels() }
        }
    }

    private func rebuildPanels() {
        var remaining = controllers
        controllers = [:]
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            let geometry = NotchGeometry(screen)
            if let existing = remaining.removeValue(forKey: id) {
                existing.update(geometry: geometry)
                controllers[id] = existing
            } else {
                let model = NotchModel(geometry: geometry, registry: registry, context: context)
                model.openSettings = { [weak self] in self?.showSettings() }
                controllers[id] = NotchController(model: model, preferences: preferences, makeMenu: { [weak self] in self?.makeNotchMenu() })
            }
        }
        remaining.values.forEach { $0.invalidate() }
    }

    private var controllerUnderPointer: NotchController? {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        return screen?.displayID.flatMap { controllers[$0] } ?? controllers.values.first
    }

    private func open(toolID: String?, input: ToolInput) {
        guard let controller = controllers.values.first(where: { $0.model.isOpen }) ?? controllerUnderPointer else { return }
        controller.open(fromKeyboard: true)
        if let toolID, let tool = registry.tool(id: toolID) { controller.model.open(tool, input: input) }
    }

    // MARK: Shortcut

    private func watchShortcut() {
        let shortcut = withObservationTracking { preferences.shortcut } onChange: { [weak self] in
            Task { @MainActor in self?.watchShortcut() }
        }
        hotKey = nil
        hotKey = HotKey(shortcut, isExclusive: true) { [weak self] in self?.shortcutPressed() }
        preferences.isShortcutTaken = hotKey == nil
        if hotKey == nil { log.error("The shortcut is taken by another app") }
    }

    private func shortcutPressed() {
        if let open = controllers.values.first(where: { $0.model.isOpen }) { open.close() } else { controllerUnderPointer?.toggle() }
    }

    // MARK: Menus

    @objc private func showSettings() { settings.show() }

    private func makeNotchMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Notchery", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return menu
    }

    /// The user never sees this menu. But Copy, Paste and Undo in the panel must have it.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = makeNotchMenu()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        return main
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
