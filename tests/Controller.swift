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
    }
}
