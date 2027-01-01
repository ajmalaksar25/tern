import AppKit
import AVFoundation
import FreefallClient
import FreefallCore
import SwiftUI

/// History, saved workflows and settings. Nothing leaves this Mac, and history
/// stays in memory unless the user opts in. Audio and screen content are never stored.
@MainActor @Observable final class CommandLibrary {
    enum Source: String, Codable { case typed, voice, library }

    enum Interruption: String, Codable {
        case pointer = "Pointer moved", click = "Mouse click", scroll = "Scrolled"
        case keyboard = "Keyboard input", escape = "Escape pressed", replaced = "New request"
        case stopped = "Stop pressed", quit = "Tern quit", window = "Tern opened"
    }

    struct Entry: Identifiable, Codable {
        var id = UUID()
        var date = Date()
        var text: String
        var outcome: String
        var workflow: Bool?
        var source: Source?
        var submitted: String?
        var interruption: Interruption?
        var sourceName: String? {
            switch source {
            case .typed: "Typed"
            case .voice: "Voice"
            case .library: workflow == true ? "Workflow" : "Replay"
            case nil: nil
            }
        }
        var subtitle: String {
            [sourceName, outcome, interruption?.rawValue ?? failure].compactMap { $0 }.joined(separator: " · ")
        }
        var displayText: String { submitted ?? text }
        var failure: String?
        // Errors can contain window details. Only keep them for this session.
        enum CodingKeys: CodingKey { case id, date, text, outcome, workflow, source, submitted, interruption }
    }
    fileprivate struct Workflow: Identifiable, Codable {
        var id = UUID()
        var name: String
        var steps: String
    }

    var activity = "Ready"
    fileprivate var grants = Set<OnboardingPermission>()
    // The ones being set up now, in order. Each starts when the one before it is on.
    fileprivate var pending: [OnboardingPermission] = []
    fileprivate var permissionNote = ""
    var onRun: ((String, Bool) -> Void)?
    var onSettings: (() -> Void)?
    var onType: (() -> Void)?
    var onEdit: ((String) -> Void)?
    var onLive: (() -> Void)?
    var onMode: ((InputMode) -> Void)?
    static let modes: [(title: String, icon: String, mode: InputMode)] = [
        ("Control Mac", "cursorarrow", .drive), ("Background", "macwindow.on.rectangle", .background),
        ("Guide", "scope", .guide), ("Preview actions", "eye", .dryRun)
    ]
    var mode = InputMode.drive { didSet { onMode?(mode) } }
    var modeTitle: String { Self.modes.first { $0.mode == mode }?.title ?? mode.rawValue }
    var modeIcon: String { Self.modes.first { $0.mode == mode }?.icon ?? "cursorarrow" }
    @ObservationIgnored private let defaults: UserDefaults

