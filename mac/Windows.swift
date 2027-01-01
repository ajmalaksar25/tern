import AppKit
import FreefallClient
import FreefallCore

extension ElementEntry where Ref == AXNode {
    var name: String? {
        [info.title, info.label, info.placeholder, info.help].compactMap { $0 }.first { !$0.isEmpty }
            .map { $0.components(separatedBy: .newlines).joined(separator: " ") }
    }
}

// Any window or tab the user has open, in any app.
struct OpenWindow {
    let app: NSRunningApplication
    let title: String
    let window: AXNode?
    var tab: AXNode?

    var row: String { "\(app.localizedName ?? ""): \(title)" }

    static func list() -> [OpenWindow] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        // One slow app must not hold up the rest.
        var found = [[OpenWindow]](repeating: [], count: apps.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let rows = of(apps[index])
            lock.withLock { found[index] = rows }
        }
        var rows = found.flatMap { $0 }
        // Accessibility leaves out windows on another Space. The window list has them.
        let seen = Set(rows.map(\.row)), known = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        for item in CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard item[kCGWindowLayer as String] as? Int == 0, let title = item[kCGWindowName as String] as? String, !title.isEmpty,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t, let app = known[pid] else { continue }
            let row = OpenWindow(app: app, title: clean(title), window: nil)
            if !seen.contains(row.row), !rows.contains(where: { $0.row == row.row }) { rows.append(row) }
        }
        return rows
    }

    private static func clean(_ title: String) -> String {
        title.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func of(_ app: NSRunningApplication) -> [OpenWindow] {
        guard Access.allowed(app.processIdentifier) else { return [] }
        let root = AXNode.application(pid: app.processIdentifier)
        AXUIElementSetMessagingTimeout(root.element, 0.25)
        return root.allWindows.flatMap { window -> [OpenWindow] in
            AXUIElementSetMessagingTimeout(window.element, 0.25)
            let title = clean(window.title)
            let own = title.isEmpty ? [] : [OpenWindow(app: app, title: title, window: window)]
            return own + tabs(in: window).compactMap { tab in
                let name = clean(tab.title.isEmpty ? tab.label : tab.title)
                return name.isEmpty || title.hasPrefix(name) ? nil : OpenWindow(app: app, title: name, window: window, tab: tab)
            }
        }
    }

    // The tab bar of the window itself. Pages draw their own tabs, which are not windows.
    private static func tabs(in window: AXNode) -> [AXNode] {
        var todo = [window], seen = 0
        while let node = todo.popLast(), seen < 400 {
            seen += 1
            let role = node.role
            if ["AXWebArea", "AXTable", "AXOutline", "AXList", "AXBrowser", "AXTextArea"].contains(role) { continue }
            if role == "AXTabGroup" || node.subrole == "AXTabBar" {
                let all = (node.attr("AXTabs") as? [AXUIElement])?.map(AXNode.init) ?? node.children
                return all.filter { ["AXRadioButton", "AXTab"].contains($0.role) }
            }
            todo.append(contentsOf: node.children.reversed())
        }
        return []
    }

    var showing: Bool {
        guard let tab else { return false }
        return tab.value == "1" || tab.attr(kAXSelectedAttribute) as? Bool == true
    }
}

extension Agent {
    // Bring one listed window or tab forward and check that it came.
    func switchTo(_ row: String) async throws -> String {
        if desk.mode == .dryRun { return "Would switch to \(row)" }
        guard desk.mode == .drive else { throw Problem("Switching windows needs the foreground.") }
        guard let target = OpenWindow.list().first(where: { $0.row == row }) else { throw Problem("\(row) is no longer open.") }
        let app = target.app
        guard app.activate() else { throw Problem("Couldn’t bring \(app.localizedName ?? "the app") forward.") }
        var deadline = ContinuousClock.now + .seconds(3)
        func pause() async throws {
            guard ContinuousClock.now < deadline else { throw Problem("Couldn’t bring \(target.title) forward.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        while Apps.frontmost?.processIdentifier != app.processIdentifier { try await pause() }
        try await desk.admit()
        deadline = ContinuousClock.now + .seconds(3)
        // A window on another Space can be read only now.
        var found = target
        while found.window == nil {
            if let next = OpenWindow.of(app).first(where: { $0.row == row }) { found = next } else { try await pause() }
        }
        guard let window = found.window else { throw Problem("Couldn’t find \(target.title).") }
        _ = window.perform(kAXRaiseAction)
        if let tab = found.tab { guard tab.perform(kAXPressAction) else { throw Problem("Couldn’t select the tab \(target.title).") } }
        let root = AXNode.application(pid: app.processIdentifier)
        while true {
            let title = root.attr(kAXFocusedWindowAttribute).map { AXNode($0 as! AXUIElement).title } ?? ""
            if found.showing || title.contains(target.title) || (found.tab == nil && target.title.contains(title) && !title.isEmpty) { break }
            try await pause()
        }
        desk.screen = Screen()
        return "Switched to \(target.title)"
    }
}

extension Desktop {
    // What each shortcut of an app does, by the name in its own menus.
    func command(for keys: [String]) -> String? {
        guard keys.contains("cmd"), let pid = executor.elementApp() else { return nil }
        if shortcuts?.pid != pid { shortcuts = (pid, Self.shortcuts(of: pid)) }
        return shortcuts?.names[Self.chord(keys)]
    }

    static func chord(_ keys: [String]) -> String { Set(keys.map { $0 == "backspace" ? "delete" : $0 }).sorted().joined(separator: "+") }

    private static func shortcuts(of pid: pid_t) -> [String: String] {
        guard Access.allowed(pid) else { return [:] }
        let root = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(root.element, 0.5)
        guard let bar = root.attr(kAXMenuBarAttribute) else { return [:] }
        var names = [String: String](), todo = [AXNode(bar as! AXUIElement)]
        while let node = todo.popLast() {
            let values = node.attrs([kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXMenuItemCmdVirtualKeyAttribute])
            let title = values[0] as? String ?? ""
            if ["Services", "Recent Items"].contains(title) { continue }
            var key = (values[1] as? String ?? "").lowercased()
            // Delete has no character of its own.
            if let code = values[3] as? Int, code == 51 || code == 117 { key = "delete" }
            if key == "\u{8}" || key == "\u{7f}" { key = "delete" }
            if !key.isEmpty, let bits = values[2] as? Int, bits & 8 == 0 {
                var keys = ["cmd", key]
                if bits & 1 != 0 { keys.append("shift") }
                if bits & 2 != 0 { keys.append("alt") }
                if bits & 4 != 0 { keys.append("ctrl") }
                names[chord(keys)] = names[chord(keys)] ?? title
            }
            todo.append(contentsOf: node.children)
        }
        return names
    }
}
