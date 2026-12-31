import AppKit
import SwiftUI
import FreefallClient

final class VoicePanel: NSPanel {
    override var canBecomeKey: Bool { styleMask.contains(.titled) }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func sendEvent(_ event: NSEvent) {
        if !InjectedInput.dropsAtOwnWindow(event.type, event.cgEvent) { super.sendEvent(event) }
    }
}

@MainActor @Observable final class VoiceHUD {
    enum Phase { case idle, listening, working, confirm, result, failure }
    var phase: Phase = .idle
    var title = ""
    var detail = ""
    var levels = Array(repeating: 0.0, count: 13)
    var live = false
    var toggle: (() -> Void)?
    var type: (() -> Void)?
    var library: (() -> Void)?
    var cancel: (() -> Void)?
    var details: (() -> Void)?
    // The question before a send, delete or payment.
    var verb = ""
    var keys = ""
    var answer: ((Bool) -> Void)?
    fileprivate var hovered: String?
    var visibleAtRest = true
    var statusChanged: ((Phase, Bool) -> Void)?
    @ObservationIgnored private var reset: Task<Void, Never>?
    @ObservationIgnored private var panel: VoicePanel?
    @ObservationIgnored private var cursor: VoicePanel?
    @ObservationIgnored private var animation: Timer?
    @ObservationIgnored private var tip: CGPoint?

    private func floating() -> VoicePanel {
        let p = VoicePanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                           backing: .buffered, defer: false)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.level = .statusBar
        return p
    }

    func update(_ phase: Phase, _ title: String = "", _ detail: String = "", live: Bool = false) {
        reset?.cancel()
        self.phase = phase
        self.title = title
        self.detail = detail
        self.live = live
        statusChanged?(phase, live)
        if phase == .idle && !visibleAtRest { panel?.orderOut(nil); return }
        if panel == nil {
            let p = floating()
            let host = NSHostingView(rootView: VoiceStrip(hud: self))
            host.sizingOptions = []
            p.contentView = host
            panel = p
        }
        guard let panel, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let w = min(phase == .idle ? TernDesign.idleStrip.width : phase == .confirm ? TernDesign.askWidth : TernDesign.stripWidth, bounds.width - 16)
        let h = phase == .idle ? TernDesign.idleStrip.height : TernDesign.stripHeight
        let rect = NSRect(x: floor(bounds.midX - w / 2), y: bounds.minY + 10, width: w, height: h)
        if panel.frame != rect { panel.setFrame(rect, display: true) }
        panel.orderFrontRegardless()
        OwnWindows.setKind(panel.windowNumber, "voice controls")
        if phase == .result || phase == .failure {
            reset = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(phase == .failure ? 6 : 3)) } catch { return }
                self?.update(live ? .listening : .idle, live ? "Listening" : "", live: live)
            }
        }
    }

    func ask(_ title: String, _ detail: String, verb: String, keys: String, live: Bool) {
        self.verb = verb
        self.keys = keys
        update(.confirm, title, detail, live: live)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(title) \(detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // A tiny click-through window follows Freefall's trajectory. The user
    // keeps their own pointer, and no display link runs between actions.
    func point(_ target: CGPoint) {
        animation?.invalidate()
        let p = cursor ?? floating()
        if cursor == nil {
            let icon = NSImageView(image: NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)!)
            icon.contentTintColor = .systemMint
            icon.symbolConfiguration = .init(pointSize: 24, weight: .bold)
            icon.setAccessibilityElement(false)
            p.contentView = icon
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.setContentSize(NSSize(width: 32, height: 32))
            cursor = p
        }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let start = tip ?? CGPoint(x: NSEvent.mouseLocation.x, y: height - NSEvent.mouseLocation.y)
        var flight = Flight.plan(from: start, to: target, at: BuddyModel.now)
        flight.duration = min(flight.duration, 0.24)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { flight.startTime -= flight.duration }
        let path = flight
        let tick = Timer(timeInterval: 1/60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let now = BuddyModel.now
                let pos = path.pose(at: now).point
                self.tip = pos
                p.setFrameTopLeftPoint(NSPoint(x: pos.x - 6, y: height - pos.y + 3))
                if !p.isVisible {
                    p.orderFrontRegardless()
                    OwnWindows.set(p.windowNumber, ignoresMouseEvents: true)
                }
                let age = now - path.startTime - path.duration
                p.alphaValue = min(1, max(0, (0.55 - age) / 0.15))
                if age >= 0.55 { self.clearCursor() }
            }
        }
        animation = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    func clearCursor() {
        animation?.invalidate()
        animation = nil
        cursor?.orderOut(nil)
        tip = nil
    }
}

