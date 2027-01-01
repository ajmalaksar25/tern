// Runs the direct tools for real, against the made-up app in tests/Room.swift.
import AppKit
import FreefallClient
import FreefallCore

@main struct Actions {
    static func expect(_ ok: Bool, _ what: String) throws {
        guard ok else { throw Problem("Failed: \(what)") }
        print("ok ·", what)
    }

    @MainActor static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        let front = NSWorkspace.shared.frontmostApplication
        do { try pure(); try await live() } catch { print(error.localizedDescription); front?.activate(); exit(1) }
        front?.activate()
        print("Direct tools, confirmation, follow-up dialog and window switching passed")
    }

    static func pure() throws {
        for (said, title, due, timed) in [("remind me to call the bank tomorrow at 9", "Call the bank", true, true), ("buy milk", "Buy milk", false, false),
                                          ("water the plants on Friday", "Water the plants", true, false), ("pay rent January 3", "Pay rent", true, false)] {
            let reminder = Reminder(said)
            guard reminder.title == title, (reminder.due != nil) == due, !timed || reminder.timed else { throw Problem("Reminder \(said) → \(reminder.described)") }
        }
        print("ok · reminders split into what and when")

        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent("tern-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        // trip-2 is already taken by a file that itself has to move.
        let names = ["IMG_10.jpg", "IMG_9.png", "trip-2.jpg"]
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let change = try Renaming(folder, first: "trip-1")
        try change.apply()
        func content(_ name: String) -> String? { (try? Data(contentsOf: folder.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) } }
        try expect(content("trip-1.png") == "IMG_9.png" && content("trip-2.jpg") == "IMG_10.jpg" && content("trip-3.jpg") == "trip-2.jpg", "files renamed in Finder order, each keeping its content")
        try change.apply(undo: true)
        try expect(names.allSatisfy { content($0) == $0 }, "rename undone")

        // Setting what is already set reads back without changing the Mac.
        let dark = try SystemControl.dark
        try SystemControl.setDark(dark)
        try expect(try SystemControl.dark == dark, "Dark Mode reads back")
        if let level = try? SystemControl.volume() { try expect(abs(try SystemControl.volume(level) - level) < 0.04, "volume reads back") }
    }

    @MainActor static func live() async throws {
        func agent() -> Agent { Agent(mode: .background, target: "TernRoom") { print("   ", $0) } }
        let eye = agent()
        func shows(_ text: String) async throws -> Bool {
            for _ in 0..<20 {
                if eye.desk.scan().contains(text) { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        guard try await shows("Nothing went out") else { throw Problem("The test app is not showing") }

        let silent = agent()
        do { _ = try await silent.run("click Send"); throw Problem("Sent without asking") }
        catch let problem as Problem { try expect(problem.localizedDescription.contains("needs a yes"), "nobody to ask, nothing sent") }
        var asked = [String]()
        let unsure = agent()
        unsure.desk.confirm = { what, detail, app in asked.append("\(what)|\(detail)|\(app)"); return false }
        try expect(try await unsure.run("click Send") == "Stopped" && asked == ["send|Send|TernRoom"], "asked before sending")
        do { _ = try await unsure.direct("@menu \"Delete Room\"", ""); throw Problem("Deleted after a no") }
        catch is Declined { try expect(try await shows("In the room") && asked.last == "delete|Delete Room…|TernRoom", "asked before deleting from a menu") }
        try expect(try await shows("Nothing went out"), "a no sends nothing")
        let sure = agent()
        sure.desk.confirm = { _, _, _ in true }
        _ = try await sure.run("click Send")
        try expect(try await shows("Went out: See you at eight"), "a yes sends it")

        // Pointing something out marks it without pressing it, and "it" is that control from then on.
        let guide = agent()
        let told = try await guide.run("Where is the Send button?")
        try expect(told.hasPrefix("Send is ") && told.hasSuffix(".") && guide.memory.target != nil, "said where the button is: \(told)")
        try expect(guide.memory.performed.allSatisfy { $0.hasPrefix("highlight ") }, "pointed, not pressed")

        // An app stuck behind a macOS question answers nothing, and must not hold Tern up.
        if let room = Apps.find("TernRoom")?.processIdentifier {
            kill(room, SIGSTOP)
            defer { kill(room, SIGCONT) }
            let start = ContinuousClock.now
            var said = ""
            do { said = try await agent().run("press cmd+k") } catch { said = error.localizedDescription }
            kill(room, SIGCONT)
            try expect(said.contains("isn’t answering") && ContinuousClock.now - start < .seconds(12), "a stuck app is reported, not waited for: \(said)")
            try expect(try await shows("In the room"), "and works again once it answers")
        }

        _ = try await sure.direct("@menu \"Show Lamp\"", "")
        try expect(try await shows("Lamp is lit"), "menu command chosen without opening the menu")
        let again = try await sure.direct("@menu \"Show Lamp\"", "") ?? ""
        let lit = try await shows("Lamp is lit")
        try expect(again.hasPrefix("Nothing to change") && lit, "the reverse command is left alone")

        // The planner has never seen these names. The dialog appears only after the click.
        if ProcessInfo.processInfo.environment["WITH_MODEL"] == "1" {
            _ = try await agent().run("leave the meeting")
            try expect(try await shows("Gone alone"), "left alone, through the dialog the click opened")
        }

        let drive = Agent(mode: .drive, target: nil) { print("   ", $0) }
        try expect(OpenWindow.list().contains { $0.row == "TernRoom: Basket" }, "window behind the front one is listed")
        _ = try await drive.switchTo("TernRoom: Basket")
        try expect(try await shows("Two pears"), "switched to the window behind")
        let root = AXNode.application(pid: pid_t(CommandLine.arguments[1])!)
        try expect(root.attr(kAXFocusedWindowAttribute).map { AXNode($0 as! AXUIElement).title } == "Basket", "it is in front")
        if ProcessInfo.processInfo.environment["WITH_MODEL"] == "1" {
            _ = try await drive.switchTo("TernRoom: Evening film")
            try expect(try await shows("The film is running") && !eye.desk.screen.labels.contains("Hold the picture"), "a control that hides is not listed")
            _ = try await Agent(mode: .drive, target: "TernRoom") { print("   ", $0) }.run("freeze the movie")
            try expect(try await shows("The film is held"), "found by moving the pointer over the window")
        }
    }
}
