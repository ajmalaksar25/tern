// Local-only meeting controls. No microphone, camera, call or network.
import AppKit

@main final class Meeting: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 475, height: 144),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let state = NSTextField(labelWithString: "Microphone muted")
    var changes = 0

    @objc func click(_ sender: NSButton) {
        changes += 1
        if sender.title == "Unmute" && changes == 1 {
            state.stringValue = "Microphone on"
            sender.title = "Mute"
        } else {
            state.stringValue = "Unexpected action"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Meeting rehearsal"
        let buttons = ["Mute notifications", "Unmute", "Leave meeting"].map {
            NSButton(title: $0, target: self, action: #selector(click(_:)))
        }
        let controls = NSStackView(views: buttons)
        let stack = NSStackView(views: [state, controls])
        stack.orientation = .vertical
        stack.spacing = 18
        stack.frame = window.contentView!.bounds
        stack.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(stack)
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Meeting()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
