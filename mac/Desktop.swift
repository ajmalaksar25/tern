import AppKit
import AVFoundation
import FreefallCore
import FreefallClient
import ScreenCaptureKit
import Vision

struct Problem: LocalizedError {
    let message: String
    enum Lookup { case application(String), control(String, String) }
    let lookup: Lookup?
    init(_ message: String, lookup: Lookup? = nil) { self.message = message; self.lookup = lookup }
    var errorDescription: String? { message }
}

// The user said no to a send, delete or payment. Nothing went wrong.
struct Declined: Error {}

struct ControlReference {
    let ref: AXNode
    let snapshot: ElementSnapshot
    let window: AXNode?
}

struct Screen {
    var window: AXNode?
    var focused: Int?
    var selected: [Int] = []
    var annotations = ""

    func reference(_ id: Int) -> ControlReference? {
        entries[id].map { ControlReference(ref: $0.ref, snapshot: $0.snapshot, window: window) }
    }

    func ordinal(_ position: Int, after prior: ControlReference?) throws -> Int {
        // An ordinal needs a single family of sibling controls, in visual order.
        let anchor = try prior.map { try resolve($0) }
        let candidates = entries.filter { _, entry in
            ["AXLink", "AXRow", "AXListItem"].contains(entry.info.role)
        }
        let group = anchor.map { candidates[$0] } ?? candidates.min(by: { $0.key < $1.key })?.value
        guard let item = group,
              let parent = item.ref.attr(kAXParentAttribute) else { throw Problem("Which list do you mean?") }
        let peers = candidates.filter { _, entry in
            entry.info.role == item.info.role && entry.ref.attr(kAXParentAttribute).map { CFEqual($0, parent) } == true
        }.sorted { a,b in
            let x = a.value.snapshot.frame, y = b.value.snapshot.frame
            return (x[1], x[0]) < (y[1], y[0])
        }
        guard position > 0, peers.count >= position, anchor != nil || peers.count == candidates.count else {
            throw Problem("Which list do you mean?")
        }
        return peers[position-1].key
    }

    func resolve(_ prior: ControlReference?) throws -> Int {
        if let prior {
            guard prior.snapshot.pid == pid, let window, let old = prior.window,
                  CFEqual(old.element, window.element),
                  let match = entries.first(where: { CFEqual($0.value.ref.element, prior.ref.element) &&
                      $0.value.snapshot.name == prior.snapshot.name && $0.value.snapshot.role == prior.snapshot.role }) else {
                throw Problem("That control changed. Which one should I use?")
            }
            return match.key
        }
        if selected.count == 1 { return selected[0] }
        if selected.isEmpty, let focused { return focused }
        throw Problem("Which control? Point to it or say its name.")
    }

    var entries: [Int: ElementEntry<AXNode>] = [:]
    var labels = ""
    var text = ""
    var pid: pid_t?

    init() {}
    init(_ executor: Executor, _ mapping: Mapping) {
        guard let id = executor.elementApp(), let app = NSRunningApplication(processIdentifier: id) else { return }
        pid = id
        text = "\(app.localizedName ?? "App") \(mapping.shotW)x\(mapping.shotH)\n"
        guard Access.allowed(id) else { text += "Tern isn’t allowed to read this app.\n"; return }
        if let silent = Desktop.silent(id) { text += silent + "\n"; return }
        let root = AXNode.application(pid: id)
        let focus = root.focused
        if let w = root.attr(kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
            window = AXNode(w as! AXUIElement)
        } else { window = root.windows.first }
        if let title = window?.title, !title.isEmpty { text += "Window: " + title.components(separatedBy: .controlCharacters).joined(separator: " ") + "\n" }
        let table = ElementReader.table(of: app, mapping: mapping)
        for entry in table.entries {
            let e = entry.info
            guard let id = e.n, e.enabled != false, !e.role.contains("Secure") else { continue }
            entries[id] = entry
            if let focus, CFEqual(focus.element, entry.ref.element) {
                focused = id
                annotations += "Focused #\(id)\n"
            }
            if ["AXRow","AXCell","AXListItem","AXRadioButton","AXTab"].contains(e.role),
               entry.ref.attr(kAXSelectedAttribute) as? Bool == true {
                selected.append(id)
                annotations += "Selected #\(id)\n"
            }
            var names: [String] = []
            for item in [e.title, e.label, e.placeholder, e.help, AXNode.textRoles.contains(e.role) ? nil : e.value, e.id] {
                guard let item, !item.isEmpty else { continue }
                let clean = item.components(separatedBy: .controlCharacters).joined(separator: " ")
                if !names.contains(clean) { names.append(clean) }
            }
            if let name = names.first {
                let role = e.role.dropFirst(2)
                names.append("\(name) \(role)")
            }
            labels += "\(id)\t\(names.joined(separator: "\t"))\n"
            text += "#\(id) \(e.role.dropFirst(2)) \(names.first ?? "")\n"
        }
    }

