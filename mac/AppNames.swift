import Foundation

// Personal corrections are explicit and local. Never rewrite free-form text.
enum AppNames {
    static let preference = "appAliases"

    static func load(_ defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: preference) as? [String: String] ?? [:]
    }

    static func key(_ raw: String) -> String {
        var name = raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if name.hasPrefix("the ") { name.removeFirst(4) }
        else if name.hasPrefix("my ") { name.removeFirst(3) }
        return name.trimmingCharacters(in: .punctuationCharacters)
    }

    static func resolve(_ raw: String, aliases: [String: String]) -> String {
        guard !raw.contains("/"), !raw.contains(":") else { return raw }
        let name = key(raw)
        if let exact = aliases[name] { return exact }
        if name.hasSuffix(" app"), let bare = aliases[String(name.dropLast(4))] { return bare }
        return raw
    }
}
