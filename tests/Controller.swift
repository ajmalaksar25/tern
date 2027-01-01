// Compiled in App.swift to exercise the same panel and callbacks.
// Inject final transcripts without opening the microphone.
@main struct ControllerChecks {
    static let suite: String = {
        let name = "local.tern.controller-test"
        UserDefaults.standard.removePersistentDomain(forName: name)
        return name
    }()
    @MainActor static func main() async throws { try await MenuController.checkInput() }
}

extension MenuController {
    static func checkInput() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        defer { UserDefaults.standard.removePersistentDomain(forName: ControllerChecks.suite) }
        let defaults = UserDefaults(suiteName: ControllerChecks.suite)!
        defaults.set(true, forKey: "keepHistory")
        if CommandLine.arguments.contains("conversation") { try await conversation(defaults); return }
        let menu = MenuController()
        menu.liveMenu = NSMenuItem()
        menu.library.mode = .dryRun
        menu.library.directOnly = true
        func typed(_ text: String) async {
            menu.typeCommand()
            menu.input.stringValue = text
            menu.submit()
            _ = await menu.worker?.value
        }
        func history() throws -> [CommandLibrary.Entry] {
            try JSONDecoder().decode([CommandLibrary.Entry].self, from: defaults.data(forKey: "history")!)
        }
        await typed("Run workflow missing")
        await typed("stop")
        menu.typeCommand()
        menu.input.stringValue = "Open Calculator"
        menu.submit()
        menu.pauseInput(.keyboard)
        _ = await menu.retiring?.value
        let records = try history()
        precondition(records.map(\.outcome) == ["Stopped", "Stopped", "Failed"])
        precondition(records.first?.interruption == .keyboard && records.allSatisfy { $0.source == .typed })
        print("Early failure, typed stop and physical input each recorded once")
        await typed("Open example.org/Case in Safari")
        await typed("Use this tab")
        precondition(menu.lastOutput.contains("Safari · Existing tab https://example.org/Case"), menu.lastOutput)
        menu.pauseInput()
        menu.spoken("No, I meant on the existing tab.")
        _ = await menu.worker?.value
        precondition(menu.lastOutput.contains("Safari · Existing tab https://example.org/Case"))
        menu.live = true
        menu.spoken("Open example.org/Second in Safari")
        _ = await menu.worker?.value
        menu.toggleLive()
        await typed("Use this tab")
        precondition(menu.lastOutput.contains("Safari · Existing tab https://example.org/Second"))
        print("Typed → typed, typed → final speech and Live → typed retained Safari and the correct URL")
        menu.stop()
        await typed("Use this tab")
        precondition(menu.lastOutput.contains("Which browser"))
        print("Explicit Stop cleared the destination")
        menu.spoken("When I say one set, I mean WhatsApp")
        precondition(menu.library.vocabulary.apply("Open one set") == "Open WhatsApp")
        await typed("Type one set")
        precondition(menu.lastOutput.contains("type \"one set\""))
        print("Spoken correction persisted and typed literals stayed intact")
        menu.stop()
        await typed("Open Safari")
        precondition(menu.memory.browser == "Safari")
        await typed("Scroll down")
        menu.spoken("Now, can you open a new tab here, please?")
        _ = await menu.worker?.value
        precondition(menu.lastOutput.contains("Safari · New tab"), menu.lastOutput)
        await typed("Open Calculator")
        precondition(menu.memory.browser == nil)
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.perplexity.comet") != nil {
            defaults.set(["comment": "Comet"], forKey: AppNames.preference)
            let live = MenuController()
            live.liveMenu = NSMenuItem()
            live.library.mode = .dryRun
            live.library.directOnly = true
            live.live = true
            live.spoken("Can you open comment?")
            _ = await live.worker?.value
            precondition(live.memory.browser == "Comet", live.lastOutput)
            live.spoken("Alright, now here open a new tab.")
            _ = await live.worker?.value
            precondition(live.lastOutput.contains("Comet · New tab"), live.lastOutput)
            print("Live alias → conversational follow-up:", live.lastOutput)
            live.stop()
            precondition(live.memory.browser == nil)
            defaults.removeObject(forKey: AppNames.preference)
        }
        try await conversation(defaults)
        // Send, delete and pay wait for an answer. Reaching for it must not cancel the task.
        menu.hud.answer = { menu.answer($0) }
        menu.tap.onDecision = { _, _ in menu.pauseInput(.pointer) }
        func question(_ act: () -> Void) async -> (yes: Bool, kept: Bool) {
            menu.stop()
            let id = UUID()
            menu.turn = id
            menu.worker = Task.detached { try? await Task.sleep(for: .seconds(20)); return SessionMemory() }
            menu.tap.agentBusy = { menu.worker != nil && menu.asking == nil }
            async let reply = menu.ask(id, "send", "See you\nat eight", "Mail")
            while menu.asking == nil { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(menu.hud.phase == .confirm && menu.hud.title == "Send this in Mail?" && menu.hud.detail == "See you at eight")
            for x in stride(from: 0.0, to: 400, by: 40) {
                menu.tap.handle(ObservedInput(kind: .mouseMove, keyCode: nil, userData: 0, time: x / 400, x: x, y: x, flags: nil))
            }
            act()
            return (await reply, menu.worker != nil)
        }
        for (name, act, yes, kept) in [
            ("button", { menu.hud.answer?(true) }, true, true), ("cancel button", { menu.hud.answer?(false) }, false, true),
            ("spoken yes", { menu.spoken("Yes, send it.") }, true, true), ("spoken okay", { menu.spoken("Okay.") }, true, true),
            ("spoken no", { menu.spoken("No.") }, false, true),
            ("escape", { menu.answer(false) }, false, true), ("yes, then escape", { menu.answer(true); menu.answer(false) }, false, false),
            ("a new request", { menu.spoken("Open Calculator") }, false, true), ("closing", { menu.pauseInput(.quit) }, false, false),
        ] as [(String, () -> Void, Bool, Bool)] {
            let got = await question(act)
            precondition(got.yes == yes && got.kept == kept && menu.asking == nil, "\(name): \(got)")
        }
        menu.stop()
        // While macOS asks about an app, reaching for its window is not taking over, and only Show, Stop or a new request do anything.
        let box = Access.box
        defer { Access.box = box }
        for (name, act, goes) in [("nothing", {}, true), ("show", { menu.hud.answer?(true) }, true), ("room noise", { menu.spoken("Yes.") }, true),
                                  ("cancel", { menu.hud.answer?(false) }, false), ("a new request", { menu.spoken("Open Calculator") }, false)] as [(String, () -> Void, Bool)] {
            menu.stop()
            var looked = 0
            Access.box = { looked += 1; return nil }
            let id = UUID()
            menu.turn = id
            menu.worker = Task.detached { try? await Task.sleep(for: .seconds(20)); return SessionMemory() }
            await menu.access(id, "Notes", "Write a note")
            precondition(menu.hud.phase == .confirm && menu.hud.title == "macOS is asking about Notes" && menu.hud.verb == "Show")
            for x in stride(from: 0.0, to: 400, by: 40) {
                menu.tap.handle(ObservedInput(kind: .mouseMove, keyCode: nil, userData: 0, time: x / 400, x: x, y: x, flags: nil))
            }
            act()
            precondition((menu.turn == id) == goes && (looked > 0) == ["show", "room noise"].contains(name), name)
            await menu.access(id, nil, "Write a note")
            precondition(menu.asking == nil && (!goes || menu.hud.phase == .working && menu.hud.title == "Write a note"), name)
        }
        menu.stop()
        print("A question from macOS pauses the task until the user has answered it")
        print("A send waits for a yes by button, key or voice, and nothing else counts as one")
        if ProcessInfo.processInfo.environment["WITH_MODEL"] == "1" {
            menu.stop()
            menu.library.directOnly = false
            func replay(_ text: String) async -> String {
                menu.spoken(text)
                _ = await menu.worker?.value
                print("Transcript:", text, menu.lastOutput)
                return menu.lastOutput
            }
            // A request with several parts used to end at the first launch.
            for (task, parts) in [("Open safari and a new tab for example.org", ["Would open Safari", "New tab https://example.org"]),
                                  ("Open a new document in TextEdit", ["Would open TextEdit", "press cmd+n"]),
                                  ("Can you open the calendar and explain the day", ["Would open Calendar", "Would "])] {
                let trace = await replay(task)
                precondition(parts.allSatisfy { trace.localizedCaseInsensitiveContains($0) }, "Dropped part of \(task): \(trace)")
                menu.stop()
            }
            print("Every part of a compound request reached the plan")
            let spelled = await replay("Open Safari, go to a new tab and open noise.org spelled S-A-M-P-L-E.org.")
            precondition(spelled.contains("Safari · New tab https://sample.org") && !spelled.contains("https://noise.org"), spelled)
            menu.stop()
            // A fixed name could be on screen, for instance in an editor showing this file.
            let absent = "Q" + String((0..<9).map { _ in "bdfgklmprtvz".randomElement()! })
            let missing = await replay("Open \(absent)")
            precondition(missing.contains("search?q=\(absent)"), missing)
            menu.stop()
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.perplexity.comet") != nil {
                let fresh = await replay("No, I said open comet the browser.")
                precondition(fresh.contains("Would open Comet") && !fresh.contains("Mac model"), fresh)
                menu.stop()
                for phrase in ["Open comment.", "Open comment.", "No, I said open comet the browser."] {
                    let trace = await replay(phrase)
                    precondition(trace.contains("Would open Comet"), trace)
                }
                let next = await replay("Open a new tab")
                precondition(next.contains("Comet · New tab"))
            }
            // Talk in the room doesn't stop the work.
            menu.live = true
            menu.spoken("Open Calculator")
            let task = menu.turn
            menu.spoken("I think he closed it yesterday")
            precondition(menu.turn == task)
            while menu.worker != nil || menu.checking != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(menu.turn == task && menu.lastOutput.contains("Would open Calculator"), menu.lastOutput)
            menu.live = false
            let literal = await replay("Type Open comment.")
            precondition(literal.contains("type \"Open comment.\"") && !literal.contains("Mac model"))
        }
        menu.stop()
    }

    // A hands-free session as people really talk: remarks, second thoughts, names misheard and names spelled out.
    private static func conversation(_ defaults: UserDefaults) async throws {
        let menu = MenuController()
        menu.liveMenu = NSMenuItem()
        menu.library.mode = .dryRun
        menu.library.directOnly = true
        menu.names = Names(terms: ["zorvaj": "zorvaj.in"])
        menu.live = true
        func settled() async { while menu.worker != nil || menu.checking != nil { try? await Task.sleep(for: .milliseconds(5)) } }
        func count() throws -> Int { try defaults.data(forKey: "history").map { try JSONDecoder().decode([CommandLibrary.Entry].self, from: $0).count } ?? 0 }
        for line in try String(contentsOfFile: "tests/sessions/hands-free.tsv", encoding: .utf8).components(separatedBy: "\n") where !line.hasPrefix("#") && !line.isEmpty {
            let fields = line.components(separatedBy: "\t"), said = fields[0], wanted = fields[2]
            menu.lastOutput = ""
            let before = try count()
            menu.spoken(said)
            await settled()
            precondition(wanted.isEmpty ? menu.lastOutput.isEmpty : wanted.components(separatedBy: " … ").allSatisfy(menu.lastOutput.contains), "\(said) → \(menu.lastOutput)")
            let kept = try count() - before
            precondition(kept == (wanted.isEmpty ? 0 : 1) && menu.live, said)
        }
        // An address that was spelled out is known from then on.
        precondition(menu.knownNames()().sites.contains("keldra.in"))
        // A breath after saying where.
        menu.lastOutput = ""
        menu.spoken("And then in Safari.")
        precondition(menu.worker == nil && menu.lastOutput.isEmpty)
        menu.spoken("Open a new tab.")
        await settled()
        precondition(menu.lastOutput.contains("Safari · New tab"), menu.lastOutput)
        // Said while something is running.
        menu.spoken("Open Calculator")
        let task = menu.turn
        menu.spoken("Okay, cool.")
        menu.spoken("And then open TextEdit")
        precondition(menu.turn == task && menu.waiting.count == 1 && menu.hud.phase == .working)
        await settled()
        precondition(menu.lastOutput.contains("Would open TextEdit") && menu.waiting.isEmpty, menu.lastOutput)
        menu.spoken("Open Calculator")
        menu.spoken("And then open TextEdit")
        menu.spoken("Wait, wait.")
        precondition(menu.worker == nil && menu.live)
        menu.lastOutput = ""
        menu.spoken("Continue")
        await settled()
        precondition(menu.lastOutput.contains("Would open TextEdit") && menu.knownNames()().spoken.isEmpty == false, menu.lastOutput)
        // The mouse and keys stop a task that has begun to act, and live mode goes on.
        func input(_ kind: ObservedInput.Kind, flags: UInt64? = nil) { menu.tookOver(.interrupt, ObservedInput(kind: kind, keyCode: nil, userData: 0, time: 0, x: 0, y: 0, flags: flags)) }
        menu.spoken("Open Calculator")
        input(.mouseMove); input(.scroll); input(.flagsChanged, flags: 1)
        precondition(menu.worker != nil)
        menu.acted = true
        input(.mouseMove)
        precondition(menu.worker == nil && menu.live)
        menu.spoken("Open AbsentFixture")
        await settled()
        precondition(menu.hud.phase == .failure && menu.previous == "Open AbsentFixture")
        menu.stop()
        print("A hands-free session keeps its place through remarks, corrections, queued requests and takeovers")
    }
}