    static func capture(_ rect: CGRect) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw Problem("Allow Screen Recording for visual inspection") }
        return try await SCScreenshotManager.captureImage(in: rect)
    }

    static func read(_ image: CGImage, in r: CGRect, carefully: Bool = false) throws -> [(String, CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = carefully ? .accurate : .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let word = item.topCandidates(1).first else { return nil }
            return (word.string, CGRect(x: r.minX + item.boundingBox.minX * r.width,
                                        y: r.minY + (1 - item.boundingBox.maxY) * r.height,
                                        width: item.boundingBox.width * r.width, height: item.boundingBox.height * r.height))
        }
    }
}

@MainActor final class Ink: NSObject, AVSpeechSynthesizerDelegate {
    var onIdle: (() -> Void)?
    static let shared = Ink()
    private(set) var activeOverlay: DrawOverlayController?
    private var timer: Timer?
    private var speaker: AVSpeechSynthesizer?

    var active: Bool { activeOverlay != nil || speaker?.isSpeaking == true }

    func speak(_ text: String) {
        if speaker == nil { speaker = AVSpeechSynthesizer(); speaker?.delegate = self }
        speaker?.speak(AVSpeechUtterance(string: text))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.active { self.onIdle?() } }
    }

    func clear() {
        timer?.invalidate()
        timer = nil
        activeOverlay?.store.clear(byUser: true)
        activeOverlay?.hide()
        activeOverlay = nil
        speaker?.stopSpeaking(at: .immediate)
        speaker = nil
    }

    func draw(_ command: Command, mapping: Mapping, element: AXNode?) throws {
        let d = mapping.display
        let bounds = CGRect(x: d.x, y: d.y, width: d.widthPt, height: d.heightPt)
        let spec: DrawSpec
        switch command {
        case .clearInk: clear(); return
        case .pointAt(let x, let y, let label): spec = DrawSpec(shape: .circle, nums: [x,y,22], text: label)
        case .pointElement(let id, let label): spec = DrawSpec(shape: .box, element: id, text: label)
        case .draw(let s): spec = s
        default: return
        }
        let overlay = activeOverlay ?? DrawOverlayController()
        if spec.shape == .erase, let id = spec.id { overlay.store.erase(name: id); return }
        var placement = DrawGeometry.place(spec, mapping: mapping, element: element?.frame, bounds: bounds)
        if spec.shape == .answer && spec.nums.isEmpty {
            placement = DrawPlacement(rect: CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0))
        }
        guard let place = placement else { throw Problem("No drawing location") }
        if spec.shape == .erase { overlay.store.erase(touching: place.rect); return }
        if let pid = element?.pid ?? Apps.frontmost?.processIdentifier,
           Access.allowed(pid), SecureFields.covers(place, shape: spec.shape, fields: SecureFields.rects(pid: pid)) {
            throw Problem("Drawing overlaps a secure field")
        }
        try overlay.store.add(DrawItem(spec: spec, place: place, start: BuddyModel.now, onElement: element != nil), element: element)
        guard timer == nil else { return }
        activeOverlay = overlay
        overlay.show()
        let t = Timer(timeInterval: 1/30, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                guard let current = self.activeOverlay else { t.invalidate(); return }
                current.advanceTern()
                if current.store.items.isEmpty {
                    current.hide()
                    self.activeOverlay = nil
                    t.invalidate()
                    self.timer = nil
                    if !self.active { self.onIdle?() }
                }
            }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }
}

