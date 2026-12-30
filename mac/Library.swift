import AppKit
import AVFoundation
import FreefallClient
import FreefallCore
import SwiftUI

/// History, saved workflows and settings. Nothing leaves this Mac, and history
/// stays in memory unless the user opts in. Audio and screen content are never stored.
@MainActor @Observable final class CommandLibrary {
    fileprivate struct Entry: Identifiable, Codable {
        var id = UUID()
        var date = Date()
        var text: String
        var outcome: String
        var workflow: Bool?
        var failure: String?
        // Errors can contain window details. Only keep them for this session.
        enum CodingKeys: CodingKey { case id, date, text, outcome, workflow }
    }
    fileprivate struct Workflow: Identifiable, Codable {
        var id = UUID()
        var name: String
        var steps: String
    }

    var activity = "Ready"
    fileprivate var grants = Set<OnboardingPermission>()
    fileprivate var pendingPermission: OnboardingPermission?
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
    var directOnly: Bool { didSet { setting(directOnly, "directOnly") } }

    fileprivate(set) var aliases: [String: String] {
        didSet { defaults.set(aliases, forKey: AppNames.preference) }
    }
    fileprivate var terms: [String: String] {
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
    fileprivate var history: [Entry] { didSet { saveHistory() } }
    fileprivate var workflows: [Workflow] { didSet { save(workflows, "workflows") } }
    fileprivate var section = "Home"
    // View state lives here because @State needs a macro plugin that only ships with Xcode.
    fileprivate var selectedWorkflow: Workflow.ID?
    fileprivate var selectedEntry: Entry.ID?
    fileprivate var search = ""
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
        directOnly = defaults.bool(forKey: "directOnly")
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

    func record(_ text: String, outcome: String, workflow: Bool, failure: String? = nil) {
        history.insert(Entry(text: text, outcome: outcome, workflow: workflow, failure: failure), at: 0)
    }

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

    /// A menu-bar app has no main menu, so text fields would lose copy, paste and undo.
    func installMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let app = NSMenu(title: "Tern")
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
                HStack(spacing: 6) {
                    TernMark().frame(width: 19, height: 19).foregroundStyle(Color.accentInk).accessibilityHidden(true)
                    Text(library.activity).font(TernDesign.label)
                }.padding(.leading, 20).accessibilityElement(children: .combine)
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
            .padding(.top, 18)
            .padding(.bottom, 16)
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
                Button { library.onType?() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "keyboard")
                        Text("Type")
                        Text("\(library.modifiers)↩").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(TernButton(kind: .surface))
                .fixedSize()
                .accessibilityLabel("Type a command")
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
            if !AXPermission.trusted && (library.mode == .drive || library.mode == .background) {
                Button {
                    library.section = "Permissions"
                } label: {
                    Label("Enable Accessibility to control apps", systemImage: "hand.raised")
                }.buttonStyle(.link)
            }
            Spacer(minLength: 4)
            Text("Tern").font(TernDesign.display).tracking(-0.8)
            ZStack {
                SoundRibbon()
                TalkOrb { library.onLive?() }
            }
            .frame(minHeight: 122, maxHeight: 195)
            Button { library.onLive?() } label: {
                HStack(spacing: 8) {
                    Text("Start live").font(.system(size: 16, weight: .semibold))
                    Keycap("\(library.modifiers)L")
                }
            }.buttonStyle(.plain)
            HStack(spacing: 6) {
                Text("Hold")
                Keycap(library.modifiers)
                Keycap("Space")
                Text("to talk")
            }
            .foregroundStyle(.secondary).font(.body)
            .padding(.top, 14)
            Spacer(minLength: 12)
        }
        .background(RadialGradient(colors: [TernDesign.mint.opacity(0.12), .clear],
                                   center: .center, startRadius: 0, endRadius: 275))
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
        .padding(.bottom, 16)
    }
}

private struct HistoryView: View {
    @Bindable var library: CommandLibrary

