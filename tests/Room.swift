// A made-up app for tests/Actions.swift. No microphone, camera, call or network.
import AppKit

// Shows its button only while the pointer moves, as video players and call windows do.
final class Film: NSView {
    let pause = NSButton(title: "Hold the picture", target: nil, action: nil)
    override func viewDidMoveToWindow() {
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        pause.isHidden = false
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        perform(#selector(rest), with: nil, afterDelay: 4)
    }
    @objc func rest() { pause.isHidden = true }
}

@main final class Room: NSObject, NSApplicationDelegate {
    let room = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 190), styleMask: [.titled], backing: .buffered, defer: false)
    let basket = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    let place = NSTextField(labelWithString: "In the room"), mail = NSTextField(labelWithString: "Nothing went out")
    let lamp = NSTextField(labelWithString: "Dark in here"), fruit = NSTextField(labelWithString: "Two pears")
    let message = NSTextField()
    let cinema = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
    let film = Film(), reel = NSTextField(labelWithString: "The film is running")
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
        case "Hold the picture": reel.stringValue = "The film is held"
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
        film.pause.target = self
        film.pause.action = #selector(click(_:))
        film.pause.isHidden = true
        film.pause.frame = NSRect(x: 130, y: 20, width: 160, height: 32)
        reel.frame = NSRect(x: 130, y: 200, width: 200, height: 20)
        film.frame = cinema.contentView!.bounds
        for view in [reel, film.pause] { film.addSubview(view) }
        cinema.title = "Evening film"
        cinema.contentView = film
        for window in [cinema, basket, room] { window.center(); window.makeKeyAndOrderFront(nil) }
        // Away from the middle, where macOS puts its own questions.
        if let corner = NSScreen.main?.visibleFrame.origin { cinema.setFrameOrigin(corner) }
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