// Check cancellation between native events. Freefall rolls an interrupted
// drag back to its origin and releases held buttons and keys via this poster.
final class InterruptiblePoster: EventPoster {
    private let downstream: EventPoster
    private var origin: (Double?, Double?)?
    private var pointer: (Double?, Double?)?
    // When Tern itself last pressed Esc, so that it isn't taken for the user's.
    nonisolated(unsafe) static var escaped: ContinuousClock.Instant?

    init(_ downstream: EventPoster) { self.downstream = downstream }

    func post(_ e: OSEvent, to target: PostTarget) throws {
        if Task.isCancelled, e.kind != .keyUp && e.kind != .mouseUp {
            guard e.kind == .mouseDrag, let origin, origin == (e.x, e.y) else { throw CancellationError() }
        }
        if e.keyCode == 53 { Self.escaped = .now }
        try downstream.post(e, to: target)
        if e.x != nil && e.y != nil { pointer = (e.x, e.y) }
        if e.kind == .mouseDown { origin = pointer }
        if e.kind == .mouseUp { origin = nil }
    }
}

// One executor lives for the turn, so modifiers, focus and the last targeted
// process survive between commands. Its methods run off the main run loop.
final class Desktop {
    let executor: Executor
    let map: Mapping
    let pointer: (x: Int, y: Int)
    let mode: InputMode
    var screen = Screen()
    var lastRead = ""
    var onAction: ((String, CGPoint?) -> Void)?
    var watcher: Watcher?
    var answered = false
    // How long a named control may take to appear.
    var patience = Duration.zero
    // Live mode answers through the microphone's own engine instead.
    var say: (String) async -> Void = { await Ink.shared.speak($0) }
    // Says that macOS is asking about an app, and nil once that is over.
    var onAccess: ((String?) async -> Void)?
    // Asks before a send, delete or payment: what it is, what goes out and the app.
    var confirm: ((String, String, String) async -> Bool)?
    private var exposed = Set<pid_t>()
    var shortcuts: (pid: pid_t, names: [String: String])?

    deinit { watcher?.stop() }

