import AppKit
import FreefallClient
import FreefallCore
import FoundationModels
import AVFoundation
import Carbon

@main struct Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if args.isEmpty {
            let menu = MenuController()
            app.delegate = menu
            withExtendedLifetime(menu) { app.run() }
            return
        }
        Task.detached {
            do {
                try await cli(args)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func cli(_ args: [String]) async throws {
        var a = args
        if a.first == "doctor" {
            print("Accessibility \(AXPermission.trusted), screen \(CGPreflightScreenCaptureAccess()), input \(CGPreflightListenEventAccess()), microphone \(MicStreamer.permission.rawValue), planner \(SystemLanguageModel.default.availability)")
            return
        }
        if a.first == "bench" {
            let cases = ["open Calculator", "press command l", "scroll down", "new tab", "type Hello World", "click Save", "zoom out", "undo"]
            var count = 0
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<10000 {
                for s in cases { if try !Blood.plan(s).isEmpty { count += 1 } }
            }
            print("\(count) routes in \(CFAbsoluteTimeGetCurrent() - start)s")
            return
        }
        if a.first == "transcribe", a.count == 2 { print(try Speech.transcribe(a[1])); return }
        if a.first == "route" { print(try Blood.plan(a.dropFirst().joined(separator:" "))); return }
        guard let name = a.first, let mode = InputMode(rawValue: name) else {
            throw Problem("Use dry-run, drive, background --app NAME, guide, route, transcribe, doctor or bench")
        }
        a.removeFirst()
        var target: String?
        if a.first == "--app", a.count >= 2 { target = a[1]; a.removeFirst(2) }
        let planner = a.first == "--planner"
        let raw = a.first == "--lines"
        if planner || raw { a.removeFirst() }
        let text: String
        if a.first == "--audio", a.count == 2 { text = try Speech.transcribe(a[1]); print("Heard: \(text)") }
        else { text = a.joined(separator: " ") }
        let agent = Agent(mode: mode, target: target) { print($0) }
        _ = try await agent.run(text, forcePlanner: planner, raw: raw)
        if mode == .guide { try await Task.sleep(for: .seconds(5)) }
    }
}

final class MenuController: NSObject, NSApplicationDelegate {}
