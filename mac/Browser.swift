import AppKit
import UniformTypeIdentifiers
import FreefallClient
import FreefallCore

struct OperationLine {
    let kind: String
    let action: String
    let first: String
    let second: String

    init(website: URL) {
        kind = "@web"
        action = "visit"
        first = ""
        second = website.absoluteString
    }

    init?(_ line: String) throws {
        guard line.hasPrefix("@web ") || line.hasPrefix("@board ") else { return nil }
        let parts = line.split(separator: " ", maxSplits: 2)
        guard parts.count == 3,
              let fields = try? JSONDecoder().decode([String].self, from: Data(parts[2].utf8)),
              fields.count == 2 else { throw Problem("Incomplete action") }
        kind = String(parts[0])
        action = String(parts[1])
        first = fields[0]
        second = fields[1]
    }
}

enum Web {
    static let sample = URL(string: "https://example.org")!

    // Same suffix data as Freefall's open_links. Leave local paths, bundle
    // identifiers and common file-like endings to the native resolver.
    // Installed apps whose own name looks like an address.
    private static let dotted = Set(Executor.installedApplications().map { $0.deletingPathExtension().lastPathComponent.lowercased() }.filter { $0.contains(".") })

    static func link(_ raw: String) -> URL? {
        let explicit = raw.lowercased().hasPrefix("https://") || raw.lowercased().hasPrefix("http://")
        guard explicit || raw.contains("."),
              var parsed = (try? OpenTarget.linkURL(explicit ? raw : "https://" + raw)).flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              let host = parsed.host?.lowercased() else { return nil }
        // Speech writes names with capitals.
        parsed.host = host
        guard let url = parsed.url else { return nil }
        if explicit { return url }
        let parts = host.components(separatedBy: ".")
        guard parts.count > 1, let suffix = parts.last, webSuffixes.contains(suffix),
              !["app","exe","txt","md","pdf","docx","xlsx"].contains(suffix),
              !(parts.count > 2 && ["com","org","net","io"].contains(parts[0])),
              !dotted.contains(host),
              !(parts.count == 2 && "am bz cc java mk ml mm mov pl pm ps py rs sc sh so tf zip".split(separator:" ").contains(Substring(suffix))),
              host.range(of: #"^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]+$"#, options: .regularExpression) != nil else { return nil }
        return url
    }

    // "open report.html" is a file on this Mac, not a site.
    static func local(_ step: String) -> String {
        guard let op = try? OperationLine(step), op.kind == "@web", op.action != "find", !op.second.contains("/"), link(op.second) == nil,
              let type = UTType(filenameExtension: (op.second as NSString).pathExtension), type.isDeclared, !type.conforms(to: .application) else { return step }
        let place = op.first.replacingOccurrences(of: #"^(the|my) "#, with: "", options: [.regularExpression, .caseInsensitive])
        let pair = place.lowercased().hasSuffix(" folder") ? ["\(place.dropLast(7))/\(op.second)", ""] : [op.second, op.first]
        return (try? JSONEncoder().encode(pair)).map { "@file " + String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") } ?? step
    }

    // Any app may register for links. Browsers also declare that they browse.
    static var browsers: [URL] { NSWorkspace.shared.urlsForApplications(toOpen: sample).filter(isBrowser) }
    static func isBrowser(_ app: URL) -> Bool {
        (Bundle(url: app)?.infoDictionary?["NSUserActivityTypes"] as? [String])?.contains(NSUserActivityTypeBrowsingWeb) == true
    }

    static func quoted(_ text: String) -> String { ((try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\"").replacingOccurrences(of: "\\/", with: "/") }
    static func open(_ site: URL) -> String { "open " + quoted(site.absoluteString) }
    static func look(_ words: String) -> String { "@web find [\"\",\(quoted(words))]" }

    // Sites installed as apps, with the address each one starts at. Browsers note it in the app itself.
    static func apps(_ installed: [URL] = Executor.installedApplications()) -> [(name: String, host: String)] {
        installed.compactMap { app in
            guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let start = info["CrAppModeShortcutURL"] as? String ?? (info["Manifest"] as? [String: Any])?["start_url"] as? String,
                  let host = URL(string: start)?.host else { return nil }
            return (app.deletingPathExtension().lastPathComponent, bare(host))
        }
    }
    static func bare(_ host: String) -> String { let h = host.lowercased(); return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }

    // A site the model named, not the user, has to exist before Tern goes there.
    static func exists(_ host: String) async -> Bool {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var found: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, "443", nil, &found)
                if let found { freeaddrinfo(found) }
                // Offline is not the same as missing. The browser will say so.
                done.resume(returning: status != EAI_NONAME)
            }
        }
    }

    static func search(_ words: String) -> URL? {
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: words)]
        return parts?.url
    }

    static func browser(_ name: String, among names: [String]) throws -> String {
        let q = Array(name.utf8), rows = Array(names.joined(separator: "\n").utf8)
        let match = try Blood.read { slip_browser(q,q.count,rows,rows.count,$0,$1) }
        guard !match.isEmpty, match != "?" else { throw Problem("Which browser did you mean by “\(name)”?") }
        return match
    }

    static func matches(_ actual: URL, _ expected: URL) -> Bool {
        guard let a = URLComponents(url: actual, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: expected, resolvingAgainstBaseURL: false) else { return false }
        // A search page adds its own parameters. The words are what matters.
        if b.path == "/search", a.path == b.path, a.host?.lowercased() == b.host?.lowercased(),
           let words = b.queryItems?.first(where: { $0.name == "q" })?.value {
            return a.queryItems?.first(where: { $0.name == "q" })?.value?.replacingOccurrences(of: "+", with: " ") == words
        }
        // Asked for by name alone, a site may send you to its www or its start page.
        if ["", "/"].contains(b.percentEncodedPath), b.query == nil, b.fragment == nil, b.port == nil, a.port == nil, a.scheme?.lowercased() == "https",
           let here = a.host.map(bare), let site = b.host.map(bare), here == site || here.hasSuffix("." + site) { return true }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && a.port == b.port && a.user == b.user && a.password == b.password
            && (a.percentEncodedPath.isEmpty ? "/" : a.percentEncodedPath) == (b.percentEncodedPath.isEmpty ? "/" : b.percentEncodedPath)
            && a.percentEncodedQuery == b.percentEncodedQuery && a.percentEncodedFragment == b.percentEncodedFragment
    }

    static func isAddress(role: String, chrome: Bool?, title: String, identifier: String) -> Bool {
        guard chrome == true, ["AXTextField","AXComboBox","AXSearchField"].contains(role) else { return false }
        return ["web_browser_address_and_search_field","urlbar-input","addressfield"].contains(identifier.lowercased())
            || ["address and search bar","search or enter address","smart search field","address bar","search or enter website name","search or enter web address","search or enter url"].contains(title.lowercased())
    }
}

