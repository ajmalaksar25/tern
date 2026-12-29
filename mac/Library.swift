import AppKit
import AVFoundation
import FreefallClient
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
    }
    fileprivate struct Workflow: Identifiable, Codable {
        var id = UUID()
        var name: String
        var steps: String
    }

    var onRun: ((String, Bool) -> Void)?
    var onSettings: (() -> Void)?
    var onPermissions: (() -> Void)?
    var onType: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    /// 0 Control Option, 1 Command Option, 2 Control Shift.
    var shortcutIndex: Int { didSet { setting(shortcutIndex, "shortcutIndex") } }
    var accurate: Bool { didSet { setting(accurate, "accurate") } }
    var directOnly: Bool { didSet { setting(directOnly, "directOnly") } }

    fileprivate var keepHistory: Bool {
        didSet {
            defaults.set(keepHistory, forKey: "keepHistory")
            saveHistory()
        }
    }
    fileprivate var history: [Entry] { didSet { saveHistory() } }
    fileprivate var workflows: [Workflow] { didSet { save(workflows, "workflows") } }
    fileprivate var section = "History"
    // View state lives here because @State needs a macro plugin that only ships with Xcode.
    fileprivate var selectedWorkflow: Workflow.ID?
    fileprivate var selectedEntry: Entry.ID?
    fileprivate var search = ""
    fileprivate var confirmingClear = false
    fileprivate var confirmingDelete = false

    @ObservationIgnored private var window: NSWindow?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
        installMenu()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func record(_ text: String, outcome: String, workflow: Bool) {
        history.insert(Entry(text: text, outcome: outcome, workflow: workflow), at: 0)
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
        window.title = "Slipstream"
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
    private func installMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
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

private extension Color {
    static let accentInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.43, green: 0.93, blue: 0.81, alpha: 1)
            : NSColor(red: 0.0, green: 0.39, blue: 0.36, alpha: 1)
    })
}

private struct LibraryView: View {
    let library: CommandLibrary

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Slipstream", systemImage: "waveform.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentInk)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                tab("History", "clock")
                tab("Workflows", "list.bullet.rectangle")
                tab("Settings", "gearshape")
                Spacer()
                Label("On this Mac", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
            .padding(EdgeInsets(top: 44, leading: 10, bottom: 14, trailing: 10))
            .frame(width: 164)
            .background(.quinary)
            Divider()
            Group {
                switch library.section {
                case "Workflows": WorkflowsView(library: library)
                case "Settings": SettingsView(library: library)
                default: HistoryView(library: library)
                }
            }
            .padding(.top, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .tint(Color.accentInk)
    }

    private func tab(_ title: String, _ symbol: String) -> some View {
        let selected = library.section == title
        return Button { library.section = title } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .foregroundStyle(selected ? Color.accentInk : Color.primary)
                .background(selected ? Color.accentInk.opacity(0.14) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Header<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack {
            Text(title).font(.title2.weight(.semibold))
            Spacer()
            actions
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }
}

private struct HistoryView: View {
    @Bindable var library: CommandLibrary

    private var entries: [CommandLibrary.Entry] {
        library.search.isEmpty ? library.history : library.history.filter { $0.text.localizedStandardContains(library.search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "History") {
                if !library.history.isEmpty {
                    TextField("Search", text: $library.search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                    Button("Clear…") { library.confirmingClear = true }
                }
            }
            if library.history.isEmpty {
                Spacer(minLength: 0)
                ContentUnavailableView {
                    Label("What would you like to do?", systemImage: "waveform")
                        .foregroundStyle(Color.accentInk)
                } description: {
                    Text("Hold \(library.modifiers)Space to talk or press \(library.modifiers)L for live mode.\nTry “Open Calculator, then press Command N.”")
                        .lineSpacing(3)
                } actions: {
                    Button("Type a command   \(library.modifiers)↩", systemImage: "keyboard") { library.onType?() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                Spacer(minLength: 0)
            } else if entries.isEmpty {
                ContentUnavailableView.search(text: library.search)
            } else {
                List(entries, selection: $library.selectedEntry) { entry in
                    row(entry)
                }
                .scrollContentBackground(.hidden)
            }
            Text(library.keepHistory ? "History is saved on this Mac." : "History is cleared when Slipstream quits.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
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
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .lineLimit(library.selectedEntry == entry.id ? nil : 2)
                Text("\(entry.outcome) · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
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
            Header(title: "Workflows") {
                Button("New Workflow", systemImage: "plus") { library.addWorkflow() }
            }
            if library.workflows.isEmpty {
                Spacer(minLength: 0)
                ContentUnavailableView {
                    Label("No workflows", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Save a set of commands under one name and run them together.")
                } actions: {
                    Button("Create Workflow") { library.addWorkflow() }
                        .buttonStyle(.borderedProminent)
                }
                Spacer(minLength: 0)
            } else {
                Divider()
                HStack(spacing: 0) {
                    List(library.workflows, selection: $library.selectedWorkflow) { workflow in
                        Text(workflow.name.isEmpty ? "Untitled" : workflow.name)
                            .lineLimit(1)
                            .padding(.vertical, 3)
                    }
                    .scrollContentBackground(.hidden)
                    .frame(width: 172)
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
                .textFieldStyle(.roundedBorder)
                .font(.title3)
            Text("One command per line. Say “Run workflow” followed by its name.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: field(\.steps))
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 7))
                .overlay(alignment: .topLeading) {
                    if workflow.steps.isEmpty {
                        Text("open Calculator\ntype 12 * 8\npress return")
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
                Text("Saved automatically")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Run", systemImage: "play.fill") { library.run(workflow.steps, workflow: true) }
                    .buttonStyle(.borderedProminent)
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
            Header(title: "Settings") {}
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
                Section("Recognition and planning") {
                    Picker("Speech recognition", selection: $library.accurate) {
                        Text("Faster").tag(false)
                        Text("More accurate").tag(true)
                    }
                    Picker("Planner", selection: $library.directOnly) {
                        Text("Automatic").tag(false)
                        Text("Direct commands only").tag(true)
                    }
                    Text("Automatic uses the on-device model when direct commands don’t match.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Privacy") {
                    Toggle("Keep history on this Mac", isOn: $library.keepHistory)
                    Text("Saves the text of your requests, including anything you dictate. Audio and screen content are never saved. Turning this off removes the saved copy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Permissions") {
                    LabeledContent("Accessibility", value: AXPermission.trusted ? "Allowed" : "Needed for control")
                    LabeledContent("Microphone", value: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "Allowed" : "Needed for voice")
                    LabeledContent("Input Monitoring", value: CGPreflightListenEventAccess() ? "Allowed" : "Needed for takeover")
                    LabeledContent("Screen Recording", value: CGPreflightScreenCaptureAccess() ? "Allowed" : "Needed for vision")
                    Button("Set Up Permissions…") { library.onPermissions?() }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}
