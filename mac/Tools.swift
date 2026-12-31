import AppKit
import AudioToolbox
import EventKit
import FreefallClient
import FreefallCore
import FoundationModels

// Outcomes the Mac can reach and read back without steering a window.
enum SystemControl {
    private static func symbol<T>(_ library: String, _ name: String, _ type: T.Type) throws -> T {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/\(library).framework/\(library)", RTLD_LAZY),
              let found = dlsym(handle, name) else { throw Problem("This macOS version doesn’t let Tern change that setting.") }
        return unsafeBitCast(found, to: type)
    }

    static var dark: Bool { get throws { try symbol("SkyLight", "SLSGetAppearanceThemeLegacy", (@convention(c) () -> Bool).self)() } }
    static func setDark(_ on: Bool) throws {
        try symbol("SkyLight", "SLSSetAppearanceThemeLegacy", (@convention(c) (Bool) -> Void).self)(on)
    }

    private static func output() throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0
        else { throw Problem("No sound output found.") }
        return device
    }

    private static func sound<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ empty: T, set next: T? = nil) throws -> T {
        let device = try output()
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value = next ?? empty, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            if next != nil {
                let failure = AudioObjectSetPropertyData(device, &address, 0, nil, size, bytes.baseAddress!)
                if failure != noErr { return failure }
            }
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { throw Problem("This sound output has no volume control.") }
        return value
    }

    static func volume(_ next: Float32? = nil) throws -> Float32 { try sound(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0), set: next) }
    static func muted(_ next: Bool? = nil) throws -> Bool { try sound(kAudioDevicePropertyMute, UInt32(0), set: next.map { $0 ? 1 : 0 }) == 1 }

    static func brightness(_ next: Float? = nil) throws -> Float {
        let display = CGMainDisplayID()
        if let next, try symbol("DisplayServices", "DisplayServicesSetBrightness", (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)(display, next) != 0 {
            throw Problem("This display has no brightness control.")
        }
        var value: Float = 0
        guard try symbol("DisplayServices", "DisplayServicesGetBrightness", (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)(display, &value) == 0
        else { throw Problem("This display has no brightness control.") }
        return value
    }

    // Pages of System Settings, by the names macOS gives them.
    static func pages() -> [(name: String, id: String)] {
        let folder = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions")
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { url in
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  let point = (bundle.infoDictionary?["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String,
                  point.contains("Settings") else { return nil }
            let name = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] ?? bundle.infoDictionary?["CFBundleDisplayName"]) as? String
            return (name ?? url.deletingPathExtension().lastPathComponent, id)
        }
    }
}

struct Renaming: Equatable {
    var folder: URL
    var pairs: [(from: String, to: String)]
    static func == (a: Self, b: Self) -> Bool { a.folder == b.folder && a.pairs.map(\.to) == b.pairs.map(\.to) }

    // "trip-1" numbers every file in Finder's name order and keeps extensions.
    init(_ folder: URL, first: String) throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false }
            .map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !files.isEmpty else { throw Problem("\(folder.lastPathComponent) has no files to rename.") }
        let number = String(first.reversed().prefix { $0.isNumber }.reversed())
        let stem = first.dropLast(number.count), start = Int(number) ?? 1
        guard !first.contains("/"), !first.hasPrefix(".") else { throw Problem("“\(first)” can’t be a file name.") }
        self.folder = folder
        pairs = files.enumerated().map { index, name in
            let ending = (name as NSString).pathExtension
            let digits = String(start + index)
            let padded = String(repeating: "0", count: max(0, number.count - digits.count)) + digits
            return (name, "\(stem)\(padded)" + (ending.isEmpty ? "" : ".\(ending)"))
        }
        let taken = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)).subtracting(files)
        if let clash = pairs.first(where: { taken.contains($0.to) }) { throw Problem("\(folder.lastPathComponent) already has \(clash.to). Nothing was renamed.") }
    }

    // Two passes, so trip-2 can take the place of a file that is itself moving.
    // A failure puts every file back.
    func apply(undo: Bool = false) throws {
        let fm = FileManager.default, mark = ".tern-\(UUID().uuidString)-"
        let moves = undo ? pairs.map { (from: $0.to, to: $0.from) } : pairs
        var done = [(URL, URL)]()
        func move(_ a: String, _ b: String) throws {
            let from = folder.appendingPathComponent(a), to = folder.appendingPathComponent(b)
            try fm.moveItem(at: from, to: to)
            done.append((from, to))
        }
        do {
            for (index, pair) in moves.enumerated() { try move(pair.from, mark + "\(index)") }
            for (index, pair) in moves.enumerated() { try move(mark + "\(index)", pair.to) }
        } catch {
            for (from, to) in done.reversed() { try? fm.moveItem(at: to, to: from) }
            throw error
        }
        let now = Set(try fm.contentsOfDirectory(atPath: folder.path))
        guard moves.allSatisfy({ now.contains($0.to) }) else { throw Problem("Couldn’t confirm the new names in \(folder.lastPathComponent).") }
    }
}

