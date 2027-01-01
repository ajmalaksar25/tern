// Full-duplex checks on synthetic audio. No microphone, no sound: speech comes
// from files and Voice renders offline.
import AVFoundation
import Foundation

struct Problem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func read(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let all = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: all)
    let out = try Resampler(file.processingFormat, to: Speech.format).convert(all)
    return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
}

// Tern's own voice, synthesized to samples.
func synthesize(_ text: String, _ path: String) throws {
    let synthesizer = AVSpeechSynthesizer()
    var file: AVAudioFile?, done = false
    synthesizer.write(AVSpeechUtterance(string: text)) { buffer in
        guard let b = buffer as? AVAudioPCMBuffer, b.frameLength > 1 else { done = true; return }
        if file == nil { file = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: b.format.settings,
                                                 commonFormat: b.format.commonFormat, interleaved: b.format.isInterleaved) }
        try? file?.write(from: b)
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

struct Job: Decodable {
    var user: String?, echo: String?, said: String?
    var userAt: Double?, echoAt: Double?, gain: Double?
    var bargeStops: Bool?
}

func send(_ value: Any) throws {
    var line = try JSONSerialization.data(withJSONObject: value)
    line.append(10)
    FileHandle.standardOutput.write(line)
}

// Feeds one mix through live recognition. Times are seconds of audio.
func live(_ job: Job, _ model: SpeechModel, _ turnModel: AnyObject?) throws {
    let user = try job.user.map(read) ?? [], echo = try job.echo.map(read) ?? []
    let userAt = Int((job.userAt ?? 0) * 16000), echoAt = Int((job.echoAt ?? 0) * 16000)
    var cursor = 0, stopped = echoAt + echo.count, events: [[String: Any]] = []
    var random = SystemRandomNumberGenerator()
    let note = { (kind: String, text: String) in
        // The first words that are not Tern's own cut its speech off.
        if job.bargeStops != false && cursor < stopped && job.echo != nil { stopped = cursor }
        events.append(["t": Double(cursor) / 16000, "kind": kind, "text": text])
    }
#if BEFORE
    let session = try LiveSpeech(model: model, accurate: false, partial: { note("partial", $0) }, turn: { note("turn", $0) })
#else
    let session = try LiveSpeech(model: model, accurate: false, endpoint: turnModel as? SmartTurn,
        own: { job.said != nil && cursor >= echoAt && cursor <= stopped + 16000 ? job.said : nil },
        partial: { note("partial", $0) }, turn: { note("turn", $0) })
#endif
    let end = max(userAt + user.count, echoAt + echo.count) + 64000
    let buffer = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: 1280)!
    buffer.frameLength = 1280
    while cursor < end {
        let out = buffer.floatChannelData![0]
        for i in 0..<1280 {
            let at = cursor + i
            // Faint room noise, about -70 dBFS.
            var x = Float.random(in: -0.0005...0.0005, using: &random)
            if at >= userAt && at - userAt < user.count { x += user[at - userAt] }
            if at >= echoAt && at - echoAt < echo.count && at < stopped { x += Float(job.gain ?? 1) * echo[at - echoAt] }
            out[i] = x
        }
        cursor += 1280
        _ = try autoreleasepool { try session.feed(buffer) }
    }
    try send(["events": events, "stopped": Double(stopped) / 16000])
}

#if !BEFORE
// Voice through an engine that renders into memory, never to a device.
func voice() throws {
    let engine = AVAudioEngine()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4800)
    Voice.shared.attach(engine)
    try engine.start()
    let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
    // Renders one tenth of a second and returns its loudness.
    func render() throws -> Float {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        _ = try engine.renderOffline(4800, to: out)
        let samples = UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
        return sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(max(1, samples.count)))
    }
    func play() throws -> Int {
        Voice.shared.say("Do you want me to open Safari or Google Chrome for that?")
        precondition(Voice.shared.speaking && Voice.shared.recent() != nil)
        var loud = 0
        for _ in 0..<200 where loud < 10 { if try render() > 0.01 { loud += 1 } }
        return loud
    }
    var loud = try play()
    precondition(loud == 10, "Voice is silent in the engine")
    let start = CFAbsoluteTimeGetCurrent()
    Voice.shared.stop()
    let stop = (CFAbsoluteTimeGetCurrent() - start) * 1000
    precondition(!Voice.shared.speaking && Voice.shared.recent() != nil)
    _ = try render()
    let after = try render()
    precondition(after < 0.001, "Voice kept playing: \(after)")
    Thread.sleep(forTimeInterval: 1.1)
    precondition(Voice.shared.recent() == nil, "Echo window stayed open")
    // It speaks again after a stop, and finishes by itself.
    loud = try play()
    precondition(loud == 10)
    var blocks = 10
    while Voice.shared.speaking && blocks < 400 { _ = try render(); blocks += 1 }
    precondition(!Voice.shared.speaking, "Speech never finished")
    Voice.shared.detach()
    engine.stop()
    try send(["stopMilliseconds": stop, "seconds": Double(blocks) / 10])
}
#endif

func footprint() -> Double {
    var info = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return Double(info.ri_phys_footprint) / 1_048_576
}

@main struct Duplex {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let mode = args.first ?? ""
        if mode == "synth" { try synthesize(args[1], args[2]); return }
        let root = URL(fileURLWithPath: "models")
#if BEFORE
        let turnModel: AnyObject? = nil
#else
        if mode == "voice" { try voice(); return }
        if mode == "memory" {
            let speech = try SpeechModel(root: root)
            var line = ["asr": footprint()]
            var turn: SmartTurn? = try SmartTurn(root: root)
            _ = try turn!.probability([Float](repeating: 0, count: 16000))
            line["live"] = footprint()
            turn = nil
            Thread.sleep(forTimeInterval: 1)
            line["released"] = footprint()
            try send(line)
            _ = speech
            return
        }
        if mode == "speech" {
            // How likely each 32 ms of a file is speech, and what that costs.
            let detector = try SpeechDetector(root: root), audio = try read(args[1]), start = CFAbsoluteTimeGetCurrent()
            let p = stride(from: 0, through: audio.count - 512, by: 512).map { Double(detector.probability(Array(audio[$0..<$0 + 512]))) }
            try send(["p": p, "ms": (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(max(1, p.count))])
            return
        }
        let loading = CFAbsoluteTimeGetCurrent()
        let turn = args.contains("--no-turn") ? nil : try SmartTurn(root: root)
        let loaded = (CFAbsoluteTimeGetCurrent() - loading) * 1000
        if mode == "probability" {
            while let path = readLine() {
                var audio = try read(path)
                if audio.isEmpty { audio = [0] }
                let start = CFAbsoluteTimeGetCurrent()
                let p = try turn!.probability(audio)
                try send(["p": p, "ms": (CFAbsoluteTimeGetCurrent() - start) * 1000, "load": loaded])
            }
            return
        }
        let turnModel: AnyObject? = turn
#endif
        let model = try SpeechModel(root: root)
        while let line = readLine() {
            try autoreleasepool {
                try live(JSONDecoder().decode(Job.self, from: Data(line.utf8)), model, turnModel)
            }
        }
    }
}
