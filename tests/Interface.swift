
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

    // Compare the title area across states within the same run, independent of OS font rendering.
    static func historyTitle(_ name: String) throws -> Data {
        let file = URL(fileURLWithPath: "build/\(name).png")
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: file))!
        let area = CGRect(x: 20, y: 78, width: 130, height: 36)
        let title = bitmap.cgImage!.cropping(to: area)!
        return NSBitmapImageRep(cgImage: title).representation(using: .png, properties: [:])!
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        let suite = "local.tern.interface-test"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = CommandLibrary(defaults: defaults)
        NSApp.mainMenu = NSMenu() // A regular app can start with an existing menu.
        library.installMenu()
        let items = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
        precondition(items.contains { $0.keyEquivalent == "q" && $0.action == #selector(NSApplication.terminate(_:)) })
        precondition(items.contains { $0.keyEquivalent == "w" && $0.action == #selector(NSWindow.performClose(_:)) })
        precondition(Set(["1", "2", "3", ",", "f", "k"]).isSubset(of: Set(items.map(\.keyEquivalent))))
        precondition(OnboardingPermission.needed.map { $0.info.pane } == ["Microphone", "Accessibility", "ScreenCapture"])
        precondition(library.learn("When I say one set, I mean WhatsApp.") != nil)
        precondition(CommandLibrary(defaults: defaults).vocabulary.apply("Open one set") == "Open WhatsApp")
        precondition(library.learn("Type when I say X I mean Y") == nil)
        let view = LibraryView(library: library)
        try render(view, "Empty", 760, 500)
        try render(view, "Dark", 760, 500, dark: true)
        var mode: InputMode?
        library.onMode = { mode = $0 }
        library.mode = .dryRun
        precondition(mode == .dryRun && library.modeTitle == "Preview actions")
        try render(view, "Compact", 660, 400, dark: true)
        library.section = "History"
        let task = "Open Calculator\nPress Command N"
        library.begin(task, source: .library, workflow: true)
        library.complete("Completed")
        precondition(CommandLibrary(defaults: defaults).history.isEmpty)
        library.keepHistory = true
        precondition(CommandLibrary(defaults: defaults).history.first?.text == task)
        library.keepHistory = false
        precondition(defaults.data(forKey: "history") == nil)
        library.begin("Scroll down", source: .voice, workflow: false)
        library.complete("Previewed")
        library.heardName = "The Paper Plane"
        library.intendedName = "Telegram"
        library.saveCorrection()
        precondition(AppNames.load(defaults)["paper plane"] == "Telegram")
        library.aliases["paper plane"] = nil
        precondition(AppNames.load(defaults).isEmpty)
        library.keepHistory = true
        library.search = "old search"
        library.begin("Open UnknownApp", source: .typed, workflow: false)
        precondition(library.search.isEmpty && library.running?.source == .typed)
        library.complete("Failed", failure: "Couldn’t find UnknownApp")
        precondition(library.complete("Stopped") == nil && library.history.count == 3)
        precondition(library.history.first?.failure != nil)
        let loaded = CommandLibrary(defaults: defaults).history
        precondition(loaded.first?.failure == nil && loaded.first?.source == .typed)
        precondition(loaded[1].source == .voice && loaded[2].source == .library)
        library.begin("Run workflow Calculate", source: .typed, workflow: false)
        library.resolve(task, workflow: true)
        library.complete("Stopped", interruption: .pointer)
        let expanded = CommandLibrary(defaults: defaults).history.first!
        precondition(expanded.displayText == "Run workflow Calculate" && expanded.text == task && expanded.workflow == true)
        precondition(expanded.subtitle == "Typed · Stopped · Pointer moved")
        var legacy = try JSONSerialization.jsonObject(with: defaults.data(forKey: "history")!) as! [[String: Any]]
        legacy[0]["interruption"] = nil
        legacy[0]["submitted"] = nil
        legacy[0]["source"] = nil
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "history")
        let reloaded = CommandLibrary(defaults: defaults).history
        precondition(reloaded.count == 4 && reloaded[0].source == nil && reloaded[0].displayText == task)
        library.keepHistory = false
        try render(view, "History", 660, 400)
        try render(view, "HistoryDark", 760, 500, dark: true)
        library.historyFilter = "Voice"
        try render(view, "HistoryVoice", 760, 500, dark: true)
        library.search = "no such command"
        try render(view, "HistoryNoMatch", 660, 400)
        library.search = ""
        library.history.removeAll { $0.source == .voice }
        library.history[0].source = nil
        try render(view, "HistoryNoVoice", 760, 500, dark: true)
        library.history = []
        try render(view, "HistoryEmpty", 660, 400)
        for (filled, empty) in [("HistoryVoice", "HistoryNoVoice"), ("History", "HistoryNoMatch"), ("History", "HistoryEmpty")] {
            let before = try historyTitle(filled)
            let after = try historyTitle(empty)
            precondition(before == after, "History toolbar moved in \(empty)")
        }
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
        let check = Access.check
        for (name, everywhere) in [("Permissions", true), ("PermissionsSome", false)] {
            Access.check = { _, _ in everywhere }
            precondition(OnboardingPermission.accessibility.partly == (!everywhere && AXPermission.trusted))
            try render(view, name, 660, 400, dark: true)
            try render(view, name + "Light", 760, 500)
            try render(SetupSteps(permission: .accessibility), name + "Steps", 320, 330, dark: everywhere)
        }
        Access.check = check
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
        for (name, live, title, detail, verb) in [("Ask-Send", false, "Send this in Microsoft Teams?", "I’ll be there at eight, and I’m bringing the printed copies", "Send"),
                                                  ("Ask-Delete", true, "Delete this in Finder?", "Move to Trash", "Delete")] {
            hud.phase = .confirm
            hud.live = live
            (hud.title, hud.detail, hud.verb, hud.keys) = (title, detail, verb, "⌃⌥↩")
            try render(VoiceStrip(hud: hud), name, Int(TernDesign.askWidth), 48)
        }
        print("History, workflow, shortcut and rendering checks passed")
    }
}
