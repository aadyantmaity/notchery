import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift]).rawValue
    }

    /// The default shortcut is Control-Option-N.
    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_N), modifiers: [.control, .option])

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    /// A shortcut with only Shift would block normal text input.
    var isAllowed: Bool { !flags.isDisjoint(with: [.command, .option, .control]) }

    @MainActor var label: String {
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    @MainActor private static func keyName(_ code: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        if let name = special[Int(code)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        return length > 0 ? String(utf16CodeUnits: characters, count: length).uppercased() : "Key \(code)"
    }
}

/// The Escape key for all open panels. Only one hot key can have it, thus the panels share the key.
@MainActor
enum EscapeKey {
    private static var users: [(id: ObjectIdentifier, action: () -> Void)] = []
    private static var key: HotKey?

    /// Escape runs the action of the newest user.
    static func start(for user: AnyObject, action: @escaping () -> Void) {
        let id = ObjectIdentifier(user)
        if !users.contains(where: { $0.id == id }) { users.append((id, action)) }
        if key == nil { key = HotKey(.init(keyCode: 53, modifiers: [])) { users.last?.action() } }
    }

    static func stop(for user: AnyObject) {
        users.removeAll { $0.id == ObjectIdentifier(user) }
        if users.isEmpty { key = nil }
    }
}

/// A system-wide shortcut. It does not need a permission. It stops when the app releases the object.
@MainActor
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var isHandlerInstalled = false

    private let id: UInt32
    private nonisolated(unsafe) var reference: EventHotKeyRef?

    /// Nil if this app already uses the shortcut. With `isExclusive`, also nil if a different app has it exclusively.
    /// macOS does not tell about apps that use the same shortcut without the exclusive option.
    init?(_ shortcut: Shortcut, isExclusive: Bool = false, action: @escaping () -> Void) {
        Self.installHandler()
        id = Self.nextID
        Self.nextID += 1
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, EventHotKeyID(signature: 0x4E54_4348, id: id),
                                         GetEventDispatcherTarget(), isExclusive ? OptionBits(kEventHotKeyExclusive) : 0, &reference)
        guard status == noErr else { return nil }
        Self.actions[id] = action
    }

    isolated deinit {
        if let reference { UnregisterEventHotKey(reference) }
        Self.actions[id] = nil
    }

    private static func installHandler() {
        guard !isHandlerInstalled else { return }
        isHandlerInstalled = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let number = id.id
            MainActor.assumeIsolated { HotKey.actions[number]?() }
            return noErr
        }, 1, &type, nil, nil)
    }
}
