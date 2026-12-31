// A made-up app for tests/Actions.swift. No microphone, camera, call or network.
import AppKit

@main final class Room: NSObject, NSApplicationDelegate {
    let room = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 190), styleMask: [.titled], backing: .buffered, defer: false)
    let basket = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    let place = NSTextField(labelWithString: "In the room"), mail = NSTextField(labelWithString: "Nothing went out")
    let lamp = NSTextField(labelWithString: "Dark in here"), fruit = NSTextField(labelWithString: "Two pears")
    let message = NSTextField()
    var sheet: NSWindow?

    func fill(_ window: NSWindow, _ title: String, _ views: [NSView]) {
        window.title = title
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.frame = window.contentView!.bounds
        stack.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(stack)
    }
    func button(_ title: String) -> NSButton { NSButton(title: title, target: self, action: #selector(click(_:))) }

    @objc func click(_ sender: NSButton) {
        switch sender.title {
        case "Step out of the room":
            let next = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
            fill(next, "", [NSTextField(labelWithString: "Who is going?"), NSStackView(views: ["Only me", "End it for everyone", "Stay"].map(button))])
            sheet = next
            room.beginSheet(next)
        case "Only me", "End it for everyone", "Stay":
            place.stringValue = ["Only me": "Gone alone", "Stay": "Stayed"][sender.title] ?? "Ended for everyone"
            if let sheet { room.endSheet(sheet) }
        case "Send": mail.stringValue = "Went out: \(message.stringValue)"
        case "Remove Pears": fruit.stringValue = "No pears"
        default: place.stringValue = "Unexpected \(sender.title)"
        }
    }
    @objc func light(_ item: NSMenuItem) {
        let on = item.title == "Show Lamp"
        lamp.stringValue = on ? "Lamp is lit" : "Dark in here"
        item.title = on ? "Hide Lamp" : "Show Lamp"
    }
    @objc func erase() { place.stringValue = "Room erased" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu(), app = NSMenuItem(), view = NSMenuItem()
        app.submenu = NSMenu(title: "TernRoom")
        view.submenu = NSMenu(title: "View")
        view.submenu!.addItem(withTitle: "Show Lamp", action: #selector(light(_:)), keyEquivalent: "").target = self
        view.submenu!.addItem(withTitle: "Delete Room…", action: #selector(erase), keyEquivalent: "").target = self
        bar.addItem(app)
        bar.addItem(view)
        NSApp.mainMenu = bar
        message.placeholderString = "Message everyone"
        message.stringValue = "See you at eight"
        fill(basket, "Basket", [fruit, button("Remove Pears")])
        fill(room, "Thursday circle", [place, mail, lamp, message, NSStackView(views: ["Quiet me", "Send", "Bring someone in", "Step out of the room"].map(button))])
        for window in [basket, room] { window.center(); window.makeKeyAndOrderFront(nil) }
        NSApp.activate()
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = Room()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
