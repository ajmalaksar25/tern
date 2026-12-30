import AppKit
import FreefallClient
import SwiftUI

/// A live session board that voice and the pointer edit together. Cards are
/// addressed by title when spoken and by a stable ID on screen. Memory only.
@MainActor @Observable final class Board {
    static let shared = Board()

    struct Card: Identifiable, Equatable {
        var id = UUID()
        var title: String
        var origin: CGPoint
        var frame: CGRect { CGRect(origin: origin, size: Board.cardSize) }
    }
    struct Link: Hashable {
        var from: UUID
        var to: UUID
    }
    struct Content: Equatable {
        var title = ""
        var cards: [Card] = []
        var links: [Link] = []
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    nonisolated static let cardSize = CGSize(width: 146, height: 64)

    private(set) var content = Content()
    private(set) var notice = ""
    /// The card a manual connection starts from, until a second card is picked.
    private(set) var linking: UUID?
    /// Typed titles that aren't committed yet. A rejected one stays in its field.
    private var drafts: [UUID: String] = [:]
    private var titleDraft: String?
    private var recent: UUID?
    private var past: [Content] = []
    var canUndo: Bool { !past.isEmpty }
    @ObservationIgnored private var drag: (id: UUID, origin: CGPoint, before: Content, saved: Bool)?
    @ObservationIgnored private let presents: Bool
    @ObservationIgnored private var panel: VoicePanel?

    init(presents: Bool = true) { self.presents = presents }

