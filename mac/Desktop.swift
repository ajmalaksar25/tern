import AppKit
import AVFoundation
import FreefallCore
import FreefallClient
import ScreenCaptureKit
import Vision

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Screen {
    var entries: [Int: ElementEntry<AXNode>] = [:]
    var labels = ""
    var text = ""
    var pid: pid_t?

    init() {}
    init(_ executor: Executor, _ mapping: Mapping) {
        guard let id = executor.elementApp(), let app = NSRunningApplication(processIdentifier: id) else { return }
        pid = id
        text = "\(app.localizedName ?? "App") \(mapping.shotW)x\(mapping.shotH)\n"
        guard AXPermission.trusted else { return }
        let table = ElementReader.table(of: app, mapping: mapping)
        for entry in table.entries {
            let e = entry.info
            guard let id = e.n, e.enabled != false, !e.role.contains("Secure") else { continue }
            entries[id] = entry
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

    static func read(_ image: CGImage, in r: CGRect) throws -> [(String, CGPoint)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let word = item.topCandidates(1).first else { return nil }
            return (word.string, CGPoint(x: r.minX + item.boundingBox.midX * r.width,
                                         y: r.minY + (1 - item.boundingBox.midY) * r.height))
        }
    }
}

@MainActor final class Ink: NSObject, AVSpeechSynthesizerDelegate {
    var onIdle: (() -> Void)?
    static let shared = Ink()
    private var activeOverlay: DrawOverlayController?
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
           SecureFields.covers(place, shape: spec.shape, fields: SecureFields.rects(pid: pid)) {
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

    init(_ downstream: EventPoster) { self.downstream = downstream }

    func post(_ e: OSEvent, to target: PostTarget) throws {
        if Task.isCancelled, e.kind != .keyUp && e.kind != .mouseUp {
            guard e.kind == .mouseDrag, let origin, origin == (e.x, e.y) else { throw CancellationError() }
        }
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

    init(_ mode: InputMode, _ target: String?) {
        self.mode = mode
        let poster = mode == .drive || mode == .background ? InterruptiblePoster(CGEventPoster()) : nil
        executor = Executor(mode: mode, targetApp: target, poster: poster)
        let p = Displays.pointer
        let display = Displays.containing(p) ?? Displays.main
        map = Mapping(shotW: Int(display.widthPt), shotH: Int(display.heightPt), display: display)
        pointer = map.toShot(p.x, p.y) ?? (0,0)
    }

    func observe() -> String {
        screen = Screen(executor, map)
        return screen.text + lastRead
    }

    var aliases = AppNames.load()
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
            return .open(target: AppNames.resolve(name, aliases: aliases))
        case .command(let c): return c
        }
    }

    func named(_ line: String) async throws -> String {
        let chunks = line.split(separator: " ", maxSplits: 2)
        guard chunks.count == 3 else { throw Problem("Missing label") }
        let label = try JSONDecoder().decode(String.self, from: Data(chunks[2].utf8))
        let op = String(chunks[1])
        _ = observe()
        var id = try Blood.match(label, screen.labels)
        if id == "?" && (op == "click" || op == "focus") {
            let role = op == "click" ? "Button" : "TextField"
            let candidate = try Blood.match(label + " " + role, screen.labels)
            if !candidate.isEmpty { id = candidate }
        }
        if id == "?" { throw Problem("Several controls match \(label). List controls and specify #N.") }
        if !id.isEmpty {
            if op == "right" || op == "double" {
                guard let index = Int(id), let entry = screen.entries[index],
                      let center = entry.snapshot.center, let pt = map.toShot(center.x, center.y),
                      screen.pid == executor.elementApp(), ElementReader.snapshot(entry.ref) == entry.snapshot else {
                    throw Problem("Target moved or is off display. Refresh the controls.")
                }
                return op == "right" ? "click \(pt.x) \(pt.y) right" : "double \(pt.x) \(pt.y)"
            }
            return "\(op) #\(id)"
        }
        guard executor.targetApp == nil, mode != .background, CGPreflightScreenCaptureAccess() else {
            throw Problem("No visible control named \(label)")
        }
        let d = map.display
        let r = CGRect(x: d.x, y: d.y, width: d.widthPt, height: d.heightPt)
        let words = try Screen.read(await Screen.capture(r), in: r)
        let hits = words.filter { $0.0.localizedCaseInsensitiveCompare(label) == .orderedSame }
        guard hits.count == 1, let hit = hits.first, let pt = map.toShot(hit.1.x,hit.1.y),
              screen.pid == executor.elementApp() else { throw Problem("No unique visible label for \(label)") }
        if op == "right" { return "click \(pt.x) \(pt.y) right" }
        if op == "circle" || op == "highlight" { return "circle \(pt.x) \(pt.y) 28" }
        return "\(op == "focus" ? "click" : op) \(pt.x) \(pt.y)"
    }

    func perform(_ cmd: Command) async throws -> String {
        try Task.checkCancellation()
        if cmd.isMutating { lastRead = "" }
        if mode == .guide && !cmd.isGuideSafe { throw Problem("Guide only points and explains") }
        if let id = cmd.element, screen.entries[id] == nil { _ = observe() }
        let entry = cmd.element.flatMap { screen.entries[$0] }
        if cmd.element != nil && entry == nil { throw Problem("Missing control. Refresh with list controls.") }
        if let onAction {
            let center = entry?.snapshot.center ?? cmd.point.map { map.toGlobal(Double($0.x), Double($0.y)) }
            let label = entry?.info.title ?? entry?.info.label ?? ""
            onAction("\(cmd.verb.capitalized) \(label)", center.map { CGPoint(x: $0.x, y: $0.y) })
        }
        try Task.checkCancellation()
        if mode != .dryRun {
            if cmd.isShow {
                try await Ink.shared.draw(cmd, mapping: map, element: entry?.ref)
                return "overlay"
            }
            switch cmd {
            case .wait(let ms): try await Task.sleep(for: .milliseconds(ms)); return "waited"
            case .say(let text): await Ink.shared.speak(text); return text
            case .done(let text), .note(let text): return text
            case .inspect(let x, let y, let w, let h), .copyRegion(let x, let y, let w, let h):
                let r = CGRect(x: map.display.x + Double(x), y: map.display.y + Double(y), width: Double(w), height: Double(h))
                let image = try await Screen.capture(r)
                try Task.checkCancellation()
                if case .copyRegion = cmd { return try check(executor.copyPicture(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))) }
                lastRead = try Screen.read(image, in: r).map { "\(Int($0.1.x - map.display.x)),\(Int($0.1.y - map.display.y)) \($0.0)" }.joined(separator: "\n")
                return lastRead
            default: break
            }
            if cmd.isMutating, !AXPermission.trusted, cmd.verb != "open" { throw Problem("Allow Accessibility in System Settings") }
        }
        try Task.checkCancellation()
        if let e = entry {
            return try check(executor.executeElement(cmd, node: e.ref, expected: e.snapshot, mapping: map))
        }
        var result = executor.execute(cmd, mapping: map)
        guard case .open(let target) = cmd else { return try check(result) }

        // Retry only a missing app. A timed-out launch may still complete.
        // Go through the executor again so preview and target checks still apply.
        var destination = target
        if !result.ok && result.error == "open_not_found" {
            switch target.lowercased() {
            case "telegram", "telegram app", "telegram desktop":
                try Task.checkCancellation()
                destination = "Telegram Web"
                result = executor.execute(.open(target: "https://web.telegram.org/"), mapping: map)
            default:
                throw Problem("Couldn’t find “\(target)”. Check the name or add an app correction in Settings.")
            }
        }
        _ = try check(result)
        if mode == .dryRun { return "Would open \(destination)" }
        if mode == .drive, let app = result.observed["opened_app"],
           Apps.frontmost?.localizedName != app {
            guard let opened = Apps.find(app), opened.activate() else { throw Problem("Could not bring \(app) forward") }
            let deadline = ContinuousClock.now + .seconds(3)
            while Apps.frontmost?.processIdentifier != opened.processIdentifier {
                guard ContinuousClock.now < deadline else { throw Problem("Waiting for \(app) to come forward. No keys sent.") }
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        return "Opened \(destination)"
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
