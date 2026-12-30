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

    @MainActor static func main() async {
        do { try await check() }
        catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor static func check() async throws {
        _ = NSApplication.shared
        func agent(_ mode: InputMode) -> Agent {
            Agent(mode: mode, target: "SlipFixture") { print($0) }
        }
        let control = agent(.background)
        let before = control.desk.observe()
        guard let pid = control.desk.screen.pid, pid == Int32(CommandLine.arguments[1]),
              before.contains("No search yet") else { throw Problem("Expected the isolated fixture") }
        _ = try await control.run("Search for invoice then press Search")
        // The header can update before the accessibility tree includes the links.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var results = control.desk.observe()
        while !results.contains("Link invoice result 3"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            results = control.desk.observe()
        }
        guard results.contains("Link invoice result 3"),
              results.contains("Results for invoice"), results.contains("Nothing opened"),
              results.contains("Not sent") else { throw Problem("Fixture search failed") }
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
        _ = try await guide.run("Highlight invoice result 1 then draw an arrow to the Search button then underline invoice result 2")
        guard let overlay = Ink.shared.activeOverlay else { throw Problem("Expected visible Guide marks") }
        let items = overlay.store.items
        guard let line = items.first(where: { $0.spec.shape == .line })?.place.points, line.count == 2,
              abs(line[0].x - second.minX) <= 1, abs(line[1].x - second.maxX) <= 1,
              line.allSatisfy({ abs($0.y - second.maxY - 2) <= 1 }),
              items.contains(where: { $0.spec.shape == .highlight && $0.place.rect == first.insetBy(dx:-4,dy:-4) }),
              let tip = items.first(where: { $0.spec.shape == .arrow })?.place.points.last,
              !button.contains(tip), button.insetBy(dx:-7,dy:-7).contains(tip) else { throw Problem("Wrong overlay placement") }
        try await capture("guide",pid,overlay)
        guard control.desk.observe() == results else { throw Problem("Guide changed the fixture") }
        Ink.shared.clear()
        let follow = agent(.background)
        follow.memory = guide.memory
        _ = try await follow.run("Click that one")
        try await Task.sleep(for: .milliseconds(250))
        let after = control.desk.observe()
        guard after.contains("Opened invoice result 2"), after.contains("Not sent") else { throw Problem("Wrong result after follow-up") }
        try await capture("result",pid)
        _ = try await follow.run("Pick the third one")
        try await Task.sleep(for: .milliseconds(250))
        guard control.desk.observe().contains("Opened invoice result 3") else { throw Problem("Wrong ordinal") }
        if CommandLine.arguments.contains("--planner") {
            let teacher = agent(.guide)
            let state = control.desk.observe()
            let lesson = try await teacher.run("Show me how to find an invoice.", forcePlanner: true)
            guard let overlay = Ink.shared.activeOverlay,
                  overlay.store.items.contains(where: { $0.spec.step == 1 && $0.spec.element == 1 }),
                  overlay.store.items.contains(where: { $0.spec.step == 2 && $0.spec.element == 2 }),
                  lesson.lowercased().contains("invoice"), control.desk.observe() == state else {
                throw Problem("Lesson did not explain and mark the field and button")
            }
            try await capture("lesson",pid,overlay)
            Ink.shared.clear()
            let recovered = agent(.background)
            _ = try await recovered.run("Click the second invoice result")
            try await Task.sleep(for: .milliseconds(300))
            let actual = control.desk.observe()
            guard actual.contains("Opened invoice result 2"), actual.contains("Not sent") else {
                throw Problem("Model recovery did not open the second result")
            }
            print("Model recovery opened result 2 without sending anything.")
        }
        print("Pick the third one opened invoice result 3.")
        print("Guide geometry and read-only state passed. Click that one opened invoice result 2. Status remained Not sent.")
    }
}
