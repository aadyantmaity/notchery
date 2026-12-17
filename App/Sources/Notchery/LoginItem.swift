import Observation
import ServiceManagement

/// Opens the app when the user logs in. macOS keeps this setting, thus the app does not save its own copy.
@MainActor @Observable
final class LoginItem {
    /// The functions of macOS. Tests replace them, thus they do not change the Mac.
    struct Service {
        var status: () -> SMAppService.Status = { SMAppService.mainApp.status }
        var register: () throws -> Void = { try SMAppService.mainApp.register() }
        var unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }
    }

    private(set) var status: SMAppService.Status
    private(set) var problem: String?
    @ObservationIgnored private let service: Service

    init(_ service: Service = Service()) {
        self.service = service
        status = service.status()
    }

    /// The user turned the app off in System Settings. Only the user can turn it on there.
    var needsApproval: Bool { status == .requiresApproval }

    var isOn: Bool {
        get { status == .enabled || status == .requiresApproval }
        set {
            problem = nil
            do {
                if newValue { try service.register() } else { try service.unregister() }
            } catch {
                // macOS also gives an error when the user must approve the app first.
                if service.status() != .requiresApproval {
                    problem = "macOS could not change this. \(error.localizedDescription)"
                }
            }
            refresh()
        }
    }

    /// The user can also change this in System Settings.
    func refresh() {
        let new = service.status()
        if status != new { status = new }
    }
}
