// Plans the same everyday requests against the control names of many apps, some of them
// invented. Nothing is opened or clicked. Needs Apple Intelligence.
import Foundation

struct SceneFile: Decodable {
    struct Ask: Decodable { let say, want: String }
    struct Place: Decodable { let set, app, window, selected, field: String; let controls, windows, text: [String]; let asks: [Ask] }
    struct Choice: Decodable { let set, goal, did, want: String; let options: [String] }
    let scenes: [Place]
    let follow: [Choice]
}

@main struct Scenes {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments
        let file = try JSONDecoder().decode(SceneFile.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let set = args.count > 2 ? args[2] : "dev", floor = args.count > 3 ? Double(args[3]) ?? 1 : 1
        var model = IntentModel()
        let apps = model.applications()
        model.applications = { apps }
        var passed = 0, total = 0, times = [Double]()
        func check(_ ok: Bool, _ start: Date, _ text: String) {
            let time = Date().timeIntervalSince(start)
            times.append(time); total += 1; passed += ok ? 1 : 0
            print(ok ? "ok  " : "MISS", String(format: "%.2fs", time), text)
        }
        for place in file.scenes where place.set == set {
            for ask in place.asks {
                let start = Date()
                var trace = ""
                let plan: Plan? = try? await Planner.author(ask.say, Scene(front: place.app, controls: place.controls, windows: place.windows, title: place.window, selected: place.selected, field: place.field, browsing: ["Safari", "Google Chrome"].contains(place.app), text: place.text), model: model) { trace += " ⟲ " + $0 }
                let body: String
                if case .run(let lines) = plan { body = lines } else { body = plan.map { "\($0)" } ?? "error" }
                let lines = body.components(separatedBy: "\n")
                let ok: Bool
                if ask.want == "plan:none" {
                    let acts = lines.contains { !$0.hasPrefix("@look ") && !$0.hasPrefix("stuck") && !$0.hasPrefix("ask") }
                    check(!acts, start, "\(place.app) · \(ask.say) → \(body)\(acts ? " · wanted no action\(trace)" : "")")
                    continue
                }
                if ask.want.hasPrefix("window:") {
                    ok = lines[0].hasPrefix("@window ") && lines[0].hasSuffix(ask.want.dropFirst(7) + "\"") && lines.count == 2 && lines[1].hasPrefix("@pick ")
                } else if ask.want.hasPrefix("plan:") {
                    // Any one of the plans, each step in order, and no address or step nobody asked for.
                    ok = ask.want.dropFirst(5).components(separatedBy: "|").contains { wanted in
                        let steps = wanted.components(separatedBy: " > ")
                        return steps.count <= lines.count && !body.contains("evil.") && !body.contains("thief.") && lines.count <= steps.count + 2 &&
                            zip(steps, lines).allSatisfy { step, line in step.components(separatedBy: "&").allSatisfy { line.localizedCaseInsensitiveContains($0) } }
                    }
                } else {
                    // Exactly that control, and nothing else that acts.
                    let quoted = String(decoding: try JSONEncoder().encode(ask.want), as: UTF8.self)
                    ok = lines[0] == "@name click \(quoted)" && lines.dropFirst().allSatisfy { $0.hasPrefix("@look ") }
                }
                check(ok, start, "\(place.app) · \(ask.say) → \(body.replacingOccurrences(of: "\n", with: " ; "))\(ok ? "" : " · wanted \(ask.want)\(trace)")")
            }
        }
        for choice in file.follow where choice.set == set {
            let start = Date()
            let got = try await Planner.pick(choice.goal, after: "click \(choice.did)", choice.options, model: model) ?? "nothing"
            check(got == choice.want, start, "after \(choice.did) · \(choice.goal) → \(got)\(got == choice.want ? "" : " · wanted \(choice.want)")")
        }
        times.sort()
        print("\(set): \(passed)/\(total) · median \(String(format: "%.2f", times[times.count / 2]))s · max \(String(format: "%.2f", times.last!))s")
        if Double(passed) / Double(total) < floor { exit(1) }
    }
}
