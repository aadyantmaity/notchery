import Foundation
import Observation

@MainActor @Observable
final class Preferences {
    static let hoverDelayRange = 0.0...0.6

    @ObservationIgnored private let defaults: UserDefaults

    /// The time in seconds that the pointer must stay on the notch.
    var hoverDelay: Double { didSet { defaults.set(hoverDelay, forKey: "hoverDelay") } }
    var shortcut: Shortcut { didSet { defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") } }

    var isFirstStart: Bool { didSet { defaults.set(!isFirstStart, forKey: "hasStarted") } }
    /// macOS refused the shortcut, because a different app has it. The app does not save this value.
    var isShortcutTaken = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let delay = defaults.object(forKey: "hoverDelay") as? Double ?? 0.12
        hoverDelay = min(max(delay, Self.hoverDelayRange.lowerBound), Self.hoverDelayRange.upperBound)
        isFirstStart = !defaults.bool(forKey: "hasStarted")
        shortcut = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
    }
}
