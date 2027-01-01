import AppKit
import FreefallClient
import FreefallCore
import FoundationModels
import AVFoundation
import Carbon

@main struct Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let app = NSApplication.shared
        app.setActivationPolicy(args.isEmpty ? .regular : .accessory)
        if args.isEmpty {
            let menu = MenuController()
            app.delegate = menu
            withExtendedLifetime(menu) { app.run() }
            return
        }
        Task.detached {
            do {
                try await cli(args)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.plain)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func cli(_ args: [String]) async throws {
        var a = args
        if a.first == "doctor" {
            print("Control \(Access.everywhere ? "every app" : AXPermission.trusted ? "some apps" : "off"), screen \(CGPreflightScreenCaptureAccess()), microphone \(MicStreamer.permission.rawValue), planner \(SystemLanguageModel.default.availability)")
            return
        }
        if a.first == "bench" {
            let cases = ["open Calculator", "press command l", "scroll down", "new tab", "type Hello World", "double click", "zoom out", "undo"]
            var count = 0
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<10000 {
                for s in cases { if try !Blood.plan(s).isEmpty { count += 1 } }
            }
            print("\(count) routes in \(CFAbsoluteTimeGetCurrent() - start)s")
            return
        }
        if a.first == "transcribe", a.count == 2 { print(try Speech.transcribe(a[1])); return }
        if a.first == "route" { print(try Blood.plan(a.dropFirst().joined(separator:" "))); return }
        guard let name = a.first, let mode = InputMode(rawValue: name) else {
            throw Problem("Use dry-run, drive, background --app NAME, guide, route, transcribe, doctor or bench")
        }
        a.removeFirst()
        // Only right after the mode, so the words of a request can never say yes.
        let yes = a.first == "--yes"
        if yes { a.removeFirst() }
        var target: String?
        if a.first == "--app", a.count >= 2 { target = a[1]; a.removeFirst(2) }
        let planner = a.first == "--planner"
        let raw = a.first == "--lines"
        let workflow = a.first == "--workflow"
        if planner || raw || workflow { a.removeFirst() }
        let text: String
        if a.first == "--audio", a.count == 2 { text = Vocabulary(Vocabulary.load()).apply(try Speech.transcribe(a[1])); print("Heard: \(text)") }
        else { text = a.joined(separator: " ") }
        let agent = Agent(mode: mode, target: target) { print($0) }
        if yes { agent.desk.confirm = { _, _, _ in true } }
        if workflow { _ = try await agent.workflow(text) }
        else { _ = try await agent.run(text, forcePlanner: planner, raw: raw) }
        if mode == .guide { try await Task.sleep(for: .seconds(5)) }
    }
}

