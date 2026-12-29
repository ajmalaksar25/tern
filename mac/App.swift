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
        if planner || raw { a.removeFirst() }
        let text: String
        if a.first == "--audio", a.count == 2 { text = try Speech.transcribe(a[1]); print("Heard: \(text)") }
        else { text = a.joined(separator: " ") }
        let agent = Agent(mode: mode, target: target) { print($0) }
        _ = try await agent.run(text, forcePlanner: planner, raw: raw)
        if mode == .guide { try await Task.sleep(for: .seconds(5)) }
    }
}

@MainActor final class MenuController: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let status = NSMenuItem()
    private let input = NSTextField()
    private let tap = UserInputTap(clock: SessionClock())
    private var key: EventHotKeyRef?
    private var textKey: EventHotKeyRef?
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 64),
                        styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Slipstream"
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        input.frame = NSRect(x: 16, y: 16, width: 428, height: 32)
        input.placeholderString = "Type a command and press Return"
        input.bezelStyle = .roundedBezel
        input.font = .systemFont(ofSize: 16)
        input.target = self
        input.action = #selector(submit)
        p.contentView?.addSubview(input)
        p.center()
        return p
    }()
    private var mic: Microphone?
    private var mode = InputMode.drive
    private var worker: Task<Void, Never>?
    private var previous = ""
    private var turn = UUID()
    private var held = false
    private var feedback = ""
    private var monitoring = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "Slipstream")
        item.menu = menu
        menu.autoenablesItems = false
        status.isEnabled = false
        menu.addItem(status)
        add("Type a command…    ⌃⌥Return", #selector(typeCommand))
        add("Show last result…", #selector(details))
        add("Stop and clear drawings", #selector(stop))
        menu.addItem(.separator())
        for (title, mode) in [("Control Mac", InputMode.drive), ("Background", .background), ("Guide", .guide), ("Preview actions", .dryRun)] {
            let choice = add(title, #selector(choose(_:)))
            choice.representedObject = mode.rawValue
            choice.state = self.mode == mode ? .on : .off
        }
        menu.addItem(.separator())
        add("Permissions…", #selector(permissions))
        add("Quit Slipstream", #selector(quit))
        tap.agentBusy = { [weak self] in self?.worker != nil }
        tap.onDecision = { [weak self] decision, event in
            if decision == .interrupt && event.kind == .flagsChanged && event.flags == 0 { return }
            self?.stop()
        }
        tap.onEscape = { [weak self] in
            guard let self, self.worker != nil || self.held || self.input.window?.isVisible == true else { return }
            self.stop()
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
            }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), nil)
        let code = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey),
                                       EventHotKeyID(signature: 0x534c4950, id: 1), GetApplicationEventTarget(), 0, &key)
        RegisterEventHotKey(UInt32(kVK_Return), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: 0x534c4950, id: 2), GetApplicationEventTarget(), 0, &textKey)
        show(code == noErr ? "Hold ⌃⌥Space to talk" : "Shortcut unavailable. Type a command.")
    }

    @discardableResult private func add(_ title: String, _ action: Selector) -> NSMenuItem {
        let m = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        m.target = self
        return m
    }

    private func show(_ text: String, icon: String = "") {
        item.button?.title = icon
        item.button?.toolTip = text
        feedback = text
        status.title = text.split(separator: "\n").first.map(String.init) ?? "Ready"
        status.title = status.title.prefix(45) + (status.title.count > 45 ? "…" : "")
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let next = InputMode(rawValue: raw) else { return }
        for m in menu.items where m.representedObject != nil { m.state = m == sender ? .on : .off }
        mode = next
    }
    @objc private func details() {
        let alert = NSAlert()
        alert.messageText = "Slipstream"
        alert.informativeText = feedback
        alert.runModal()
    }
    @objc private func permissions() {
        let alert = NSAlert()
        alert.messageText = "Mac permissions"
        alert.informativeText = "Choose a permission to set up. Accessibility controls apps. Input Monitoring detects takeover. Screen Recording enables visual text recognition. Voice uses the microphone only while you hold ⌃⌥Space. Reopen after changing permissions."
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
        typeCommand()
        return false
    }
    @objc private func typeCommand() {
        if worker != nil || held { stop() }
        panel.title = "Slipstream · " + mode.rawValue
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(input)
    }

    @objc private func submit() {
        let text = input.stringValue
        input.stringValue = ""
        menu.cancelTracking()
        stop()
        execute(text)
    }

    private func monitor() {
        if !monitoring && (CGPreflightListenEventAccess() || AXPermission.trusted) { monitoring = tap.start() }
    }

    private func talk(_ down: Bool) {
        if down {
            guard !held else { return }
            stop()
            held = true
            guard MicStreamer.permission == .authorized else {
                show("Enable the microphone, then hold ⌃⌥Space")
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
            do { mic = try Microphone(); monitor(); show("Listening…", icon: " ●") }
            catch { show(error.localizedDescription, icon: " !") }
        } else {
            held = false
            guard let active = mic else { return }
            mic = nil
            let id = turn
            show("Transcribing…", icon: " …")
            active.stop(cancel: false) { [weak self] result in
                guard let self, id == self.turn else { return }
                do { self.execute(try result.get()) }
                catch { self.stopMonitoring(); self.show(error.localizedDescription, icon: " !") }
            }
        }
    }

    private func execute(_ text: String) {
        let id = UUID()
        monitor()
        turn = id
        show(text, icon: " …")
        let mode = mode, previous = previous
        worker = Task.detached { [weak self] in
            var journal = ""
            let agent = Agent(mode: mode, target: nil, previous: previous) { journal += $0 + "\n" }
            do {
                try await Task.sleep(for: .milliseconds(120))
                _ = try await agent.run(text)
                let output = journal
                await self?.finish(id, text, output, false)
            } catch { await self?.finish(id, text, journal + error.localizedDescription, true) }
        }
    }
    private func finish(_ id: UUID, _ command: String, _ result: String, _ failed: Bool) {
        guard turn == id else { return }
        worker = nil
        if !Ink.shared.active { stopMonitoring() }
        if !failed, (try? Blood.plan(command)) != "@again" { previous = command }
        show(result, icon: failed ? " !" : "")
    }
    private func stopMonitoring() {
        if monitoring { tap.stop(); monitoring = false }
    }

    @objc private func stop() {
        stopMonitoring()
        turn = UUID()
        input.window?.orderOut(nil)
        worker?.cancel()
        worker = nil
        held = false
        mic?.stop(cancel: true) { _ in }
        mic = nil
        Ink.shared.clear()
        show("Stopped")
    }
    @objc private func quit() { stop(); NSApp.terminate(nil) }
}
