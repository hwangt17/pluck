import Foundation
import ServiceManagement

// Open at Login state and toggling, against a fake service: no real login item is registered.

private final class FakeService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var calls = [String]()
    var approvalNeeded = false
    func register() throws {
        calls.append("register")
        status = approvalNeeded ? .requiresApproval : .enabled
    }
    func unregister() throws {
        calls.append("unregister")
        status = .notRegistered
    }
}

@main enum LaunchAtLoginTests {
    static func main() throws {
        let fake = FakeService()
        let login = LaunchAtLogin(service: fake)
        precondition(login.state == .off && !login.isEnabled)
        try login.setEnabled(true)
        precondition(login.state == .on && fake.calls == ["register"])
        try login.setEnabled(true)
        precondition(fake.calls == ["register"], "no second register")
        try login.setEnabled(false)
        precondition(login.state == .off && fake.calls == ["register", "unregister"])
        fake.approvalNeeded = true
        try login.setEnabled(true)
        precondition(login.state == .needsApproval && login.isEnabled, "waiting for approval counts as on")
        fake.status = .notFound
        precondition(login.state == .off)
        print("LaunchAtLogin tests passed")
    }
}
