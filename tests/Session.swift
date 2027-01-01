// Compiled with App.swift by session.sh.
@main struct SessionChecks {
    static let suite: String = {
        let name = "local.tern.session-test"
        UserDefaults.standard.removePersistentDomain(forName: name)
        return name
    }()
    @MainActor static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        // A background process gets slow timers otherwise, and the sound would drag.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing a session")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await MenuController.session(Array(CommandLine.arguments.dropFirst())) }
            catch { print(error.localizedDescription); exit(1) }
            UserDefaults.standard.removePersistentDomain(forName: suite)
            exit(0)
        }
        NSApp.run()
    }
}

// Sound in place of a microphone, at the speed it was spoken.
final class Tape {
    private(set) var samples = [Float]()
    private(set) var played = 0
    private var timer: DispatchSourceTimer?

    func add(_ file: URL) throws {
        let audio = try AVAudioFile(forReading: file)
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
        try audio.read(into: buffer)
        let sound = try Resampler(audio.processingFormat, to: Speech.format).convert(buffer)
        samples += UnsafeBufferPointer(start: sound.floatChannelData![0], count: Int(sound.frameLength))
    }

    func rest(_ seconds: Double) { samples += (0..<Int(seconds * 16000)).map { _ in Float.random(in: -0.0002...0.0002) } }
    var over: Bool { played >= samples.count }

    func play(_ receive: @escaping (Result<AVAudioPCMBuffer, Error>) -> Void) -> () -> Void {
        let next = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tape", qos: .userInteractive)), size = 1280
        next.schedule(deadline: .now(), repeating: .milliseconds(80), leeway: .milliseconds(2))
        next.setEventHandler { [self] in
            let buffer = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(size))!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<size { buffer.floatChannelData![0][i] = played + i < samples.count ? samples[played + i] : 0 }
            played += size
            receive(.success(buffer))
        }
        next.resume()
        timer = next
        return { next.cancel() }
    }
}

extension MenuController {
    static func session(_ files: [String]) async throws {
        let defaults = UserDefaults(suiteName: SessionChecks.suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tern-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        if let path = files.first {
            // The names the user taught Tern belong to the recording. They are read, never changed.
            let own = UserDefaults(suiteName: "local.slipstream.agent")
            for key in [Vocabulary.preference, AppNames.preference] { defaults.set(own?.dictionary(forKey: key), forKey: key) }
            let file = URL(fileURLWithPath: path), tape = Tape()
            try tape.add(file)
            tape.rest(4)
            let now = try await play(tape, folder)
            func show(_ title: String, _ rows: [[String: String]]) {
                print("\n\(title)")
                for row in rows {
                    let (what, text) = row.first { $0.key != "at" } ?? ("", "")
                    print("  \(row["at"] ?? "")s \(what) · " + text.split(separator: "\n").joined(separator: " | "))
                }
            }
            show("Then", try notes(file.deletingPathExtension().appendingPathExtension("jsonl")))
            show("Now, as a preview", now)
            return
        }

        let cases = try String(contentsOfFile: "tests/sessions/hands-free.tsv", encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }.map { $0.components(separatedBy: "\t") }
        defaults.set(["zorvaj": "zorvaj.in"], forKey: Vocabulary.preference)
        let tape = Tape()
        var starts = [Double]()
        func clip(_ index: Int) -> URL { folder.appendingPathComponent("\(index).aiff") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, line) in cases.enumerated() {
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", ProcessInfo.processInfo.environment["VOICE"] ?? "Samantha", "-o", clip(index).path, line[1].isEmpty ? line[0] : line[1]]
                group.addTask {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                        say.terminationHandler = { _ in done.resume() }
                        do { try say.run() } catch { done.resume(throwing: error) }
                    }
                }
            }
            try await group.waitForAll()
        }
        for index in cases.indices {
            starts.append(Double(tape.samples.count) / 16000)
            try tape.add(clip(index))
            tape.rest(2.5)
        }
        tape.rest(1)
        let rows = try await play(tape, folder)
        var right = 0
        for (index, line) in cases.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] + 0.3 : .infinity
            let mine = rows.filter { let at = Double($0["at"] ?? "") ?? 0; return at > starts[index] + 0.3 && at <= end }
            let did = mine.compactMap { $0["did"] ?? $0["failed"] }.joined(separator: " | ")
            let ok = line[2].isEmpty ? did.isEmpty : line[2].components(separatedBy: " … ").allSatisfy(did.contains)
            right += ok ? 1 : 0
            print("\(ok ? "right" : "WRONG") · \(line[1].isEmpty ? line[0] : line[1])\n        heard \(mine.compactMap { $0["heard"] }) → \(did.split(separator: "\n").joined(separator: " | "))")
        }
        print("\(right) of \(cases.count) right")
        if right < cases.count { exit(1) }
    }

    private static func notes(_ file: URL) throws -> [[String: String]] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
    }

    // Plays the sound through the real live mode, and gives back what the recorder wrote.
    private static func play(_ tape: Tape, _ folder: URL) async throws -> [[String: String]] {
        let menu = MenuController()
        menu.liveMenu = NSMenuItem()
        menu.library.mode = .dryRun
        menu.library.records = true
        menu.recordings = folder
        Microphone.source = tape.play
        menu.startListening(continuous: true)
        let start = ContinuousClock.now
        defer { print("Played \(tape.samples.count / 16000) s of sound in \(Int((ContinuousClock.now - start) / .seconds(1))) s") }
        while !tape.over || menu.worker != nil || menu.checking != nil {
            guard menu.live else { throw Problem("Live mode ended early: \(menu.lastOutput)") }
            try await Task.sleep(for: .milliseconds(50))
        }
        menu.stop()
        try await Task.sleep(for: .milliseconds(200))
        let log = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "jsonl" }
        guard let log else { throw Problem("Nothing was recorded") }
        return try notes(log)
    }
}