    private var entries: [CommandLibrary.Entry] {
        library.search.isEmpty ? library.history : library.history.filter { $0.text.localizedStandardContains(library.search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !library.history.isEmpty {
                Header(title: "History") {
                    TextField("Search", text: $library.search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                    Button("Clear…") { library.confirmingClear = true }
                }
            }
            if library.history.isEmpty {
                ContentUnavailableView("No history yet", systemImage: "clock")
            } else if entries.isEmpty {
                ContentUnavailableView.search(text: library.search)
            } else {
                List(entries, selection: $library.selectedEntry) { entry in
                    row(entry)
                }
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $library.confirmingClear) {
            Button("Clear History", role: .destructive) { library.history = [] }
        }
    }

    private func row(_ entry: CommandLibrary.Entry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(entry.outcome))
                .foregroundStyle(entry.outcome == "Failed" ? Color.red : entry.outcome == "Completed" ? Color.accentInk : Color.secondary)
                .frame(width: 18)
                .accessibilityLabel(entry.outcome)
                .help(entry.outcome)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.text)
                    .lineLimit(library.selectedEntry == entry.id ? nil : 2)
                if let failure = entry.failure {
                    Text(failure).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(library.selectedEntry == entry.id ? nil : 2)
                }
            }
            Spacer(minLength: 8)
            Text(entry.date.formatted(date: Calendar.current.isDateInToday(entry.date) ? .omitted : .abbreviated,
                                      time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            if ["Failed", "Needs clarification"].contains(entry.outcome) && entry.workflow != true {
                Button("Edit") { library.onEdit?(entry.text) }
                    .buttonStyle(.borderless)
            }
            Button("Run again", systemImage: "play.fill") { library.run(entry.text, workflow: entry.workflow == true) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Run again")
            Menu {
                actions(entry)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions")
        }
        .padding(.vertical, 5)
        .contextMenu { actions(entry) }
    }

    @ViewBuilder private func actions(_ entry: CommandLibrary.Entry) -> some View {
        Button("Run Again") { library.run(entry.text, workflow: entry.workflow == true) }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.text, forType: .string)
        }
        Button("Save as Workflow") { library.addWorkflow(steps: entry.text) }
        Divider()
        Button("Delete", role: .destructive) { library.history.removeAll { $0.id == entry.id } }
    }

    private func symbol(_ outcome: String) -> String {
        switch outcome {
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
                    Text("Includes dictated text. Turn off to erase saved history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}

private extension OnboardingPermission {
    var info: (name: String, purpose: String, icon: String, pane: String) {
        switch self {
        case .accessibility: ("Accessibility", "Control apps and type for you", "hand.tap", "Accessibility")
        case .microphone: ("Microphone", "Listen while you talk or use Live", "mic", "Microphone")
        case .inputMonitoring: ("Input Monitoring", "Stop when you take over", "keyboard", "ListenEvent")
        case .screenRecording: ("Screen Recording", "Read text and find controls on screen", "macwindow", "ScreenCapture")
        }
    }

    var allowed: Bool {
        switch self {
        case .accessibility: AXPermission.trusted
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .inputMonitoring: CGPreflightListenEventAccess()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    @MainActor func request() {
        switch self {
        case .accessibility: _ = AXPermission.check(prompt: true)
        case .inputMonitoring: UserInputTap.ensureListenAccess()
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .microphone: break // Uses the async audio prompt.
        }
    }
}

private struct PermissionsView: View {
    let library: CommandLibrary

    private func refresh() {
        library.grants = Set(OnboardingPermission.allCases.filter(\.allowed))
    }

    private var footer: String {
        let page = ControlPermission.page()
        return page == "Accessibility" ? "Reopen Tern if a change hasn’t taken effect."
            : "On this Mac, Accessibility opens “\(page)”."
    }

    private func alertApp() -> NSRunningApplication? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        guard let pid = PermissionAlertWindow.pid(in: windows as? [[String: Any]] ?? []) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    private func openSettings(_ permission: OnboardingPermission) {
        library.permissionNote = ""
        let info = permission.info
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(info.pane)")!
        if !NSWorkspace.shared.open(url) {
            let page = permission == .accessibility ? ControlPermission.page() : info.name
            library.permissionNote = "Open System Settings → Privacy & Security → \(page)."
        }
    }

    private func request(_ permission: OnboardingPermission) async {
        defer { library.pendingPermission = nil; refresh() }
        library.permissionNote = ""
        if permission == .microphone {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                openSettings(permission)
            }
            return
        }
        let outcome = await PermissionAsk.ask(
            alreadyAllowed: permission.allowed,
            bringOpenAlertForward: {
                guard let app = alertApp() else { return false }
                NSApp.yieldActivation(to: app)
                app.activate()
                return true
            },
            request: { permission.request() },
            wait: { try await Task.sleep(for: PermissionAsk.alertWait) },
            alertShown: { alertApp() != nil || !NSApp.isActive },
            alertOpen: { alertApp() != nil },
            settingsInFront: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" },
            poll: { try await Task.sleep(for: .milliseconds(500)) },
            openSettings: { openSettings(permission) })
        if outcome == .answerOpenAlertFirst { library.permissionNote = "Answer the open macOS prompt, then try again." }
    }

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Mac permissions") {
                Button("Back to Settings") { library.section = "Settings" }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(OnboardingPermission.allCases, id: \.self) { permission in
                        let info = permission.info
                        let allowed = library.grants.contains(permission)
                        if permission != OnboardingPermission.allCases.first { Divider() }
                        HStack(spacing: 12) {
                            Image(systemName: info.icon).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name).font(TernDesign.label)
                                Text(info.purpose).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if allowed {
                                Label("Allowed", systemImage: "checkmark").foregroundStyle(Color.accentInk)
                            } else if library.pendingPermission == permission {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Request") { library.pendingPermission = permission }
                                    .buttonStyle(.link)
                                    .disabled(library.pendingPermission != nil)
                                    .accessibilityLabel("Request \(info.name) access")
                            }
                            Button { openSettings(permission) } label: {
                                HStack(spacing: 6) {
                                    Text("Settings")
                                    Image(systemName: "arrow.up.right").font(.caption.weight(.medium))
                                }
                            }
                            .buttonStyle(TernButton(kind: .surface))
                            .accessibilityLabel("Open \(info.name) settings")
                            .help("Open \(permission == .accessibility ? ControlPermission.page() : info.name) in System Settings")
                        }
                        .frame(minHeight: 46)
                    }
                    Text(library.permissionNote.isEmpty ? footer : library.permissionNote)
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                }
                .padding(.horizontal, TernDesign.gutter)
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .task(id: library.pendingPermission) { if let pending = library.pendingPermission { await request(pending) } }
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
            Header(title: "Personal dictionary") {
                Button("Settings") { library.section = "Settings" }
            }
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