// What the user is likely to name: their apps, the sites they use and their own words.
struct Names {
    private(set) var sites = [String]()
    private(set) var spoken = ""

    // Browser history would know more sites, but it is private and stays unread.
    init(aliases: [String: String] = [:], terms: [String: String] = [:], installed: [URL] = [], running: [String] = []) {
        let words = terms.values.filter { Web.link($0) == nil }.sorted()
        sites = Set(terms.values.compactMap { Web.link($0)?.host }.map(Web.bare) + Web.apps(installed).map(\.host)).sorted()
        let apps = installed.filter { !$0.path.hasPrefix("/System/") }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
        // The recognizer keeps the first few, so the surest come first.
        var seen = Set<String>(), list = [String]()
        func add(_ name: String) { if seen.insert(name.lowercased()).inserted { list.append(name) } }
        (aliases.values.sorted() + sites.map { String($0.prefix { $0 != "." }) } + running).forEach(add)
        for i in 0..<max(words.count, apps.count) {
            if i < words.count { add(words[i]) }
            if i < apps.count { add(apps[i]) }
        }
        spoken = list.joined(separator: " - ")
    }
}

struct WebIntent {
    var browser: String
    var url: URL?
    var originalTab: AXNode?
    var created = false
    var submitted = false
    var window: AXNode?
    var tab: AXNode?
    var oldTitle: String?
}

