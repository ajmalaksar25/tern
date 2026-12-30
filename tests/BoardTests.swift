import AppKit
import SwiftUI

/// Synthetic board only. The panel is never shown and renders stay offscreen.
@MainActor func testBoard() throws {
    _ = NSApplication.shared
    let board = Board(presents: false)
    func say(_ action: String, _ first: String = "", _ second: String = "") throws {
        _ = try board.apply(action, first, second)
    }
    func refused(_ action: String, _ first: String = "", _ second: String = "") -> Bool {
        let before = board.content
        do { try say(action, first, second); return false }
        catch { return board.content == before }
    }

    precondition(board.summary.isEmpty)
    try say("start", "Launch plan")
    for title in ["Research", "Draft", "Review"] { try say("add", title) }
    try say("connect", "research", "draft")
    try say("connect", "Draft", "Review")
    try say("connect", "Draft", "Review")
    precondition(board.content.links.count == 2)
    precondition(board.summary == "Board: Launch plan\nCards: Research; Draft; Review\nLast card: Review\nLinks: Research -> Draft; Draft -> Review")
    try say("renameLast", "", "Reviewers")
    precondition(board.content.cards.last?.title == "Reviewers")
    try say("undo")
    precondition(refused("add", " draft "))
    precondition(refused("add", " "))
    precondition(refused("rename", "Draft", "Review"))
    precondition(refused("remove", "Missing"))

    // Stable IDs keep links through a rename, and undo restores a removal with its links.
    let id = board.content.cards[1].id
    try say("rename", "Draft", "Write copy")
    precondition(board.content.cards[1].id == id && board.summary.contains("Research -> Write copy"))
    let linked = board.content
    try say("remove", "Write copy")
    precondition(board.content.links.isEmpty)
    try say("undo")
    precondition(board.content == linked)

    // A whole drag is one step.
    let origin = board.content.cards[1].origin
    board.move(id, by: CGSize(width: 10, height: 40))
    board.move(id, by: CGSize(width: 30, height: 150))
    board.endMove()
    precondition(board.content.cards[1].origin == CGPoint(x: origin.x + 30, y: origin.y + 150))
    board.undo()
    precondition(board.content == linked)

    // Typed titles commit together. A clash keeps the typed text and the old title.
    board[title: id] = "Review"
    board.commit()
    precondition(board[title: id] == "Review" && board.content == linked && board.notice.contains("already"))
    board[title: id] = "Edit copy"
    board.commit()
    precondition(board.content.cards[1].title == "Edit copy")
    board.undo()
    precondition(board.content == linked)

    // Replacing a board is recoverable.
    try say("start", "Next")
    precondition(board.content.cards.isEmpty)
    try say("undo")
    precondition(board.content == linked)

    for title in ["Ship", "A much longer card title that has to truncate", "Measure"] { try say("add", title) }
    try say("connect", "Review", "Ship")
    let frames = board.content.cards.map(\.frame)
    for (i, frame) in frames.enumerated() {
        precondition(!frames.dropFirst(i + 1).contains { $0.intersects(frame) })
    }

    try FileManager.default.createDirectory(atPath: "build", withIntermediateDirectories: true)
    for (name, width, height, dark) in [("Board-compact", 660, 400, false), ("Board-regular", 900, 600, true)] {
        try renderBoard(BoardView(board: board), name, width, height, dark)
    }
    try renderBoard(BoardView(board: Board(presents: false)), "Board-empty", 660, 400, true)
}

@MainActor private func renderBoard(_ content: BoardView, _ name: String, _ width: Int, _ height: Int, _ dark: Bool) throws {
    let view = NSHostingView(rootView: content)
    view.sizingOptions = []
    view.frame = CGRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    window.appearance = appearance
    view.appearance = appearance
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: image) }
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/\(name).png"))
}