    // macOS waits six seconds for each question to an app that is stuck, and a screen takes dozens.
    private static let wait: Float = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)
        return 1.5
    }()

    // Says so when an app has stopped answering, often because macOS is asking the user something about it.
    static func silent(_ pid: pid_t) -> String? {
        let start = ContinuousClock.now, limit = Double(wait)
        var role: CFTypeRef?
        // An app that is still starting fails at once. Only one that is stuck uses up the time.
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXRoleAttribute as CFString, &role) == .cannotComplete,
              ContinuousClock.now - start >= .seconds(limit * 0.9) else { return nil }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "The app"
        return "\(name) isn’t answering. macOS may be waiting for your reply to a question about it."
    }

    init(_ mode: InputMode, _ target: String?) {
        self.mode = mode
        _ = Self.wait
        let poster = mode == .drive || mode == .background ? InterruptiblePoster(CGEventPoster()) : nil
        executor = Executor(mode: mode, targetApp: target, poster: poster)
        executor.menuBarPanelPID = {
            guard Apps.menuBarPanelApp() != nil else { return nil }
            return Self.panel(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        }
        // Speech splits names. "quick time" and "text edit" are one app each.
        let exact = executor.resolveOpen
        executor.resolveOpen = { name in
            let apps = Executor.installedApplications() + Web.browsers
            func called(_ name: String) -> OpenTarget? { apps.first { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }.map { .app(path: $0.path) } }
            if let target = called(name) ?? exact(name) { return target }
            guard name.contains(" "), let close = try? Blood.installed(name, apps.map { $0.deletingPathExtension().lastPathComponent }), !close.isEmpty else { return nil }
            return called(close)
        }
        let opensLinks = executor.isBrowser
        executor.isBrowser = { opensLinks($0, $1) && Web.isBrowser($0) }
        executor.targetBrowser = { [weak executor] in
            guard let executor, let target = executor.targetApp else { return nil }
            let app: URL?
            if let running = Apps.find(target)?.bundleURL { app = running }
            else if case .app(let path) = executor.resolveOpen(target) { app = URL(fileURLWithPath: path) }
            else { return nil }
            guard let app, executor.isBrowser(app, Web.sample) else { return nil }
            return app
        }
        let p = Displays.pointer
        let display = Displays.containing(p) ?? Displays.main
        map = Mapping(shotW: Int(display.widthPt), shotH: Int(display.heightPt), display: display)
        pointer = map.toShot(p.x, p.y) ?? (0,0)
    }

    // A menu bar app with an open panel gets the commands. A tooltip is no panel, and one can stay up for hours.
    // AppKit puts tooltips two levels above menus.
    static func panel(_ windows: [[String: Any]], app: (pid_t) -> (bundle: String?, accessory: Bool) = {
        let app = NSRunningApplication(processIdentifier: $0)
        return (app?.bundleIdentifier, app?.activationPolicy == .accessory)
    }) -> pid_t? {
        let tooltip = Int(CGWindowLevelForKey(.popUpMenuWindow)) + 2
        let shown = windows.compactMap { window -> ScreenTableFilter.PanelWindow? in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer != tooltip,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            let owner = app(pid)
            return .init(pid: pid, rect: rect, layer: layer, alpha: (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                         bundle: owner.bundle, accessory: owner.accessory)
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ScreenTableFilter.menuBarPanel(shown, displays: ids.prefix(Int(count)).map(CGDisplayBounds), menuBarHeight: 38,
                                              front: Apps.frontmost?.processIdentifier, own: getpid())
    }

    func observe() async throws -> String {
        try await admit()
        return scan()
    }

    // Looks without asking for anything.
    func scan() -> String {
        screen = Screen(executor, map)
        if let pid = screen.pid, Access.allowed(pid), exposed.insert(pid).inserted, Executor.exposePage(of: pid) {
            // Asked just now. Wait for the page to join the window's own controls.
            let bare = screen.entries.count, deadline = ContinuousClock.now + .milliseconds(800)
            while screen.entries.count <= bare && ContinuousClock.now < deadline {
                usleep(60_000)
                screen = Screen(executor, map)
            }
        }
        return screen.text + screen.annotations + lastRead
    }

    var aliases = AppNames.load()
    var correctTerm: (String) -> String = { $0 }
    var folders = Folders()

    func parse(_ line: String, correctNames: Bool = true) throws -> Command {
        if correctNames && line.hasPrefix("@folder ") {
            let path = try JSONDecoder().decode(String.self, from: Data(line.dropFirst(8).utf8))
            return .open(target: try folders.resolve(path).path)
        }
        if line.hasPrefix("type "), let data = String(line.dropFirst(5)).data(using: .utf8),
           let value = try? JSONDecoder().decode(String.self, from: data), !value.isEmpty {
            return .type(text: value)
        }
        guard let parsed = CommandParser.parse(line, width: map.shotW, height: map.shotH) else {
            throw Problem("Unknown command: \(line)")
        }
        switch parsed.result {
        case .rejected(let why): throw Problem(why)
        case .command(.open(let name)) where correctNames:
            let target = AppNames.resolve(Web.link(name) == nil ? correctTerm(name) : name, aliases: aliases)
            return .open(target: Web.link(target)?.absoluteString ?? target)
        case .command(let c): return c
        }
    }

    var namedReference: ControlReference?

    func named(_ line: String) async throws -> String {
        namedReference = nil
        let chunks = line.split(separator: " ", maxSplits: 2)
        guard chunks.count == 3 else { throw Problem("Missing label") }
        let label = try JSONDecoder().decode(String.self, from: Data(chunks[2].utf8))
        let op = String(chunks[1])
        _ = try await observe()
        // A preview never asks macOS, so it says what is in the way instead.
        if let app = screen.pid.flatMap(NSRunningApplication.init), !Access.allowed(app.processIdentifier) { throw Problem(Access.refused(app.localizedName ?? "this app")) }
        var id = try Blood.match(label, screen.labels)
        let deadline = ContinuousClock.now + patience
        while id.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(80))
            _ = try await observe()
            id = try Blood.match(label, screen.labels)
        }
        if id == "?" && (op == "click" || op == "focus") {
            let role = op == "click" ? "Button" : "TextField"
            let candidate = try Blood.match(label + " " + role, screen.labels)
            if !candidate.isEmpty { id = candidate }
        }
        if id == "?" { throw Problem("Several controls match \(label). List controls and specify #N.") }
        if !id.isEmpty {
            guard let index = Int(id) else { throw Problem("Missing control") }
            namedReference = screen.reference(index)
            return try targetLine(op, index)
        }
        guard executor.targetApp == nil, mode != .background, CGPreflightScreenCaptureAccess() else {
            throw Problem("No visible control named \(label)", lookup: .control(op, label))
        }
        let d = map.display
        let r = CGRect(x: d.x, y: d.y, width: d.widthPt, height: d.heightPt)
        let words = try Screen.read(await Screen.capture(r), in: r)
        let hits = words.filter { $0.0.localizedCaseInsensitiveCompare(label) == .orderedSame }
        guard hits.count == 1, let hit = hits.first, let pt = map.toShot(hit.1.midX,hit.1.midY),
              screen.pid == executor.elementApp() else { throw Problem("No unique visible label for \(label)", lookup: hits.isEmpty ? .control(op, label) : nil) }
        if op == "right" { return "click \(pt.x) \(pt.y) right" }
        if ["highlight","circle","box","ellipse","underline","arrow","label"].contains(op) {
            return try mark(op, hit.1, label)
        }
        return "\(op == "focus" ? "click" : op) \(pt.x) \(pt.y)"
    }

    func targetLine(_ op: String, _ id: Int, caption: String = "") throws -> String {
        guard let entry = screen.entries[id], screen.pid == executor.elementApp(),
              ElementReader.snapshot(entry.ref) == entry.snapshot else {
            throw Problem("Target changed. Refresh the controls.")
        }
        if op == "right" || op == "double" {
            guard let c = entry.snapshot.center, let pt = map.toShot(c.x,c.y) else { throw Problem("Target off display") }
            return op == "right" ? "click \(pt.x) \(pt.y) right" : "double \(pt.x) \(pt.y)"
        }
        if op == "underline" {
            guard let frame = entry.ref.frame else { throw Problem("Missing text bounds") }
            return try mark(op, frame, "")
        }
        if op == "step" && caption.isEmpty { return "step \(stepNumber) #\(id)" }
        if op == "label" || op == "step" {
            let text = caption.isEmpty ? (entry.info.title ?? entry.info.label ?? "Here") : caption
            let quoted = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
            return "\(op == "step" ? "step \(stepNumber)" : op) #\(id) \(quoted)"
        }
        return "\(op) #\(id)"
    }

    var stepNumber = 1

    private func mark(_ op: String, _ rect: CGRect, _ label: String) throws -> String {
        guard let a = map.toShot(rect.minX,rect.minY), let b = map.toShot(rect.maxX,rect.maxY+2) else {
            throw Problem("Target off display")
        }
        let w = b.x-a.x, h = b.y-a.y
        switch op {
        case "underline": return "line \(a.x) \(b.y) \(b.x) \(b.y)"
        case "circle": return "circle \(a.x+w/2) \(a.y+h/2) \(max(w,h)/2+4)"
        case "arrow": return "arrow \(max(0,a.x-45)) \(max(0,a.y-32)) \(a.x) \(a.y+h/2)"
        case "label": return "label \(a.x) \(b.y) " + String(decoding: try JSONEncoder().encode(label), as: UTF8.self)
        default: return "\(op) \(a.x) \(a.y) \(w) \(h)"
        }
    }

    func perform(_ cmd: Command) async throws -> String {
        try Task.checkCancellation()
        if cmd.isMutating { lastRead = "" }
        if mode == .guide && !cmd.isGuideSafe { throw Problem("Guide only points and explains") }
        if let id = cmd.element, screen.entries[id] == nil { _ = try await observe() }
        let entry = cmd.element.flatMap { screen.entries[$0] }
        if cmd.element != nil && entry == nil { throw Problem("Missing control. Refresh with list controls.") }
        if let onAction {
            let center = entry?.snapshot.center ?? cmd.point.map { map.toGlobal(Double($0.x), Double($0.y)) }
            let label = entry?.info.title ?? entry?.info.label ?? ""
            let context = screen.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
            onAction([context, "\(cmd.verb.capitalized) \(label)"].compactMap { $0 }.joined(separator: " · "), center.map { CGPoint(x: $0.x, y: $0.y) })
        }
        try Task.checkCancellation()
        if mode != .dryRun {
            if cmd.isShow {
                try await Ink.shared.draw(cmd, mapping: map, element: entry?.ref)
                return "overlay"
            }
            switch cmd {
            case .wait(let ms): try await Task.sleep(for: .milliseconds(ms)); return "waited"
            case .say(let text): await say(text); return text
            case .done(let text), .note(let text): return text
            case .inspect(let x, let y, let w, let h), .copyRegion(let x, let y, let w, let h):
                let r = CGRect(x: map.display.x + Double(x), y: map.display.y + Double(y), width: Double(w), height: Double(h))
                let image = try await Screen.capture(r)
                try Task.checkCancellation()
                if case .copyRegion = cmd { return try check(executor.copyPicture(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))) }
                lastRead = try Screen.read(image, in: r).map { "\(Int($0.1.midX - map.display.x)),\(Int($0.1.midY - map.display.y)) \($0.0)" }.joined(separator: "\n")
                return lastRead
            default: break
            }
            if cmd.isMutating, cmd.verb != "open" { try await admit() }
        }
        try Task.checkCancellation()
        answered = false
        let question = try await approve(cmd, entry)
        if let e = entry {
            return try await observing(e.ref) {
                try check(executor.executeElement(cmd, node: e.ref, expected: e.snapshot, mapping: map))
            } + question
        }
        guard case .open(let target) = cmd else {
            guard ["click", "double", "drag", "scroll", "type", "press"].contains(cmd.verb) else { return try check(executor.execute(cmd, mapping: map)) }
            let result = try await observing { executor.execute(cmd, mapping: map) }
            if result.observed["confirm"] == Executor.unconfirmed { answered = false }
            return try check(result) + question
        }
        let result = executor.execute(cmd, mapping: map)

        // A timed-out launch may still complete, so only a missing app is looked up again.
        if !result.ok && result.error == "open_not_found" {
            throw Problem("Couldn’t find “\(target)”. Check the name or add an app correction in Settings.", lookup: .application(target))
        }
        _ = try check(result)
        if mode == .dryRun { return "Would open \(target)" }
        if mode == .drive, result.observed["open"] == "app", let bundle = executor.openedApp {
            // The launch callback can arrive before the app appears in the
            // workspace. Check the actual bundle before any following keys.
            let expected = bundle.resolvingSymlinksInPath().standardizedFileURL
            let deadline = ContinuousClock.now + .seconds(3)
            var activated = false
            while Apps.frontmost?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL != expected {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw Problem("Couldn’t verify \(target) in front. No keys sent.")
                }
                if !activated, let app = NSWorkspace.shared.runningApplications.first(where: {
                    $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == expected
                }) { activated = app.activate() }
                try await Task.sleep(for: .milliseconds(40))
            }
        } else if mode == .drive, let app = result.observed["opened_app"],
           Apps.frontmost?.localizedName != app {
            guard let opened = Apps.find(app), opened.activate() else { throw Problem("Could not bring \(app) forward") }
            let deadline = ContinuousClock.now + .seconds(3)
            while Apps.frontmost?.processIdentifier != opened.processIdentifier {
                guard ContinuousClock.now < deadline else { throw Problem("Waiting for \(app) to come forward. No keys sent.") }
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        try await ready()
        return "Opened \(target)"
    }

    // Send, Delete and Pay wait for a yes. Everything else just runs.
    private func approve(_ cmd: Command, _ entry: ElementEntry<AXNode>?) async throws -> String {
        switch cmd {
        case .press(let keys): return try await approve("press", keys.joined(separator: "+"))
        case .type(let text), .typeElement(_, let text): return text.hasSuffix("\n") ? try await approve("press", "return") : ""
        case .pressElement: return try await approve("click", entry?.info.title ?? entry?.info.label ?? "")
        case .click(let x, let y, _, _):
            guard mode != .dryRun, let pid = executor.elementApp() else { return "" }
            let point = map.toGlobal(Double(x), Double(y))
            let hit = AXNode.application(pid: pid).element(at: CGPoint(x: point.x, y: point.y))
            return try await approve("click", [hit?.title, hit?.label, hit?.parent?.title].compactMap { $0 }.first { !$0.isEmpty } ?? "")
        default: return ""
        }
    }

    @discardableResult func approve(_ kind: String, _ target: String) async throws -> String {
        guard mode != .guide else { return "" }
        let pid = executor.elementApp(), app = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? ""
        var what = "", control = kind == "click" ? target : ""
        if kind == "click" { what = try Blood.consequence(kind, target) }
        else if target.contains("+") || target == "return" || target == "enter" {
            let field = pid.flatMap { AXNode.application(pid: $0).focused }.flatMap { AXNode.textRoles.contains($0.role) ? $0 : nil }
            let typing = field?.value?.isEmpty == false
            // The app's own menu says what a shortcut does.
            if let command = command(for: target.components(separatedBy: "+")), !(typing && command.isEmpty) {
                what = try Blood.consequence("click", command)
                control = command
            }
            if what.isEmpty, typing, let field {
                if screen.pid != pid || screen.entries.isEmpty { _ = try await observe() }
                let sendable = try screen.entries.values.contains { try $0.actionable && Blood.consequence("click", $0.name ?? "") == "send" }
                let about = [field.title, field.label, field.string("AXPlaceholderValue") ?? ""].joined(separator: " ")
                what = try Blood.consequence(kind, target, field: about, typing: true, sendable: sendable)
                control = field.value ?? ""
            }
        }
        guard !what.isEmpty else { return "" }
        if mode == .dryRun { return " · asks before it will \(what)" }
        guard let confirm else { throw Problem("Tern needs a yes before it can \(what). Run it from the app, or start with --yes.") }
        let yes = await confirm(what, control, app)
        try Task.checkCancellation()
        guard yes else { throw Declined() }
        guard executor.elementApp() == pid else { throw Problem("\(app) is no longer in front. Nothing was \(what == "pay" ? "paid" : what == "send" ? "sent" : "deleted").") }
        return ""
    }

    func check(_ result: ExecOutcome) throws -> String {
        guard result.ok else { throw Problem(result.error ?? "Execution failed") }
        return mode == .dryRun ? "dry-run (\(result.planned.count) events)" : result.via
    }
}

extension Screen {
    // Capture only the chosen window. Avoid copying a full Retina desktop or
    // unrelated windows into the on-device model's prompt.
    func windowImage() async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess(), let pid else { throw Problem("Window capture needs Screen Recording access and a target app") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 1 && $0.frame.height > 1
        }) else { throw Problem("No visible window in the target app") }
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.width = Int(w.frame.width.rounded(.up))
        config.height = Int(w.frame.height.rounded(.up))
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: config)
    }
}
