import AppKit
import Foundation
import FreefallCore

struct Folders {
    var home = FileManager.default.homeDirectoryForCurrentUser

    // Fold a chain before opening anything. A missing final component must
    // never leave Finder in an intermediate directory or launch an app.
    func steps(_ lines: [String]) throws -> [String] {
        guard lines.contains(where: { $0.hasPrefix("@folder ") || $0.hasPrefix("@navigate ") }) else {
            return lines
        }
        var result: [String] = []
        var parts: [String] = []
        func flush() throws {
            if parts.isEmpty { return }
            let path = parts.joined(separator: "/")
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            result.append("@folder " + String(decoding: try encoder.encode(path), as: UTF8.self))
            parts.removeAll()
        }
        for (index, line) in lines.enumerated() {
            if let space = line.firstIndex(of: " ") {
                let verb = line[..<space]
                let payload = line[line.index(after: space)...]
                if ["@folder", "@navigate", "open"].contains(verb),
                   let name = try? JSONDecoder().decode(String.self, from: Data(payload.utf8)) {
                    let root = OpenTarget.folders[name.lowercased()] != nil
                    let nextFolder = index + 1 < lines.count &&
                        (lines[index + 1].hasPrefix("@folder ") || lines[index + 1].hasPrefix("@navigate "))
                    if verb == "@folder" || (verb == "@navigate" && (!parts.isEmpty || root || nextFolder)) ||
                       (verb == "open" && root && (nextFolder || !parts.isEmpty)) {
                        if name == "~" || name.hasPrefix("~/") || name.hasPrefix("/") { parts.removeAll() }
                        parts.append(name)
                        continue
                    }
                    if verb == "@navigate" {
                        try flush()
                        result.append("open " + payload)
                        continue
                    }
                }
            }
            try flush()
            result.append(line)
        }
        try flush()
        return result
    }

    func resolve(_ path: String) throws -> URL {
        let fm = FileManager.default
        var parts = path.split(separator: "/").map(String.init)
        var current = path.hasPrefix("/") ? URL(fileURLWithPath: "/") : home
        if parts.first == "~" { parts.removeFirst() }
        guard !path.isEmpty else { throw Problem("Which folder should I open?") }
        func directory(_ url: URL) -> Bool {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
                  !NSWorkspace.shared.isFilePackage(atPath: url.path) else { return false }
            // A spoken name must not follow a link outside its selected parent.
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
            return url.resolvingSymlinksInPath().deletingLastPathComponent().path == parent
        }
        func key(_ text: String) -> String {
            text.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
        }
        for (index, raw) in parts.enumerated() {
            try Task.checkCancellation()
            let suffix = " folder"
            var name = raw.lowercased().hasSuffix(suffix) ? String(raw.dropLast(suffix.count)) : raw
            guard !name.isEmpty, name != ".", name != ".." else { throw Problem("Invalid folder name") }
            if index == 0 && current == home, let root = OpenTarget.folders[name.lowercased()] {
                if root.isEmpty { continue }
                if root.hasPrefix("/") { current = URL(fileURLWithPath: root); continue }
                name = root
            }
            let exact = current.appendingPathComponent(name, isDirectory: true)
            if directory(exact) { current = exact; continue }

            // Inspect only the requested parent. Match spoken spaces to
            // underscores and dashes, without fuzzy substring selection.
            let wanted = key(name)
            let children = try fm.contentsOfDirectory(at: current, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            let matches = children.filter { !wanted.isEmpty && key($0.lastPathComponent) == wanted && directory($0) }
            guard let match = matches.first else {
                throw Problem("No folder named “\(name)” in \(current.lastPathComponent).")
            }
            guard matches.count == 1 else {
                throw Problem("Several folders match “\(name)”. Use the exact spelling.")
            }
            current = match
        }
        return current
    }
}