@MainActor final class MenuController: NSObject, NSApplicationDelegate {
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let status = NSMenuItem()
    private let input = NSTextField()
    private let tap = UserInputTap(clock: SessionClock())
    private let library = CommandLibrary()
    private let hud = VoiceHUD()
    private var shortcuts: [EventHotKeyRef] = []
    private var listeningID = UUID()
    private var live = false
    private var memory = SessionMemory()
    private var lastWorkflow = false
    private var lastOutput = "No results yet"
    private var prior: NSRunningApplication?
    private var liveMenu: NSMenuItem!
    private var typeMenu: NSMenuItem!
    private let menuMark: NSImage? = {
        guard let image = TernMark.image?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 19, height: 19)
        image.isTemplate = true
        return image
    }()
    private var pillMenu: NSMenuItem!
    private lazy var panel: NSPanel = {
        let p = VoicePanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 64),
                        styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Tern"
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        input.frame = NSRect(x: 20, y: 17, width: 376, height: 27)
        input.placeholderString = "Type a command…"
        input.isBezeled = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.setAccessibilityLabel("Command")
        input.font = .systemFont(ofSize: 16)
        input.target = self
        input.action = #selector(submit)
        p.contentView?.addSubview(input)
        let send = NSButton(image: NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "Run command")!,
                            target: self, action: #selector(submit))
        send.frame = NSRect(x: 405, y: 12, width: 40, height: 40)
        send.isBordered = false
        send.symbolConfiguration = .init(pointSize: 27, weight: .medium)
        send.contentTintColor = .systemTeal
        send.toolTip = "Submit (Return)"
        p.contentView?.addSubview(send)
        p.center()
        OwnWindows.setKind(p.windowNumber, "command box")
        return p
    }()
    private var mic: Microphone?
    private var recording: Recording?
    private var recordings = CommandLibrary.recordings
    private var mode: InputMode { library.mode }
    private var worker: Task<SessionMemory, Never>?
    private var retiring: Task<SessionMemory, Never>?
    private var previous = ""
    private var doing = ""              // what the HUD says about the task that is running
    private var opening: (text: String, at: Date)? // a turn that only said where
    private var cut = false             // whether the last task was stopped halfway
    private var begun = false           // whether that task got as far as its own plan
    private var acted = false           // whether that task has touched anything yet
    private var waiting: [String] = []  // said with "and then" while a task was running
    private var heard: [String] = []    // said while the model decides about the turn before
    private var checking: Task<Void, Never>?
    private var names = Names()
    private var turn = UUID()
    private var held = false
    private var monitoring = false
    private var pointer: Any?
    private var escape: Timer?
    // A send, delete or payment waiting for a yes or no.
    // macOS asking about an app waits in its own window, so there yes only brings that window forward.
    private struct Question { let title, detail, verb: String; var reply: CheckedContinuation<Bool, Never>?; var access = false }
    private var asking: Question?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Create the status item only after AppKit has finished launching.
        // The title stays visible even when an SVG cannot be decoded.
        item.autosaveName = "Tern"
        item.isVisible = true
        item.button?.imagePosition = .imageLeading
        item.button?.font = NSFont.menuBarFont(ofSize: 0)
        item.button?.setAccessibilityLabel("Tern")
        hud.statusChanged = { [weak self] phase, live in self?.setStatus(phase, live) }
        library.installMenu()
        // Dock and app-switcher activation bypass openLibrary.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(trackFocus(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        item.menu = menu
        Ink.shared.onIdle = { [weak self] in
            guard let self, self.mic == nil && self.worker == nil else { return }
            self.stopMonitoring()
        }
        menu.autoenablesItems = false
        status.isEnabled = false
        menu.addItem(status)
        add("Open Tern", #selector(home))
        typeMenu = add("Type a command…", #selector(typeCommand))
        liveMenu = add("Start live mode", #selector(toggleLive))
        add("Session board…", #selector(board))
        add("History…", #selector(history))
        add("Workflows…", #selector(workflows))
        add("Settings…", #selector(settings))
        pillMenu = add("Show floating controls", #selector(togglePill))
        hud.visibleAtRest = !UserDefaults.standard.bool(forKey: "hidePill")
        pillMenu.state = hud.visibleAtRest ? .on : .off
        add("Show last result…", #selector(details))
        add("Stop and clear drawings", #selector(stop))
        menu.addItem(.separator())
        for (title, _, mode) in CommandLibrary.modes {
            let choice = add(title, #selector(choose(_:)))
            choice.representedObject = mode.rawValue
            choice.state = self.mode == mode ? .on : .off
        }
        menu.addItem(.separator())
        add("Permissions…", #selector(permissions))
        add("Quit Tern", #selector(NSApplication.terminate(_:))).target = NSApp
        // Reaching for the answer is not taking over.
        tap.agentBusy = { [weak self] in self?.worker != nil && self?.asking == nil }
        tap.onDecision = { [weak self] in self?.tookOver($0, $1) }
        tap.onEscape = { [weak self] in
            if self?.asking != nil { self?.answer(false); return }
            self?.interrupt(.escape)
            self?.stop()
        }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
            guard let ctx, let event else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<MenuController>.fromOpaque(ctx).takeUnretainedValue()
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                if id.id == 1 { controller.talk(down) }
                else if id.id == 2 && down { controller.asking == nil ? controller.typeCommand() : controller.answer(true) }
                else if id.id == 3 && down { controller.toggleLive() }
            }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), nil)
        library.onRun = { [weak self] text, workflow in
            self?.pauseInput()
            self?.restoreFocus()
            self?.execute(text, source: .library, workflow: workflow)
        }
        library.onMode = { [weak self] mode in
            guard let self else { return }
            for entry in self.menu.items where entry.representedObject != nil {
                entry.state = entry.representedObject as? String == mode.rawValue ? .on : .off
            }
        }
        library.onLive = { [weak self] in self?.toggleLive() }
        library.onType = { [weak self] in self?.typeCommand() }
        library.onEdit = { [weak self] text in
            self?.input.stringValue = text
            self?.typeCommand()
        }
        library.onSettings = { [weak self] in self?.registerShortcuts() }
        hud.toggle = { [weak self] in self?.toggleLive() }
        hud.type = { [weak self] in self?.typeCommand() }
        hud.library = { [weak self] in self?.home() }
        hud.cancel = { [weak self] in self?.stop() }
        hud.details = { [weak self] in self?.details() }
        hud.answer = { [weak self] in self?.answer($0) }
        registerShortcuts()
        hud.update(.idle)
        // Without these two nothing works yet.
        library.show(AXPermission.trusted && MicStreamer.permission != .notDetermined ? "Home" : "Permissions")
    }

    // The user's own hands on the mouse or the keys.
    private func tookOver(_ decision: InputArbiter.Decision, _ event: ObservedInput) {
        let reason: CommandLibrary.Interruption = switch event.kind {
        case .mouseMove, .mouseDrag: .pointer
        case .scroll: .scroll
        case .mouseDown, .mouseUp: .click
        case .keyDown, .keyUp, .flagsChanged: .keyboard
        }
        guard decision == .interrupt else { pauseInput(reason); return }
        // Carbon delivers the live toggle after its modifiers, which do nothing by themselves.
        if event.kind == .flagsChanged && (event.flags == 0 || live) { return }
        // Until Tern has touched anything there is nothing to get in the way of.
        if !acted && (reason == .pointer || reason == .scroll) { return }
        guard live else { pauseInput(reason); return }
        // Taking over ends the task, not the conversation.
        interrupt(reason)
        hud.update(.result, "Stopped. It’s yours", "Live · Say Continue to carry on", live: true)
    }

    @objc private func trackFocus(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier != getpid(), app.activationPolicy == .regular {
            prior = app
        }
    }

    private func registerShortcuts() {
        for key in shortcuts { UnregisterEventHotKey(key) }
        shortcuts.removeAll()
        let flags = [controlKey | optionKey, cmdKey | optionKey, controlKey | shiftKey][library.shortcutIndex]
        for (index, code) in [kVK_Space, kVK_Return, kVK_ANSI_L].enumerated() {
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(code), UInt32(flags), EventHotKeyID(signature: 0x534c4950, id: UInt32(index + 1)),
                                   GetApplicationEventTarget(), 0, &ref) == noErr, let ref { shortcuts.append(ref) }
        }
        typeMenu.title = "Type a command…    \(library.modifiers)Return"
        updateLiveMenu()
        show(shortcuts.count == 3 ? "Hold \(library.modifiers)Space to talk" : "Shortcut conflict. Change keys in Settings.")
    }

    private func updateLiveMenu() {
        liveMenu.title = (live ? "Stop" : "Start") + " live mode    \(library.modifiers)L"
    }

    @objc private func togglePill() {
        hud.visibleAtRest.toggle()
        UserDefaults.standard.set(!hud.visibleAtRest, forKey: "hidePill")
        pillMenu.state = hud.visibleAtRest ? .on : .off
        if hud.phase == .idle { hud.update(.idle) }
    }

    @objc private func board() { _ = try? Board.shared.apply("show", "", "") }
    @objc private func home() { openLibrary("Home") }
    @objc private func settings() { openLibrary("Settings") }
    @objc private func workflows() { openLibrary("Workflows") }
    @objc private func history() { openLibrary("History") }

    private func openLibrary(_ section: String) {
        pauseInput(.window)
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { prior = app }
        library.show(section)
    }

    private func restoreFocus() {
        let restore = NSApp.isActive
        if library.visible || restore { library.dismiss() }
        if restore { prior?.activate() }
    }

    @discardableResult private func add(_ title: String, _ action: Selector) -> NSMenuItem {
        let m = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        m.target = self
        return m
    }

    private func setStatus(_ phase: VoiceHUD.Phase, _ live: Bool) {
        let label: String
        let symbol: String
        let on = recording != nil ? "Tern Recording" : "Tern Live"
        switch phase {
        case .listening: label = live || recording != nil ? on : "Tern Mic"; symbol = "waveform"
        case .working: label = "Tern"; symbol = "ellipsis.circle.fill"
        case .failure: label = live ? on : "Tern"; symbol = "exclamationmark.circle"
        default: label = live ? on : "Tern"; symbol = live ? "waveform" : "bird.fill"
        }
        item.button?.title = label
        item.button?.image = symbol == "bird.fill" && menuMark != nil
            ? menuMark : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.button?.setAccessibilityLabel(label)
        library.activity = phase == .working ? "Working" : phase == .confirm ? "Waiting for your answer" : live ? "Live" : phase == .listening ? "Listening" : "Ready"
    }

    private func show(_ text: String) {
        item.button?.toolTip = text
        status.title = text.split(separator: "\n").first.map(String.init) ?? "Ready"
        status.title = status.title.prefix(45) + (status.title.count > 45 ? "…" : "")
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let next = InputMode(rawValue: raw) else { return }
        library.mode = next
    }
    @objc private func details() {
        let alert = NSAlert()
        alert.messageText = "Tern"
        alert.informativeText = lastOutput
        alert.runModal()
    }
    @objc private func permissions() { openLibrary("Permissions") }
    func applicationDidBecomeActive(_ notification: Notification) {
        if !library.visible && input.window?.isVisible != true && worker == nil && mic == nil {
            library.show(library.section)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !library.visible { home() } else { library.show(library.section) }
        return false
    }
    @objc private func typeCommand() {
        if live { interrupt() } else { pauseInput() }
        restoreFocus()
        panel.title = "Tern · " + library.modeTitle
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(input)
    }

    @objc private func submit() {
        let text = input.stringValue
        input.stringValue = ""
        menu.cancelTracking()
        panel.orderOut(nil)
        execute(text, source: .typed)
    }

    private func monitor() {
        tap.tolerance = library.pointerTolerance.effective(for: mode)
        guard !monitoring else { return }
        monitoring = Access.everywhere && tap.start()
        if !monitoring { listen() }
    }

    // macOS sends the tap nothing while only some apps are allowed. The pointer and the state of Esc need no permission.
    private func listen() {
        monitoring = true
        let clock = SessionClock()
        pointer = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp,
                                                               .leftMouseDragged, .rightMouseDragged, .scrollWheel]) { [weak self] event in
            guard let event = event.cgEvent, let seen = UserInputTap.observe(event.type, event, time: clock.now()) else { return }
            self?.tap.handle(seen)
        }
        var down = false
        escape = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            let own = InterruptiblePoster.escaped.map { ContinuousClock.now - $0 < .milliseconds(250) } ?? false
            let now = !own && CGEventSource.keyState(.hidSystemState, key: 53)
            defer { down = now }
            if now && !down { MainActor.assumeIsolated { self?.tap.onEscape?() } }
        }
    }

    @objc private func toggleLive() {
        if live { pauseInput(.stopped) } else { startListening(continuous: true) }
    }

    private func startListening(continuous: Bool) {
        // Answering a question aloud must not cancel what it is about.
        if asking == nil {
            pauseInput()
            restoreFocus()
        } else {
            listeningID = UUID()
            mic?.stop(cancel: true) { _ in }
            mic = nil
        }
        guard Microphone.source != nil || MicStreamer.permission == .authorized else {
            guard MicStreamer.permission == .notDetermined else {
                if asking == nil { failure("Tern can’t use the microphone. Choose Permissions in Tern’s menu to change that.") }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async { if allowed, continuous { self?.startListening(continuous: true) } }
            }
            return
        }
        live = continuous
        held = !continuous
        updateLiveMenu()
        let id = listeningID
        // Speech callbacks arrive in order on the decoder queue. A stopped
        // session can never deliver late drafts or actions into the next one.
        let deliver: (@escaping (MenuController) -> Void) -> Void = { [weak self] body in
            DispatchQueue.main.async {
                guard let self, self.listeningID == id else { return }
                body(self)
            }
        }
        let next: ((String) -> Void)? = continuous ? { text in
            deliver { $0.spoken(text) }
        } : nil
        let known = knownNames()
        recording = nil
        if library.records {
            do { recording = try Recording(in: recordings) } catch { show(error.localizedDescription) }
        }
        do {
            mic = try Microphone(accurate: library.accurate, names: {
                let names = known()
                deliver { $0.names = names }
                return names.spoken
            }, recording: recording, level: { level in
                deliver { c in
                    if c.hud.phase == .listening {
                        c.hud.levels.removeFirst()
                        c.hud.levels.append(level)
                    }
                }
            }, partial: { text in
                deliver { c in
                    guard c.mic != nil, !(c.live && c.asking != nil) else { return }
                    // Only a stop can't wait for the end of the sentence.
                    if c.live, Blood.urgent(text) { c.interrupt(.stopped) }
                    c.hud.update(.listening, text, live: c.live)
                }
            }, turn: next, failure: { error in
                deliver { c in c.stop(); c.failure(error.localizedDescription) }
            })
            monitor()
            hud.levels = Array(repeating: 0, count: hud.levels.count)
            hud.update(.listening, "Listening", live: live)
            show(live ? "Live mode" : "Listening")
            if live { showQuestion() }
        } catch { stop(); failure(error.localizedDescription) }
    }

    // Read anew for each session, away from the main thread.
    private func knownNames() -> () -> Names {
        let aliases = library.aliases, terms = library.terms
        return {
            Names(aliases: aliases, terms: terms, installed: Executor.installedApplications(),
                  running: NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName))
        }
    }

    private func talk(_ down: Bool) {
        if down {
            if !held && !(live && asking != nil) { startListening(continuous: false) }
            return
        }
        guard held, let active = mic else { return }
        held = false
        mic = nil
        let id = listeningID
        hud.update(.working, "Transcribing", "TinyASR · On this Mac")
        active.stop(cancel: false) { [weak self] result in
            guard let self, id == self.listeningID else { return }
            do { self.spoken(try result.get()) }
            catch where self.asking != nil { self.showQuestion() }
            catch { self.stop(); self.failure(error.localizedDescription) }
        }
    }

    private func failure(_ text: String) {
        lastOutput = text
        show(text)
        let remaining = memory.pending.count + memory.workflowTail.count + waiting.count
        hud.update(.failure, text, remaining > 0 ? "\(remaining) unfinished · Say Continue to retry" : "Click to see details", live: live)
    }

    private func ask(_ id: UUID, _ what: String, _ detail: String, _ app: String) async -> Bool {
        guard turn == id, worker != nil else { return false }
        let verb = what.capitalized, place = app.isEmpty ? "" : " in \(app)"
        let yes = await withCheckedContinuation { reply in
            asking = Question(title: what == "pay" ? "Pay\(place)?" : "\(verb) this\(place)?",
                              detail: detail.replacingOccurrences(of: "\n", with: " "), verb: verb, reply: reply)
            showQuestion()
            // Nothing in this sentence may sound like an answer to it.
            if live { Voice.shared.say("\(["send": "Sending", "delete": "Deleting", "pay": "Paying"][what] ?? verb)\(place). Is that okay?") }
        }
        guard yes, turn == id else { return false }
        hud.update(.working, verb, detail, live: live)
        await settled()
        asking = nil
        return turn == id
    }

    // macOS is asking about an app. Only the user can answer, so wait and say so.
    private func access(_ id: UUID, _ app: String?, _ text: String) async {
        guard turn == id, worker != nil else { return }
        if let app {
            asking = Question(title: "macOS is asking about \(app)", detail: "Allow it there and Tern carries on", verb: "Show", access: true)
            showQuestion()
            if live { Voice.shared.say("macOS is asking if I can control \(app).") }
        } else if asking?.access == true {
            hud.update(.working, text, mode.rawValue, live: live)
            await settled()
            if turn == id { asking = nil }
        }
    }

    // The hand that answered is still on the mouse or the keys.
    private func settled() async {
        var last = NSEvent.mouseLocation
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            let now = NSEvent.mouseLocation, keys = NSEvent.modifierFlags.intersection([.command, .control, .option, .shift])
            if now == last && keys.isEmpty { break }
            last = now
        }
    }

    private func showQuestion() {
        guard let asking else { return }
        hud.ask(asking.title, asking.detail, verb: asking.verb, keys: library.modifiers + "↩", live: live)
        show(asking.title)
    }

    private func answer(_ yes: Bool) {
        guard let question = asking else { return }
        if question.access, yes { Access.showBox(); return }
        guard let reply = question.reply else {
            // Yes was said a moment ago and nothing has gone out yet.
            if !yes { interrupt(.escape); hud.update(live ? .listening : .idle, live ? "Listening" : "", live: live) }
            return
        }
        Voice.shared.stop()
        if yes { asking?.reply = nil } else { asking = nil }
        reply.resume(returning: yes)
    }

    private func spoken(_ text: String) {
        recording?.note("heard", text)
        if asking != nil {
            switch try? Blood.verdict(text) {
            case "yes": answer(true); return
            case "no": answer(false); return
            // Scraps of Tern's own question are not a new request.
            default: if live && Voice.shared.recent() != nil { return }
            }
        }
        // Stop always wins, even if a personal term overlaps it.
        guard live, (try? Blood.session(text)) != "@stop" else { execute(text, source: .voice); return }
        if checking != nil { heard.append(text); return }
        let manner = (try? Blood.manner(text)) ?? "new", idle = worker == nil
        if manner == "noise", !idle || memory.question.isEmpty { settle(); return }
        // "And then in Safari", a breath, "open a new tab".
        if manner == "where", memory.question.isEmpty { opening = (text, Date()); settle(); return }
        if let start = opening {
            opening = nil
            if manner != "hold", Date().timeIntervalSince(start.at) < 8 {
                spoken(start.text.trimmingCharacters(in: .punctuationCharacters) + ", " + text)
                return
            }
        }
        if manner == "hold" {
            interrupt(.stopped)
            memory.question = ""
            settle()
            return
        }
        if idle { execute(text, source: .voice); return }
        if manner == "more" { waiting.append(text); settle(); return }
        if library.directOnly || Blood.asks(text) || (try? Blood.plan(text))?.isEmpty == false { execute(text, source: .voice); return }
        // Talk in the room must not stop the work, so find out who it is for first.
        let id = listeningID
        checking = Task { [weak self] in
            let meant = (try? await IntentModel().meant(text)) ?? true
            guard let self, self.listeningID == id, !Task.isCancelled else { return }
            self.checking = nil
            if meant { self.execute(text, source: .voice, meant: true) } else { self.settle() }
            let rest = self.heard
            self.heard = []
            rest.forEach(self.spoken)
        }
    }

    // Back to what was going on before something was said.
    private func settle() {
        if worker == nil { hud.update(.listening, "Listening", live: live) }
        else { hud.update(.working, doing, waiting.isEmpty ? mode.rawValue : "Then: \(waiting.joined(separator: " · "))", live: live) }
    }

    private func execute(_ request: String, source: CommandLibrary.Source, workflow: Bool = false, meant: Bool = false, following: Bool = false) {
        let spoken = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        interrupt()
        let route = workflow ? "" : (try? Blood.plan(spoken)) ?? ""
        if !following && route != "@continue" { waiting = [] }
        let voice = source == .voice
        library.begin(spoken, source: source, workflow: workflow)
        func fail(_ message: String) {
            library.complete("Failed", failure: message)
            if !live { stopMonitoring() }
            failure(message)
        }
        let directive: String
        do { directive = workflow ? "" : try Blood.session(spoken) }
        catch { stop(); fail(error.localizedDescription); return }
        if directive == "@stop" {
            library.complete("Stopped", interruption: .stopped)
            stop()
            return
        }
        if !workflow, let reply = library.learn(spoken) {
            library.complete("Completed")
            show(reply)
            hud.update(.result, reply, "Personal dictionary", live: live)
            if !live { stopMonitoring() }
            return
        }
        var body = voice ? library.vocabulary.apply(spoken) : spoken
        if voice { body = (try? Blood.tuned(body, names.sites)) ?? body }
        var multi = workflow
        if directive.hasPrefix("@workflow ") {
            let name = String(directive.dropFirst("@workflow ".count)).trimmingCharacters(in: .punctuationCharacters)
            guard let saved = library.workflow(named: name) else {
                fail("No workflow named “\(name)”")
                return
            }
            body = saved
            multi = true
        } else if route == "@again" && !previous.isEmpty {
            // What a failed attempt already did is not done twice.
            let unfinished = memory.goal == previous && !(memory.pending.isEmpty && memory.workflowTail.isEmpty)
            body = unfinished ? "Continue" : previous
            multi = !unfinished && lastWorkflow
        } else if route == "@continue", memory.pending.isEmpty, memory.workflowTail.isEmpty {
            // Stopped before its first step, so it starts over.
            if cut, !begun || memory.performed.isEmpty { (body, multi) = (previous, lastWorkflow) }
            else if !waiting.isEmpty { body = waiting.removeFirst() }
        }
        library.resolve(body, workflow: multi)
        let text = body, steps = multi
        let id = UUID()
        turn = id
        doing = text
        begun = false
        acted = false
        monitor()
        show(text)
        hud.update(.working, text, mode.rawValue, live: live)
        let mode = mode, previous = previous, direct = library.directOnly, prior = memory, handsFree = live
        let vocabulary = library.vocabulary, aliases = library.aliases
        let predecessor = retiring
        retiring = nil
        worker = Task.detached { [weak self] in
            var journal = ""
            let agent = Agent(mode: mode, target: nil, previous: previous) { [weak self] entry in
                journal += entry + "\n"
                if entry.hasPrefix("Mac model · ") {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.turn == id, self.worker != nil else { return }
                        self.hud.update(.working, entry, text, live: handsFree)
                    }
                }
            }
            agent.directOnly = direct
            agent.desk.aliases = aliases
            if !voice { agent.desk.correctTerm = vocabulary.apply }
            agent.memory = await predecessor?.value ?? prior
            agent.onProgress = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self, self.turn == id, self.worker != nil else { return }
                    self.memory = state
                    self.begun = true
                }
            }
            agent.listening = handsFree
            agent.meant = meant || following
            if handsFree { agent.desk.say = { Voice.shared.say($0) } }
            agent.desk.confirm = { [weak self] what, detail, app in await self?.ask(id, what, detail, app) ?? false }
            agent.desk.onAccess = { [weak self] app in await self?.access(id, app, text) }
            agent.desk.onAction = { [weak self] action, point in
                DispatchQueue.main.async {
                    guard let self, self.turn == id, self.worker != nil else { return }
                    self.acted = true
                    let left = self.memory.pending.count + self.memory.workflowTail.count + self.waiting.count
                    self.hud.update(.working, action, left > 1 ? "\(left) steps left · \(text)" : text, live: handsFree)
                    if let point { self.hud.point(point) }
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = steps ? try await agent.workflow(text) : try await agent.run(text)
                let output = journal
                agent.memory.result = result
                await self?.finish(id, agent.memory, output, false, agent.unverified, learned: agent.learned)
            } catch {
                agent.memory.result = Task.isCancelled ? "Interrupted by the user" : error.plain
                await self?.finish(id, agent.memory, journal + error.plain, true)
            }
            return agent.memory
        }
    }

    private func finish(_ id: UUID, _ state: SessionMemory, _ output: String, _ failed: Bool, _ unverified: Bool = false, learned: String? = nil) {
        guard turn == id else { return }
        worker = nil
        cut = false
        if !failed, state.result == Agent.ignored {
            let result = memory.result
            memory = state
            memory.result = result
            library.discard()
            settle()
            goOn()
            return
        }
        memory = state
        if let learned { library.remember(learned) }
        let result = state.result
        if !live && !Ink.shared.active { stopMonitoring() }
        let outcome = failed ? (state.question.isEmpty ? "Failed" : "Needs clarification") : result == "Stopped" ? "Stopped" : mode == .dryRun ? "Previewed" : unverified ? "Sent" : "Completed"
        guard let entry = library.complete(outcome, failure: failed ? result : nil) else { return }
        let current = entry.text
        if result != "Stopped" { remember(entry) }
        if failed {
            failure(result)
            // Nobody has to be looking at the screen in live mode.
            if live, mode != .dryRun { Voice.shared.say(state.question.isEmpty ? String(result.prefix { $0 != "\n" }) : state.question) }
        }
        else {
            show(live ? "Live mode" : outcome)
            hud.update(.result, result.isEmpty ? outcome : result, live ? "Live · Listening for your next request" : current, live: live)
        }
        lastOutput = output.isEmpty ? result : output
        recording?.note(failed ? "failed" : "did", lastOutput)
        if !failed && result != "Stopped" { goOn() }
    }

    // What was asked for in the meantime.
    private func goOn() {
        if !waiting.isEmpty { execute(waiting.removeFirst(), source: .voice, following: true) }
    }

    // "Try again" means the last thing asked for, whether or not it worked.
    private func remember(_ entry: CommandLibrary.Entry) {
        guard let route = try? Blood.plan(entry.text), route != "@again", route != "@continue" else { return }
        previous = entry.text
        lastWorkflow = entry.workflow == true
    }

    private func stopMonitoring() {
        guard monitoring else { return }
        tap.stop()
        if let pointer { NSEvent.removeMonitor(pointer) }
        escape?.invalidate()
        (pointer, escape, monitoring) = (nil, nil, false)
    }

    private func interrupt(_ reason: CommandLibrary.Interruption = .replaced) {
        guard let task = worker else { return }
        turn = UUID()
        retiring = task
        memory.result = "Interrupted by the user"
        recording?.note("stopped", reason.rawValue)
        cut = true
        task.cancel()
        let question = asking
        asking = nil
        question?.reply?.resume(returning: false)
        worker = nil
        if let entry = library.complete("Stopped", interruption: reason) { remember(entry) }
        hud.clearCursor()
    }

    @objc private func stop() {
        pauseInput(.stopped)
        retiring = nil
        memory = SessionMemory()
        previous = ""
        cut = false
        waiting = []
        lastWorkflow = false
    }

    private func pauseInput(_ reason: CommandLibrary.Interruption = .replaced) {
        stopMonitoring()
        interrupt(reason)
        recording = nil
        listeningID = UUID()
        checking?.cancel()
        checking = nil
        heard = []; opening = nil
        input.window?.orderOut(nil)
        held = false
        live = false
        updateLiveMenu()
        mic?.stop(cancel: true) { _ in }
        mic = nil
        Voice.shared.stop()
        Ink.shared.clear()
        hud.clearCursor()
        hud.update(.idle)
        show("Hold \(library.modifiers)Space to talk")
    }
    func applicationWillTerminate(_ notification: Notification) {
        pauseInput(.quit)
        // Browsers were asked to describe their pages. Leave them as they were.
        SecureFieldMask.restoreManualAccessibility()
    }
}
