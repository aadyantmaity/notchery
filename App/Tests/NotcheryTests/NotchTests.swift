import AppKit
import Core
import Testing
@testable import Notchery

private let notched = NotchGeometry(
    screen: CGRect(x: 0, y: 0, width: 1470, height: 956), safeTop: 32,
    leftArea: CGRect(x: 0, y: 924, width: 643, height: 32), rightArea: CGRect(x: 828, y: 924, width: 642, height: 32),
    menuBarHeight: 33)
/// A second display, above and to the left.
private let plain = NotchGeometry(
    screen: CGRect(x: -1920, y: 956, width: 1920, height: 1080), safeTop: 0, leftArea: nil, rightArea: nil, menuBarHeight: 24)

@Suite struct GeometryTests {
    @Test func notchComesFromTheScreen() {
        #expect(notched.hasNotch)
        #expect(notched.closed == CGRect(x: 643, y: 924, width: 185, height: 32))
    }

    /// The real values from a 13-inch MacBook Air. Its notch starts at half a point.
    @Test func windowEdgesAreWholePoints() {
        let air = NotchGeometry(
            screen: CGRect(x: 0, y: 0, width: 1470, height: 956), safeTop: 32,
            leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32), rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
            menuBarHeight: 33)
        for geometry in [air, notched] {
            for size in [geometry.openSize(contentHeight: 100), geometry.closedSize(showsActivity: false)] {
                let frame = geometry.windowFrame(size, margin: 8)
                #expect(frame == frame.integral)
                #expect(frame.midX == geometry.closed.midX)
            }
        }
    }

    @Test func otherScreensGetACenteredPill() {
        #expect(!plain.hasNotch)
        #expect(plain.closed.midX == plain.screen.midX)
        #expect(plain.closed.maxY == plain.screen.maxY)
        #expect(plain.closed.height + plain.pillInset <= 24)
        #expect(plain.pillInset > 0)
    }

    @Test(arguments: [notched, plain], [CGFloat(0), 60, 5000])
    func everyFrameIsCenteredAtTheTop(_ geometry: NotchGeometry, contentHeight: CGFloat) {
        for size in [geometry.openSize(contentHeight: contentHeight), geometry.closedSize(showsActivity: true), geometry.closedSize(showsActivity: false)] {
            let visible = geometry.visibleFrame(size)
            let window = geometry.windowFrame(size, margin: 8)
            #expect(visible.midX == geometry.closed.midX && window.midX == visible.midX)
            #expect(visible.maxY == geometry.screen.maxY && window.maxY == visible.maxY)
            #expect(window.contains(visible))
        }
    }

    @Test func heightFollowsContentUpToALimit() {
        #expect(notched.openSize(contentHeight: 100) == CGSize(width: 360, height: 132))
        #expect(notched.openSize(contentHeight: 5000).height == 300)
        #expect(notched.openSize(contentHeight: 5000, .large) == CGSize(width: 520, height: 500))
    }

    @Test func fitsSmallScreens() {
        let small = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 400, height: 250), safeTop: 0, leftArea: nil, rightArea: nil, menuBarHeight: 0)
        #expect(small.screen.contains(small.largestWindow))
    }
}

@Test func shapeStaysCenteredAtEverySize() {
    let canvas = CGRect(x: 0, y: 0, width: 480, height: 340)
    for size in [CGSize(width: 179, height: 32), CGSize(width: 287, height: 32), CGSize(width: 343.5, height: 150), CGSize(width: 400, height: 281)] {
        let bounds = NotchShape(size: size, topRadius: 10, bottomRadius: 22).path(in: canvas).boundingRect
        #expect(abs(bounds.midX - canvas.midX) < 0.01)
        #expect(bounds.minY == 0 && abs(bounds.maxY - size.height) < 0.01)
    }
}

