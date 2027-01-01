import AppKit
import FreefallCore
import FreefallClient

@main struct Interruption {
    static func main() async throws {
        let sink = RecordingPoster()
        let poster = InterruptiblePoster(sink)
        try poster.post(OSEvent(.keyDown, key: "shift"), to: .system)
        try poster.post(OSEvent(.mouseDown, x: 10, y: 20), to: .system)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            for event in [OSEvent(.mouseDrag, x: 40, y: 55), OSEvent(.unicode, text: "skipped"), OSEvent(.keyDown, key: "a")] {
                do { try poster.post(event, to: .system); fatalError("Unexpected input") }
                catch is CancellationError {}
            }
            for event in [OSEvent(.mouseDrag, x: 10, y: 20), OSEvent(.mouseUp, x: 10, y: 20), OSEvent(.keyUp, key: "shift")] {
                try poster.post(event, to: .system)
            }
        }
        try await cancelled.value
        precondition(sink.log.map { $0.0.kind } == [.keyDown, .mouseDown, .mouseDrag, .mouseUp, .keyUp])
        var actions = [String]()
        let agent = Agent(mode: .dryRun, target: nil) { actions.append($0) }
        agent.directOnly = true
        _ = try await agent.workflow("hold shift\nclick 45 65\nrelease shift\nnew tab\nagain")
        precondition(actions.count == 5 && actions.suffix(2).allSatisfy { $0.hasPrefix("press cmd+t") })
        actions.removeAll()
        let job = Task { try await agent.workflow("new tab\nscroll down") }
        job.cancel()
        do { _ = try await job.value; fatalError("Completed cancelled job") } catch is CancellationError {}
        precondition(actions.isEmpty)
        panels()
        modelDown()
        try await permissions()
        try await sessions()
        try testBoard()
        try await launches()
        try await automatic()
        try await navigation()
        print("Event cancellation, drag cleanup, workflows, repeat and launches passed")
    }

    // macOS may allow some apps and ask about the rest. Its answers are played back here; the real question never appears.
    static func permissions() async throws {
        let real = (Access.check, Access.box)
        defer { (Access.check, Access.box) = real }
        var asked = [String](), told = [String?](), allowed = false, shown = false
        Access.check = { bundle, ask in
            if ask { asked.append(bundle ?? "all") }
            return bundle != nil && allowed
        }
        Access.box = { shown ? NSRunningApplication.current : nil }
        let finder = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }!.processIdentifier
        func desk(_ mode: InputMode) -> Desktop {
            let desk = Desktop(mode, "com.apple.finder")
            desk.onAccess = { told.append($0) }
            return desk
        }
        // Looking around, previews and opening an app ask nothing.
        precondition(desk(.guide).scan().contains("isn’t allowed to read this app"))
        _ = try await desk(.dryRun).observe()
        do { _ = try await desk(.dryRun).named(#"@name click "Recents""#); fatalError("Found a control it can’t see") }
        catch { precondition(error.localizedDescription == Access.refused("Finder")) }
        try await desk(.drive).ready()
        precondition(OpenWindow.of(NSRunningApplication(processIdentifier: finder)!).isEmpty && asked.isEmpty && told.isEmpty)
        // One question, a wait for its answer, then on with the task.
        let start = ContinuousClock.now
        Task { try? await Task.sleep(for: .milliseconds(300)); shown = true; try? await Task.sleep(for: .milliseconds(500)); allowed = true; shown = false }
        try await desk(.guide).admit()
        precondition(asked == ["com.apple.finder"] && told == ["Finder", nil] && ContinuousClock.now - start >= .milliseconds(750))
        try await desk(.guide).admit()
        precondition(asked.count == 1)
        // Turned down, never shown, or stopped while it waits.
        for (name, appears, cancels, limit) in [("refused", true, false, 2.0), ("no window", false, false, 3.6), ("stopped", true, true, 0.6)] {
            (allowed, shown, asked, told) = (false, appears, [], [])
            let start = ContinuousClock.now
            let job = Task { try await desk(.guide).admit() }
            Task { try? await Task.sleep(for: .milliseconds(300)); if cancels { job.cancel() } else { shown = false } }
            do { try await job.value; fatalError("\(name) was let through") }
            catch is CancellationError { precondition(cancels, name) }
            catch { precondition(!cancels && error.localizedDescription == Access.refused("Finder"), "\(name): \(error)") }
            precondition(asked.count == 1 && told == (appears ? ["Finder", nil] : []) && ContinuousClock.now - start < .seconds(limit), "\(name) \(ContinuousClock.now - start)")
        }
        print("macOS’s question about an app is asked once, waited for and never triggered by just looking")
    }

    static func modelDown() {
        let cause = NSError(domain: "ModelManagerServices.ModelManagerError", code: 1013)
        let filter = NSError(domain: "com.apple.SensitiveContentAnalysisML", code: 15, userInfo: [NSMultipleUnderlyingErrorsKey: [cause]])
        precondition((NSError(domain: "FoundationModels.LanguageModelError", code: -1, userInfo: [NSMultipleUnderlyingErrorsKey: [filter]]) as Error).plain.hasPrefix("Apple’s model"))
        precondition(Problem("No visible control").plain == "No visible control")
    }

    // A menu bar app's tooltip is not an open panel; its menu and its window under the menu bar are.
    static func panels() {
        let top = CGDisplayBounds(CGMainDisplayID())
        func found(_ windows: (pid: pid_t, level: CGWindowLevel, height: CGFloat)...) -> pid_t? {
            Desktop.panel(windows.map { window in
                let rect = CGRect(x: top.minX + 200, y: top.minY + 30, width: 128, height: window.height)
                return [kCGWindowOwnerPID as String: window.pid, kCGWindowLayer as String: Int(window.level),
                        kCGWindowAlpha as String: 1.0, kCGWindowBounds as String: rect.dictionaryRepresentation]
            }) { _ in ("test.extra", true) }
        }
        let menu = CGWindowLevelForKey(.popUpMenuWindow), status = CGWindowLevelForKey(.statusWindow)
        precondition(found((900001, menu + 2, 21)) == nil)
        precondition(found((900001, menu, 200)) == 900001 && found((900001, status, 200)) == 900001)
        precondition(found((900001, menu + 2, 21), (900002, menu, 200)) == 900002)
        print("A tooltip under the menu bar isn’t taken for an open panel")
    }

    static func sessions() async throws {
        precondition(!Decision.choices(guide: false, ids: [], board: false).contains("click"))
        precondition(!Decision.choices(guide: true, ids: [1], board: true).contains("open"))
        precondition(Decision.choices(guide: false, ids: [1], board: true).contains("connectCards"))
        for name in ["Notes.app", "com.apple.Safari", "main.py", "invoice.zip", "not.a.tld", "~/Projects", "file:///tmp/x", "https://user@example.org"] {
            precondition(Web.link(name) == nil, name)
        }
        let url = URL(string: "https://example.org/Case")!
        precondition(Web.link("example.org/Case") == url)
        precondition(Web.link("example.io")?.scheme == "https")
        precondition(Web.isAddress(role: "AXTextField", chrome: true, title: "Address and search bar", identifier: ""))
        precondition(!Web.isAddress(role: "AXTextField", chrome: false, title: "Address and search bar", identifier: ""))
        precondition(!Web.isAddress(role: "AXTextField", chrome: true, title: "Find", identifier: ""))
        for failure in ["none", "completed", "focus", "wrong value", "cancel"] {
            var focused = true, typed = "", sent: [String] = []
            let bar = AddressBar(targeted: { focused }, read: { typed }, send: { command in
                switch command {
                case .type(let value):
                    sent.append(value)
                    typed = failure == "wrong value" ? "wrong" : failure == "completed" ? value + "/2024" : value
                    if failure == "focus" { focused = false }
                    if failure == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                case .press(let keys):
                    sent.append(keys.joined(separator: "+"))
                    if keys == ["delete"] { typed = url.absoluteString }
                default: fatalError("Unexpected action")
                }
            })
            let task = Task { try await bar.visit(url) }
            let works = ["none", "completed"].contains(failure)
            do { try await task.value; precondition(works) }
            catch { precondition(!works) }
            precondition(sent == ["cmd+l", url.absoluteString] + (failure == "completed" ? ["delete"] : []) + (works ? ["return"] : []))
        }
        var events = [String]()
        let agent = Agent(mode: .dryRun, target: nil) { events.append($0) }
        agent.directOnly = true
        agent.desk.executor.performOpen = { _,_ in fatalError("Preview launched something") }
        agent.desk.aliases = ["orchard":"Safari"]
        _ = try await agent.run("On Orchard can you open a new tab?")
        let next = Agent(mode: .dryRun, target: nil) { events.append($0) }
        next.memory = agent.memory
        next.directOnly = true
        _ = try await next.run("No, I meant on the existing tab.")
        precondition(events.count == 2 && events[0].contains("Safari · New tab") && events[1].contains("Safari · Existing tab"))
        let preview = try await next.run("Open a tab here called example.org")
        precondition(preview.contains("https://example.org"))
        let before = await Board.shared.summary
        _ = try await next.run("Start a board called Release then add Research to the board")
        let after = await Board.shared.summary
        precondition(before == after)
        events.removeAll()
        do {
            _ = try await agent.run("Scroll down then open AbsentFixture then press Command N")
            fatalError("Preview missed a missing app")
        } catch is Problem {}
        precondition(agent.memory.performed.count == 1 && agent.memory.pending.count == 2)
        agent.desk.executor.resolveOpen = { _ in .app(path:"/Applications/Test.app") }
        _ = try await agent.run("continue")
        precondition(events.count == 3 && agent.memory.pending.isEmpty && events.last!.contains("cmd+n"))
        events.removeAll()
        let a = Agent(mode: .dryRun, target: nil) { events.append($0) }
        a.directOnly = true
        a.desk.executor.performOpen = { _, _ in fatalError("Preview acted") }
        _ = try await a.run("Open example.org/Case in Safari")
        let manual = try await a.run("Use this tab")
        precondition(manual.contains("Safari · Existing tab https://example.org/Case"))
        _ = try await a.run("Scroll up")
        do { _ = try await a.run("Use this tab"); fatalError("Stale browser") } catch is Problem {}
        _ = try await a.run("Open a new tab")
        precondition(a.memory.web != nil)
        let window = try await a.run("Switch to the existing Safari window")
        precondition(window.contains("existing Safari window"))
        events.removeAll()
        do {
            _ = try await a.workflow("Scroll down\nOpen AbsentFixture\nPress Command F")
            fatalError("Missing app accepted")
        } catch is Problem {}
        let b = Agent(mode: .dryRun, target: nil) { events.append($0) }
        b.memory = a.memory
        b.desk.executor.resolveOpen = { _ in .app(path:"/Applications/Test.app") }
        _ = try await b.run("Continue")
        precondition(events.count == 3 && events.first!.hasPrefix("scroll") && events.last!.contains("cmd+f"))
        precondition(b.memory.workflowTail.isEmpty && b.memory.pending.isEmpty)
        events.removeAll()
        do {
            _ = try await a.run("Open example.org in MissingAuditBrowser then press Command F")
            fatalError("Unknown browser")
        } catch is Problem {}
        do { _ = try await a.run("Use this tab"); fatalError("Unknown browser") } catch is Problem {}
        precondition(a.memory.pending.last == "press cmd+f" && events.isEmpty)
        events.removeAll()
        do {
            _ = try await a.workflow("Unknown task for the planner\nPress Command F")
            fatalError("Unknown task succeeded")
        } catch is Problem {}
        do { _ = try await a.run("Continue"); fatalError("Skipped failed step") } catch is Problem {}
        precondition(events.isEmpty)
        precondition(Web.matches(url, url))
        for other in ["http://example.org/Case","https://example.org:9443/Case","https://example.org/case","https://example.org/Case?x=1"] {
            precondition(!Web.matches(URL(string: other)!, url))
        }
        let site = URL(string: "https://example.org")!
        for (other, same) in ["https://www.example.org/home": true, "https://start.example.org/?a=1": true, "http://example.org/x": false, "https://notexample.org/": false] {
            precondition(Web.matches(URL(string: other)!, site) == same, other)
        }
        print("Tab correction, topic change, saved workflow recovery and exact destinations passed")
        print("Browser focus, address verification, preview isolation, session correction and continuation passed")
    }

    static func navigation() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = home.appendingPathComponent("Documents/annual_reports", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home.appendingPathComponent("Projects/web"), withIntermediateDirectories: true)
        let agent = Agent(mode: .background, target: nil) { _ in }
        agent.directOnly = true
        agent.desk.folders.home = home
        var opened: [String] = []
        agent.desk.executor.performOpen = { target, _ in
            guard case .folder(let path) = target else { fatalError("Expected a folder") }
            opened.append(path)
            return nil
        }
        // Freefall Finder cases 010 and 011, using an isolated home directory.
        _ = try await agent.run("Open my Projects folder")
        _ = try await agent.run("Use Go to Folder to open ~/Projects/web")
        precondition(opened == [home.path + "/Projects", home.path + "/Projects/web"])
        let chain = "Can you open my files and go to documents and go to the Annual Reports folder?"
        _ = try await agent.run(chain)
        _ = try await agent.run("Open the Annual Reports folder in Documents")
        let planned = try agent.desk.parse("@folder \"Documents/Annual Reports\"")
        _ = try await agent.desk.perform(planned)
        precondition(opened.count == 5 && opened.suffix(3).allSatisfy { $0 == folder.path })
        try fm.createDirectory(at: home.appendingPathComponent("Documents/Annual-Reports"), withIntermediateDirectories: true)
        do {
            _ = try await agent.run(chain)
            fatalError("Ambiguous match")
        } catch let error as Problem { precondition(error.message.contains("Several folders")) }
        do {
            _ = try await agent.run("Open my files then go to Documents then go to the Missing folder")
            fatalError("Missing folder")
        } catch let error as Problem { precondition(error.message.contains("No folder")) }
        precondition(opened.count == 5)
        print("Finder cases 010/011, nested folders, model action, ambiguity and missing destination passed")
    }

    // An installed app, a site installed as an app, the site itself, or a search, in that order.
    static func places() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tern-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        func app(_ name: String, _ info: [String: Any]) throws -> URL {
            let url = folder.appendingPathComponent("\(name).app")
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
            return url
        }
        let apps = [try app("Calendar", [:]), try app("Lantern", ["CrAppModeShortcutURL": "https://www.lantern.example.org/?from=app"]),
                    try app("Harbor", ["Manifest": ["start_url": "https://harbor.example.org/"]])]
        var asked = [String]()
        let agent = Agent(mode: .dryRun, target: nil) { _ in }
        agent.desk.aliases = ["lantern": "Calendar"]
        agent.model.applications = { apps }
        agent.model.site = { asked.append($0); return $0 == "orchard" ? URL(string: "https://orchard.example.org") : nil }
        for (said, wanted) in ["Open calendar.": #"open "Calendar""#, "open my calender": #"open "Calendar""#,
                               "open lantern": #"open "Calendar""#, "open harbor": #"open "Harbor""#, "go to lantern.example.org": #"open "Lantern""#, "open harbor.example.org": #"open "Harbor""#,
                               "open the lantern website": #"open "https://lantern.example.org""#, "open lantern.example.org website": #"open "https://lantern.example.org""#,
                               "No, I want you to come back to harbor.": #"open "Harbor""#, "open kallendur": #"open "Calendar""#,
                               "open example.org": #"open "https://example.org""#, "open orchard website": #"open "https://orchard.example.org""#,
                               "open zorbly website": #"@web find ["","zorbly"]"#] {
            let found = try await agent.destination(said, Blood.plan(said))
            precondition(found == wanted, "\(said) → \(found ?? "nothing")")
        }
        for said in ["open orchard", "open calendar and write hello", "open lantern.example.org/docs", "open that site", "go to sleep"] {
            let found = try await agent.destination(said, Blood.plan(said))
            precondition(found == nil, "\(said) → \(found!)")
        }
        precondition(asked.sorted() == ["orchard", "zorbly"])
        // A bare name that is nothing on this Mac is a known site, or else a search.
        for (name, wanted) in ["orchard": "open \"https://orchard.example.org\"", "zorbly": "@web find [\"\",\"zorbly\"]"] {
            let plan = try await Planner.author("open \(name)", Scene(front: "Finder"), unknown: name, model: agent.model) { _ in }
            precondition(plan == .run(wanted) || (name == "zorbly" && plan == .stuck), "\(name) → \(plan)")
        }
        // A name given again corrects the last one.
        agent.memory.web = WebIntent(browser: "Lantern", url: URL(string: "https://sorva.example.org"))
        for (said, wanted) in ["Z-O-R-V-A.in": "@web current [\"Lantern\",\"zorva.in\"]", "No, it's zorva.in": "@web current [\"Lantern\",\"zorva.in\"]", "harbor.example.org": "open \"Harbor\"", "Scroll down": nil, "Okay": nil] {
            let fixed = try agent.amended(said)
            precondition(fixed == wanted, "\(said) → \(fixed ?? "nothing")")
        }
        precondition(agent.learned == "zorva.in")
        let window = CGRect(x: 0, y: 0, width: 900, height: 600)
        precondition(Agent.place(CGRect(x: 800, y: 20, width: 60, height: 20), in: window) == "at the top right"
            && Agent.place(CGRect(x: 420, y: 290, width: 60, height: 20), in: window) == "in the middle")
        print("Apps, web apps, sites and searches are told apart")
    }

    static func automatic() async throws {
        var events = [String]()
        let agent = Agent(mode: .dryRun, target: nil) { events.append($0) }
        guard agent.canPlan else { print("Model unavailable, skipped automatic recovery"); return }
        let installed = URL(fileURLWithPath: "/Applications/Comet.app")
        agent.desk.aliases = [:]
        agent.desk.executor.resolveOpen = { name in name == "Comet" ? .app(path: installed.path) : nil }
        agent.desk.executor.performOpen = { _,_ in fatalError("Preview had an effect") }
        agent.model.applications = { [installed] }
        var modelCalls = 0
        var plans = 0
        agent.model.choose = { _, _, names in
            if names.last == "inspect" { plans += 1; return names[0] }
            modelCalls += 1
            precondition(names.contains("Comet"))
            return "Comet"
        }
        _ = try await agent.run("Open Comet")
        _ = try await agent.run("Type No, I said open comet the browser.")
        precondition(plans == 0 && modelCalls == 0 && events.last!.contains("type \"No, I said open comet the browser.\""))
        events.removeAll()
        _ = try await agent.workflow("Scroll down then open comment then press Command N\nPress Command F")
        precondition(modelCalls == 1 && events.filter { $0.hasPrefix("scroll ") }.count == 1)
        precondition(events.filter { $0.hasPrefix("press ") }.count == 2 && agent.memory.pending.isEmpty)
        do { _ = try await agent.run("open comment", raw: true); fatalError("Raw changed") } catch is Problem {}
        precondition(modelCalls == 1)
        let controlled = Agent(mode: .background,target:nil) { _ in }
        controlled.desk.aliases = [:]
        controlled.desk.executor.resolveOpen = agent.desk.executor.resolveOpen
        controlled.model = agent.model
        var attempts = 0
        controlled.desk.executor.performOpen = { _,_ in attempts += 1; return "open_timeout" }
        do { _ = try await controlled.run("Open Comet"); fatalError("timeout") }
        catch let e as Problem { precondition(e.message == "open_timeout") }
        precondition(attempts == 1 && modelCalls == 1)
        controlled.model.choose = { _, _, options in
            if options.last == "inspect" { return options[0] }
            withUnsafeCurrentTask { $0?.cancel() }
            return "Comet"
        }
        let task = Task { try await controlled.run("Open comment") }
        do { _ = try await task.value; fatalError("Ignored cancellation") } catch is CancellationError {}
        precondition(attempts == 1)
        print("Automatic recovery preserved previous actions and pending steps. Raw, literal, cancellation and timeout passed")
    }

    static func launches() async throws {
        let preview = Agent(mode: .dryRun, target: nil) { _ in }
        preview.directOnly = true
        preview.desk.aliases = ["paper plane": "Telegram"]
        preview.desk.executor.resolveOpen = { _ in nil }
        preview.desk.executor.performOpen = { _, _ in fatalError("Preview launched an app") }
        do {
            _ = try await preview.run("Could you open the paper plane?")
            fatalError("Opened an app that isn’t installed")
        } catch let error as Problem { precondition(error.message.contains("Telegram")) }
        let raw = try preview.desk.parse("open paper plane", correctNames: false)
        guard case .open("paper plane") = raw else { fatalError("Changed a raw target") }
        let typed = try preview.desk.parse(Blood.plan("Type Open paper plane."))
        guard case .type("Open paper plane.") = typed else { fatalError("Changed dictation") }
        let agent = Agent(mode: .background, target: nil) { _ in }
        agent.directOnly = true
        agent.desk.aliases = preview.desk.aliases
        var launched: [OpenTarget] = []
        let native = OpenTarget.app(path: "/Applications/Test-Telegram.app")
        agent.desk.executor.resolveOpen = { name in name == "Telegram" ? native : nil }
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return nil }
        _ = try await agent.run("Open the paper plane")
        precondition(launched == [native])
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return "open_timeout" }
        do {
            _ = try await agent.run("Open Telegram")
            fatalError("Missed timeout")
        } catch let error as Problem { precondition(error.message == "open_timeout") }
        precondition(launched == [native, native])
        agent.desk.executor.resolveOpen = { _ in nil }
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return nil }
        // A missing app has no website built in. The planner finds one, or asks.
        do {
            _ = try await agent.run("Open the paper plane then stop")
            fatalError("Assumed a website")
        } catch let error as Problem { precondition(error.message.contains("Telegram")) }
        try await places()
        precondition(launched.count == 2)
    }
}
