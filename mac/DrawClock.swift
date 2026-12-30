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
