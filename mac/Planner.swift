import AppKit
import FoundationModels
import FreefallClient
import FreefallCore

// The on-device model writes the steps. Blood grounds and completes them
// (engine/planner.blood) before anything runs.
enum Planner {
    static let tools: [(name: String, use: String)] = [
        ("openApp", "app or browser name. Opens or switches to it"),
        ("switchTo", "title of one other open window, when the request is about something there and not in the app in front"),
        ("newTab", "web address, or empty for a blank tab. For a website the user names, its address"),
        ("webSearch", "words to look up on the web"),
        ("searchHere", "words to find with the search field of the current app or page"),
        ("chooseResult", "position of a result or list item, such as 1"),
        ("click", "exact name of one listed control"),
        ("newDocument", "empty. Makes a new document, note or window in the current app"),
        ("typeText", "words the user dictated, exactly"),
        ("composeText", "what to write, when the user wants text written for them"),
        ("saveDocument", "file name"),
        ("menu", "name of a menu bar command of the current app, such as Enter Full Screen"),
        ("pressKeys", "shortcut such as cmd+z for undo, cmd+w to close a tab or window, cmd+r to reload"),
        ("scroll", "up or down"),
        ("openFolder", "folder path such as Documents/Work"),
        ("openFile", "file name | app, when the user names a file to open, such as plan.pdf | Preview"),
        ("findMoment", "what the video in front shows at the moment the user wants, such as the screen goes white"),
        ("copyTable", "name of the PDF or picture that holds the table, then | and the app to put it in"),
        ("renameFiles", "folder path | first new name, such as Desktop/trip | trip-1"),
        ("createReminder", "what and when, in the user's words"),
        ("systemSetting", "setting = value, such as Dark Mode = on, Volume = 40, Mute = on"),
        ("lookAndAnswer", "the question. Answers from the current screen"),
        ("lookAgain", "what is left to do. Use when the next control is not listed yet"),
        ("ask", "one question, only if the request cannot be understood"),
    ]