@Test func closesOnlyWhenNothingIsGoingOn() {
    #expect(CloseConditions().mayClose)
    #expect(!CloseConditions(isPointerInside: true).mayClose)
    #expect(!CloseConditions(isMouseDown: true).mayClose)
    #expect(!CloseConditions(hasTyped: true).mayClose)
    #expect(!CloseConditions(isHeld: true).mayClose)
    #expect(!CloseConditions(isKeyboardOnly: true).mayClose)
}

@Test func shortcutNeedsARealModifier() {
    #expect(Shortcut.standard.isAllowed)
    #expect(!Shortcut(keyCode: 45, modifiers: .shift).isAllowed)
    #expect(!Shortcut(keyCode: 45, modifiers: []).isAllowed)
}

/// Added by the stress test. The original tests used the real clipboard of the user.
@MainActor let privateBoard = NSPasteboard.withUniqueName()

@MainActor func makeModel(tools: [Tool] = SampleModule.tools) throws -> NotchModel {
    let folder = FileManager.default.temporaryDirectory.appending(path: "notch-app-\(UUID().uuidString)", directoryHint: .isDirectory)
    let paths = ToolkitPaths(support: folder)
    let context = ToolkitContext(paths: paths)
    // The count is already current. Thus the test does not read the real clipboard of the user.
    context.clipboard.changeCount = privateBoard.changeCount
    return NotchModel(geometry: notched, registry: ToolRegistry(tools: tools), context: context)
}

@MainActor @Suite struct ModelTests {
    @Test func everyModuleIsRegistered() {
        #expect(Modules.all.count == 7)
    }

    @Test func sampleAppearsInSuggestions() async throws {
        let model = try makeModel()
        model.setInput(.text("hello there"))
        for _ in 0..<100 where model.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.suggestions.map(\.id) == [SampleModule.toolID])
        model.setInput(.none)
        #expect(model.suggestions.isEmpty)
    }

    @Test func searchThenReturnOpensTheTool() throws {
        let model = try makeModel()
        model.query = "change"
        #expect(model.selection == 0)
        model.openSelection()
        guard case .tool(let tool, _) = model.route else { Issue.record("no tool opened"); return }
        #expect(tool.id == SampleModule.toolID)
        model.goHome()
        #expect(model.query.isEmpty)
    }

    @Test func categoriesShowUntilSomethingIsTyped() throws {
        let model = try makeModel()
        #expect(model.items.map(\.id) == ["category.everyday"])
        #expect(model.selection == nil)
        model.isSearchFocused = true
        #expect(model.items.map(\.id) == ["category.everyday"])
        #expect(model.selection == nil)
        model.query = "change"
        #expect(model.items.map(\.id) == ["tool." + SampleModule.toolID])
    }

    @Test func hintsNeedTheKeyboard() throws {
        let model = try makeModel()
        model.query = "change"
        let item = try #require(model.items.first)
        #expect(model.hint(for: item) == nil)
        model.hasKeyboard = true
        #expect(model.hint(for: item) == "↩")
    }

    @Test func labelSaysWhatWasCopied() async throws {
        let model = try makeModel()
        #expect(model.inputLabel == nil)
        model.setInput(.text("hello"))
        for _ in 0..<100 where model.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.inputLabel == "Text")
        model.isSearchFocused = true
        #expect(model.inputLabel == nil)
    }

    @Test func arrowsStayInRange() throws {
        let model = try makeModel()
        model.isSearchFocused = true
        model.moveSelection(by: -1)
        #expect(model.selection == 0)
        model.moveSelection(by: 1)
        #expect(model.selection == 0)
    }

    @Test func onlyGivenInputFillsATool() throws {
        let model = try makeModel()
        let tool = try #require(model.registry.tool(id: SampleModule.toolID))
        for isGiven in [false, true] {
            model.setInput(.text("hello"), isGiven: isGiven)
            model.open(tool)
            guard case .tool(_, let input) = model.route else { Issue.record("no tool opened"); return }
            #expect(input == (isGiven ? .text("hello") : .none))
        }
    }

    @Test func toolsGetOnlyInputTheyCanUse() throws {
        let model = try makeModel()
        model.setInput(.files([URL(filePath: "/tmp/a.png")]), isGiven: true)
        model.open(try #require(model.registry.tool(id: SampleModule.toolID)))
        guard case .tool(_, let input) = model.route else { Issue.record("no tool opened"); return }
        #expect(input == .none)
    }
}

