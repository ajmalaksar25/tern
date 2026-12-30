
@main struct InterfaceTest {
    @MainActor static func render<V: View>(_ content: V, _ name: String, _ width: Int, _ height: Int, dark: Bool = false) throws {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        view.appearance = appearance
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: image) }
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/\(name).png"))
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        let suite = "local.slipstream.test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = CommandLibrary(defaults: defaults)
        library.installMenu()
        let items = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
        precondition(items.contains { $0.keyEquivalent == "q" && $0.action == #selector(NSApplication.terminate(_:)) })
        precondition(items.contains { $0.keyEquivalent == "w" && $0.action == #selector(NSWindow.performClose(_:)) })
        precondition(Set(OnboardingPermission.allCases.map { $0.info.pane }) ==
                     ["Accessibility", "ScreenCapture", "Microphone", "ListenEvent"])
        precondition(library.learn("When I say one set, I mean WhatsApp.") != nil)
        precondition(CommandLibrary(defaults: defaults).vocabulary.apply("Open one set") == "Open WhatsApp")
        precondition(library.learn("Type when I say X I mean Y") == nil)
        let view = LibraryView(library: library)
        try render(view, "Empty", 760, 500)
        var mode: InputMode?
        library.onMode = { mode = $0 }
        library.mode = .dryRun
        precondition(mode == .dryRun && library.modeTitle == "Preview actions")
        try render(view, "Compact", 660, 400, dark: true)
        library.section = "History"
        let task = "Open Calculator\nPress Command N"
        library.record(task, outcome: "Completed", workflow: true)
        precondition(CommandLibrary(defaults: defaults).history.isEmpty)
        library.keepHistory = true
        precondition(CommandLibrary(defaults: defaults).history.first?.text == task)
        library.keepHistory = false
        precondition(defaults.data(forKey: "history") == nil)
        library.record("Scroll down", outcome: "Previewed", workflow: false)
        library.heardName = "The Paper Plane"
        library.intendedName = "Telegram"
        library.saveCorrection()
        precondition(AppNames.load(defaults)["paper plane"] == "Telegram")
        library.aliases["paper plane"] = nil
        precondition(AppNames.load(defaults).isEmpty)
        library.keepHistory = true
        library.record("Open UnknownApp", outcome: "Failed", workflow: false, failure: "Couldn’t find UnknownApp")
        precondition(library.history.first?.failure != nil)
        precondition(CommandLibrary(defaults: defaults).history.first?.failure == nil)
        library.keepHistory = false
        try render(view, "History", 660, 400)
        library.addWorkflow(steps: task)
        library.workflows[0].name = "Calculate"
        precondition(CommandLibrary(defaults: defaults).workflow(named: "calculate") == task)
        var ran = false
        library.onRun = { ran = $1 && $0 == task }
        library.run(task, workflow: true)
        precondition(ran)
        try render(view, "Workflows", 660, 400, dark: true)
        library.section = "Settings"
        library.shortcutIndex = 1
        precondition(CommandLibrary(defaults: defaults).modifiers == "⌘⌥")
        try render(view, "Settings", 760, 500)
        library.section = "Permissions"
        try render(view, "Permissions", 660, 400, dark: true)
        try render(view, "PermissionsLight", 760, 500)
        try testVocabulary()
        library.section = "Dictionary"
        library.phrase = "sky right"
        library.spelling = "SkyWrite"
        library.saveWord()
        precondition(CommandLibrary(defaults: defaults).vocabulary.apply("Launch sky right") == "Launch SkyWrite")
        try render(view, "Dictionary", 660, 400)
        let hud = VoiceHUD()
        try render(VoiceStrip(hud: hud), "Idle", Int(TernDesign.idleStrip.width), Int(TernDesign.idleStrip.height))
        hud.phase = .listening
        hud.live = true
        hud.title = "Open Calculator, then press Command N"
        hud.levels = [0.1, 0.5, 0.4, 0.9, 0.5, 0.7, 0.4, 0.3, 0.4, 0.8, 0.4, 0.2, 0.1]
        try render(VoiceStrip(hud: hud), "Listening", 408, 48)
        print("History, workflow, shortcut and rendering checks passed")
    }
}