    // Some tools are shown only to a request that could mean them. A small model uses whatever it is offered.
    static func offered(_ request: String, video: Bool) -> [(name: String, use: String)] {
        let file = #"\b(open|show|view|bring up|pull up)\b.*(\b(file|pdf|spreadsheet|presentation)\b|\w\.(?!com\b|org\b|net\b)[a-z]\w{1,4}\b)"#
        let table = #"\b(copy|put|paste|move|import|extract|get)\b.*\btable\b"#
        var hidden = [("openFile", file), ("copyTable", table)].filter { request.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) == nil }.map(\.0)
        // A video has moments, and no search field.
        hidden += moment(request, video: video) ? ["searchHere", "webSearch"] : ["findMoment"]
        return tools.filter { !hidden.contains($0.name) }
    }

    // "The frame where" is always about a video. "The part where" is when one is in front.
    static func moment(_ request: String, video: Bool) -> Bool {
        func says(_ pattern: String) -> Bool { request.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let seek = "go|jump|skip|scrub|seek|move|take me|stop|pause"
        return says(#"\b(\#(seek)|get|find|show)\b.*\b(frame|scene|shot)\b"#) || video && (says(#"\b(\#(seek))\b.*\b(when|where)\b"#)
            || says(#"\b(\#(seek)|get|find|show)\b.*\b(moment|part|point|bit|second|time) (where|when|with|that|of|the|an?|it)\b"#))
    }

    // What the video shows then, in the user's own words. Nil when there is more to
    // the request, or nothing in it that can be looked for.
    static func sight(_ request: String) -> String? {
        guard request.range(of: #"\b(and|then)\b|,.*\bto\b.*,"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let mark = request.range(of: #"\b(where|when|with|that|of|moment|part|point|bit|second|time)\b"#, options: [.regularExpression, .caseInsensitive])
        let words = (mark.map { String(request[$0.upperBound...]) } ?? request).trimmingCharacters(in: .whitespaces)
        return Sight(words) == nil ? nil : words
    }

    static func rules(_ tools: [(name: String, use: String)]) -> String {
        """
        Turn a spoken Mac request into an ordered plan of tool calls that finishes the whole request, with no extra steps.
        Tools and their argument:
        \(tools.map { "\($0.name): \($0.use)." }.joined(separator: "\n"))
        Cover every part of the request in order. Never invent a web address. Use earlier turns to resolve corrections such as "no, I meant".
        For words such as this, that link or the author, keep them in the argument as the user said them.

        Examples:
        "start Orion and a fresh tab with news.org" = openApp Orion, newTab news.org
        "no, in Orion" after opening news.org elsewhere = openApp Orion, newTab news.org
        "new note in Bear saying call Sam" = openApp Bear, newDocument, typeText call Sam
        "find boots here and open the second" = searchHere boots, chooseResult 2
        "draft an apology to Kim in Bear" = openApp Bear, newDocument, composeText an apology to Kim
        "open my pinfold" = newTab pinfold.com
        "pause the film" while Bear is in front and Films: Dune is open = switchTo Films: Dune, lookAgain pause the film
        """
    }

    static func write(_ prompt: String, _ tools: [(name: String, use: String)]) async throws -> String {
        let step = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "tool", schema: .init(name: "Tool", anyOf: tools.map(\.name))),
            .init(name: "argument", schema: .init(type: String.self))
        ])
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Plan", properties: [
            .init(name: "steps", schema: .init(arrayOf: step, minimumElements: 1, maximumElements: 8))
        ]), dependencies: [])
        // A free-text argument can otherwise run on until the context is full.
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 300)
        let reply = try await LanguageModelSession(instructions: rules(tools)).respond(to: prompt, schema: schema, options: options)
        return try reply.content.value([GeneratedContent].self, forProperty: "steps").map {
            let argument = try $0.value(String.self, forProperty: "argument").replacingOccurrences(of: "\n", with: "\r").replacingOccurrences(of: "\t", with: " ")
            return "\(try $0.value(String.self, forProperty: "tool"))\t\(argument)"
        }.joined(separator: "\n")
    }
}

// What the planner may know about the Mac, whichever app is in front.
struct Scene {
    var front = ""
    var controls = [String]()   // "Leave call (Button)"
    var windows = [String]()    // "Browser: Weekly sync", never the one in front
    var said = ""
    var title = "", selected = "", field = ""
    var browsing = false, video = false
    var text = [String]()       // what can be read in the window, in reading order