private func screenIsLocked() -> Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

/// A real panel with a simulated mouse.
@MainActor @Suite(.serialized) struct ControllerTests {
    final class Mouse { var location = CGPoint.zero; var buttons = 0 }
    private let mouse = Mouse()
    private let model: NotchModel
    private let controller: NotchController
    private let onNotch = CGPoint(x: 735, y: 956)
    private let away = CGPoint(x: 100, y: 100)

    init() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        model = try makeModel()
        let defaults = try #require(UserDefaults(suiteName: "notch-tests"))
        defaults.removePersistentDomain(forName: "notch-tests")
        controller = NotchController(model: model, preferences: Preferences(defaults: defaults), makeMenu: { nil },
                                     pointer: { [mouse] in mouse.location }, pressedButtons: { [mouse] in mouse.buttons }, board: privateBoard)
    }

    private func move(to point: CGPoint) { mouse.location = point; controller.pointerChanged() }
    private func closedFrame(activity: Bool) -> CGRect {
        notched.windowFrame(notched.closedSize(showsActivity: activity), margin: NotchGeometry.closedMargin)
    }
    private func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
        controller.panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: controller.panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)))
    }
    private func wait(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    @Test func hoverOpensAndLeavingCloses() async throws {
        defer { controller.invalidate() }
        #expect(controller.panel.isVisible)
        #expect(controller.panel.frame == closedFrame(activity: false))
        move(to: onNotch)
        #expect(!model.isOpen)
        try await wait(300)
        #expect(model.isOpen)
        #expect(controller.panel.frame == notched.windowFrame(model.visibleSize, margin: NotchGeometry.openMargin))
        #expect(model.visibleSize.width == 360 && model.visibleSize.height < 300)
        #expect(!controller.panel.isKeyWindow)
        move(to: away)
        for _ in 0..<300 where controller.panel.frame != closedFrame(activity: false) { try await wait(10) }
        #expect(!model.isOpen)
        #expect(controller.panel.frame == closedFrame(activity: false))
    }

    /// If the content moved relative to the notch, the panel would seem to come from the side.
    @Test func contentStaysCenteredOnTheNotch() throws {
        defer { controller.invalidate() }
        let content = try #require(controller.container.content)
        func onScreen() -> CGRect { controller.panel.convertToScreen(content.convert(content.bounds, to: nil)) }
        let closed = onScreen()
        #expect(closed.midX == notched.closed.midX && closed.maxY == notched.screen.maxY)
        controller.open(fromKeyboard: false)
        #expect(onScreen() == closed)
        controller.close()
        #expect(onScreen() == closed)
    }

    @Test func passingByDoesNotOpen() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        move(to: away)
        try await wait(300)
        #expect(!model.isOpen)
        mouse.buttons = 1
        move(to: onNotch)
        try await wait(300)
        #expect(!model.isOpen)
    }

    @Test func staysOpenWhileDragging() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        mouse.buttons = 1
        move(to: away)
        try await wait(800)
        #expect(model.isOpen)
        mouse.buttons = 0
        try await wait(600)
        #expect(!model.isOpen)
    }

    @Test func staysOpenWhileHeld() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        model.context.notch.hold("test")
        move(to: away)
        try await wait(600)
        #expect(model.isOpen)
        model.context.notch.release("test")
        try await wait(700)
        #expect(!model.isOpen)
    }

    /// The user selected a file, and the pointer is still where the dialog was.
    @Test func staysOpenAfterAFileDialog() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        model.context.notch.hold(NotchStore.dialog)
        move(to: away)
        try await wait(400)
        model.context.notch.release(NotchStore.dialog)
        try await wait(900)
        #expect(model.isOpen)
        // After the pointer comes back, the panel closes as usual.
        move(to: onNotch)
        try await wait(100)
        move(to: away)
        try await wait(700)
        #expect(!model.isOpen)
    }

    /// The user lets go of a handle outside the panel.
    @Test func staysOpenAfterADragThatEndsOutside() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        model.context.notch.hold(NotchStore.drag)
        move(to: away)
        try await wait(400)
        model.context.notch.release(NotchStore.drag)
        try await wait(900)
        #expect(model.isOpen)
    }

    /// A drag that ends in the panel changes nothing.
    @Test func closesAsUsualAfterADragInThePanel() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        model.context.notch.hold(NotchStore.drag)
        try await wait(100)
        model.context.notch.release(NotchStore.drag)
        try await wait(100)
        move(to: away)
        try await wait(800)
        #expect(!model.isOpen)
    }

    @Test func staysOpenWhileTypingAndEscapeCloses() async throws {
        defer { controller.invalidate() }
        move(to: onNotch)
        try await wait(300)
        controller.panel.onTyping()
        move(to: away)
        try await wait(600)
        #expect(model.isOpen)
        try press("\u{1b}", code: 53)
        #expect(!model.isOpen)
    }

    @Test func shortcutTogglesAndWaitsForThePointer() async throws {
        defer { controller.invalidate() }
        mouse.location = away
        controller.toggle()
        controller.pointerChanged()
        try await wait(600)
        #expect(model.isOpen)
        controller.toggle()
        #expect(!model.isOpen)
    }

    @Test(.enabled(if: !screenIsLocked(), "macOS gives the keyboard to no app while the screen is locked"))
    func shortcutTakesKeysButNotFocusFromTheFrontApp() async throws {
        defer { controller.invalidate() }
        mouse.location = away
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        controller.toggle()
        try await wait(300)
        // A click of the user or a screen lock at this moment takes the keyboard away.
        for _ in 0..<2 where !controller.panel.isKeyWindow {
            controller.close()
            try await wait(1_000)
            controller.open(fromKeyboard: true)
            try await wait(300)
        }
        if !controller.panel.isKeyWindow, screenIsLocked() { return }
        #expect(controller.panel.isKeyWindow && model.hasKeyboard)
        #expect(!model.isSearchFocused)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        controller.toggle()
        #expect(!controller.panel.isKeyWindow)
    }

    /// The field must not lose letters when the user types quickly before it has focus.
    @Test func typingStartsASearch() async throws {
        defer { controller.invalidate() }
        mouse.location = away
        controller.toggle()
        try await wait(300)
        for (letter, code) in [("c", 8), ("h", 4), ("a", 0)] as [(String, UInt16)] { try press(letter, code: code) }
        try await wait(400)
        #expect(model.query == "cha")
        #expect(model.isSearchFocused)
        #expect(model.items.map(\.id) == ["tool." + SampleModule.toolID])
    }

    @Test func returnOpensTheSuggestion() async throws {
        defer { controller.invalidate() }
        mouse.location = away
        controller.toggle()
        model.setInput(.text("hello"))
        try await wait(300)
        try press("\r", code: 36)
        guard case .tool(let tool, let input) = model.route else { Issue.record("no tool opened"); return }
        #expect(tool.id == SampleModule.toolID && input == .none)
    }

    @Test func opensAtTheToolOfTheActivity() async throws {
        defer { controller.invalidate() }
        model.context.notch.show(NotchActivity(id: "rec", icon: .symbol("record.circle"), text: "0:01", label: "Recording",
                                               priority: 100, toolID: SampleModule.toolID))
        controller.open(fromKeyboard: false)
        #expect(model.isShowing(SampleModule.tools[0]))
    }

    @Test func activitiesWidenTheClosedNotch() async throws {
        defer { controller.invalidate() }
        model.context.notch.show(NotchActivity(id: "a", icon: .spinner, text: "1", label: "A"))
        try await wait(100)
        #expect(controller.panel.frame == closedFrame(activity: true))
    }
}