// Keep the target pinned through the whole address-bar transaction, even
// between a successful write and Return. A native Find field isn't a URL bar.
struct AddressBar {
    let targeted: () -> Bool
    let read: () -> String?
    let send: (Command) async throws -> Void

    func visit(_ url: URL) async throws {
        func check() throws {
            try Task.checkCancellation()
            guard targeted() else { throw Problem("The browser lost focus. Stopped navigation.") }
        }
        try check()
        try await send(.press(keys: ["cmd","l"]))
        let deadline = ContinuousClock.now + .seconds(1)
        while read() == nil && ContinuousClock.now < deadline {
            try check()
            try await Task.sleep(for: .milliseconds(35))
        }
        try check()
        guard read() != nil else { throw Problem("Couldn’t identify the address bar. No text entered.") }
        try await send(.type(text: url.absoluteString))
        try check()
        // The browser may have completed the address from its history. The rest is selected.
        if let value = read(), value != url.absoluteString, value.hasPrefix(url.absoluteString) {
            try await send(.press(keys: ["delete"]))
            try check()
        }
        guard read() == url.absoluteString else { throw Problem("Address not confirmed. Return wasn’t sent.") }
        try check()
        try await send(.press(keys: ["return"]))
    }
}

extension Desktop {
    func browserTarget(_ requested: String) throws -> URL {
        let handlers = Web.browsers
        if !requested.isEmpty {
            let resolved = AppNames.resolve(requested, aliases: aliases)
            let names = handlers.map { $0.deletingPathExtension().lastPathComponent }
            let name = try Web.browser(resolved, among: names)
            guard let index = names.firstIndex(of: name) else { throw Problem("Browser unavailable.") }
            return handlers[index]
        }
        if executor.targetApp != nil {
            guard let target = executor.targetBrowser() else { throw Problem("The target app isn’t a browser.") }
            return target
        }
        for candidate in [executor.openedApp, executor.frontApp(), executor.defaultHandler(Web.sample)] {
            if let candidate, executor.isBrowser(candidate, Web.sample) { return candidate }
        }
        throw Problem("Which browser should I use?")
    }
}

private struct BrowserWindow {
    let app: NSRunningApplication
    var root: AXNode { AXNode.application(pid: app.processIdentifier) }
    static func front(_ bundle: String) -> BrowserWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundle, Access.allowed(app.processIdentifier) else { return nil }
        return BrowserWindow(app: app)
    }
    var window: AXNode? {
        if let value = root.attr(kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
            return AXNode(value as! AXUIElement)
        }
        return root.windows.first
    }
    var address: AXNode? {
        guard let field = root.focused, !field.isSecure,
              let focus = AXSearch.focus(of: app),
              Web.isAddress(role: focus.role, chrome: focus.chrome, title: focus.title, identifier: field.identifier),
              let still = root.focused, CFEqual(field.element, still.element) else { return nil }
        return field
    }
    var document: String? {
        let value = window?.attr(kAXDocumentAttribute)
        return (value as? URL)?.absoluteString ?? value as? String
    }
    // Walk the browser chrome, never the page's own tab-like controls.
    var selected: AXNode? {
        guard let window else { return nil }
        var todo = [window]
        while let node = todo.popLast() {
            let role = node.role
            if role == "AXWebArea" || role == "AXScrollArea" { continue }
            if role == "AXTabGroup" || node.subrole == "AXTabBar" {
                let tabs = node.attr("AXTabs") as? [AXUIElement]
                if let tab = (tabs?.map(AXNode.init) ?? node.children).first(where: {
                    ($0.attr(kAXSelectedAttribute) as? Bool) == true || $0.value == "1"
                }) { return tab }
            }
            todo.append(contentsOf: node.children.reversed())
        }
        return nil
    }
}

