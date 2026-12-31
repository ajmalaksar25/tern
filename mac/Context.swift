import AppKit
import FreefallClient
import FreefallCore

// What the user can read in the window in front. It is read when a request
// needs it, used for that request, and never stored or sent anywhere.
extension Desktop {
    func context(into scene: inout Scene) {
        guard AXPermission.trusted, let pid = screen.pid, let window = screen.window else { return }
        let root = AXNode.application(pid: pid)
        scene.title = Self.line(window.title)
        scene.browsing = NSRunningApplication(processIdentifier: pid)?.bundleURL.map(Web.isBrowser) ?? false
        if let field = root.focused, !field.isSecure {
            scene.selected = String(Self.selection(field).prefix(500))
            if AXNode.textRoles.contains(field.role) {
                scene.field = Self.line([field.title, field.label, field.string("AXPlaceholderValue") ?? ""].first { !$0.isEmpty } ?? "")
            }
        }
        scene.text = Self.text(in: window)
    }

    private static func line(_ text: String) -> String {
        text.components(separatedBy: .controlCharacters).joined(separator: " ").split(separator: " ").joined(separator: " ")
    }

    // A page keeps its selection on the web area, not on the focused control.
    private static func selection(_ field: AXNode) -> String {
        var node: AXNode? = field
        for _ in 0..<12 {
            guard let here = node, here.role != "AXWindow", here.role != "AXApplication" else { break }
            if let text = here.string(kAXSelectedTextAttribute).map(line), !text.isEmpty { return text }
            if here.role == "AXWebArea" {
                var value: CFTypeRef?
                if let range = here.attr("AXSelectedTextMarkerRange"),
                   AXUIElementCopyParameterizedAttributeValue(here.element, "AXStringForTextMarkerRange" as CFString, range, &value) == .success,
                   let text = value as? String { return line(text) }
            }
            node = here.parent
        }
        return ""
    }

    // Visible text in reading order. Long pages keep their start and their
    // end, since the newest message of a chat is at the bottom.
    static func text(in window: AXNode, limit: Int = 2400) -> [String] {
        guard let bounds = window.frame else { return [] }
        let deadline = ContinuousClock.now + .milliseconds(300)
        var todo = [window], rows = [String](), seen = 0
        while let node = todo.popLast(), seen < 2500, ContinuousClock.now < deadline {
            seen += 1
            if node.isSecure { continue }
            let role = node.role
            if ["AXToolbar", "AXMenuBar", "AXScrollBar", "AXTabGroup"].contains(role), node.children.count < 60, role != "AXTabGroup" { continue }
            if let frame = node.frame, frame.width > 1, frame.height > 1, !frame.intersects(bounds) { continue }
            if AXNode.textRoles.contains(role) {
                rows.append(contentsOf: visible(node).components(separatedBy: .newlines).map(line))
                continue
            }
            if role == "AXStaticText" || role == "AXHeading" {
                let text = line(node.value ?? "")
                rows.append(text.isEmpty ? line(node.title.isEmpty ? node.label : node.title) : text)
                if role == "AXStaticText" { continue }
            }
            todo.append(contentsOf: node.children.reversed())
        }
        var kept = [String]()
        for row in rows where !row.isEmpty && row != kept.last { kept.append(String(row.prefix(400))) }
        guard kept.reduce(0, { $0 + $1.count + 1 }) > limit else { return kept }
        func take(_ rows: [String], _ room: Int) -> [String] {
            var left = room
            return rows.prefix { left -= $0.count + 1; return left >= 0 }.map { $0 }
        }
        let head = take(kept, limit / 2), tail = take(kept.reversed(), limit / 2).reversed()
        return head + ["…"] + tail
    }

    // Only the part of a long document that is on screen.
    private static func visible(_ field: AXNode) -> String {
        if let range = field.attr(kAXVisibleCharacterRangeAttribute) {
            var value: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(field.element, kAXStringForRangeParameterizedAttribute as CFString, range, &value) == .success,
               let text = value as? String { return text }
        }
        return String((field.value ?? "").prefix(2000))
    }
}

extension Agent {
    // "Search for this" reads as a command, but only the screen says what for.
    func pointsAtScreen(_ route: String) throws -> Bool {
        for line in route.components(separatedBy: "\n") {
            let words: String
            if let op = try OperationLine(line) { guard op.kind == "@web", ["new", "find", "visit"].contains(op.action) else { continue }; words = op.second }
            else if line.hasPrefix("@search ") { words = (try? JSONDecoder().decode(String.self, from: Data(line.dropFirst(8).utf8))) ?? "" }
            else if line.hasPrefix("open "), case .open(let name) = try desk.parse(line) { words = name }
            else { continue }
            if Web.link(words) == nil, !words.hasPrefix("/"), Blood.points(words) { return true }
        }
        return false
    }
}
