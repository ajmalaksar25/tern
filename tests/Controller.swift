// Compiled in App.swift to exercise the same panel and callbacks.
// Inject final transcripts without opening the microphone.
@main struct ControllerChecks {
    static let suite = "local.tern.controller.\(UUID())"
    @MainActor static func main() async throws { try await MenuController.checkInput() }
}

extension MenuController {
    static func checkInput() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        defer { UserDefaults.standard.removePersistentDomain(forName: ControllerChecks.suite) }
        let defaults = UserDefaults(suiteName: ControllerChecks.suite)!
        defaults.set(true, forKey: "keepHistory")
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
            precondition(spelled.contains("Mac model · plan") && spelled.contains("Safari · New tab https://sample.org") && !spelled.contains("https://noise.org"), spelled)
            menu.stop()
            // A fixed name could be on screen, for instance in an editor showing this file.
            let absent = "Q" + String((0..<9).map { _ in "bdfgklmprtvz".randomElement()! })
            let missing = await replay("Open \(absent)")
            precondition(missing.contains("Which installed app"), missing)
            menu.stop()
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.perplexity.comet") != nil {
                let fresh = await replay("No, I said open comet the browser.")
                precondition(fresh.contains("Mac model · plan · ") && fresh.contains("Would open Comet"), fresh)
                menu.stop()
                for phrase in ["Open comment.", "Open comment.", "No, I said open comet the browser."] {
                    let trace = await replay(phrase)
                    precondition(trace.contains("Mac model · ") && trace.contains("Would open Comet"), trace)
                }
                let next = await replay("Open a new tab")
                precondition(next.contains("Comet · New tab"))
            }
            let literal = await replay("Type Open comment.")
            precondition(literal.contains("type \"Open comment.\"") && !literal.contains("Mac model"))
        }
        menu.stop()
    }
}