    /// 0 Control Option, 1 Command Option, 2 Control Shift.
    var shortcutIndex: Int { didSet { setting(shortcutIndex, "shortcutIndex") } }
    var accurate: Bool { didSet { setting(accurate, "accurate") } }
    var pointerTolerance: PointerTolerance {
        didSet { defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance") }
    }
    // Labs. Off unless the user turns it on.
    var records: Bool { didSet { setting(records, "records") } }
    static let recordings = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tern/Recordings")
    var directOnly: Bool { didSet { setting(directOnly, "directOnly") } }

    fileprivate(set) var aliases: [String: String] {
        didSet { defaults.set(aliases, forKey: AppNames.preference) }
    }
    fileprivate(set) var terms: [String: String] {
        didSet {
            defaults.set(terms, forKey: Vocabulary.preference)
            vocabulary = Vocabulary(terms)
        }
    }
    private(set) var vocabulary: Vocabulary
    fileprivate var phrase = ""
    fileprivate var spelling = ""
    fileprivate var dictionaryQuery = ""
    fileprivate var importing = false
    fileprivate var importStatus = ""

    func learn(_ request: String) -> String? {
        let parts = request.trimmingCharacters(in: .punctuationCharacters)
        let prefix = "when I say "
        guard parts.lowercased().hasPrefix(prefix.lowercased()),
              let split = parts.range(of: " I mean ", options: .caseInsensitive) else { return nil }
        let key = Vocabulary.key(String(parts[..<split.lowerBound].dropFirst(prefix.count)).trimmingCharacters(in: .punctuationCharacters))
        let value = parts[split.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !value.isEmpty else { return nil }
        terms[key] = value
        return "Remembered \(key) → \(value)"
    }

    // An address the user spelled out is one they will say again.
    func remember(_ address: String) {
        if terms[Vocabulary.key(address)] == nil { terms[Vocabulary.key(address)] = address }
    }

    fileprivate func saveWord() {
        let value = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let key = Vocabulary.key(phrase)
        terms[key.isEmpty ? Vocabulary.key(value) : key] = value
        phrase = ""
        spelling = ""
    }

    fileprivate func importWords() {
        importing = true
        Task {
            defer { importing = false }
            do {
                let incoming = try await Task.detached { try Vocabulary.wispr(Vocabulary.flowDatabase) }.value
                let count = terms.count
                terms = terms.merging(incoming) { saved, _ in saved }
                importStatus = "Added \(terms.count - count) words. Kept your existing spellings."
            } catch {
                importStatus = "Couldn’t read Wispr Flow on this Mac. " + error.localizedDescription
            }
        }
    }

    fileprivate var heardName = ""
    fileprivate var intendedName = ""

    fileprivate var keepHistory: Bool {
        didSet {
            defaults.set(keepHistory, forKey: "keepHistory")
            saveHistory()
        }
    }
    fileprivate var running: Entry?
    fileprivate var history: [Entry] { didSet { saveHistory() } }
    fileprivate var workflows: [Workflow] { didSet { save(workflows, "workflows") } }
    fileprivate(set) var section = "Home"
    // View state lives here because @State needs a macro plugin that only ships with Xcode.
    fileprivate var selectedWorkflow: Workflow.ID?
    fileprivate var selectedEntry: Entry.ID?
    fileprivate var search = ""
    fileprivate var historyFilter = "All"
    fileprivate var focusSearch = false
    fileprivate var confirmingClear = false
    fileprivate var confirmingDelete = false

    @ObservationIgnored private var window: NSWindow?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        aliases = AppNames.load(defaults)
        let words = Vocabulary.load(defaults)
        terms = words
        vocabulary = Vocabulary(words)
        shortcutIndex = min(max(defaults.integer(forKey: "shortcutIndex"), 0), 2)
        accurate = defaults.object(forKey: "accurate") as? Bool ?? true
        pointerTolerance = PointerTolerance(rawValue: defaults.string(forKey: "pointerTolerance") ?? "") ?? .standard
        directOnly = defaults.bool(forKey: "directOnly")
        records = defaults.bool(forKey: "records")
        let keep = defaults.bool(forKey: "keepHistory")
        keepHistory = keep
        history = keep ? Self.load("history", defaults) : []
        workflows = Self.load("workflows", defaults)
    }

    func show(_ section: String) {
        self.section = section
        if window == nil { window = makeWindow() }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func begin(_ text: String, source: Source, workflow: Bool) {
        search = ""
        historyFilter = "All"
        selectedEntry = nil
        running = Entry(text: text, outcome: "Running", workflow: workflow, source: source)
    }

    func resolve(_ body: String, workflow: Bool) {
        guard var entry = running else { return }
        if entry.source != .library && entry.text != body { entry.submitted = entry.text }
        entry.text = body
        entry.workflow = workflow
        running = entry
    }

    @discardableResult
    func complete(_ outcome: String, failure: String? = nil, interruption: Interruption? = nil) -> Entry? {
        guard var entry = running else { return nil }
        running = nil
        entry.outcome = outcome
        entry.failure = failure
        entry.interruption = interruption
        history.insert(entry, at: 0)
        return entry
    }

    // Overheard talk is not the user's history.
    func discard() { running = nil }

    fileprivate func saveCorrection() {
        let key = AppNames.key(heardName)
        let app = intendedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !app.isEmpty else { return }
        aliases[key] = app
        heardName = ""
        intendedName = ""
    }

    func workflow(named name: String) -> String? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return workflows.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame
        }?.steps
    }

    var modifiers: String { ["⌃⌥", "⌘⌥", "⌃⇧"][min(max(shortcutIndex, 0), 2)] }

    var visible: Bool { window?.isVisible == true }

    func dismiss() {
        // Hand focus back to the app the command is meant for, keeping overlays visible.
        window?.orderOut(nil)
        if NSApp.isActive {
            NSApp.hide(nil)
            NSApp.unhideWithoutActivation()
        }
    }

    fileprivate func run(_ text: String, workflow: Bool) {
        onRun?(text, workflow)
    }

