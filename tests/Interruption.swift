import AppKit
import FreefallCore
import FreefallClient

@main struct Interruption {
    static func main() async throws {
        let sink = RecordingPoster()
        let poster = InterruptiblePoster(sink)
        try poster.post(OSEvent(.keyDown, key: "shift"), to: .system)
        try poster.post(OSEvent(.mouseDown, x: 10, y: 20), to: .system)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            for event in [OSEvent(.mouseDrag, x: 40, y: 55), OSEvent(.unicode, text: "skipped"), OSEvent(.keyDown, key: "a")] {
                do { try poster.post(event, to: .system); fatalError("Unexpected input") }
                catch is CancellationError {}
            }
            for event in [OSEvent(.mouseDrag, x: 10, y: 20), OSEvent(.mouseUp, x: 10, y: 20), OSEvent(.keyUp, key: "shift")] {
                try poster.post(event, to: .system)
            }
        }
        try await cancelled.value
        precondition(sink.log.map { $0.0.kind } == [.keyDown, .mouseDown, .mouseDrag, .mouseUp, .keyUp])
        var actions = [String]()
        let agent = Agent(mode: .dryRun, target: nil) { actions.append($0) }
        agent.directOnly = true
        _ = try await agent.workflow("hold shift\nclick 45 65\nrelease shift\nnew tab\nagain")
        precondition(actions.count == 5 && actions.suffix(2).allSatisfy { $0.hasPrefix("press cmd+t") })
        actions.removeAll()
        let job = Task { try await agent.workflow("new tab\nscroll down") }
        job.cancel()
        do { _ = try await job.value; fatalError("Completed cancelled job") } catch is CancellationError {}
        precondition(actions.isEmpty)
        try await launches()
        print("Event cancellation, drag cleanup, workflows, repeat and launches passed")
    }

    static func launches() async throws {
        let preview = Agent(mode: .dryRun, target: nil) { _ in }
        preview.directOnly = true
        preview.desk.aliases = ["paper plane": "Telegram"]
        preview.desk.executor.resolveOpen = { _ in nil }
        preview.desk.executor.performOpen = { _, _ in fatalError("Preview launched an app") }
        let result = try await preview.run("Could you open the paper plane?")
        precondition(result == "Would open Telegram Web")
        let raw = try preview.desk.parse("open paper plane", correctNames: false)
        guard case .open("paper plane") = raw else { fatalError("Changed a raw target") }
        let typed = try preview.desk.parse(Blood.plan("Type Open paper plane."))
        guard case .type("Open paper plane.") = typed else { fatalError("Changed dictation") }
        let agent = Agent(mode: .drive, target: nil) { _ in }
        agent.directOnly = true
        agent.desk.aliases = preview.desk.aliases
        var launched: [OpenTarget] = []
        let native = OpenTarget.app(path: "/Applications/Test-Telegram.app")
        agent.desk.executor.resolveOpen = { name in name == "Telegram" ? native : nil }
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return nil }
        _ = try await agent.run("Open the paper plane")
        precondition(launched == [native])
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return "open_timeout" }
        do {
            _ = try await agent.run("Open Telegram")
            fatalError("Missed timeout")
        } catch let error as Problem { precondition(error.message == "open_timeout") }
        precondition(launched == [native, native])
        agent.desk.executor.resolveOpen = { _ in nil }
        agent.desk.executor.performOpen = { target, _ in launched.append(target); return nil }
        _ = try await agent.run("Open the paper plane then stop")
        guard launched.count == 3, case .link(let url, _) = launched.last else { fatalError("Expected one link") }
        precondition(url.absoluteString == "https://web.telegram.org/")
        do {
            _ = try await agent.run("Open UnknownApp")
            fatalError("Assumed an unknown destination")
        } catch let error as Problem { precondition(error.message.contains("UnknownApp")) }
        precondition(launched.count == 3)
    }
}