struct Reminder: Equatable {
    var title: String
    var due: Date?
    var timed = false

    // Take the date out of "call the bank tomorrow at 9" and keep the rest.
    init(_ text: String) {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for lead in ["remind me to ", "remind me ", "to "] where body.lowercased().hasPrefix(lead) { body.removeFirst(lead.count); break }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)), let range = Range(match.range, in: body) {
            due = match.date
            let said = body[range].lowercased()
            timed = said.contains { $0.isNumber } || ["noon", "midnight", "morning", "afternoon", "evening", "tonight"].contains { said.contains($0) }
            body.removeSubrange(range)
        }
        body = body.split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;"))
        for tail in [" on", " at", " by", " for"] where body.lowercased().hasSuffix(tail) { body.removeLast(tail.count) }
        for lead in ["on to ", "at to ", "to "] where body.lowercased().hasPrefix(lead) { body.removeFirst(lead.count); break }
        title = body.prefix(1).uppercased() + body.dropFirst()
    }

    var described: String { title + (due.map { " · " + $0.formatted(date: .abbreviated, time: timed ? .shortened : .omitted) } ?? "") }

    func save() async throws {
        let store = EKEventStore()
        guard try await store.requestFullAccessToReminders() else { throw Problem("Allow Tern to use Reminders in System Settings → Privacy & Security.") }
        let item = EKReminder(eventStore: store)
        item.title = title
        item.calendar = store.defaultCalendarForNewReminders()
        if let due {
            item.dueDateComponents = Calendar.current.dateComponents(timed ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: due)
            if timed { item.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        try store.save(item, commit: true)
        guard (EKEventStore().calendarItem(withIdentifier: item.calendarItemIdentifier) as? EKReminder)?.title == title else {
            throw Problem("Couldn’t confirm the reminder.")
        }
    }
}

extension Agent {
    // Steps only the planner writes. Returns nil for any other line.
    func direct(_ step: String, _ goal: String) async throws -> String? {
        guard step.hasPrefix("@") else { return nil }
        let space = step.firstIndex(of: " ") ?? step.endIndex
        let name = step[..<space], rest = String(step[space...].dropFirst())
        let preview = desk.mode == .dryRun
        func text() throws -> String { try JSONDecoder().decode(String.self, from: Data(rest.utf8)) }
        guard ["@answer", "@look"].contains(name) || desk.mode != .guide || !Self.tools.contains(String(name)) else {
            throw Problem("Guide only points and explains")
        }
        switch name {
        case "@answer": return try await describe(text())
        case "@look": return preview ? "Would look at the screen and \(try text())" : try await reason(text())
        case "@setting": return try await setting(rest)
        case "@menu": return try await menu(text())
        case "@window": return try await switchTo(text())
        case "@save": return try await save(text())
        case "@submit":
            if preview { return "Would start the search" }
            _ = desk.observe()
            if let id = Int(try Blood.match("Search Button", desk.screen.labels)) { return try await desk.perform(.pressElement(n: id)) }
            return try await desk.perform(.press(keys: ["return"]))
        case "@scroll": return try await desk.perform(desk.parse(Blood.plan("scroll \(rest)", desk.pointer.x, desk.pointer.y)))
        case "@compose":
            let body = try await compose(text(), goal)
            return try await desk.perform(.type(text: body)) + "\n" + body
        case "@remind":
            let reminder = Reminder(try text())
            guard !reminder.title.isEmpty else { throw Problem("What should I remind you about?") }
            if preview { return "Would add the reminder \(reminder.described)" }
            try await reminder.save()
            return "Reminder added · \(reminder.described)"
        case "@rename":
            let fields = try JSONDecoder().decode([String].self, from: Data(rest.utf8))
            guard fields.count == 2 else { throw Problem("Which folder, and what should the first file be called?") }
            let change = try Renaming(desk.folders.resolve(fields[0]), first: fields[1])
            let summary = "\(change.pairs.count) files in \(change.folder.lastPathComponent)\n" + change.pairs.map { "\($0.from) → \($0.to)" }.joined(separator: "\n")
            if preview { return "Would rename " + summary }
            try change.apply()
            memory.renamed = change
            return "Renamed " + summary
        default: return nil
        }
    }

    static let tools: Set<String> = ["@window", "@setting", "@menu", "@save", "@submit", "@scroll", "@compose", "@remind", "@rename"]
    // These confirm their own outcome. The others depend on what the app shows.
    static let confirmed: Set<String> = ["@window", "@answer", "@look", "@setting", "@save", "@remind", "@rename"]

    private func setting(_ line: String) async throws -> String {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : "", preview = desk.mode == .dryRun
        func level(_ now: Float) -> Float { value == "up" ? min(1, now + 0.1) : value == "down" ? max(0, now - 0.1) : min(1, (Float(value) ?? 0) / 100) }
        func close(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.04 }
        switch parts.first {
        case "dark":
            let on = value == "on"
            if preview { return "Would turn Dark Mode \(value)" }
            if try SystemControl.dark != on { try SystemControl.setDark(on) }
            guard try SystemControl.dark == on else { throw Problem("Dark Mode didn’t change.") }
            return "Dark Mode is \(value)"
        case "mute":
            if preview { return "Would turn mute \(value)" }
            guard try SystemControl.muted(value == "on") == (value == "on") else { throw Problem("The sound didn’t change.") }
            return value == "on" ? "Sound is muted" : "Sound is on"
        case "volume":
            let goal = level(try SystemControl.volume())
            if preview { return "Would set the volume to \(Int((goal * 100).rounded()))%" }
            guard close(try SystemControl.volume(goal), goal) else { throw Problem("The volume didn’t change.") }
            if goal > 0, try SystemControl.muted() { _ = try SystemControl.muted(false) }
            return "Volume is \(Int((goal * 100).rounded()))%"
        case "brightness":
            let goal = level(try SystemControl.brightness())
            if preview { return "Would set the brightness to \(Int((goal * 100).rounded()))%" }
            guard close(try SystemControl.brightness(goal), goal) else { throw Problem("The brightness didn’t change.") }
            return "Brightness is \(Int((goal * 100).rounded()))%"
        default:
            let pages = SystemControl.pages()
            let match = Int(try Blood.match(value, pages.enumerated().map { "\($0)\t\($1.name)" }.joined(separator: "\n")))
            let page = match.map { pages[$0] }
            if preview { return "Would open System Settings\(page.map { " · \($0.name)" } ?? "")" }
            guard let url = URL(string: "x-apple.systempreferences:\(page?.id ?? "")") else { throw Problem("No settings page named \(value).") }
            guard NSWorkspace.shared.open(url) else { throw Problem("System Settings didn’t open.") }
            let deadline = ContinuousClock.now + .seconds(4)
            while Apps.frontmost?.bundleIdentifier != "com.apple.systempreferences" {
                guard ContinuousClock.now < deadline else { throw Problem("System Settings didn’t come forward.") }
                try await Task.sleep(for: .milliseconds(40))
            }
            try await desk.ready()
            return "Opened System Settings\(page.map { " · \($0.name)" } ?? "")"
        }
    }

    // Every command in the app's menu bar, without opening a menu.
    private func menu(_ name: String) async throws -> String {
        guard AXPermission.trusted else { throw Problem(Desktop.permissionMessage) }
        guard let pid = desk.executor.elementApp(), let value = AXNode.application(pid: pid).attr(kAXMenuBarAttribute) else { throw Problem("This app has no menu bar.") }
        var items = [(path: String, title: String, node: AXNode)]()
        func walk(_ node: AXNode, _ path: [String]) {
            for child in node.children {
                let title = child.title
                let inner = child.role == "AXMenu" ? path : path + (title.isEmpty ? [] : [title])
                let below = child.children
                if below.isEmpty, child.role == "AXMenuItem", !title.isEmpty { items.append((inner.joined(separator: " › "), title, child)) }
                else if inner.last != "Services", inner.last != "Recent Items" { walk(child, inner) }
            }
        }
        walk(AXNode(value as! AXUIElement), [])
        guard !items.isEmpty else { throw Problem("This app’s menus can’t be read.") }
        let wanted = name.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        let rows = items.enumerated().map { "\($0)\t\($1.title.replacingOccurrences(of: "…", with: ""))" }.joined(separator: "\n")
        var pick = Int(try Blood.match(wanted, rows))
        if pick == nil, let done = items.first(where: { Blood.opposite(wanted, $0.title) }) { return "Nothing to change · the menu offers \(done.title)" }
        if pick == nil, canPlan {
            report("Mac model · finding \(name) in the menus")
            let close = Array(try Blood.rank(name, items.map(\.path)).prefix(60))
            let choice = try await model.decide("Choose the menu command that does what is asked. Choose none if no command does it.",
                                                "Asked for: \(name)\nMenu commands:\n\(close.joined(separator: "\n"))", close + ["none"])
            pick = items.firstIndex { $0.path == choice }
        }
        guard let pick else { throw Problem("No menu command named “\(name)”.") }
        let item = items[pick]
        guard item.node.enabled else { throw Problem("\(item.path) isn’t available right now.") }
        if desk.mode == .dryRun { return "Would choose \(item.path)" }
        try await desk.approve("click", item.title)
        try await desk.observing { guard item.node.perform(kAXPressAction) else { throw Problem("\(item.path) didn’t respond.") } }
        return "Chose \(item.path)"
    }

    private func save(_ name: String) async throws -> String {
        if desk.mode == .dryRun { return "Would save\(name.isEmpty ? "" : " as \(name)")" }
        guard let pid = desk.executor.elementApp() else { throw Problem("Which window should I save?") }
        let app = AXNode.application(pid: pid)
        func window() -> AXNode? { app.attr(kAXFocusedWindowAttribute).map { AXNode($0 as! AXUIElement) } }
        func panel() -> AXNode? { window().flatMap { w in w.children.first { $0.role == "AXSheet" } ?? (w.subrole == "AXDialog" ? w : nil) } }
        _ = try await desk.perform(.press(keys: ["cmd", "s"]))
        var deadline = ContinuousClock.now + .milliseconds(900)
        while panel() == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        guard panel() != nil else {
            // The document already has a file.
            guard window()?.attr("AXModified") as? Bool != true else { throw Problem("The document still has unsaved changes.") }
            return "Saved \(window()?.title ?? "")"
        }
        guard !name.isEmpty else { throw Problem("What should I call this file?") }
        guard app.focused?.role == "AXTextField" else { throw Problem("The save window didn’t offer a name field.") }
        _ = try await desk.perform(.press(keys: ["cmd", "a"]))
        _ = try await desk.perform(.type(text: name))
        _ = try await desk.perform(.press(keys: ["return"]))
        deadline = ContinuousClock.now + .seconds(3)
        while panel() != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(60)) }
        guard panel() == nil else { throw Problem("The save window is still open. A file called \(name) may already exist.") }
        let stem = (name as NSString).deletingPathExtension
        while window()?.title.localizedCaseInsensitiveContains(stem) != true {
            guard ContinuousClock.now < deadline else { throw Problem("Couldn’t confirm that \(name) was saved.") }
            try await Task.sleep(for: .milliseconds(60))
        }
        return "Saved \(window()?.title ?? name)"
    }

    private func compose(_ what: String, _ goal: String) async throws -> String {
        if desk.mode == .dryRun { return "[\(what)]" }
        report("Mac model · writing \(what)")
        let writer = LanguageModelSession(instructions: """
            Write the text the user asked for, ready to paste into their document. Use only facts from the request.
            No title, notes, options, placeholders in brackets or commentary unless the request asks for them.
            """)
        let body = try await writer.respond(to: "Request: \(goal)\nWrite: \(what)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1200)).content
        try Task.checkCancellation()
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