struct VoiceStrip: View {
    let hud: VoiceHUD
    private var idle: Bool { hud.phase == .idle }
    private var active: Bool { hud.phase == .listening || hud.phase == .working || hud.live }
    private let mint = TernDesign.mint

    private func control(_ icon: String?, _ label: String, _ action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Group {
                if let icon {
                    Image(systemName: icon).font(.system(size: 15, weight: .medium))
                } else {
                    TernMark().frame(width: 21, height: 21)
                }
            }
            .frame(width: 30, height: 30).contentShape(.circle)
            .background(.white.opacity(hud.hovered == label ? 0.12 : 0), in: Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
        .onHover { inside in
            if inside { hud.hovered = label } else if hud.hovered == label { hud.hovered = nil }
        }
    }

    private func reply(_ label: String, _ keys: String, _ yes: Bool) -> some View {
        Button { hud.answer?(yes) } label: {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 13, weight: .semibold))
                Text(keys).font(TernDesign.key).opacity(0.7)
            }
            .fixedSize().padding(.horizontal, 12).frame(height: 30).contentShape(.capsule)
            .background(yes ? mint : .white.opacity(hud.hovered == label ? 0.2 : 0.12), in: Capsule())
            .foregroundStyle(yes ? TernDesign.ink : .white)
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .onHover { inside in
            if inside { hud.hovered = label } else if hud.hovered == label { hud.hovered = nil }
        }
    }

    var body: some View {
        HStack(spacing: idle ? 4 : 6) {
            if idle {
                control(nil, "Open Tern", hud.library).foregroundStyle(mint)
                Divider().frame(height: 14).overlay(.white.opacity(0.14))
                control("waveform", "Start live mode", hud.toggle)
                control("keyboard", "Type a command", hud.type)
                Divider().frame(height: 14).overlay(.white.opacity(0.14))
                control("power", "Quit Tern", { NSApp.terminate(nil) })
                    .foregroundStyle(.white.opacity(0.78))

            } else {
                if hud.phase == .listening {
                    HStack(spacing: 2) {
                        ForEach(hud.levels.indices, id: \.self) { i in
                            Capsule().fill(mint).frame(width: 2.5, height: 3 + hud.levels[i] * 26)
                        }
                    }.frame(width: 64).accessibilityHidden(true)
                } else if hud.phase == .working {
                    ProgressView().controlSize(.small).frame(width: 32)
                } else if hud.phase != .confirm {
                    Image(systemName: hud.phase == .failure ? "exclamationmark.circle" : "checkmark.circle")
                        .font(.title2).foregroundStyle(hud.phase == .failure ? Color.orange : mint).frame(width: 32)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(hud.title)
                        .font(.system(size: 14, weight: .medium))
                        .minimumScaleFactor(0.86)
                        .truncationMode(hud.phase == .listening ? .head : .tail)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .help(hud.detail.isEmpty ? (hud.live ? "Say “Stop listening” to finish" : "Release to run") : hud.detail)
                        .onTapGesture { if hud.phase == .result || hud.phase == .failure { hud.details?() } }
                    if [.working, .confirm, .failure].contains(hud.phase) && !hud.detail.isEmpty {
                        Text(hud.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if hud.phase == .confirm {
                    reply("Cancel", "esc", false)
                    reply(hud.verb, hud.keys, true)
                } else if hud.live {
                    Label("Live", systemImage: "mic.fill").font(TernDesign.key).foregroundStyle(mint)
                        .accessibilityLabel("Live microphone")
                }
                if hud.phase != .confirm {
                    control(active ? "stop.fill" : "xmark", active ? "Stop" : "Dismiss", hud.cancel)
                        .background(.white.opacity(0.12), in: Circle())
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, idle ? 7 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(rgb: 0x101D1C).opacity(0.98), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
        .environment(\.colorScheme, .dark)
    }
}
