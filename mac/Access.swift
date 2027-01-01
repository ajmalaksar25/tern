import AppKit
import FreefallClient
import FreefallCore

// Since macOS 27.3 the user can let Tern control every app, or only some and be asked about them.
// Reading an app that isn't allowed brings up that question, so Tern checks first and asks on purpose.
enum Access {
    // Tests answer for macOS here.
    static var check: (_ bundle: String?, _ ask: Bool) -> Bool = { bundle, ask in
        var options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: ask as Any]
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = bundle ?? kAXTrustedCheckTargetAllApplications as String
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    static var everywhere: Bool { AXPermission.trusted && check(nil, false) }

    static func allowed(_ pid: pid_t) -> Bool {
        guard AXPermission.trusted else { return false }
        return everywhere || NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map { check($0, false) } ?? false
    }

    // The window macOS asks in. It belongs to no app the user knows, so it gets lost behind others.
    static var box: () -> NSRunningApplication? = {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return PermissionAlertWindow.pid(in: windows as? [[String: Any]] ?? []).flatMap(NSRunningApplication.init)
    }

    static func showBox() {
        guard let app = box() else { return }
        DispatchQueue.main.async {
            NSApp?.yieldActivation(to: app)
            app.activate()
        }
    }

    static func refused(_ name: String) -> String {
        "Tern isn’t allowed to control \(name). Choose Permissions in Tern’s menu to change that."
    }
}