    fileprivate func addWorkflow(steps: String = "") {
        var name = "New workflow"
        var number = 2
        while workflow(named: name) != nil { name = "New workflow \(number)"; number += 1 }
        let new = Workflow(name: name, steps: steps)
        workflows.append(new)
        selectedWorkflow = new.id
        section = "Workflows"
    }

    private func setting(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onSettings?()
    }

    private func saveHistory() {
        if keepHistory { save(history, "history") }
        else if defaults.object(forKey: "history") != nil { defaults.removeObject(forKey: "history") }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ key: String, _ defaults: UserDefaults) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }

    private func makeWindow() -> NSWindow {
        let window = LibraryWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Tern"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: LibraryView(library: self))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 660, height: 400)
        window.center()
        return window
    }

    @objc private func navigate(_ item: NSMenuItem) {
        switch item.keyEquivalent {
        case ",": show("Settings")
        case "f": show("History"); focusSearch = true
        case "k": onType?()
        default: show(item.title)
        }
    }

    func installMenu() {
        // Regular Dock apps may already have a placeholder menu at launch.
        let main = NSMenu()
        let app = NSMenu(title: "Tern")
        app.addItem(withTitle: "Settings…", action: #selector(navigate(_:)), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Tern", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Tern", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Tern", action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        let view = NSMenu(title: "View")
        for (title, key) in [("Home", "1"), ("History", "2"), ("Workflows", "3"),
                             ("Search History…", "f"), ("Type a Command…", "k")] {
            view.addItem(withTitle: title, action: #selector(navigate(_:)), keyEquivalent: key).target = self
        }
        main.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = view
        NSApp.mainMenu = main
    }
}

private final class LibraryWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if !InjectedInput.dropsAtOwnWindow(event.type, event.cgEvent) { super.sendEvent(event) }
    }
}

private struct LibraryView: View {
    let library: CommandLibrary

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tab("Home", "waveform")
                tab("History", "clock")
                tab("Workflows", "square.stack.3d.up")
            }
            .padding(4)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if library.section != "Home" {
                    Button { library.section = "Home" } label: {
                        TernMark().frame(width: 24, height: 24).foregroundStyle(Color.accentInk)
                            .padding(5).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, TernDesign.gutter - 5)
                    .accessibilityLabel("Tern Home, \(library.activity)")
                    .help("Tern Home · \(library.activity)")
                }
            }
            .overlay(alignment: .trailing) {
                Button { library.section = "Settings" } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(library.section == "Settings" ? Color.accentInk : .secondary)
                        .background(library.section == "Settings" ? TernDesign.selected : .clear, in: Circle())
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .help("Settings")
                .padding(.trailing, 18)
            }
            .padding(.top, 30)
            .padding(.bottom, 12)
            Group {
                switch library.section {
                case "Workflows": WorkflowsView(library: library)
                case "Settings": SettingsView(library: library)
                case "Permissions": PermissionsView(library: library)
                case "Dictionary": DictionaryView(library: library)
                case "History": HistoryView(library: library)
                default: HomeView(library: library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Menu {
                    ForEach(CommandLibrary.modes, id: \.mode.rawValue) { item in
                        Button { library.mode = item.mode } label: {
                            Label(item.title, systemImage: item.mode == library.mode ? "checkmark" : item.icon)
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: library.modeIcon).foregroundStyle(Color.accentInk)
                        Text(library.modeTitle)
                    }.font(TernDesign.label).padding(.vertical, 8).contentShape(.rect)

                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Choose how Tern acts")
                Spacer()
                if library.section == "Home" {
                    HStack(spacing: 6) {
                        Text("Hold")
                        Keycap(library.modifiers)
                        Keycap("Space")
                        Text("to talk")
                    }
                    .foregroundStyle(.secondary).font(.body)
                } else {
                    TypeCommandButton(library: library)
                }
            }
            .padding(.horizontal, TernDesign.gutter)
            .frame(height: 62)
        }
        .background(TernDesign.surface)
        .ignoresSafeArea()
        .tint(Color.accentInk)
    }

    private func tab(_ title: String, _ symbol: String) -> some View {
        let selected = library.section == title
        return Button { library.section = title } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(TernDesign.label)
            .padding(.horizontal, 14)
            .frame(height: 31)
            .foregroundStyle(selected ? Color.accentInk : Color.secondary)
            .background(selected ? TernDesign.raised : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct HomeView: View {
    let library: CommandLibrary

    var body: some View {
        VStack(spacing: 0) {
            if !Access.everywhere && (library.mode == .drive || library.mode == .background) {
                Button {
                    library.section = "Permissions"
                } label: {
                    Label(AXPermission.trusted ? "Stop macOS asking about each app" : "Let Tern control your apps", systemImage: "hand.raised")
                }.buttonStyle(.link)
            }
            Spacer(minLength: 8)
            TernSignature().accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Button { library.onLive?() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                        Text("Start live")
                        Text("\(library.modifiers)L").opacity(0.7)
                    }.font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 6).frame(height: 46)
                }
                .buttonStyle(TernButton(kind: .primary))
                .accessibilityLabel("Start live mode")
                .help("Keep listening until you stop Live")
                TypeCommandButton(library: library, prominent: true)
            }.padding(.top, 36)
            Spacer(minLength: 16)
        }
    }
}

