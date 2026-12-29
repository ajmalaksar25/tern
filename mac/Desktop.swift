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
            for item in [e.title, e.label, e.placeholder, e.help, e.value, e.id] {
                guard let item, !item.isEmpty else { continue }
                let clean = item.components(separatedBy: .controlCharacters).joined(separator: " ")
                if !names.contains(clean) { names.append(clean) }
            }
            labels += "\(id)\t\(names.joined(separator: "\t"))\n"
            text += "#\(id) \(e.role.dropFirst(2)) \(e.x),\(e.y) \(names.first ?? "")\n"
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

@MainActor final class Ink {
    static let shared = Ink()
    private let overlay = DrawOverlayController()
    private var timer: Timer?
    private let speaker = AVSpeechSynthesizer()

    func speak(_ text: String) { speaker.speak(AVSpeechUtterance(string: text)) }

    func clear() {
        timer?.invalidate()
        timer = nil
        overlay.store.clear(byUser: true)
        overlay.hide()
        speaker.stopSpeaking(at: .immediate)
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
        overlay.show()
        let t = Timer(timeInterval: 1/30, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                self.overlay.advanceSlipstream()
                if self.overlay.store.items.isEmpty { self.overlay.hide(); t.invalidate(); self.timer = nil }
            }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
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

    init(_ mode: InputMode, _ target: String?) {
        self.mode = mode
        executor = Executor(mode: mode, targetApp: target)
        let p = Displays.pointer
        let display = Displays.containing(p) ?? Displays.main
        map = Mapping(shotW: Int(display.widthPt), shotH: Int(display.heightPt), display: display)
        pointer = map.toShot(p.x, p.y) ?? (0,0)
    }

    func observe() -> String {
        screen = Screen(executor, map)
        return screen.text + lastRead
    }

    func parse(_ line: String) throws -> Command {
        guard let parsed = CommandParser.parse(line, width: map.shotW, height: map.shotH) else {
            throw Problem("Unknown command: \(line)")
        }
        switch parsed.result {
        case .rejected(let why): throw Problem(why)
        case .command(let c): return c
        }
    }

    func named(_ line: String) async throws -> String {
        let chunks = line.split(separator: " ", maxSplits: 2)
        guard chunks.count == 3 else { throw Problem("Missing label") }
        let label = try JSONDecoder().decode(String.self, from: Data(chunks[2].utf8))
        let op = String(chunks[1])
        _ = observe()
        let id = try Blood.match(label, screen.labels)
        if id == "?" { throw Problem("Several controls match \(label). List controls and specify #N.") }
        if !id.isEmpty { return "\(op) #\(id)" }
        guard executor.targetApp == nil, mode != .background, CGPreflightScreenCaptureAccess() else {
            throw Problem("No visible control named \(label)")
        }
        let d = map.display
        let r = CGRect(x: d.x, y: d.y, width: d.widthPt, height: d.heightPt)
        let words = try Screen.read(await Screen.capture(r), in: r)
        let hits = words.filter { $0.0.localizedCaseInsensitiveCompare(label) == .orderedSame }
        guard hits.count == 1, let hit = hits.first, let pt = map.toShot(hit.1.x,hit.1.y),
              screen.pid == executor.elementApp() else { throw Problem("No unique visible label for \(label)") }
        if op == "circle" || op == "highlight" { return "circle \(pt.x) \(pt.y) 28" }
        return "\(op == "focus" ? "click" : op) \(pt.x) \(pt.y)"
    }

    func perform(_ cmd: Command) async throws -> String {
        try Task.checkCancellation()
        if mode == .guide && !cmd.isGuideSafe { throw Problem("Guide only points and explains") }
        if let id = cmd.element, screen.entries[id] == nil { _ = observe() }
        let entry = cmd.element.flatMap { screen.entries[$0] }
        if cmd.element != nil && entry == nil { throw Problem("Missing control. Refresh with list controls.") }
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
        return try check(executor.execute(cmd, mapping: map))
    }

    func check(_ result: ExecOutcome) throws -> String {
        guard result.ok else { throw Problem(result.error ?? "Execution failed") }
        return mode == .dryRun ? "dry-run (\(result.planned.count) events)" : result.via
    }
}
