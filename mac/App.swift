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
        app.setActivationPolicy(.accessory)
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
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func cli(_ args: [String]) async throws {
        var a = args
        if a.first == "doctor" {
            print("Accessibility \(AXPermission.trusted), screen \(CGPreflightScreenCaptureAccess()), input \(CGPreflightListenEventAccess()), microphone \(MicStreamer.permission.rawValue), planner \(SystemLanguageModel.default.availability)")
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
    private var current = ""
    private var lastWorkflow = false
    private var lastOutput = "No results yet"
    private var prior: NSRunningApplication?
    private var liveMenu: NSMenuItem!
    private var typeMenu: NSMenuItem!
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
    private var mode: InputMode { library.mode }
    private var worker: Task<SessionMemory, Never>?
    private var retiring: Task<SessionMemory, Never>?
    private var previous = ""
    private var turn = UUID()
    private var held = false
    private var monitoring = false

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
        add("Quit Tern", #selector(quit))
        tap.agentBusy = { [weak self] in self?.worker != nil }
        tap.onDecision = { [weak self] decision, event in
            if decision == .interrupt && event.kind == .flagsChanged {
                if event.flags == 0 { return }
                // Carbon delivers the live toggle after its modifiers.
                if let self, self.live {
                    self.interrupt()
                    self.hud.update(.listening, "Listening", live: true)
                    return
                }
            }
            self?.pauseInput()
        }
        tap.onEscape = { [weak self] in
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
                else if id.id == 2 && down { controller.typeCommand() }
                else if id.id == 3 && down { controller.toggleLive() }
            }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), nil)
        library.onRun = { [weak self] text, workflow in
            self?.pauseInput()
            self?.restoreFocus()
            self?.execute(text, workflow: workflow)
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
        library.onPermissions = { [weak self] in self?.permissions() }
        hud.toggle = { [weak self] in self?.toggleLive() }
        hud.type = { [weak self] in self?.typeCommand() }
        hud.library = { [weak self] in self?.home() }
        hud.cancel = { [weak self] in self?.stop() }
        hud.details = { [weak self] in self?.details() }
        registerShortcuts()
        hud.update(.idle)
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
        pauseInput()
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
        switch phase {
        case .listening: label = live ? "Tern Live" : "Tern Mic"; symbol = "waveform"
        case .working: label = "Tern"; symbol = "ellipsis.circle.fill"
        case .failure: label = live ? "Tern Live" : "Tern"; symbol = "exclamationmark.circle"
        default: label = live ? "Tern Live" : "Tern"; symbol = live ? "waveform" : "bird.fill"
        }
        item.button?.title = label
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.button?.setAccessibilityLabel(label)
        library.activity = phase == .working ? "Working" : live ? "Live" : phase == .listening ? "Listening" : "Ready"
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
    @objc private func permissions() {
        let alert = NSAlert()
        alert.messageText = "Mac permissions"
        alert.informativeText = "Choose a permission to set up. Accessibility controls apps. Input Monitoring detects takeover. Screen Recording enables visual text recognition. Voice listens while you hold the talk shortcut or until you end live mode. Reopen after changing permissions."
        for title in ["Accessibility", "Microphone", "Input Monitoring", "Screen Recording", "Cancel"] { alert.addButton(withTitle: title) }
        switch alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue {
        case 0: _ = AXPermission.check(prompt: true)
        case 1: AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case 2: _ = UserInputTap.ensureListenAccess()
        case 3: _ = CGRequestScreenCaptureAccess()
        default: break
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        home()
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
        execute(text)
    }

    private func monitor() {
        if !monitoring && (CGPreflightListenEventAccess() || AXPermission.trusted) { monitoring = tap.start() }
    }

    @objc private func toggleLive() {
        if live { pauseInput() } else { startListening(continuous: true) }
    }

    private func startListening(continuous: Bool) {
        pauseInput()
        restoreFocus()
        guard MicStreamer.permission == .authorized else {
            failure("Allow microphone access in Settings, then try again.")
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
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
        do {
            mic = try Microphone(accurate: library.accurate, level: { level in
                deliver { c in
                    if c.hud.phase == .listening {
                        c.hud.levels.removeFirst()
                        c.hud.levels.append(level)
                    }
                }
            }, partial: { text in
                deliver { c in
                    guard c.mic != nil else { return }
                    if c.live { c.interrupt() }
                    c.hud.update(.listening, text, live: c.live)
                }
            }, turn: next, failure: { error in
                deliver { c in c.stop(); c.failure(error.localizedDescription) }
            })
            monitor()
            hud.levels = Array(repeating: 0, count: hud.levels.count)
            hud.update(.listening, "Listening", live: live)
            show(live ? "Live mode" : "Listening")
        } catch { stop(); failure(error.localizedDescription) }
    }

    private func talk(_ down: Bool) {
        if down {
            if !held { startListening(continuous: false) }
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
            catch { self.stop(); self.failure(error.localizedDescription) }
        }
    }

    private func failure(_ text: String) {
        lastOutput = text
        show(text)
        let remaining = memory.pending.count + memory.workflowTail.count
        hud.update(.failure, text, remaining > 0 ? "\(remaining) unfinished · Say Continue to retry" : "Click to see details", live: live)
    }

    private func spoken(_ text: String) {
        // Stop always wins, even if a personal term overlaps it.
        execute(text, voice: true)
    }

    private var currentWorkflow = false
    private func execute(_ request: String, workflow: Bool = false, voice: Bool = false) {
        let spoken = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let directive: String
        do { directive = workflow ? "" : try Blood.session(spoken) }
        catch { stop(); failure(error.localizedDescription); return }
        if directive == "@stop" {
            stop()
            return
        }
        interrupt()
        if !workflow, let reply = library.learn(spoken) {
            show(reply)
            hud.update(.result, reply, "Personal dictionary", live: live)
            if !live { stopMonitoring() }
            return
        }
        var body = voice ? library.vocabulary.apply(spoken) : spoken
        var multi = workflow
        if directive.hasPrefix("@workflow ") {
            let name = String(directive.dropFirst("@workflow ".count)).trimmingCharacters(in: .punctuationCharacters)
            guard let saved = library.workflow(named: name) else {
                failure("No workflow named “\(name)”")
                if !live { stopMonitoring() }
                return
            }
            body = saved
            multi = true
        } else if !workflow && (try? Blood.plan(spoken)) == "@again" && !previous.isEmpty {
            body = previous
            multi = lastWorkflow
        }
        current = body
        currentWorkflow = multi
        let text = body, steps = multi
        let id = UUID()
        turn = id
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
                }
            }
            agent.listening = handsFree
            agent.desk.onAction = { [weak self] action, point in
                DispatchQueue.main.async {
                    guard let self, self.turn == id, self.worker != nil else { return }
                    let left = self.memory.pending.count + self.memory.workflowTail.count
                    self.hud.update(.working, action, left > 1 ? "\(left) steps left · \(text)" : text, live: handsFree)
                    if let point { self.hud.point(point) }
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = steps ? try await agent.workflow(text) : try await agent.run(text)
                let output = journal
                agent.memory.result = result
                await self?.finish(id, agent.memory, output, false, agent.unverified)
            } catch {
                agent.memory.result = Task.isCancelled ? "Interrupted by the user" : error.localizedDescription
                await self?.finish(id, agent.memory, journal + error.localizedDescription, true)
            }
            return agent.memory
        }
    }

    private func finish(_ id: UUID, _ state: SessionMemory, _ output: String, _ failed: Bool, _ unverified: Bool = false) {
        guard turn == id else { return }
        worker = nil
        memory = state
        let result = state.result
        if !live && !Ink.shared.active { stopMonitoring() }
        let outcome = failed ? (state.question.isEmpty ? "Failed" : "Needs clarification") : result == "Stopped" ? "Stopped" : mode == .dryRun ? "Previewed" : unverified ? "Sent" : "Completed"
        library.record(current, outcome: outcome, workflow: currentWorkflow, failure: failed ? result : nil)
        if !failed && result != "Stopped", let route = try? Blood.plan(current), route != "@again", route != "@continue" {
            previous = current
            lastWorkflow = currentWorkflow
        }
        if failed { failure(result) }
        else {
            show(live ? "Live mode" : outcome)
            hud.update(.result, result.isEmpty ? outcome : result, live ? "Live · Listening for your next request" : current, live: live)
        }
        lastOutput = output.isEmpty ? result : output
    }

    private func stopMonitoring() {
        if monitoring { tap.stop(); monitoring = false }
    }

    private func interrupt() {
        guard let task = worker else { return }
        turn = UUID()
        retiring = task
        memory.result = "Interrupted by the user"
        task.cancel()
        worker = nil
        library.record(current, outcome: "Stopped", workflow: currentWorkflow)
        hud.clearCursor()
    }

    @objc private func stop() {
        pauseInput()
        retiring = nil
        memory = SessionMemory()
        previous = ""
        lastWorkflow = false
    }

    private func pauseInput() {
        stopMonitoring()
        interrupt()
        listeningID = UUID()
        input.window?.orderOut(nil)
        held = false
        live = false
        updateLiveMenu()
        mic?.stop(cancel: true) { _ in }
        mic = nil
        Ink.shared.clear()
        hud.clearCursor()
        hud.update(.idle)
        show("Hold \(library.modifiers)Space to talk")
    }
    @objc private func quit() { stop(); NSApp.terminate(nil) }
}