private struct TypeCommandButton: View {
    let library: CommandLibrary
    var prominent = false

    var body: some View {
        Button { library.onType?() } label: {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                Text("Type a command")
                Text("\(library.modifiers)↩").foregroundStyle(.secondary)
            }
            .font(prominent ? .system(size: 15, weight: .medium) : TernDesign.label)
            .padding(.horizontal, prominent ? 6 : 0)
            .frame(height: prominent ? 46 : 36)
        }
        .buttonStyle(TernButton(kind: .surface))
        .fixedSize()
        .accessibilityLabel("Type a command")
        .help("Enter a command with the keyboard instead of speaking")
    }
}

private struct Header<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack {
            Text(title).font(TernDesign.heading)
            Spacer()
            actions
        }
        .padding(.horizontal, TernDesign.gutter)
        .padding(.bottom, 10)
    }
}

private struct HistoryView: View {
    @Bindable var library: CommandLibrary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searching: Bool

    private var entries: [CommandLibrary.Entry] {
        let all = library.running.map { [$0] + library.history } ?? library.history
        return all.filter { entry in
            let matches: Bool = switch library.historyFilter {
            case "Unfinished": ["Stopped", "Failed", "Needs clarification"].contains(entry.outcome)
            case "All": true
            default: entry.sourceName == library.historyFilter
            }
            return matches && (library.search.isEmpty || [entry.displayText, entry.text, entry.subtitle]
                .contains { $0.localizedStandardContains(library.search) })
        }
    }

    var body: some View {
        let results = entries
        VStack(spacing: 0) {
            Header(title: "History") {
                Picker("Filter history", selection: $library.historyFilter) {
                    ForEach(["All", "Typed", "Voice", "Unfinished"], id: \.self) { Text($0) }
                }
                .labelsHidden().fixedSize()
                TextField("Search history", text: $library.search)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .focused($searching).accessibilityLabel("Search history")
                Button {
                    library.confirmingClear = true
                } label: {
                    Image(systemName: "trash").font(.system(size: 14))
                        .frame(width: 28, height: 28).contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .help("Clear all history…")
                .accessibilityLabel("Clear all history")
                .disabled(library.history.isEmpty)
            }
            // Keep the scroll area mounted so its empty state never moves the toolbar.
            List(results, selection: $library.selectedEntry) { entry in
                row(entry)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 12)
            .accessibilityHidden(results.isEmpty)
            .overlay {
                if results.isEmpty {
                    emptyState.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: library.historyFilter)
        }
        .onChange(of: library.focusSearch, initial: true) { _, focus in
            if focus {
                searching = true
                library.focusSearch = false
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $library.confirmingClear, titleVisibility: .visible) {
            Button("Clear All History", role: .destructive) {
                library.selectedEntry = nil
                library.history = []
                resetFilters()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also clears commands hidden by filters. Saved workflows are kept.")
        }
    }

    private func resetFilters() {
        library.search = ""
        library.historyFilter = "All"
    }

    @ViewBuilder private var emptyState: some View {
        if library.history.isEmpty && library.running == nil {
            ContentUnavailableView("No history yet", systemImage: "clock",
                                   description: Text("Typed and spoken commands appear here."))
        } else {
            let message = switch (library.search.isEmpty, library.historyFilter) {
            case (true, "Voice"): "No voice commands"
            case (true, "Typed"): "No typed commands"
            case (true, "Unfinished"): "No unfinished commands"
            default: "No matching commands"
            }
            ContentUnavailableView {
                Label(message, systemImage: "magnifyingglass")
            } description: {
                if library.search.isEmpty, ["Voice", "Typed"].contains(library.historyFilter),
                   library.history.contains(where: { $0.source == nil }) {
                    Text("Older commands have no input type.")
                }
            } actions: {
                Button("Show all history", action: resetFilters)
            }
        }
    }

    private func row(_ entry: CommandLibrary.Entry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(entry.outcome))
                .foregroundStyle(entry.outcome == "Failed" ? Color.orange : entry.outcome == "Completed" ? Color.accentInk : .secondary)
                .font(.system(size: 15, weight: .medium)).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.displayText).font(.body.weight(.medium))
                    .lineLimit(library.selectedEntry == entry.id ? nil : 2)
                Text(entry.subtitle).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(library.selectedEntry == entry.id ? nil : 1)
                    .help(entry.subtitle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Text(entry.date.formatted(date: Calendar.current.isDateInToday(entry.date) ? .omitted : .abbreviated,
                                      time: .shortened))
                .font(.caption).foregroundStyle(.secondary).fixedSize()
            if entry.outcome != "Running" {
                Button {
                    library.run(entry.text, workflow: entry.workflow == true)
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26).contentShape(.circle)
                }
                .buttonStyle(.borderless).help("Run again").accessibilityLabel("Run again")
                Menu { actions(entry) } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 26)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More actions")
            }
        }
        .padding(.vertical, 5)
        .contextMenu { if entry.outcome != "Running" { actions(entry) } }
    }

