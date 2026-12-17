import AppKit
import Observation

// MARK: Clipboard

/// The source for suggestions. Clipboard writes to it, and the app updates it when the panel opens.
@MainActor @Observable
public final class ClipboardStore {
    public enum Access: Sendable, Equatable { case allowed, asks, denied }

    public var current: ToolInput = .none
    public var access: Access = .allowed
    /// The `NSPasteboard.changeCount` at the time of the last read of `current`. Thus the app reads each change only
    /// one time.
    public var changeCount = -1
    public init() {}
}

// MARK: Notch

/// The contents of the closed notch. It has an icon on the left and one or two words on the right.
public struct NotchActivity: Identifiable, Sendable, Equatable {
    public enum Icon: Sendable, Equatable {
        /// The SF Symbol name.
        case symbol(String)
        case spinner
    }
    public enum Tint: Sendable { case plain, green, orange, red, blue }

    public let id: String
    public var icon: Icon
    public var tint: Tint
    /// A maximum of approximately six characters, such as "2", "Done" or "0:42".
    public var text: String
    /// VoiceOver reads this text.
    public var label: String
    /// Only the activity with the highest priority shows. A recording uses 100, thus it always shows.
    public var priority: Int
    /// The tool that the panel opens while this activity shows, such as the tool with the Stop button.
    public var toolID: String?

    public init(
        id: String, icon: Icon, tint: Tint = .plain, text: String, label: String, priority: Int = 0, toolID: String? = nil
    ) {
        self.id = id
        self.icon = icon
        self.tint = tint
        self.text = text
        self.label = label
        self.priority = priority
        self.toolID = toolID
    }
}

/// The connection between modules and the notch panel.
@MainActor @Observable
public final class NotchStore {
    public private(set) var activities: [NotchActivity] = []
    public private(set) var pulseCount = 0
    /// The reasons why the panel must stay open, such as an open file dialog.
    public private(set) var holds: Set<String> = []
    /// The app sets this.
    @ObservationIgnored public var openHandler: ((_ toolID: String?, _ input: ToolInput) -> Void)?
    @ObservationIgnored public var closeHandler: (() -> Void)?

    public init() {}

    public func show(_ activity: NotchActivity) {
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            guard activities[index] != activity else { return }
            activities[index] = activity
        } else {
            activities.append(activity)
        }
    }

    public func hide(id: String) {
        guard activities.contains(where: { $0.id == id }) else { return }
        activities.removeAll { $0.id == id }
    }

    public var topActivity: NotchActivity? { activities.max { $0.priority < $1.priority } }

    /// Animates the closed notch for a short time. It never takes the focus.
    public func pulse() { pulseCount += 1 }

    public func hold(_ reason: String) { holds.insert(reason) }
    public func release(_ reason: String) { holds.remove(reason) }

    public static let dialog = "dialog"
    /// The user drags an item in a tool. The pointer can go out of the panel during the drag.
    public static let drag = "drag"
    /// The app that was in front before the dialog. The panel gives the keyboard back to it.
    @ObservationIgnored public var appBeforeDialog: NSRunningApplication?

    /// Shows a file dialog. The panel stays open during the dialog and after it. `onURLs` runs only after a selection.
    public func show(_ panel: NSOpenPanel, onURLs: @escaping ([URL]) -> Void) {
        let front = NSWorkspace.shared.frontmostApplication
        if front != .current { appBeforeDialog = front }
        hold(Self.dialog)
        NSApp.activate()
        panel.level = .modalPanel
        panel.begin { response in
            MainActor.assumeIsolated {
                self.release(Self.dialog)
                if response == .OK { onURLs(panel.urls) }
            }
        }
    }

    /// Opens the panel, and opens a tool if there is an id. Use this only after an action of the user.
    public func open(toolID: String? = nil, input: ToolInput = .none) { openHandler?(toolID, input) }
    public func close() { closeHandler?() }
}

// MARK: Context

/// All shared objects. `ToolModule.start` gets this context. Each tool view can read it with
/// `@Environment(ToolkitContext.self)`.
@MainActor @Observable
public final class ToolkitContext {
    public let clipboard = ClipboardStore()
    public let notch = NotchStore()
    public let paths: ToolkitPaths

    public init(paths: ToolkitPaths) { self.paths = paths }
}
