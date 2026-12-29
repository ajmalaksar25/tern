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
        print("Event cancellation, drag cleanup, workflow and repeat passed")
    }
}
