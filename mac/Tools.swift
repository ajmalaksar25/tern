import AppKit
import AudioToolbox
import EventKit
import FreefallClient
import FreefallCore
import FoundationModels
import UniformTypeIdentifiers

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
        case "@answer": return try await answer(text())
        case "@where": return "Would point out \(try text())"
        case "@look": return preview ? "Would look at the screen and \(try text())" : try await reason(text())
        case "@setting": return try await setting(rest)
        case "@menu": return try await menu(text())
        case "@window": return try await switchTo(text())
        case "@save": return try await save(text())
        case "@submit":
            if preview { return "Would start the search" }
            _ = try await desk.observe()
            if let id = Int(try Blood.match("Search Button", desk.screen.labels)) { return try await desk.perform(.pressElement(n: id)) }
            return try await desk.perform(.press(keys: ["return"]))
        case "@scroll": return try await desk.perform(desk.parse(Blood.plan("scroll \(rest)", desk.pointer.x, desk.pointer.y)))
        case "@compose":
            let body = try await compose(text(), goal)
            return try await execute(.type(text: body)) + "\n" + body
        case "@moment": return try await moment(text(), goal)
        case "@table": return try await table(text())
        case "@file":
            let fields = try JSONDecoder().decode([String].self, from: Data(rest.utf8))
            return try await openFile(desk.folders.file(fields[0]), in: fields[1])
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

    static let tools: Set<String> = ["@window", "@setting", "@menu", "@save", "@submit", "@scroll", "@compose", "@file", "@remind", "@rename", "@moment", "@table"]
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

    // A new document may first ask for a template. Take the one it offers.
    func readyToWrite() async throws {
        guard desk.mode == .drive || desk.mode == .background, let pid = desk.executor.elementApp() else { return }
        let app = AXNode.application(pid: pid), deadline = ContinuousClock.now + .seconds(4)
        var quiet = 0
        while ContinuousClock.now < deadline, quiet < 5 {
            let role = app.focused?.role ?? ""
            if AXNode.textRoles.contains(role) { return }
            // Only a list of templates. A notice has a default button too.
            if ["AXList", "AXGrid", "AXBrowser", "AXOutline", "AXTable"].contains(role) {
                quiet = 0
                if let window = app.attr(kAXFocusedWindowAttribute).map({ AXNode($0 as! AXUIElement) }),
                   let offer = window.attr(kAXDefaultButtonAttribute).map({ AXNode($0 as! AXUIElement) }), offer.enabled, !offer.title.isEmpty {
                    let title = offer.title
                    try await desk.approve("click", title)
                    try await desk.observing { _ = offer.perform(kAXPressAction) }
                    report("click \(title)")
                }
            } else if !role.isEmpty { quiet += 1 }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    // Some editors draw their page themselves and show Accessibility no text
    // field. If their own Paste command is ready, they do take text.
    func paste(_ text: String) async throws -> String? {
        guard desk.mode == .drive else { return nil }
        let board = NSPasteboard.general
        let kept = (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard histories leave these alone.
        for mark in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] { item.setData(Data(), forType: .init(mark)) }
        board.clearContents()
        board.writeObjects([item])
        let mine = board.changeCount
        defer {
            if board.changeCount == mine {
                board.clearContents()
                board.writeObjects(kept.map { data in
                    let item = NSPasteboardItem()
                    for (type, value) in data { item.setData(value, forType: type) }
                    return item
                })
            }
        }
        let name = desk.command(for: ["cmd", "v"]) ?? "Paste", undo = desk.command(for: ["cmd", "z"]) ?? "Undo"
        func last() async throws -> String { try await commands().first { $0.title.hasPrefix(undo.components(separatedBy: " ")[0]) }.map { "\($0.title) \($0.node.enabled)" } ?? "" }
        let before = try await last()
        guard let command = try await commands().first(where: { $0.title == name }), command.node.enabled else { return nil }
        try await desk.observing { guard command.node.perform(kAXPressAction) else { throw Problem("\(name) didn’t respond.") } }
        // Its Undo command now names what just happened.
        let deadline = ContinuousClock.now + .seconds(2)
        while try await last() == before {
            guard ContinuousClock.now < deadline else { return "pasted" }
            try await Task.sleep(for: .milliseconds(60))
        }
        desk.answered = true
        return "pasted"
    }

    private func openFile(_ url: URL, in name: String) async throws -> String {
        let app: URL?
        if name.isEmpty { app = NSWorkspace.shared.urlForApplication(toOpen: url) }
        else if case .app(let path) = desk.executor.resolveOpen(name) { app = URL(fileURLWithPath: path) }
        else { throw Problem("Couldn’t find \(name).") }
        guard let app else { throw Problem("No app opens \(url.lastPathComponent).") }
        let said = "\(url.lastPathComponent) in \(app.deletingPathExtension().lastPathComponent)"
        if desk.mode == .dryRun { return "Would open \(said)" }
        let how = NSWorkspace.OpenConfiguration()
        how.activates = desk.mode == .drive
        func titles(_ pid: pid_t?) -> [String] { pid.flatMap { Access.allowed($0) ? $0 : nil }.map { AXNode.application(pid: $0).allWindows.map(\.title).filter { !$0.isEmpty }.sorted() } ?? [] }
        let before = titles(NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }?.processIdentifier)
        let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: how)
        // Its window can be checked only in an app Tern may read.
        guard Access.allowed(running.processIdentifier) else { desk.answered = true; return "Opened \(said)" }
        // The window carries the file, its name, or a title of its own that wasn't there before.
        let stem = url.deletingPathExtension().lastPathComponent, root = AXNode.application(pid: running.processIdentifier)
        let deadline = ContinuousClock.now + .seconds(5)
        desk.answered = false
        while !desk.answered, ContinuousClock.now < deadline {
            desk.answered = root.allWindows.contains { window in
                (window.attr("AXDocument") as? String).flatMap(URL.init(string:))?.standardizedFileURL == url.standardizedFileURL || window.title.localizedCaseInsensitiveContains(stem)
            } || !Set(titles(running.processIdentifier)).subtracting(before).isEmpty
            if !desk.answered { try await Task.sleep(for: .milliseconds(80)) }
        }
        return "Opened \(said)"
    }

    // Every command in the app's menu bar, without opening a menu.
    private func commands() async throws -> [(path: String, title: String, node: AXNode)] {
        try await desk.admit()
        if let stuck = desk.executor.elementApp().flatMap(Desktop.silent) { throw Problem(stuck) }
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
        return items
    }

    private func menu(_ name: String) async throws -> String {
        let items = try await commands()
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

    private func save(_ path: String) async throws -> String {
        if desk.mode == .dryRun { return "Would save\(path.isEmpty ? "" : " as \(path)")" }
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        let folder = path.contains("/") ? try desk.folders.resolve(String(path.dropLast(name.count + 1))) : nil
        if let folder, FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            throw Problem("\(folder.lastPathComponent) already has \(name). Nothing was saved.")
        }
        guard let pid = desk.executor.elementApp() else { throw Problem("Which window should I save?") }
        try await desk.admit()
        let app = AXNode.application(pid: pid)
        func window() -> AXNode? { app.attr(kAXFocusedWindowAttribute).map { AXNode($0 as! AXUIElement) } }
        func panel() -> AXNode? { window().flatMap { w in w.role == "AXSheet" ? w : w.children.first { $0.role == "AXSheet" } ?? (w.subrole == "AXDialog" ? w : nil) } }
        // A web page or a script is plain text. An editor of styled text may first have to drop the styles.
        if let type = UTType(filenameExtension: (name as NSString).pathExtension), type.conforms(to: .text), !type.conforms(to: .rtf),
           let plain = try await commands().first(where: { $0.title == "Make Plain Text" && $0.node.enabled }) {
            try await desk.observing { _ = plain.node.perform(kAXPressAction) }
            if panel() != nil { _ = try await desk.perform(.press(keys: ["return"])) }
        }
        _ = try await desk.perform(.press(keys: ["cmd", "s"]))
        var deadline = ContinuousClock.now + .milliseconds(900)
        while panel() == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        guard panel() != nil else {
            // The document already has a file.
            guard window()?.attr("AXModified") as? Bool != true else { throw Problem("The document still has unsaved changes.") }
            let stem = (name as NSString).deletingPathExtension, title = window()?.title ?? ""
            guard stem.isEmpty || title.localizedCaseInsensitiveContains(stem) else { throw Problem("This document is already saved as \(title). Use Save As or Duplicate for a new name.") }
            return "Saved \(window()?.title ?? "")"
        }
        guard !name.isEmpty else { throw Problem("What should I call this file?") }
        guard app.focused?.role == "AXTextField" else { throw Problem("The save window didn’t offer a name field.") }
        _ = try await desk.perform(.press(keys: ["cmd", "a"]))
        _ = try await desk.perform(.type(text: name))
        if let folder {
            // Every Mac save window takes a typed folder this way.
            let field = app.focused
            _ = try await desk.perform(.press(keys: ["cmd", "shift", "g"]))
            deadline = ContinuousClock.now + .seconds(2)
            func moved() -> Bool { app.focused.map { now in now.role == "AXTextField" && field.map { !CFEqual($0.element, now.element) } ?? true } ?? false }
            while !moved() {
                guard ContinuousClock.now < deadline else { throw Problem("The save window didn’t let me choose a folder.") }
                try await Task.sleep(for: .milliseconds(40))
            }
            _ = try await desk.perform(.press(keys: ["cmd", "a"]))
            _ = try await desk.perform(.type(text: folder.path))
            // The first Return may only accept the suggestion under the path.
            for _ in 0..<3 where moved() {
                _ = try await desk.perform(.press(keys: ["return"]))
                deadline = ContinuousClock.now + .milliseconds(900)
                while moved() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
            }
            guard !moved() else { throw Problem("The save window didn’t go to \(folder.lastPathComponent).") }
        }
        _ = try await desk.perform(.press(keys: ["return"]))
        deadline = ContinuousClock.now + .seconds(3)
        let ending = "." + (name as NSString).pathExtension
        while let open = panel(), ContinuousClock.now < deadline {
            // macOS asks which ending to keep when it isn't the usual one for this document.
            if ending != ".", let keep = open.children.first(where: { $0.role == "AXButton" && $0.title.hasSuffix(ending) }) {
                try await desk.observing { _ = keep.perform(kAXPressAction) }
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        guard panel() == nil else { throw Problem("The save window is still open. A file called \(name) may already exist.") }
        if let folder {
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { throw Problem("\(name) is not in \(folder.lastPathComponent).") }
            return "Saved \(name) in \(folder.lastPathComponent)"
        }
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
            For a web page, code or another file format, write its complete source and nothing around it.
            """)
        let body = try await writer.respond(to: "Request: \(goal)\nWrite: \(what)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1200)).content
        try Task.checkCancellation()
        // Models like to wrap source in a fence.
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^```\w*\n|\n?```$"#, with: "", options: .regularExpression)
    }
}
