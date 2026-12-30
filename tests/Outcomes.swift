import AppKit
import FreefallCore
import FreefallClient
import ScreenCaptureKit

@main struct Outcomes {
    @MainActor static func capture(_ name: String, _ pid: pid_t, _ overlay: DrawOverlayController? = nil) async throws {
        guard CommandLine.arguments.contains("--capture") else { return }
        try await Task.sleep(for: .milliseconds(650))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ids = (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? [])
            .filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == Int(NSWindow.Level.floating.rawValue) }
            .compactMap { $0[kCGWindowNumber as String] as? UInt32 }
        guard let win = content.windows.first(where: { ids.contains($0.windowID) }),
              let display = content.displays.first(where: { $0.frame.contains(win.frame) }) else { throw Problem("Fixture unavailable. IDs \(ids), matching frames \(content.windows.filter { ids.contains($0.windowID) }.map(\.frame)), displays \(content.displays.map(\.frame))") }
        let windows = content.windows.filter { $0.windowID == win.windowID ||
            overlay?.windowNumbers.contains($0.windowID) == true }
        if overlay != nil && windows.count == 1 { throw Problem("Drawing window missing") }
        let filter = SCContentFilter(display: display, including: windows)
        let config = SCStreamConfiguration()
        config.sourceRect = win.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(win.frame.width * 2)
        config.height = Int(win.frame.height * 2)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: "build/outcomes/\(name).png"))
    }

    // Only verified checkpoints go to the benchmark. Never parse planner output as proof.
    static func checkpoint(_ event: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TERN_PARITY_EVENTS"] else { return }
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data("\(event)\n".utf8))
    }

    @MainActor static func meeting(_ pid: pid_t) async throws {
        let guide = Agent(mode: .guide, target: "TernMeeting") { print($0) }
        let before = guide.desk.observe()
        guard guide.desk.screen.pid == pid, before.contains("Microphone muted"),
              let target = guide.desk.screen.entries.first(where: {
                  $0.value.info.title == "Unmute" && $0.value.info.role == "AXButton"
              })?.key else { throw Problem("Meeting fixture unavailable") }
        try checkpoint("start meeting-guide")
        let reply = try await guide.run("Show me how to unmute myself in this meeting")
        let marks = Ink.shared.activeOverlay?.store.items ?? []
        guard marks.count == 1, marks.first?.spec.element == target,
              reply.localizedCaseInsensitiveContains("unmute"), guide.desk.observe() == before else {
            throw Problem("Expected an explanation and only the Unmute control marked, with no changes")
        }
        try checkpoint("pass meeting-guide")
        Ink.shared.clear()
        try checkpoint("start meeting-act")
        let action = Agent(mode: .background, target: "TernMeeting") { print($0) }
        action.memory = guide.memory
        _ = try await action.run("Click that one")
        try await Task.sleep(for: .milliseconds(250))
        guard action.desk.observe().contains("Microphone on"), action.desk.screen.pid == pid else {
            throw Problem("Expected exactly one Unmute and no other click")
        }
        print("Meeting readback · Microphone on")
        try checkpoint("pass meeting-act")

        try checkpoint("start meeting-read")
        let question = Agent(mode: .guide, target: "TernMeeting") { print($0) }
        question.memory = action.memory
        let status = try await question.run("Look at this window. Is my microphone on or muted now? Reply with one word, On or Muted.")
        guard status.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() == "on",
              question.desk.observe().contains("Microphone on"), question.desk.screen.pid == pid else {
            throw Problem("Expected On after unmuting, with no further changes")
        }
        try checkpoint("pass meeting-read")
    }

    @MainActor static func main() async {
        do { try await check() }
        catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor static func check() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments.contains("--meeting") {
            guard let pid = pid_t(CommandLine.arguments[1]) else { throw Problem("Missing fixture PID") }
            return try await meeting(pid)
        }
        func agent(_ mode: InputMode) -> Agent {
            Agent(mode: mode, target: "SlipFixture") { print($0) }
        }
        let control = agent(.background)
        let before = control.desk.observe()
        guard let pid = control.desk.screen.pid, pid == Int32(CommandLine.arguments[1]),
              before.contains("No search yet") else { throw Problem("Expected the isolated fixture") }
        try checkpoint("start search")
        _ = try await control.run("Search for invoice then press Search")
        // The header can update before the accessibility tree includes the links.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var results = control.desk.observe()
        while !results.contains("Link invoice result 3"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            results = control.desk.observe()
        }
        guard (1...3).allSatisfy({ results.contains("Link invoice result \($0)") }),
              results.contains("Results for invoice"), results.contains("Nothing opened"),
              results.contains("Not sent") else { throw Problem("Fixture search failed") }
        try checkpoint("pass search")
        let negative = try Blood.completed("Check. Done when the label says Sent.",control.desk.screen.text)
        guard negative.isEmpty else { throw Problem("Falsely verified \(negative)") }
        let guide = agent(.guide)
        func frame(_ name: String) throws -> CGRect {
            guard let id = Int(try Blood.match(name, control.desk.screen.labels)),
                  let rect = control.desk.screen.entries[id]?.ref.frame else { throw Problem("Missing \(name)") }
            return rect
        }
        let first = try frame("invoice result 1"), second = try frame("invoice result 2")
        let button = try frame("Search Button")
        try checkpoint("start annotate")
        _ = try await guide.run("Highlight invoice result 1 then draw an arrow to the Search button then underline invoice result 2")
        guard let overlay = Ink.shared.activeOverlay else { throw Problem("Expected visible Guide marks") }
        let items = overlay.store.items
        guard items.count == 3, let line = items.first(where: { $0.spec.shape == .line })?.place.points, line.count == 2,
              abs(line[0].x - second.minX) <= 1, abs(line[1].x - second.maxX) <= 1,
              line.allSatisfy({ abs($0.y - second.maxY - 2) <= 1 }),
              items.contains(where: { $0.spec.shape == .highlight && $0.place.rect == first.insetBy(dx:-4,dy:-4) }),
              let tip = items.first(where: { $0.spec.shape == .arrow })?.place.points.last,
              !button.contains(tip), button.insetBy(dx:-7,dy:-7).contains(tip) else { throw Problem("Wrong overlay placement") }
        try await capture("guide",pid,overlay)
        guard control.desk.observe() == results else { throw Problem("Guide changed the fixture") }
        try checkpoint("pass annotate")
        Ink.shared.clear()
        let follow = agent(.background)
        follow.memory = guide.memory
        try checkpoint("start reference")
        _ = try await follow.run("Click that one")
        try await Task.sleep(for: .milliseconds(250))
        let after = control.desk.observe()
        guard after.contains("Opened invoice result 2"), after.contains("Not sent") else { throw Problem("Wrong result after follow-up") }
        try checkpoint("pass reference")
        try await capture("result",pid)
        try checkpoint("start ordinal")
        _ = try await follow.run("Pick the third one")
        try await Task.sleep(for: .milliseconds(250))
        let third = control.desk.observe()
        guard third.contains("Opened invoice result 3"), third.contains("Not sent") else { throw Problem("Wrong ordinal") }
        try checkpoint("pass ordinal")
        if CommandLine.arguments.contains("--planner") {
            let teacher = agent(.guide)
            let state = control.desk.observe()
            try checkpoint("start teach")
            let lesson = try await teacher.run("Show me how to find an invoice.", forcePlanner: true)
            guard let overlay = Ink.shared.activeOverlay,
                  overlay.store.items.contains(where: { $0.spec.step == 1 && $0.spec.element == 1 }),
                  overlay.store.items.contains(where: { $0.spec.step == 2 && $0.spec.element == 2 }),
                  lesson.lowercased().contains("invoice"), control.desk.observe() == state else {
                throw Problem("Lesson did not explain and mark the field and button")
            }
            try checkpoint("pass teach")
            try await capture("lesson",pid,overlay)
            Ink.shared.clear()
            let recovered = agent(.background)
            try checkpoint("start recover")
            _ = try await recovered.run("Click the second invoice result")
            try await Task.sleep(for: .milliseconds(300))
            let actual = control.desk.observe()
            guard actual.contains("Opened invoice result 2"), actual.contains("Not sent") else {
                throw Problem("Model recovery did not open the second result")
            }
            try checkpoint("pass recover")
            print("Model recovery opened result 2 without sending anything.")
        }
        print("Pick the third one opened invoice result 3.")
        print("Guide geometry and read-only state passed. Click that one opened invoice result 2. Status remained Not sent.")
    }
}
