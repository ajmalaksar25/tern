import AppKit
import FreefallCore

// Compiled inside FreefallClient to expose its internal overlay clock.
extension DrawOverlayController {
    public func advanceTern() { step(pointer: Displays.pointer, now: BuddyModel.now) }
}

// Use the executor's own discovery rules, including apps one folder down.
extension Executor {
    public static func installedApplications() -> [URL] {
        let directories = OpenTarget.appDirectories(home: FileManager.default.homeDirectoryForCurrentUser.path)
        return ApplicationNames.candidates(in: directories)
    }
}

// Chromium and Electron apps build their page tree only when asked. Returns
// true when this call asked, so the first read can wait for it.
extension Executor {
    public static func exposePage(of pid: pid_t) -> Bool {
        let app = AXNode.application(pid: pid)
        guard app.attr("AXManualAccessibility") as? Bool != true else { return false }
        SecureFieldMask.enableManualAccessibility(pid: pid)
        return app.attr("AXManualAccessibility") as? Bool == true
    }
}