extension Agent {
    func navigate(_ op: OperationLine) async throws -> String {
        let executor = desk.executor
        guard desk.mode != .guide else { throw Problem("Guide only points and explains") }
        let correction = op.action == "correct"
        var intent: WebIntent
        let manual = op.action == "manual"
        let retry = op.action == "resume"
        if correction || manual || retry {
            guard let previous = memory.web else { throw Problem("Which browser and address should I use?") }
            intent = previous
            if !retry {
                intent.submitted = false
                intent.tab = nil
                if manual { intent.created = false; intent.window = nil }
            }
        } else {
            let url = op.action == "find" ? Web.search(op.second) : Web.link(op.second)
            guard op.second.isEmpty || url != nil else { throw Problem("What’s the full website address?") }
            var browser = op.first
            if browser.isEmpty, op.action == "new", executor.targetApp == nil {
                browser = memory.browser ?? ""
                // An explicit focus change to another browser takes precedence.
                if desk.mode == .drive, let front = executor.frontApp(), executor.isBrowser(front, Web.sample) {
                    browser = front.deletingPathExtension().lastPathComponent
                }
            }
            intent = WebIntent(browser: browser, url: url)
        }
        memory.web = intent
        let target = try desk.browserTarget(intent.browser)
        let name = target.deletingPathExtension().lastPathComponent
        intent.browser = name
        memory.web = intent
        guard let bundle = Bundle(url: target)?.bundleIdentifier else { throw Problem("No browser identity") }
        if let requested = executor.targetApp, ![name,bundle].contains(where: { $0.caseInsensitiveCompare(requested) == .orderedSame }),
           Apps.find(requested)?.bundleIdentifier != bundle { throw Problem("Different browser requested for this target") }
        memory.browser = name
        if op.action == "window" {
            if desk.mode == .dryRun { return "Would switch to an existing \(name) window" }
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { throw Problem("No existing \(name) window.") }
            try await desk.admit(app.processIdentifier)
            guard let window = BrowserWindow(app: app).window else { throw Problem("No existing \(name) window.") }
            try Task.checkCancellation()
            guard app.activate(), window.perform(kAXRaiseAction) else { throw Problem("Couldn’t raise \(name).") }
            try await Task.sleep(for: .milliseconds(120))
            guard app.isActive, let current = BrowserWindow(app: app).window, CFEqual(current.element, window.element) else {
                throw Problem("Couldn’t verify the active window.")
            }
            return "Switched to \(name)"
        }
        let description = "\(name) · \(op.action == "find" ? "Search" : op.action == "new" ? "New tab" : op.action == "visit" ? "Open" : "Existing tab") \(intent.url?.absoluteString ?? "")"
        if desk.mode == .dryRun { return "Would use \(description)" }
        let new = op.action == "new", earlier = BrowserWindow.front(bundle)?.document
        if ["visit", "find"].contains(op.action), let url = intent.url {
            executor.openedApp = target
            _ = try await desk.perform(.open(target: url.absoluteString))
            checkpoint(submitted: true)
        } else {
            if !new && NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
                throw Problem("No existing \(name) window. Ask for a new tab.")
            }
            if executor.elementApp().flatMap({ NSRunningApplication(processIdentifier: $0) })?.bundleIdentifier != bundle {
                _ = try await desk.perform(.open(target: name))
            }
        }
        var deadline = ContinuousClock.now + .seconds(3)
        func active() -> NSRunningApplication? {
            guard let pid = executor.elementApp(), let app = NSRunningApplication(processIdentifier: pid),
                  app.bundleIdentifier == bundle else { return nil }
            return app
        }
        while active() == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        guard let app = active() else { throw Problem("Couldn’t confirm \(name) as the target.") }
        // Opening an address needs no look inside the browser.
        if ["visit", "find"].contains(op.action), !Access.allowed(app.processIdentifier) { return description }
        try await desk.admit()
        deadline = ContinuousClock.now + .seconds(3)
        let page = BrowserWindow(app: app)
        // A cold browser can be frontmost before its window is exposed to Accessibility.
        while page.window == nil && ContinuousClock.now < deadline {
            guard active()?.processIdentifier == app.processIdentifier else { throw Problem("Browser focus changed.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard active()?.processIdentifier == app.processIdentifier, let window = page.window else {
            throw Problem("No visible browser window.")
        }
        if let saved = intent.window, !CFEqual(saved.element, window.element) {
            throw Problem("The browser window changed. Select it and say “use this tab”.")
        }
        memory.web?.window = window
        let sameWindow = {
            active()?.processIdentifier == app.processIdentifier && !app.isTerminated &&
            page.window.map { CFEqual($0.element, window.element) } == true
        }
        if new {
            memory.web?.originalTab = page.selected
            memory.web?.oldTitle = page.window?.title
            guard sameWindow() else { throw Problem("Browser changed before the new tab opened.") }
            _ = try await desk.perform(.press(keys: ["cmd","t"]))
            memory.web?.created = true
            checkpoint(submitted: false)
            try await Task.sleep(for: .milliseconds(150))
            guard sameWindow() else { throw Problem("Browser changed after the new tab opened.") }
        }
        if new || (retry && intent.created && intent.tab == nil && !intent.submitted) {
            let changed = memory.web?.originalTab.flatMap { old in page.selected.map { !CFEqual(old.element, $0.element) } }
            if changed != true && (changed == false || memory.web?.oldTitle == page.window?.title) {
                throw Problem("Sent New Tab but couldn’t confirm a different tab. Check \(name).")
            }
        } else if correction && intent.created {
            guard let tab = intent.originalTab, tab.pid == app.processIdentifier, sameWindow() else {
                throw Problem("I can’t identify the earlier tab. Select it and say “use this tab”.")
            }
            try Task.checkCancellation()
            guard tab.perform(kAXPressAction) else { throw Problem("The previous tab is unavailable.") }
            try await Task.sleep(for: .milliseconds(120))
            guard let current = page.selected, CFEqual(tab.element, current.element) else { throw Problem("Select the previous tab in \(name).") }
            memory.web?.created = false
        }
        let tab = intent.tab ?? page.selected
        memory.web?.tab = tab
        let targeted = {
            guard sameWindow() else { return false }
            if let tab { return page.selected.map { CFEqual($0.element, tab.element) } == true }
            return true
        }
        guard targeted() else { throw Problem("The browser tab changed.") }
        guard let url = intent.url else {
            guard page.window != nil else { throw Problem("No visible browser window.") }
            return description
        }
        if !["visit", "find"].contains(op.action) && !intent.submitted && page.document != url.absoluteString {
            let bar = AddressBar(targeted: targeted, read: { page.address?.value }, send: { _ = try await self.desk.perform($0) })
            try await bar.visit(url)
            checkpoint(submitted: true)
        }
        let wait = ContinuousClock.now + .seconds(2)
        var arrived: (at: String, since: ContinuousClock.Instant)?
        repeat {
            try Task.checkCancellation()
            guard targeted() else { break }
            if let document = page.document, let final = URL(string: document) {
                if Web.matches(final, url) { return description }
                // Many sites send you on to another address. A new page that stays is where it leads.
                if document != earlier, let host = final.host, ["http", "https"].contains(final.scheme) {
                    if arrived?.at != document { arrived = (document, .now) }
                    else if let arrived, ContinuousClock.now - arrived.since > .milliseconds(600) { return "\(description) → \(host)" }
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < wait
        unverified = true
        if memory.pending.count > 1 || !memory.workflowTail.isEmpty || memory.pending.isEmpty {
            throw Problem("Page unverified in \(name). Check the destination before continuing.")
        }
        return "Sent to \(name) · page unverified"
    }

    // What is already on this Mac decides: an installed app, a site installed as an app,
    // or else the site itself. The model is asked only for an address nobody gave.
    func destination(_ goal: String, _ route: String) async throws -> String? {
        let apps = model.names, known = Set(apps.map { $0.lowercased() })
        // The user's own names for apps count as names too.
        let found = try Blood.destination(goal, apps + desk.aliases.keys.filter { !known.contains($0.lowercased()) }.sorted())
        guard found.count > 1 else { return nil }
        let name = found[1]
        switch found[0] {
        case "address":
            if let browser = ownTab(for: name), Web.link(name) != nil { return "@web current [\(Web.quoted(browser)),\(Web.quoted(name))]" }
            if let app = Web.apps(model.applications()).first(where: { $0.host == name }) { return "open " + Web.quoted(app.name) }
            return Web.link(name).map(Web.open)
        case "app":
            // The user's own corrections come first.
            guard case .open(let known) = try? desk.parse(route), case let app = try Blood.installed(known, apps), !app.isEmpty else { return "open " + Web.quoted(AppNames.resolve(name, aliases: desk.aliases)) }
            return "open " + Web.quoted(app)
        case "like":
            return onScreen(found[2]) ? nil : "open " + Web.quoted(AppNames.resolve(name, aliases: desk.aliases))
        default:
            if let site = Web.link(name) { return Web.open(site) }
            if let app = Web.apps(model.applications()).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }), let site = Web.link("https://" + app.host) { return Web.open(site) }
            guard canPlan else { return nil }
            report("Looking up the address")
            return try await model.site(name).map(Web.open) ?? Web.look(name)
        }
    }

    // The tab Tern just opened empty, or for this same site, while it is still in front.
    private func ownTab(for site: String) -> String? {
        guard let web = memory.web, web.url?.host.map(Web.bare) == site || (web.url == nil && memory.performed.last?.hasPrefix("@web new ") == true) else { return nil }
        if desk.mode == .dryRun { return web.browser }
        guard let app = NSWorkspace.shared.frontmostApplication, app.localizedName == web.browser || app.bundleURL?.deletingPathExtension().lastPathComponent == web.browser,
              Access.allowed(app.processIdentifier), let tab = web.tab, let now = BrowserWindow(app: app).selected, CFEqual(tab.element, now.element) else { return nil }
        return web.browser
    }

    // A turn that only gives a name again, such as "Z-O-R-V-A.in", puts the last one right.
    func amended(_ text: String) throws -> String? {
        let fix = try Blood.amended(text, after: memory.web?.url?.host ?? "")
        guard fix.count == 2 else { return nil }
        let name = fix[1]
        if let site = Web.link(name), let host = site.host {
            if fix[0] == "spelled" { learned = name }
            if site.path.count < 2, let app = Web.apps(model.applications()).first(where: { $0.host == Web.bare(host) }) { return "open " + Web.quoted(app.name) }
            return memory.web.map { "@web current [\(Web.quoted($0.browser)),\(Web.quoted(name))]" } ?? Web.open(site)
        }
        guard fix[0] == "spelled", (memory.performed + memory.pending).last?.hasPrefix("open ") == true else { return nil }
        let app = try Blood.installed(name, model.names)
        return "open " + Web.quoted(app.isEmpty ? name : app)
    }

    // The pending head becomes a continuation. A retry must neither open a
    // second tab nor resubmit an address after Return has already been posted.
    func checkpoint(submitted: Bool) {
        memory.web?.submitted = submitted
        if !memory.pending.isEmpty { memory.pending[0] = Self.webContinuation }
    }

    static let webContinuation = #"@web resume ["",""]"#
}
