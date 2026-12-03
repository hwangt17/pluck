import Foundation
import ServiceManagement

/// What `LaunchAtLogin` needs from SMAppService; a protocol so tests never register a real login item.
protocol LoginItemService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// "Open at Login", backed by SMAppService.mainApp. The system keeps the state (the user can also
/// change it in System Settings → General → Login Items), so nothing is stored in UserDefaults.
final class LaunchAtLogin {
    static let standard = LaunchAtLogin(service: SMAppService.mainApp)

    enum State: Equatable {
        case on
        case off
        /// Registered, but the user has to allow it in System Settings → General → Login Items.
        case needsApproval
    }

    private let service: LoginItemService

    init(service: LoginItemService) {
        self.service = service
    }

    var state: State {
        switch service.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    var isEnabled: Bool { state != .off }

    /// Registers or unregisters Pluck as a login item. Throws the system's error.
    func setEnabled(_ enabled: Bool) throws {
        guard enabled != isEnabled else { return }
        if enabled { try service.register() } else { try service.unregister() }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
