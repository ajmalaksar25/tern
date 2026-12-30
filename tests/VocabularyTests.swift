import Foundation
import SQLite3

func testVocabulary() throws {
    func check<T: Equatable>(_ actual: T, _ expected: T, line: UInt = #line) throws {
        if actual != expected {
            throw NSError(domain: "testVocabulary", code: Int(line),
                          userInfo: [NSLocalizedDescriptionKey: "line \(line): \(actual) != \(expected)"])
        }
    }

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("vocabulary-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    var db: OpaquePointer?
    try check(sqlite3_open(url.path, &db), SQLITE_OK)
    let own = "'00000000-0000-0000-0000-000000000000'"
    let status = sqlite3_exec(db, """
        CREATE TABLE Dictionary (phrase TEXT, replacement TEXT, isDeleted INTEGER, isSnippet INTEGER, teamDictionaryId TEXT);
        INSERT INTO Dictionary VALUES
          ('Sky  Write', 'SkyWrite', 0, 0, \(own)),
          ('TinyASR', NULL, 0, 0, \(own)),
          ('Freefall', '  ', 0, 0, \(own)),
          ('deleted', 'x', 1, 0, \(own)),
          ('snippet', 'x', 0, 1, \(own)),
          ('team', 'x', 0, 0, 'other');
        """, nil, nil, nil)
    sqlite3_close(db)
    try check(status, SQLITE_OK)
    let before = try Data(contentsOf: url)
    try check(try Vocabulary.wispr(url), ["sky write": "SkyWrite", "tinyasr": "TinyASR", "freefall": "Freefall"])
    try check(try Data(contentsOf: url), before)

    let missing = url.appendingPathExtension("missing")
    try check((try? Vocabulary.wispr(missing)) == nil, true)
    try check(FileManager.default.fileExists(atPath: missing.path), false)

    let words = Vocabulary(["new york": "NYC", "new york city": "the City", "york": "York", "nyc": "wrong",
                            "github": "GitHub", "éclair": "Éclair", "c++": "C++", "cost": "$0\\1", "": "x"])
    try check(words.apply("NEW   YORK CITY, new york and york"), "the City, NYC and York")
    try check(words.apply("yorkshire new_york york2 ÉCLAIRS"), "yorkshire new_york york2 ÉCLAIRS")
    try check(words.apply("ÉCLAIR in c++."), "Éclair in C++.")
    try check(words.apply("open github https://github.com/github and www.github.com or github.com/york"),
              "open GitHub https://github.com/github and www.github.com or github.com/york")
    try check(words.apply("👋 cost"), "👋 $0\\1")
    try check(Vocabulary(["b c d": "long", "a b": "short"]).apply("a b c d"), "a long")
    try check(Vocabulary([:]).apply("unchanged"), "unchanged")
}