    /// Titles and links for the planner.
    var summary: String {
        guard content != Content() else { return "" }
        var lines = ["Board: \(content.title.isEmpty ? "Untitled" : content.title)"]
        if !content.cards.isEmpty { lines.append("Cards: " + content.cards.map(\.title).joined(separator: "; ")) }
        if let recent, !name(recent).isEmpty { lines.append("Last card: " + name(recent)) }
        if !content.links.isEmpty {
            lines.append("Links: " + content.links.map { "\(name($0.from)) -> \(name($0.to))" }.joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }

    func apply(_ action: String, _ first: String, _ second: String) throws -> String {
        let message: String
        switch action {
        case "start":
            let title = clean(first).isEmpty ? "Session" : clean(first)
            let replaced = !content.cards.isEmpty
            change { $0 = Content(title: title) }
            drafts = [:]
            titleDraft = nil
            linking = nil
            recent = nil
            message = "Started \(title)" + (replaced ? ". Undo brings the last board back" : "")
        case "show":
            message = "Showing the board"
        case "add":
            message = "Added \(try add(first).title)"
        case "connect":
            message = connect(try card(first), try card(second))
        case "rename", "renameLast":
            let old: Card
            if action == "renameLast" {
                guard let current = content.cards.first(where: { $0.id == recent }) else { throw Failure("Which card should I rename?") }
                old = current
            } else { old = try card(first) }
            try rename(old.id, to: second)
            drafts[old.id] = nil
            message = "Renamed \(old.title) to \(clean(second))"
        case "remove":
            let old = try card(first)
            remove(old.id)
            message = "Removed \(old.title)"
        case "undo":
            message = undo()
        default:
            throw Failure("The board can’t \(action)")
        }
        notice = message
        if presents { show() }
        return message
    }

    // MARK: Edits shared by voice and pointer

    @discardableResult
    private func add(_ raw: String) throws -> Card {
        let title = try unused(raw)
        let card = Card(title: title, origin: freeSlot())
        change { $0.cards.append(card) }
        recent = card.id
        return card
    }

    func addBlank() {
        var title = "New card", number = 2
        while find(title) != nil { title = "New card \(number)"; number += 1 }
        if (try? add(title)) != nil { notice = "" }
    }

    private func rename(_ id: UUID, to raw: String) throws {
        let title = try unused(raw, except: id)
        recent = id
        change { content in
            if let i = content.cards.firstIndex(where: { $0.id == id }) { content.cards[i].title = title }
        }
    }

    func remove(_ id: UUID) {
        change {
            $0.cards.removeAll { $0.id == id }
            $0.links.removeAll { $0.from == id || $0.to == id }
        }
        drafts[id] = nil
        if linking == id { linking = nil }
    }

    private func connect(_ from: Card, _ to: Card) -> String {
        if from.id == to.id { return "\(from.title) is one card. Pick two" }
        let link = Link(from: from.id, to: to.id)
        if content.links.contains(link) { return "\(from.title) already connects to \(to.title)" }
        change { $0.links.append(link) }
        return "Connected \(from.title) to \(to.title)"
    }

    func disconnect(_ link: Link) {
        change { $0.links.removeAll { $0 == link } }
    }

    /// First pick starts a connection, a second card finishes it, the same card cancels.
    func pick(_ id: UUID) {
        guard let start = linking else {
            linking = id
            notice = "Choose a card to connect \(name(id)) to"
            return
        }
        linking = nil
        notice = ""
        if start != id, let from = content.cards.first(where: { $0.id == start }),
           let to = content.cards.first(where: { $0.id == id }) {
            notice = connect(from, to)
        }
    }

    @discardableResult
    func undo() -> String {
        commit()
        drag = nil
        linking = nil
        guard let previous = past.popLast() else {
            notice = "Nothing to undo"
            return notice
        }
        content = previous
        drafts = drafts.filter { id, _ in previous.cards.contains { $0.id == id } }
        notice = "Undone"
        return notice
    }

    // One drag is one undo step, saved only once the card really moves.
    func move(_ id: UUID, by offset: CGSize) {
        guard let card = content.cards.first(where: { $0.id == id }) else { return }
        if drag?.id != id { drag = (id, card.origin, content, false) }
        guard var current = drag else { return }
        let origin = CGPoint(x: max(8, current.origin.x + offset.width), y: max(8, current.origin.y + offset.height))
        guard origin != card.origin else { return }
        if !current.saved {
            past.append(current.before)
            current.saved = true
            drag = current
        }
        if let i = content.cards.firstIndex(where: { $0.id == id }) { content.cards[i].origin = origin }
    }

    func endMove() { drag = nil }

    // MARK: Typed titles

    subscript(title id: UUID) -> String {
        get { drafts[id] ?? name(id) }
        set { drafts[id] = newValue == name(id) ? nil : newValue }
    }

    var heading: String {
        get { titleDraft ?? content.title }
        set { titleDraft = newValue }
    }

    func commit() {
        if let draft = titleDraft {
            titleDraft = nil
            change { $0.title = clean(draft) }
        }
        for (id, draft) in drafts {
            do {
                try rename(id, to: draft)
                drafts[id] = nil
                notice = ""
            } catch { notice = error.localizedDescription }
        }
    }

    // MARK: Lookup

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func name(_ id: UUID) -> String { content.cards.first { $0.id == id }?.title ?? "" }

    private func find(_ title: String) -> Card? {
        let wanted = clean(title)
        return content.cards.first { $0.title.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    private func card(_ title: String) throws -> Card {
        guard let card = find(title) else { throw Failure("No card called \(clean(title))") }
        return card
    }

    private func unused(_ raw: String, except id: UUID? = nil) throws -> String {
        let title = clean(raw)
        if title.isEmpty { throw Failure("A card needs a title") }
        if let other = find(title), other.id != id { throw Failure("There’s already a card called \(other.title)") }
        return title
    }

    private func change(_ edit: (inout Content) -> Void) {
        var next = content
        edit(&next)
        guard next != content else { return }
        past.append(content)
        content = next
    }

    private func freeSlot() -> CGPoint {
        var slot = 0
        while true {
            let origin = CGPoint(x: 11 + CGFloat(slot % 4) * 164, y: 16 + CGFloat(slot / 4) * 92)
            let frame = CGRect(origin: origin, size: Self.cardSize).insetBy(dx: -8, dy: -8)
            if !content.cards.contains(where: { $0.frame.intersects(frame) }) { return origin }
            slot += 1
        }
    }

    // MARK: Panel

    /// Comes forward without activating Tern, so the current app keeps focus.
    private func show() {
        if panel == nil {
            let p = VoicePanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 400),
                               styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                               backing: .buffered, defer: false)
            p.title = "Session board"
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isReleasedWhenClosed = false
            p.isFloatingPanel = true
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: BoardView(board: self))
            host.sizingOptions = []
            p.contentView = host
            p.contentMinSize = NSSize(width: 660, height: 400)
            p.center()
            panel = p
        }
        guard let panel else { return }
        panel.orderFrontRegardless()
        OwnWindows.setKind(panel.windowNumber, "session board")
    }
}

struct BoardView: View {
    @Bindable var board: Board

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            canvas
        }
        .background(TernDesign.surface)
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { _ in
            board.commit()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            TextField("Session board", text: $board.heading)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .onSubmit { board.commit() }
                .accessibilityLabel("Board title")
                .frame(maxWidth: 220)
            Text(board.notice)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(board.notice)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Button("Undo") {
                // While typing, Command Z belongs to the text field.
                if let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView,
                   NSApp.currentEvent?.type == .keyDown {
                    editor.undoManager?.undo()
                } else {
                    board.undo()
                }
            }
            .buttonStyle(TernButton(kind: .quiet))
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!board.canUndo)
            Button("Add card") { board.addBlank() }
                .buttonStyle(TernButton(kind: .surface))
        }
        // Leaves room for the panel's close button.
        .padding(.leading, 36)
        .padding(.trailing, 12)
        .frame(height: 48)
    }

    private var canvas: some View {
        GeometryReader { viewport in
            let cards = board.content.cards
            let width = max(viewport.size.width, (cards.map(\.frame.maxX).max() ?? 0) + 16)
            let height = max(viewport.size.height, (cards.map(\.frame.maxY).max() ?? 0) + 16)
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Connections(content: board.content)
                    ForEach(cards) { card in
                        cardView(card).position(x: card.frame.midX, y: card.frame.midY)
                    }
                }
                .frame(width: width, height: height)
            }
            .overlay {
                if cards.isEmpty {
                    VStack(spacing: 6) {
                        Text("Nothing on the board yet").font(TernDesign.label)
                        Text("Say “Add Research to the board” or press Add card.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func cardView(_ card: Board.Card) -> some View {
        let picked = board.linking == card.id
        return VStack(spacing: 2) {
            HStack(spacing: 0) {
                Capsule().fill(Color.primary.opacity(0.18))
                    .frame(width: 22, height: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .gesture(mover(card.id))
                    .help("Drag to move")
                iconButton(picked ? "xmark.circle" : "arrow.up.right",
                           board.linking == nil ? "Connect from \(card.title)" : picked ? "Cancel connection" : "Connect to \(card.title)") {
                    board.pick(card.id)
                }
                iconButton("minus", "Remove \(card.title)") { board.remove(card.id) }
            }
            .frame(height: 20)
            TextField("Title", text: $board[title: card.id])
                .textFieldStyle(.plain)
                .font(TernDesign.label)
                .onSubmit { board.commit() }
                .help(card.title)
        }
        .padding(.horizontal, 10)
        .frame(width: Board.cardSize.width, height: Board.cardSize.height)
        .background {
            RoundedRectangle(cornerRadius: TernDesign.radius)
                .fill(TernDesign.raised)
                .shadow(color: .black.opacity(0.07), radius: 3, y: 1)
                .gesture(mover(card.id))
        }
        .overlay {
            RoundedRectangle(cornerRadius: TernDesign.radius)
                .strokeBorder(picked ? Color.accentInk : TernDesign.stroke, lineWidth: picked ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .simultaneousGesture(TapGesture().onEnded {
            if board.linking != nil && !picked { board.pick(card.id) }
        })
        .contextMenu {
            ForEach(board.content.links.filter { $0.from == card.id || $0.to == card.id }, id: \.self) { link in
                let other = link.from == card.id ? link.to : link.from
                Button("Disconnect from \(board[title: other])") { board.disconnect(link) }
            }
            Button("Remove card") { board.remove(card.id) }
        }
    }

    private func mover(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { board.move(id, by: $0.translation) }
            .onEnded { _ in board.endMove() }
    }

    private func iconButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 20).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Arrows from edge to edge, redrawn from card positions.
private struct Connections: View {
    let content: Board.Content

    var body: some View {
        Canvas { context, _ in
            for link in content.links {
                guard let a = content.cards.first(where: { $0.id == link.from })?.frame,
                      let b = content.cards.first(where: { $0.id == link.to })?.frame else { continue }
                let start = edge(of: a, toward: b), end = edge(of: b, toward: a)
                let angle = atan2(end.y - start.y, end.x - start.x)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                for side in [-0.5, 0.5] {
                    path.move(to: end)
                    path.addLine(to: CGPoint(x: end.x - 8 * cos(angle + side), y: end.y - 8 * sin(angle + side)))
                }
                context.stroke(path, with: .color(.accentInk), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("\(content.links.count) connections")
    }

    private func edge(of rect: CGRect, toward other: CGRect) -> CGPoint {
        let dx = other.midX - rect.midX, dy = other.midY - rect.midY
        let scale = min(dx == 0 ? .infinity : (rect.width / 2 + 3) / abs(dx),
                        dy == 0 ? .infinity : (rect.height / 2 + 3) / abs(dy), 0.5)
        return CGPoint(x: rect.midX + dx * scale, y: rect.midY + dy * scale)
    }
}