    @ViewBuilder private func actions(_ entry: CommandLibrary.Entry) -> some View {
        if entry.workflow != true || entry.submitted != nil {
            Button("Edit command…") { library.onEdit?(entry.displayText) }
        }
        Button("Run Again") { library.run(entry.text, workflow: entry.workflow == true) }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.displayText, forType: .string)
        }
        Button("Save as Workflow") { library.addWorkflow(steps: entry.text) }
        Divider()
        Button("Delete", role: .destructive) { library.history.removeAll { $0.id == entry.id } }
    }

    private func symbol(_ outcome: String) -> String {
        switch outcome {
        case "Running": "clock"
        case "Sent": "paperplane"
        case "Completed": "checkmark.circle"
        case "Needs clarification": "questionmark.circle"
        case "Failed": "exclamationmark.triangle"
        case "Previewed": "eye"
        default: "stop.circle"
        }
    }
}

private struct WorkflowsView: View {
    @Bindable var library: CommandLibrary

    var body: some View {
        VStack(spacing: 0) {
            if library.workflows.isEmpty {
                Spacer()
                Image(systemName: "square.stack.3d.up").font(.system(size: 38)).foregroundStyle(Color.accentInk)
                Button("New Workflow", systemImage: "plus") { library.addWorkflow() }
                    .buttonStyle(TernButton(kind: .primary))
                    .padding(.top, 18)
                Spacer()
            } else {
                Header(title: "Workflows") {
                    Button("New Workflow", systemImage: "plus") { library.addWorkflow() }
                        .labelStyle(.iconOnly)
                        .help("New Workflow")
                }
                Divider()
                HStack(spacing: 0) {
                    List(library.workflows, selection: $library.selectedWorkflow) { workflow in
                        Text(workflow.name.isEmpty ? "Untitled" : workflow.name)
                            .lineLimit(1)
                            .padding(.vertical, 3)
                    }
                    .scrollContentBackground(.hidden)
                    .frame(width: 204)
                    Divider()
                    if let index = library.workflows.firstIndex(where: { $0.id == library.selectedWorkflow }) {
                        editor(library.workflows[index])
                            .id(library.workflows[index].id)
                    } else {
                        ContentUnavailableView("Select a workflow", systemImage: "cursorarrow.click")
                    }
                }
            }
        }
        .onAppear {
            if library.selectedWorkflow == nil { library.selectedWorkflow = library.workflows.first?.id }
        }
    }

