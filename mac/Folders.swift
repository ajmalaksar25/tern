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

    private var usual: [URL] { ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) } }

    // A folder named without its place is in the home folder or where people keep things.
    func resolve(_ path: String) throws -> URL {
        do { return try walk(path) }
        catch let failure as Problem {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else { throw failure }
            let found = usual.compactMap { try? Folders(home: $0).walk(path) }
            guard found.count < 2 else { throw Problem("“\(path)” is in \(found.map { $0.deletingLastPathComponent().lastPathComponent }.joined(separator: " and ")). Which one?") }
            guard let one = found.first else { throw failure }
            return one
        }
    }

    // A file by path, or by name from the usual folders and then Spotlight.
    func file(_ path: String) throws -> URL {
        let fm = FileManager.default, parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { throw Problem("Which file should I open?") }
        func inside(_ folder: URL) -> URL? {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            func same(_ text: String) -> Bool { text.caseInsensitiveCompare(name) == .orderedSame }
            if let exact = items.first(where: { same($0.lastPathComponent) }) { return exact }
            let close = items.filter { same($0.deletingPathExtension().lastPathComponent) }
            return close.count == 1 ? close[0] : nil
        }
        if parts.count > 1 {
            let folder = try resolve((path.hasPrefix("/") ? "/" : "") + parts.dropLast().joined(separator: "/"))
            guard let found = inside(folder) else { throw Problem("No file named “\(name)” in \(folder.lastPathComponent).") }
            return found
        }
        if let found = ([home] + usual).lazy.compactMap(inside).first { return found }
        let search = Process(), pipe = Pipe()
        search.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "*", with: "\\*")
        search.arguments = ["-onlyin", home.path, "(kMDItemFSName == '\(quoted)'cd || kMDItemFSName == '\(quoted).*'cd) && kMDItemContentType != 'public.folder'"]
        search.standardOutput = pipe
        search.standardError = FileHandle.nullDevice
        try search.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        search.waitUntilExit()
        func changed(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        guard let newest = output.split(separator: "\n").map({ URL(fileURLWithPath: String($0)) }).filter({ !$0.path.contains("/Library/") && !$0.path.contains("/.") }).max(by: { changed($0) < changed($1) }) else {
            throw Problem("No file named “\(name)”.")
        }
        return newest
    }

    private func walk(_ path: String) throws -> URL {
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
