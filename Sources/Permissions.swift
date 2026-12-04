import AppKit
import ApplicationServices

// Screen Recording and Accessibility: asking once, opening the right Privacy pane, and the status
// the Settings window and the welcome window show. The system checks are injected so tests never
// prompt or read the real grants.

enum Permission: String, CaseIterable {
    case screenRecording, accessibility

    var title: String { self == .screenRecording ? "Screen Recording" : "Accessibility" }
    /// Set once Pluck has shown macOS's own prompt (macOS shows it only once per app anyway).
    var askedKey: String { self == .screenRecording ? "askedScreenRecording" : "askedAccessibility" }
    /// Set whenever Pluck sees the permission granted, for the "Needs a reset" heuristic.
    var seenGrantedKey: String { self == .screenRecording ? "seenScreenRecording" : "seenAccessibility" }
    var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?" + (self == .screenRecording ? "Privacy_ScreenCapture" : "Privacy_Accessibility"))
    }
}

enum PermissionStatus: Equatable {
    case allowed
    case notAllowed
    /// The system says no, but Pluck saw it allowed before (see `PermissionCenter.status`).
    case needsReset

    var pill: String {
        switch self {
        case .allowed: return "✓ Allowed"
        case .notAllowed: return "Not allowed"
        case .needsReset: return "Needs a reset"
        }
    }

    /// The honest part: macOS doesn't say *why* a permission is missing. Pluck only knows that it
    /// saw the permission granted at some point and now doesn't. That is what a rebuilt or moved
    /// copy looks like (System Settings still shows Pluck switched on, but the grant belongs to the
    /// old code signature), and also what Screen Recording looks like right after it's switched on
    /// (it only takes effect after a relaunch). It is also what the user switching it off looks
    /// like; the advice is written so it's still right then ("If System Settings shows…").
    static func from(granted: Bool, seenGrantedBefore: Bool) -> PermissionStatus {
        if granted { return .allowed }
        return seenGrantedBefore ? .needsReset : .notAllowed
    }
}

/// What the Permissions tab says under a permission that isn't allowed.
struct PermissionAdvice: Equatable {
    enum Button: Equatable { case openSettings, showMe, relaunch }
    var lead: String
    var text: String
    var buttons: [Button]

    static func make(_ permission: Permission, _ status: PermissionStatus) -> PermissionAdvice? {
        switch (permission, status) {
        case (_, .allowed):
            return nil
        case (.screenRecording, .notAllowed):
            return PermissionAdvice(lead: "Pluck can’t see your screen yet.",
                                    text: "Turn on Pluck under Screen Recording. macOS may ask you to quit and reopen Pluck.",
                                    buttons: [.openSettings, .relaunch])
        case (.screenRecording, .needsReset):
            return PermissionAdvice(lead: "If System Settings shows Pluck switched on, macOS hasn’t picked it up.",
                                    text: "Quit and reopen Pluck first. Still off? Select Pluck in the list, press –, then add it again with +.",
                                    buttons: [.openSettings, .showMe, .relaunch])
        case (.accessibility, .notAllowed):
            return PermissionAdvice(lead: "Off for now.", text: "Turn it on for exact text and pasting for you.", buttons: [.openSettings])
        case (.accessibility, .needsReset):
            return PermissionAdvice(lead: "If System Settings shows Pluck switched on, macOS doesn’t recognise this copy.",
                                    text: "This happens after Pluck is rebuilt. Select Pluck in the list, press –, then add it again with +.",
                                    buttons: [.openSettings, .showMe])
        }
    }

    /// The three steps behind Show me.
    static func resetSteps(_ permission: Permission) -> [String] {
        ["Open System Settings → Privacy & Security → \(permission.title).",
         "Select Pluck in the list and press – to remove it.",
         "Press +, choose Pluck in Applications, and switch it on."]
    }
}

final class PermissionCenter {
    static let standard = PermissionCenter()

    let defaults: UserDefaults
    private let granted: (Permission) -> Bool
    private let request: (Permission) -> Void
    private let open: (URL) -> Void

    init(defaults: UserDefaults = .standard,
         granted: @escaping (Permission) -> Bool = PermissionCenter.systemGranted,
         request: @escaping (Permission) -> Void = PermissionCenter.systemRequest,
         open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        self.granted = granted
        self.request = request
        self.open = open
    }

    static func systemGranted(_ permission: Permission) -> Bool {
        permission == .screenRecording ? CGPreflightScreenCaptureAccess() : AXIsProcessTrusted()
    }

    static func systemRequest(_ permission: Permission) {
        switch permission {
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
    }

    func isGranted(_ permission: Permission) -> Bool {
        let yes = granted(permission)
        if yes { defaults.set(true, forKey: permission.seenGrantedKey) }
        return yes
    }

    func status(_ permission: Permission) -> PermissionStatus {
        let yes = isGranted(permission)
        return PermissionStatus.from(granted: yes, seenGrantedBefore: defaults.bool(forKey: permission.seenGrantedKey))
    }

    /// Shows macOS's own prompt if Pluck never asked; returns false when it already did.
    @discardableResult
    func askSystem(_ permission: Permission) -> Bool {
        guard !defaults.bool(forKey: permission.askedKey) else { return false }
        defaults.set(true, forKey: permission.askedKey)
        request(permission)
        return true
    }

    /// A Fix it / Turn on button: macOS's prompt the first time, the Privacy pane after that.
    func fix(_ permission: Permission) {
        if askSystem(permission) { return }
        // Ask macOS again anyway: it shows no second prompt, but it is what puts Pluck into the
        // Privacy list. A new signature (or a moved app) has no entry until the app asks, and a
        // copied "asked" flag would otherwise leave the user with nothing to switch on.
        request(permission)
        openSettings(permission)
    }

    func openSettings(_ permission: Permission) {
        if let url = permission.settingsURL { open(url) }
    }
}

/// Quits Pluck and opens it again once this process is gone (Pluck runs one copy at a time, so
/// the new one must start after this one has exited). A detached shell waits for our PID.
func relaunchPluck(bundlePath: String = Bundle.main.bundlePath) {
    let pid = ProcessInfo.processInfo.processIdentifier
    let script = "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$1\""
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script, "sh", bundlePath]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        NSLog("Pluck could not arrange to reopen: %@", error.localizedDescription)
        return
    }
    NSApp.terminate(nil)
}
