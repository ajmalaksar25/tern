import AppKit
import FreefallClient

// What an action could have changed, cheap enough to read around every one.
struct Evidence: Equatable {
    var window = "", windows = 0, focus = "", value = "", target = "", clipboard = 0

    init(_ pid: pid_t, target node: AXNode?) {
        func text(_ node: AXNode, _ names: [String]) -> String {
            node.attrs(names).map { $0.map { "\($0)" } ?? "" }.joined(separator: "\u{1F}")
        }
        let root = AXNode.application(pid: pid)
        let open = root.windows
        windows = open.count
        window = (root.attr(kAXFocusedWindowAttribute).map { AXNode($0 as! AXUIElement) } ?? open.first)?.title ?? ""
        if let field = root.focused {
            focus = text(field, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute])
            if !field.isSecure { value = text(field, [kAXValueAttribute, kAXSelectedTextRangeAttribute]) }
        }
        if let node, !node.isSecure {
            target = text(node, [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXSelectedAttribute, kAXExpandedAttribute, kAXEnabledAttribute])
        }
        clipboard = NSPasteboard.general.changeCount
    }
}

// Listens to one app while Tern works in it. An action is over when the app
// has reported a change and gone quiet, instead of after a fixed pause.
final class Watcher {
    let pid: pid_t
    private var observer: AXObserver?
    private let lock = NSLock()
    private var last: ContinuousClock.Instant?
    static let signals = [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification,
                          kAXMenuOpenedNotification, kAXMenuClosedNotification, kAXValueChangedNotification, kAXTitleChangedNotification,
                          kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification, kAXRowCountChangedNotification,
                          kAXSheetCreatedNotification, kAXLayoutChangedNotification, kAXUIElementDestroyedNotification,
                          "AXLoadComplete", "AXLayoutComplete", "AXLiveRegionChanged", "AXExpandedChanged"]

    init(_ pid: pid_t) {
        self.pid = pid
        guard AXPermission.trusted, AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<Watcher>.fromOpaque(context).takeUnretainedValue().note()
        }, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        for name in Self.signals {
            AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func note() { lock.withLock { last = .now } }
    func begin() { lock.withLock { last = nil } }

    // Callbacks run on the main loop, so the source goes away there too.
    func stop() {
        guard let observer else { return }
        self.observer = nil
        DispatchQueue.main.async {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            withExtendedLifetime(self) {}
        }
    }

    // True once something changed and settled. A page that never goes quiet
    // (a timer, a video) stops holding things up after a second.
    func settle(_ limit: Duration = .milliseconds(400)) async throws -> Bool {
        let start = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            if let last = lock.withLock({ last }) {
                if now - last >= .milliseconds(60) || now - start >= .seconds(1) { return true }
            } else if now - start >= limit { return false }
            try await Task.sleep(for: .milliseconds(12))
        }
    }
}

extension Desktop {
    // Returns once Tern may read and control the app. macOS puts its question to the user, and only they can answer it.
    func admit(_ id: pid_t? = nil) async throws {
        guard mode != .dryRun, let pid = id ?? executor.elementApp(), !Access.allowed(pid),
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        let name = app.localizedName ?? "this app"
        guard let bundle = app.bundleIdentifier else { throw Problem(Access.refused(name)) }
        _ = Access.check(bundle, true)
        var shown = false, quiet = ContinuousClock.now
        do {
            while !Access.allowed(pid) {
                try await Task.sleep(for: .milliseconds(150))
                if Access.box() != nil {
                    if !shown { shown = true; await onAccess?(name); Access.showBox() }
                    quiet = .now
                // The window closes just before the answer counts. For an app the user turned down it never comes.
                } else if ContinuousClock.now - quiet > .seconds(shown ? 1 : 3) { throw Problem(Access.refused(name)) }
            }
            if mode == .drive, id == nil {
                let deadline = ContinuousClock.now + .seconds(3)
                while executor.elementApp() != pid {
                    guard !app.isTerminated, ContinuousClock.now < deadline else { throw Problem("\(name) is no longer in front.") }
                    app.activate()
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
        } catch {
            if shown { await onAccess?(nil) }
            throw error
        }
        if shown { await onAccess?(nil) }
        try Task.checkCancellation()
    }

    func watch(_ pid: pid_t) -> Watcher {
        if let watcher, watcher.pid == pid { return watcher }
        watcher?.stop()
        let next = Watcher(pid)
        watcher = next
        return next
    }

    // Run one action and learn whether the app answered it.
    func observing<T>(_ target: AXNode? = nil, _ body: () async throws -> T) async throws -> T {
        guard mode == .drive || mode == .background, let pid = executor.elementApp() else { return try await body() }
        try await admit()
        // Loading something big can keep an app busy for a moment.
        if Self.silent(pid) != nil, Self.silent(pid) != nil, let stuck = Self.silent(pid) { throw Problem(stuck) }
        let watcher = watch(pid)
        let before = Evidence(pid, target: target), labels = screen.pid == pid ? screen.labels : ""
        watcher.begin()
        let result = try await body()
        let signalled = try await watcher.settle()
        answered = executor.elementApp() != pid || Evidence(pid, target: target) != before
        if !answered, signalled, !labels.isEmpty {
            // The click may have changed the page around it. Compare what is listed.
            _ = scan()
            answered = screen.labels != labels
        }
        return result
    }

    // A launched app takes keys only once it has a window or finished without one.
    func ready() async throws {
        guard mode == .drive, let app = executor.elementApp().flatMap({ NSRunningApplication(processIdentifier: $0) }) else { return }
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(3) {
            try Task.checkCancellation()
            // Opening an app needs no look inside it.
            let allowed = Access.allowed(app.processIdentifier)
            if allowed, !AXNode.application(pid: app.processIdentifier).windows.isEmpty { return }
            if app.isFinishedLaunching, !allowed || ContinuousClock.now - start > .milliseconds(700) { return }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
