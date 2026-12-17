import AppKit
import Observation

/// A permission that the user gives in macOS. No app can give permissions to itself.
@MainActor
public struct Permission: Identifiable {
    public enum State: Sendable, Equatable {
        case on
        /// macOS did not ask the user yet, or it does not tell the app.
        case notAsked
        /// The user can change this only in System Settings.
        case off
    }

    public nonisolated let id: String
    public let name: String
    public let purpose: String
    /// The page of System Settings with the switch.
    public let page: URL?
    /// macOS tells the app about a change only after the app opens again.
    public let needsReopening: Bool
    public let state: () -> State
    /// Shows the question of macOS, if macOS has one. Returns after the answer.
    public let request: () async -> Void
    /// For a permission with a state that the app can find only with a test.
    public let recheck: () async -> Void

    public init(id: String, name: String, purpose: String, page: String, needsReopening: Bool = false,
                state: @escaping () -> State, request: @escaping () async -> Void, recheck: @escaping () async -> Void = {}) {
        self.id = id
        self.name = name
        self.purpose = purpose
        self.page = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")
        self.needsReopening = needsReopening
        self.state = state
        self.request = request
        self.recheck = recheck
    }
}

/// Goes through all missing permissions, one at a time. Thus macOS never shows two questions together.
@MainActor @Observable
public final class PermissionSetup {
    public enum Phase: Equatable {
        case idle
        /// macOS shows its question.
        case asking(id: String)
        /// The user must use a switch in System Settings.
        case inSettings(id: String)
    }

    public let permissions: [Permission]
    public private(set) var states: [String: Permission.State] = [:]
    public private(set) var phase = Phase.idle
    /// A permission can be on, but the app does not know it before it opens again.
    public private(set) var needsReopening = false
    @ObservationIgnored private let openPage: (URL) -> Void
    @ObservationIgnored private var waiting: [Permission] = []

    public init(_ permissions: [Permission], openPage: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.permissions = permissions
        self.openPage = openPage
        refresh()
    }

    /// Permissions with a simple question are first. Permissions that need System Settings are last.
    public static func ordered(_ permissions: [Permission]) -> [Permission] {
        let last = ["screen", "clipboard"]
        return permissions.filter { !last.contains($0.id) } + last.compactMap { id in permissions.first { $0.id == id } }
    }

    public var isComplete: Bool { permissions.allSatisfy { states[$0.id] == .on } }

    /// This never shows a question.
    public func refresh() {
        for permission in permissions {
            let new = permission.state()
            if states[permission.id] != new { states[permission.id] = new }
        }
    }

    /// Asks for all permissions that are not on.
    public func setUpAll() async {
        guard phase == .idle else { return }
        refresh()
        waiting = permissions.filter { states[$0.id] != .on }
        await next()
    }

    public func setUp(_ permission: Permission) async {
        guard phase == .idle else { return }
        waiting = [permission]
        await next()
    }

    /// The user is ready with System Settings.
    public func proceed() async {
        guard case .inSettings(let id) = phase, let permission = permissions.first(where: { $0.id == id }) else { return }
        await permission.recheck()
        refresh()
        if states[id] != .on, permission.needsReopening { needsReopening = true }
        phase = .idle
        await next()
    }

    public func cancel() {
        waiting = []
        if case .inSettings = phase { phase = .idle }
    }

    private func next() async {
        while !waiting.isEmpty {
            let permission = waiting.removeFirst()
            phase = .asking(id: permission.id)
            await permission.request()
            refresh()
            guard states[permission.id] != .on else { continue }
            if let page = permission.page { openPage(page) }
            phase = .inSettings(id: permission.id)
            return
        }
        phase = .idle
    }
}