    private func editor(_ workflow: CommandLibrary.Workflow) -> some View {
        // Bind by id: a field can still write after its workflow is deleted.
        func field(_ path: WritableKeyPath<CommandLibrary.Workflow, String>) -> Binding<String> {
            Binding {
                library.workflows.first { $0.id == workflow.id }?[keyPath: path] ?? ""
            } set: { value in
                guard let index = library.workflows.firstIndex(where: { $0.id == workflow.id }) else { return }
                library.workflows[index][keyPath: path] = value
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: field(\.name))
                .textFieldStyle(.plain)
                .font(.title3.weight(.medium))
                .help("Say “Run workflow” followed by its name")
            TextEditor(text: field(\.steps))
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(TernDesign.raised, in: .rect(cornerRadius: TernDesign.radius))
                .overlay(alignment: .topLeading) {
                    if workflow.steps.isEmpty {
                        Text("One command per line")
                            .font(.body.monospaced())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Commands")
            HStack {
                Button("Delete…", role: .destructive) { library.confirmingDelete = true }
                Spacer()
                Button("Run", systemImage: "play.fill") { library.run(workflow.steps, workflow: true) }
                    .buttonStyle(TernButton(kind: .primary))
                    .disabled(workflow.steps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .confirmationDialog("Delete “\(workflow.name)”?", isPresented: $library.confirmingDelete) {
            Button("Delete Workflow", role: .destructive) {
                library.workflows.removeAll { $0.id == workflow.id }
                library.selectedWorkflow = library.workflows.first?.id
            }
        }
    }
}

private struct SettingsView: View {
    @Bindable var library: CommandLibrary

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Settings") {
                Button("Permissions") { library.section = "Permissions" }
                Button("Dictionary") { library.section = "Dictionary" }
            }
            Form {
                Section("Shortcuts") {
                    Picker("Modifier keys", selection: $library.shortcutIndex) {
                        Text("Control Option ⌃⌥").tag(0)
                        Text("Command Option ⌘⌥").tag(1)
                        Text("Control Shift ⌃⇧").tag(2)
                    }
                    LabeledContent("Hold to talk", value: "\(library.modifiers)Space")
                    LabeledContent("Type a command", value: "\(library.modifiers)Return")
                    LabeledContent("Live mode", value: "\(library.modifiers)L")
                }
                Section("Takeover") {
                    Picker("Pointer movement", selection: $library.pointerTolerance) {
                        ForEach(PointerTolerance.allCases, id: \.self) { Text($0.title) }
                    }
                    Text(library.pointerTolerance.note).font(.caption).foregroundStyle(.secondary)
                }
                Section("Models") {
                    Picker("Speech recognition", selection: $library.accurate) {
                        Text("Faster").tag(false)
                        Text("More accurate").tag(true)
                    }
                    Picker("Planner", selection: $library.directOnly) {
                        Text("Automatic").tag(false)
                        Text("Direct commands only").tag(true)
                    }
                    .help("Automatic uses the Mac model for intent, planning and recovery. Exact commands run directly.")
                }
                Section("App name corrections") {
                    ForEach(library.aliases.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(library.aliases[key] ?? "").fontWeight(.medium)
                            Spacer()
                            Button("Remove", systemImage: "minus.circle") { library.aliases[key] = nil }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .accessibilityLabel("Remove correction for \(key)")
                        }
                    }
                    HStack {
                        TextField("What Tern heard", text: $library.heardName)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("App name", text: $library.intendedName)
                            .onSubmit { library.saveCorrection() }
                        Button("Save") { library.saveCorrection() }
                            .disabled(AppNames.key(library.heardName).isEmpty ||
                                      library.intendedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .textFieldStyle(.roundedBorder)
                }
                Section("Privacy") {
                    Toggle("Keep history on this Mac", isOn: $library.keepHistory)
                    Text("Includes typed and spoken commands. Turn off to erase saved history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Labs") {
                    Toggle("Record sessions for replay", isOn: $library.records)
                    HStack {
                        Text("For testing Tern. Keeps the sound and the outcome of each session on this Mac, including anyone else in the room. Experiments can change or disappear.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show recordings") { NSWorkspace.shared.open(CommandLibrary.recordings) }
                            .disabled(!FileManager.default.fileExists(atPath: CommandLibrary.recordings.path))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}

extension OnboardingPermission {
    // In the order setup asks. macOS wants Tern reopened after the last one.
    static let needed: [OnboardingPermission] = [.microphone, .accessibility, .screenRecording]

    var info: (name: String, purpose: String, icon: String, pane: String) {
        switch self {
        case .microphone: ("Microphone", "Hear you while you talk or use Live", "mic", "Microphone")
        case .screenRecording: ("Screen Recording", "See pictures and video on screen", "macwindow", "ScreenCapture")
        default: ("Control apps", "Read, press and type for you, and stop when you take over", "hand.tap", "Accessibility")
        }
    }

    var allowed: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .screenRecording: CGPreflightScreenCaptureAccess()
        default: Access.everywhere
        }
    }

    // Only the apps the user picked. Tern works there, but macOS asks about every other one.
    var partly: Bool { self == .accessibility && AXPermission.trusted && !allowed }

    // What to do on the page that macOS opens.
    var steps: [String] {
        switch self {
        case .microphone: ["Turn on **Tern**"]
        case .screenRecording: ["Turn on **Tern**", "Choose **Quit & Reopen**"]
        default:
            ControlPermission.page() != ControlPermission.overrideName ? ["Turn on **Tern**"] :
                (partly ? ["Select **Tern** in the list and click **−**"] : []) +
                ["Click **+** and choose **Tern**", "Choose **Override System Protections**", "Click **OK** on every line, then **Allow**"]
        }
    }

    var note: String? {
        guard self == .accessibility, ControlPermission.page() == ControlPermission.overrideName else { return nil }
        return "Only want some apps? Pick **Choose Apps** instead, add them and set each to **Always**."
    }
}

// The steps, kept above System Settings. macOS has no way to grant these in one go or from inside an app.
struct SetupSteps: View {
    let permission: OnboardingPermission
    var done: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In System Settings").font(.callout).foregroundStyle(.secondary)
            ForEach(Array(permission.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)").font(TernDesign.key).foregroundStyle(Color.accentInk).frame(width: 14)
                    Text(.init(step)).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let note = permission.note {
                Divider()
                Text(.init(note)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Close", action: done).buttonStyle(TernButton(kind: .surface))
            }
        }
        .padding(18)
        .frame(width: 320)
        .background(TernDesign.surface)
    }
}

@MainActor private enum SetupGuide {
    private static var panel: VoicePanel?
    static var open: Bool { panel?.isVisible == true }

    static func show(_ permission: OnboardingPermission) {
        close()
        let host = NSHostingView(rootView: SetupSteps(permission: permission, done: close))
        let p = VoicePanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                           styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = permission.info.name
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = host
        if let bounds = NSScreen.main?.visibleFrame { p.setFrameTopLeftPoint(NSPoint(x: bounds.maxX - p.frame.width - 16, y: bounds.maxY - 16)) }
        p.orderFrontRegardless()
        panel = p
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: permission.steps.joined(separator: ". ").replacingOccurrences(of: "*", with: ""),
            .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    static func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct PermissionsView: View {
    let library: CommandLibrary

    private func refresh() {
        library.grants = Set(OnboardingPermission.needed.filter(\.allowed))
    }

    private func openSettings(_ permission: OnboardingPermission) {
        let info = permission.info
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(info.pane)")!
        if !NSWorkspace.shared.open(url) {
            library.permissionNote = "Open System Settings → Privacy & Security → \(permission == .accessibility ? ControlPermission.page() : info.name)."
        }
    }

    private func request(_ permission: OnboardingPermission) async {
        library.permissionNote = ""
        if permission == .microphone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        } else if !permission.allowed {
            SetupGuide.show(permission)
            defer { SetupGuide.close() }
            await PermissionAsk.ask(
                alreadyAllowed: permission == .microphone,
                bringOpenAlertForward: {
                    guard Access.box() != nil else { return false }
                    Access.showBox()
                    return true
                },
                request: {
                    if permission == .screenRecording { _ = CGRequestScreenCaptureAccess() } else { _ = Access.check(nil, true) }
                },
                wait: { try await Task.sleep(for: PermissionAsk.alertWait) },
                alertShown: { Access.box() != nil || !NSApp.isActive },
                alertOpen: { Access.box() != nil },
                settingsInFront: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" },
                poll: { try await Task.sleep(for: .milliseconds(500)) },
                openSettings: { if SetupGuide.open { openSettings(permission) } })
            while !permission.allowed, SetupGuide.open, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(400)) }
            // Screen Recording ends with a question from macOS that Tern must not cover.
            if permission.allowed, permission != .screenRecording { NSApp.activate() }
        }
        guard !Task.isCancelled else { return }
        refresh()
        if permission.allowed || permission.partly { library.pending.removeFirst() } else { library.pending = [] }
    }

    private func row(_ permission: OnboardingPermission) -> some View {
        let info = permission.info, allowed = library.grants.contains(permission), partly = !allowed && permission.partly
        return HStack(spacing: 12) {
            Image(systemName: info.icon).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).font(TernDesign.label)
                Text(partly ? "Only some apps. macOS asks about each of the others, every day" : info.purpose)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                if allowed { openSettings(permission) } else { library.pending = [permission] }
            } label: {
                HStack(spacing: 6) {
                    if library.pending.first == permission {
                        ProgressView().controlSize(.small)
                    } else if allowed {
                        Image(systemName: "checkmark")
                        Text("Allowed")
                        Image(systemName: "arrow.up.right").font(.caption)
                    } else {
                        Text(partly ? "Allow every app" : "Allow")
                    }
                }
                .frame(width: 104)
                .foregroundStyle(allowed ? Color.accentInk : Color.primary)
            }
            .buttonStyle(TernButton(kind: .surface))
            .disabled(!allowed && !library.pending.isEmpty)
            .accessibilityLabel(allowed ? "\(info.name) is allowed. Open its settings" : "Allow \(info.name)")
            .help(allowed ? "Open this page in System Settings" : "Tern shows you the steps")
        }
        .frame(minHeight: 52)
    }

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Mac permissions") {
                let missing = OnboardingPermission.needed.filter { !library.grants.contains($0) }
                if !missing.isEmpty {
                    Button("Set up") { library.pending = missing }
                        .buttonStyle(TernButton(kind: .primary)).disabled(!library.pending.isEmpty)
                        .help("Go through everything that is missing, one after the other")
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(OnboardingPermission.needed, id: \.self) { permission in
                        if permission != OnboardingPermission.needed.first { Divider() }
                        row(permission)
                    }
                    Text(library.permissionNote.isEmpty ? "macOS lets only you turn these on. Nothing Tern reads leaves this Mac." : library.permissionNote)
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                }
                .padding(.horizontal, TernDesign.gutter)
            }
        }
        .onAppear { refresh() }
        .onDisappear { library.pending = [] }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .task(id: library.pending.first) { if let next = library.pending.first { await request(next) } }
    }
}

private struct DictionaryView: View {
    @Bindable var library: CommandLibrary
    private static let flowIcon: NSImage? = {
        let workspace = NSWorkspace.shared
        guard let app = workspace.urlForApplication(withBundleIdentifier: "com.electron.wispr-flow") else { return nil }
        return workspace.icon(forFile: app.path)
    }()

