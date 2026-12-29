import Foundation
import FoundationModels
import FreefallClient
import FreefallCore

enum Blood {
    // The returned byte count is also the required size. Retry only on overflow.
    static func read(_ call: (UnsafeMutablePointer<UInt8>?, Int) -> UInt64) throws -> String {
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let n = buffer.withUnsafeMutableBufferPointer { Int(call($0.baseAddress, $0.count)) }
            guard blood_last_trap_code() == 0 else { throw Problem(String(cString: blood_last_trap_msg())) }
            if n <= buffer.count { return String(decoding: buffer.prefix(n), as: UTF8.self) }
            buffer = [UInt8](repeating: 0, count: n)
        }
    }

    static func plan(_ text: String, _ x: Int = 0, _ y: Int = 0) throws -> String {
        let bytes = Array(text.utf8)
        return try read { slip_route(bytes, bytes.count, Int32(x), Int32(y), $0, $1) }
    }

    static func match(_ name: String, _ rows: String) throws -> String {
        let n = Array(name.utf8), r = Array(rows.utf8)
        return try read { slip_resolve(n, n.count, r, r.count, $0, $1) }
    }

    static func stalled(_ a: String, _ b: String, _ unchanged: Bool) -> Bool {
        let prev = Array(a.utf8), next = Array(b.utf8)
        return slip_stalled(prev, prev.count, next, next.count, unchanged)
    }
}

final class Agent {
    let desk: Desktop
    let report: (String) -> Void
    var previous: String
    init(mode: InputMode, target: String?, previous: String = "", report: @escaping (String) -> Void) {
        desk = Desktop(mode, target)
        self.report = report
        self.previous = previous
    }

    func run(_ text: String, forcePlanner: Bool = false, raw: Bool = false) async throws -> String {
        defer { _ = desk.executor.releaseAll() }
        let goal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { throw Problem("Enter a command") }
        let p = desk.pointer
        var lines = raw ? goal : try Blood.plan(goal, p.x, p.y)
        if lines == "@again" {
            guard !previous.isEmpty else { throw Problem("No previous command") }
            return try await run(previous)
        }
        if lines.isEmpty && !forcePlanner && !goal.contains("\n"), (try? desk.parse(goal)) != nil { lines = goal }
        if forcePlanner || lines.isEmpty {
            return try await reason(goal)
        }
        let steps = lines.components(separatedBy: "\n")
        var result = ""
        for step in steps {
            try Task.checkCancellation()
            if step == "@stop" { await Ink.shared.clear(); return "Stopped" }
            if step == "@read" { result = desk.observe(); report(result); continue }
            let line = step.hasPrefix("@name ") ? try await desk.named(step) : step
            let command = try desk.parse(line)
            result = try await desk.perform(command)
            report("\(line)  ·  \(result)")
            if case .done = command { break }
            if command.isMutating {
                desk.screen = Screen()
                if desk.mode != .dryRun && steps.count > 1 { try await Task.sleep(for: .milliseconds(100)) }
            }
        }
        return result
    }

    // No persistent model session or background screenshot loop. Request a
    // single action against the latest AX snapshot, then observe again.
    private func reason(_ goal: String) async throws -> String {
        guard case .available = SystemLanguageModel.default.availability else {
            throw Problem("Enable Apple Intelligence for open-ended tasks. Direct commands still work.")
        }
        let rules = try Blood.read { slip_instructions(desk.mode == .guide, $0, $1) }
        var history = "", last = "", lastScreen = ""
        while true {
            try Task.checkCancellation()
            let screen = desk.observe()
            let prompt = "User goal: \(goal)\nPrevious actions: \(history)\nCurrent screen:\n\(screen)"
            let session = LanguageModelSession(instructions: rules)
            let response = try await session.respond(to: prompt, options: GenerationOptions(sampling: .greedy))
            try Task.checkCancellation()
            let line = response.content.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`")))
            guard !line.contains("\n") else { throw Problem("Planner returned several actions: \(line)") }
            let command = try desk.parse(line)
            if Blood.stalled(last, line, lastScreen == screen) { throw Problem("No visible progress after \(last)") }
            if case .done(let answer) = command { report(answer); return answer }
            let via = try await desk.perform(command)
            report("\(line)  ·  \(via)")
            if desk.mode == .dryRun { return line }
            history += "\n\(line) → \(via)"
            last = line
            lastScreen = screen
            try await Task.sleep(for: .milliseconds(180))
        }
    }
}
