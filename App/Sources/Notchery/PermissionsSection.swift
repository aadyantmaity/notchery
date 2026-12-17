import AppKit
import Core
import SwiftUI

/// The permissions in the settings window. This window follows light and dark mode, thus this uses system colors.
struct PermissionsSection: View {
    let setup: PermissionSetup
    var reopen: @MainActor () -> Void = AppReopener.reopen

    var body: some View {
        Section {
            ForEach(setup.permissions) { permission in
                LabeledContent {
                    control(permission)
                } label: {
                    Text(permission.name)
                    Text(permission.purpose)
                }
            }
            HStack {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                buttons
            }
        } header: {
            Text("Permissions")
        }
    }

    @ViewBuilder private func control(_ permission: Permission) -> some View {
        if setup.states[permission.id] == .on {
            Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if setup.phase == .asking(id: permission.id) {
            ProgressView().controlSize(.small)
        } else {
            Button(setup.states[permission.id] == .off ? "Turn On…" : "Allow…") { Task { await setup.setUp(permission) } }
                .disabled(setup.phase != .idle)
                .accessibilityLabel("Allow \(permission.name)")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch setup.phase {
        case .idle where setup.needsReopening: Button("Reopen Notchery", action: reopen)
        case .idle: if !setup.isComplete { Button("Set Up All") { Task { await setup.setUpAll() } }.buttonStyle(.borderedProminent) }
        case .asking: EmptyView()
        case .inSettings:
            Button("Stop") { setup.cancel() }
            Button("Continue") { Task { await setup.proceed() } }.buttonStyle(.borderedProminent)
        }
    }

    private var message: String {
        func name(_ id: String) -> String { setup.permissions.first { $0.id == id }?.name ?? "" }
        switch setup.phase {
        case .idle where setup.needsReopening: return "Reopen the app to use the permissions you turned on."
        case .idle: return setup.isComplete ? "Everything is set up." : "Optional. Each tool also asks when you first need it."
        case .asking(let id): return "\(name(id)): answer the question from macOS."
        case .inSettings(let id): return "\(name(id)): turn on Notchery in System Settings, then click Continue."
        }
    }
}

/// Quits the app and opens it again.
@MainActor
enum AppReopener {
    /// The script waits for the end of this app, because only one copy can run.
    static let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\""

    static func reopen() {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script, "sh", "\(getpid())", Bundle.main.bundlePath]
        do { try process.run() } catch { return }
        NSApp.terminate(nil)
    }
}

/// The folders where people usually keep files. macOS asks about each folder one time.
@MainActor
enum FolderPermission {
    /// macOS does not give this state. Thus the app saves that the user allowed the folders.
    private static let savedKey = "foldersAllowed"
    private static var state: Permission.State = UserDefaults.standard.bool(forKey: savedKey) ? .on : .notAsked
    private static let folders: [URL] = [.desktopDirectory, .documentsDirectory, .downloadsDirectory]

    static let permission = Permission(
        id: "folders", name: "Desktop, Documents and Downloads", purpose: "To save new files next to the originals. macOS asks once for each folder.",
        page: "Privacy_FilesAndFolders", state: { state }, request: check, recheck: check)

    private static func check() async {
        state = await canRead(folders) ? .on : .off
        UserDefaults.standard.set(state == .on, forKey: savedKey)
    }

    /// macOS has no function that gives the state of this permission. A list of the files shows the question.
    @concurrent static func canRead(_ folders: [URL]) async -> Bool {
        var isAllowed = true
        for folder in folders {
            do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile {} catch { isAllowed = false }
        }
        return isAllowed
    }
}
