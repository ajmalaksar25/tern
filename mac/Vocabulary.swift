import Foundation
import SQLite3

// Local spelling corrections for finalized voice text.
struct Vocabulary {
    private let terms: [(pattern: NSRegularExpression, value: String)]

    static let preference = "personalVocabulary"
    static var flowDatabase: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Wispr Flow/flow.sqlite")
    }

    static func load(_ defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: preference) as? [String: String] ?? [:]
    }

    static func wispr(_ url: URL) throws -> [String: String] {
        var db: OpaquePointer?, rows: OpaquePointer?
        defer { sqlite3_finalize(rows); sqlite3_close(db) }
        func failure() -> NSError {
            NSError(domain: "Vocabulary", code: Int(sqlite3_errcode(db)),
                    userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, """
                  SELECT phrase, replacement FROM Dictionary WHERE isDeleted=0 AND isSnippet=0
                  AND teamDictionaryId='00000000-0000-0000-0000-000000000000'
                  """, -1, &rows, nil) == SQLITE_OK else { throw failure() }

        func text(_ column: Int32) -> String {
            sqlite3_column_text(rows, column).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        }
        var result: [String: String] = [:]
        while true {
            switch sqlite3_step(rows) {
            case SQLITE_ROW:
                let phrase = text(0), replacement = text(1)
                if !phrase.isEmpty { result[key(phrase)] = replacement.isEmpty ? phrase : replacement }
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }

    static func key(_ raw: String) -> String {
        raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    init(_ terms: [String: String]) {
        let word = #"[\p{L}\p{M}\p{N}_]"#
        self.terms = Dictionary(terms.map { (Self.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
            .filter { !$0.key.isEmpty }
            .sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
            .compactMap { key, value in
                let body = key.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
                return (try? NSRegularExpression(pattern: "(?<!\(word))\(body)(?!\(word))", options: .caseInsensitive))
                    .map { ($0, value) }
            }
    }

    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func apply(_ text: String) -> String {
        guard !terms.isEmpty else { return text }
        let whole = NSRange(text.startIndex..., in: text)
        // Every match is found in the original text, so replacements never cascade.
        var taken = Self.links?
            .matches(in: text, range: whole).map(\.range) ?? []
        var edits: [(range: NSRange, value: String)] = []
        for term in terms {
            for match in term.pattern.matches(in: text, range: whole)
            where !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                taken.append(match.range)
                edits.append((match.range, term.value))
            }
        }
        let result = NSMutableString(string: text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: edit.range, with: edit.value)
        }
        return result as String
    }
}