    var body: some View {
        VStack(spacing: 12) {
            Header(title: "Personal dictionary") { EmptyView() }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Applies to speech only. Saved on this Mac.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { library.importWords() } label: {
                        HStack(spacing: 6) {
                            if let icon = Self.flowIcon {
                                Image(nsImage: icon).renderingMode(.original).resizable()
                                    .frame(width: 21, height: 21).accessibilityHidden(true)
                            }
                            Text(library.importing ? "Importing…" : "Import Wispr Flow")
                        }.padding(.vertical, 2)
                    }
                        .disabled(library.importing)
                        .help("Copy personal words and corrections once. Excludes team entries, snippets and deleted words.")
                }
                if !library.importStatus.isEmpty { Text(library.importStatus).foregroundStyle(Color.accentInk) }
                HStack {
                    TextField("Heard as (optional)", text: $library.phrase)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("Preferred spelling", text: $library.spelling).onSubmit { library.saveWord() }
                    Button("Save") { library.saveWord() }
                        .disabled(library.spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Divider()
                HStack {
                    Text(library.terms.count == 1 ? "1 word" : "\(library.terms.count) words").font(TernDesign.label)
                    Spacer()
                    TextField("Find a word", text: $library.dictionaryQuery).frame(maxWidth: 220)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(library.terms.keys.sorted().filter {
                            library.dictionaryQuery.isEmpty || $0.localizedCaseInsensitiveContains(library.dictionaryQuery)
                            || (library.terms[$0] ?? "").localizedCaseInsensitiveContains(library.dictionaryQuery)
                        }, id: \.self) { key in
                            HStack {
                                Text(key).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                                Text(library.terms[key] ?? "").fontWeight(.medium)
                                Spacer()
                                Button("Edit", systemImage: "pencil") {
                                    library.phrase = key
                                    library.spelling = library.terms[key] ?? ""
                                }.accessibilityLabel("Edit " + key)
                                Button("Remove", systemImage: "minus.circle") { library.terms[key] = nil }
                                    .accessibilityLabel("Remove " + key)
                            }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(.vertical, 9)
                            Divider()
                        }
                    }
                }
            }.textFieldStyle(.roundedBorder).padding(.horizontal, TernDesign.gutter)
        }
    }
}