    // What "this", "that link" or "her" can stand for.
    var seen: String {
        [title.isEmpty ? "" : "Window title: \(title)", selected.isEmpty ? "" : "Selected text: \(selected)", field.isEmpty ? "" : "Typing goes to: \(field)",
         text.isEmpty ? "" : "Text on screen:\n\(text.joined(separator: "\n"))"].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

enum Plan: Equatable { case run(String), ask(String), stuck }

extension Planner {
    // Command lines for a request, from the names on the screen alone. Nothing
    // here knows any particular app.
    // `unknown`: a bare "open X" that is not an installed app. Unrelated
    // controls would only tempt the model into clicking something else.
    static func author(_ goal: String, _ scene: Scene, unknown: String? = nil, model: IntentModel, report: (String) -> Void) async throws -> Plan {
        var scene = scene
        let said = scene.said
        // The controls in front mean nothing to a request about another app.
        let apps = try Blood.named(goal, model.names), elsewhere = !apps.isEmpty && !apps.contains(scene.front)
        let video = scene.video && !elsewhere
        let known = video && moment(goal, video: true) ? sight(goal).map { "findMoment\t\($0)" } : nil
        let listed = elsewhere ? [] : Array(try Blood.rank(goal, scene.controls, only: unknown != nil).prefix(120))
        if let unknown, listed.isEmpty, let site = try await model.site(unknown) { return .run(Web.open(site)) }
        var prompt = "\(scene.said)\nApp in front: \(scene.front)"
            + (listed.isEmpty ? "" : "\nControls: " + listed.joined(separator: ", "))
            + (scene.windows.isEmpty || unknown != nil ? "" : "\nOther open windows: " + scene.windows.joined(separator: ", "))
        for attempt in 0..<2 {
            let raw: String
            do { raw = if let known, attempt == 0 { known } else { try await model.write(prompt + "\nRequest: \(goal)", offered(goal, video: video)) } }
            catch {
                // The model would not plan this. It may still match one control.
                try Task.checkCancellation()
                let look = "@look " + String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
                let body = try await settle(goal, look, listed, scene, model)
                guard body != look else { throw error }
                return .run(body)
            }
            let written = try named(raw, listed, scene, model)
            let (steps, filled) = try await fill(written, goal, scene, model, report)
            try Task.checkCancellation()
            if ProcessInfo.processInfo.environment["TERN_TRACE"] != nil { report("Steps · " + steps.replacingOccurrences(of: "\n", with: " → ").replacingOccurrences(of: "\t", with: " ")) }
            scene.said = said + filled
            let bound = try Blood.bind(goal, scene, apps: model.names, steps: steps, last: attempt == 1)
            var body = bound.split(separator: "\n", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            var missing: String?
            for line in body.components(separatedBy: "\n") {
                guard let op = try OperationLine(line), op.kind == "@web", let host = Web.link(op.second)?.host,
                      !"\(goal) \(scene.said)".localizedCaseInsensitiveContains(host), await !Web.exists(host) else { continue }
                missing = host
            }
            if let missing { body = "\(missing) does not exist." }
            else if unknown != nil, listed.isEmpty, body.contains("@name ") || body.contains("@look ") { body = "No listed control has that name." }
            else if unknown != nil, body.contains("@web find ") { body = "The user did not ask to search the web." }
            else if let unknown, body.caseInsensitiveCompare("open " + Web.quoted(unknown)) == .orderedSame { return .stuck }
            else if bound.hasPrefix("run") { return .run(try await settle(goal, body, listed, scene, model)) }
            if bound.hasPrefix("ask") { return .ask(body.isEmpty ? "What should I do?" : body) }
            report("Mac model · revising the plan · \(body)")
            prompt += "\nThe last plan was wrong. \(body)"
        }
        return .stuck
    }

    private static func bare(_ row: String) -> String { row.replacingOccurrences(of: #" \(\w+\)$"#, with: "", options: .regularExpression) }

    // "Switch to Participants" with a Participants button and no such window or
    // app means the button.
    private static func named(_ steps: String, _ listed: [String], _ scene: Scene, _ model: IntentModel) throws -> String {
        let controls = Set(listed.map(bare))
        return try steps.components(separatedBy: "\n").map { row in
            let parts = row.components(separatedBy: "\t")
            guard parts.count == 2, ["switchTo", "openApp"].contains(parts[0]), controls.contains(parts[1]),
                  !scene.windows.contains(where: { $0.localizedCaseInsensitiveContains(parts[1]) }), try Blood.installed(parts[1], model.names).isEmpty else { return row }
            return "click\t\(parts[1])"
        }.joined(separator: "\n")
    }

    // Tools are chosen without the page, which would pull a small model off
    // course. The page only fills in what "this" or "that link" stands for.
    private static func fill(_ steps: String, _ goal: String, _ scene: Scene, _ model: IntentModel, _ report: (String) -> Void) async throws -> (String, String) {
        guard !scene.text.isEmpty || !scene.selected.isEmpty else { return (steps, "") }
        let seen = scene.seen
        var rows = [String](), filled = ""
        var here = true
        for row in steps.components(separatedBy: "\n") {
            let parts = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            var tool = parts[0], words = parts.count > 1 ? parts[1] : ""
            switch tool {
            case "openApp": if try !Blood.installed(words, model.names).isEmpty { here = false }
            case "newTab": if Web.link(words) != nil { here = false }
            case "switchTo": if !words.isEmpty { here = false }
            default: break
            }
            // A page without a search field can only mean the web.
            let web = goal.range(of: #"\b(web|online|internet)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            if tool == "searchHere", here, web || (scene.browsing && !scene.controls.contains { $0.range(of: "search|find", options: [.regularExpression, .caseInsensitive]) != nil }) { tool = "webSearch" }
            if tool == "webSearch", Web.link(words) != nil, !goal.localizedCaseInsensitiveContains(words) { tool = "newTab" }
            if tool == "newTab", !words.isEmpty, Web.link(words) == nil || !goal.localizedCaseInsensitiveContains(words) {
                // One of the addresses on the screen, and never any other.
                let links = try Blood.addresses(seen)
                if Blood.points(goal), let first = links.first {
                    words = links.count == 1 ? first : (try? await pick(goal, after: "", links, model: model)) ?? first
                    filled += "\n" + words
                }
            } else if ["webSearch", "searchHere", "createReminder", "composeText"].contains(tool), !words.isEmpty {
                // The model tends to drop "the" from "the author".
                if let range = goal.range(of: words, options: .caseInsensitive), let lead = goal[..<range.lowerBound].split(separator: " ").last,
                   Blood.points("\(lead) \(words)") { words = "\(lead) \(words)" }
                if Blood.points(words) {
                    // "this" alone is the selection, or else the document in front. Only a
                    // phrase such as "the author" needs the model to read the page.
                    let bare = Blood.barePointer(words)
                    var name = bare && !scene.selected.isEmpty ? scene.selected : bare && tool == "createReminder" ? scene.title : ""
                    if name.isEmpty { name = try await model.resolve(goal, words, seen) }
                    let known = Blood.grounded(name, "\(seen) \(goal) \(words)")
                    let phrase = known ? try Blood.standIn(words, name) : words
                    report("On screen · “\(words)” is \(known ? phrase : "unclear")")
                    words = phrase
                    filled += "\n" + phrase
                }
            }
            // A browser has no documents of its own. "Make a note" there means the app for notes.
            if tool == "newDocument", here, scene.browsing, let app = try Blood.rank(goal, model.names, only: true).first { rows.append("openApp\t\(app)") }
            rows.append("\(tool)\t\(words)")
        }
        return (rows.joined(separator: "\n"), filled)
    }

    // Choosing among twenty tools and a hundred controls at once is where a
    // small model slips. A plan that comes down to one control gets a second
    // question with only the real names as answers, and a tie gets a third.
    private static func settle(_ goal: String, _ body: String, _ listed: [String], _ scene: Scene, _ model: IntentModel) async throws -> String {
        func quoted(_ text: String) throws -> String { String(decoding: try JSONEncoder().encode(text), as: UTF8.self) }
        // Leaving for a window the request says nothing about deserves a second question.
        if body.hasPrefix("@window ") {
            let row = try JSONDecoder().decode(String.self, from: Data(body.prefix { $0 != "\n" }.dropFirst(8).utf8))
            if try Blood.rank(goal, [row], only: true).isEmpty {
                guard let meant = try await pick(goal, after: "", scene.windows.map { "Go to window \($0)" }, model: model) else { return try "@look \(quoted(goal))" }
                return try "@window \(quoted(String(meant.dropFirst(13))))\n@pick \(quoted(goal))"
            }
        }
        guard !listed.isEmpty, !body.contains("\n"), body.hasPrefix("@name click ") || body.hasPrefix("@look ") else { return body }
        var names = [String]()
        for name in listed.map(bare) where !names.contains(name) { names.append(name) }
        let planned = body.hasPrefix("@name ") ? try JSONDecoder().decode(String.self, from: Data(body.dropFirst(12).utf8)) : nil
        if let planned, Blood.said(goal, planned) { return body }
        // What is meant may be in a window behind this one, or a link in the text.
        // "That link" is in front of the user, not in some other window.
        let windows = Dictionary((Blood.points(goal) ? [] : scene.windows).map { ("Go to window \($0)", $0) }, uniquingKeysWith: { a, _ in a })
        let opens = goal.range(of: #"\b(open|visit|follow|link|site|website|page)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        let links = Dictionary(opens && (Blood.points(goal) || goal.contains(" the ")) ? try Blood.addresses(scene.seen).map { ("Open link \($0)", $0) } : [], uniquingKeysWith: { a, _ in a })
        guard var choice = try await pick(goal, after: "", names + windows.keys.sorted() + links.keys.sorted(), model: model) else { return body }
        if let planned, planned != choice, names.contains(planned) {
            choice = try await pick(goal, after: "", [planned, choice], model: model) ?? planned
        }
        if let link = links[choice] { return "@web new " + String(decoding: try JSONEncoder().encode(["", link]), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") }
        if let window = windows[choice] { return try "@window \(quoted(window))\n@pick \(quoted(goal))" }
        return try "@name click " + quoted(choice)
    }

    // The one control that does what was asked, or nothing. Also answers what a
    // click brings up: leave or end for all, which screen to share.
    static func pick(_ goal: String, after done: String, _ options: [String], model: IntentModel) async throws -> String? {
        let choice = try await model.match("""
            Match a spoken request to one control of a Mac app. First say in plain words what the user wants to happen. Then choose the control whose name means that, even if it uses quite different words.
            Prefer a control that acts at once over settings or options, and one that affects only the user. Choose nothing if the request is already done, or if no control does it.
            """, "Controls: \(options.joined(separator: ", "))" + (done.isEmpty ? "" : "\nAlready done: \(done)") + "\nRequest: \(goal)", options + ["nothing"])
        return choice == "nothing" ? nil : choice
    }
}

extension Agent {
    // Command lines for a request the grammar can't read by itself.
    func author(_ goal: String, unknown: String? = nil) async throws -> String {
        report("Mac model · planning")
        // A request about another app needs no look at this one.
        let front = desk.executor.elementApp().flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        if unknown == nil, try Blood.named(goal, model.names).allSatisfy({ $0 == front }) { try await desk.admit() }
        async let open = Task.detached { OpenWindow.list() }.value
        _ = desk.scan()
        var scene = Scene(front: desk.screen.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "", said: memory.spoken)
        scene.controls = desk.screen.entries.sorted { $0.key < $1.key }.compactMap { _, entry in
            entry.actionable ? entry.name.map { "\($0) (\(entry.info.role.dropFirst(2)))" } : nil
        }
        desk.context(into: &scene)
        scene.video = desk.video != nil
        // A test or a background run is bound to one app.
        if desk.executor.targetApp == nil {
            let here = desk.screen.window?.title ?? ""
            scene.windows = Array(await open.map(\.row).filter { $0 != "\(scene.front): \(here)" }.prefix(25))
        }
        switch try await Planner.author(goal, scene, unknown: unknown, model: model, report: report) {
        case .run(var body):
            // Nothing listed does it. The control may only be hiding.
            if body.hasPrefix("@look "), !body.contains("\n"), let line = try await uncover(goal, after: "") { body = line }
            report("Mac model · plan · " + (try tools(in: body)).joined(separator: " → "))
            return body
        case .ask(let question):
            memory.begin(goal, steps: [])
            memory.question = question
            throw Problem(question)
        case .stuck:
            // Nothing on this Mac goes by that name.
            if let unknown { return Web.look(unknown) }
            // Nothing usable twice. One control may still do it. If not, work it out from the screen, a step at a time.
            if let line = try await pick(goal) { return line }
            return "@look " + String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
        }
    }

    // Find the control on a screen that was not visible when the plan was made.
    func pick(_ goal: String) async throws -> String? {
        if desk.mode == .dryRun { return nil }
        let deadline = ContinuousClock.now + desk.patience
        repeat {
            _ = try await desk.observe()
            if desk.screen.entries.values.contains(where: \.actionable) { break }
            try await Task.sleep(for: .milliseconds(80))
        } while ContinuousClock.now < deadline
        let done = memory.performed.last ?? ""
        if let found = try await choose(goal, after: done, among: { $0.actionable }) { return try desk.targetLine("click", found) }
        return try await uncover(goal, after: done)
    }

    // Calls and players hide their controls until the pointer moves over the window.
    // Only what that brings up is new: the rest was already turned down.
    private func uncover(_ goal: String, after done: String) async throws -> String? {
        guard desk.mode == .drive, let frame = desk.screen.window?.frame, let middle = desk.map.toShot(frame.midX, frame.midY) else { return nil }
        let before = Set(desk.screen.entries.values.compactMap { $0.actionable ? $0.name : nil })
        for step in [0, 16] { _ = try await desk.perform(.move(x: middle.x + step, y: middle.y + step)) }
        let deadline = ContinuousClock.now + .milliseconds(600)
        repeat {
            _ = try await desk.observe()
            if let found = try await choose(goal, after: done, among: { $0.actionable && $0.name.map { !before.contains($0) } == true }) { return try desk.targetLine("click", found) }
            try await Task.sleep(for: .milliseconds(60))
        } while ContinuousClock.now < deadline
        return nil
    }

    // The last click of a request may have opened a sheet, menu or dialog.
    func followUp(_ goal: String, _ step: String, before: Set<String>) async throws -> String? {
        guard desk.mode == .drive || desk.mode == .background, desk.answered, canPlan else { return nil }
        _ = try await desk.observe()
        return try await choose(goal, after: step) { $0.actionable && $0.info.layer != nil && $0.name.map { !before.contains($0) } == true }.map { try desk.targetLine("click", $0) }
    }

    private func choose(_ goal: String, after done: String, among allowed: (ElementEntry<AXNode>) -> Bool) async throws -> Int? {
        var offered = [String: [Int]]()
        for (id, entry) in desk.screen.entries where allowed(entry) {
            if let name = entry.name { offered[name, default: []].append(id) }
        }
        guard !offered.isEmpty else { return nil }
        let names = Array(try Blood.rank(goal, offered.keys.sorted()).prefix(150))
        report("Mac model · choosing among \(names.count) controls")
        guard let choice = try await Planner.pick(goal, after: done, names, model: model), let ids = offered[choice] else { return nil }
        guard ids.count == 1 else { throw Problem("Several controls are called \(choice). Which one?") }
        return ids[0]
    }

    // Where something is: a line that marks it, and the place in words.
    func locate(_ what: String, _ goal: String) async throws -> (String, String?)? {
        _ = try await desk.observe()
        let name = what.replacingOccurrences(of: #"^(the|my) | (button|link|icon)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        var found = Int(try Blood.match(name, desk.screen.labels))
        if found == nil, canPlan { found = try await choose(goal, after: "", among: { $0.actionable }) }
        guard let found, let entry = desk.screen.entries[found], let spot = entry.ref.frame, let window = desk.screen.window?.frame else { return nil }
        return (try desk.targetLine("highlight", found), "\(entry.name ?? name) is \(Self.place(spot, in: window)).")
    }

    static func place(_ spot: CGRect, in window: CGRect) -> String {
        let x = (spot.midX - window.minX) / window.width, y = (spot.midY - window.minY) / window.height
        let row = y < 0.34 ? "top" : y > 0.66 ? "bottom" : "", side = x < 0.34 ? "left" : x > 0.66 ? "right" : ""
        return row.isEmpty ? (side.isEmpty ? "in the middle" : "on the \(side)") : "at the \(row)" + (side.isEmpty ? "" : " \(side)")
    }
}

extension Error {
    // When macOS's own model service fails, its error is only a code.
    var plain: String {
        func broken(_ error: NSError) -> Bool {
            error.domain.hasPrefix("ModelManagerServices") || error.underlyingErrors.contains { broken($0 as NSError) }
        }
        return broken(self as NSError)
            ? "Apple’s model on this Mac isn’t answering. Try again in a minute, or restart your Mac if it keeps happening." : localizedDescription
    }
}
