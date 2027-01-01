import AVFoundation
import Foundation

final class SpeechModel {
    let handle: OpaquePointer, root: URL
    init(root: URL = Bundle.main.resourceURL!) throws {
        self.root = root
        var error = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file(root.appendingPathComponent("en.tzf").path,
                                        root.appendingPathComponent("vad.onnx").path, &error, 512) else {
            throw Problem(String(cString: error))
        }
        tinyasr_set_threads(m, 1)
        handle = m
    }
    deinit { tinyasr_free(handle) }
}

private struct Word: Decodable {
    let text: String
    let join: Bool?
    func append(to output: inout String) {
        if !output.isEmpty && join != true { output += " " }
        output += text
    }
}

final class Speech {
    private let model: SpeechModel
    private let names: String
    private let file: OpaquePointer
    private var result = ""
    // Only short utterances need a second chance. The recognizer itself
    // keeps one second of leading context and compresses longer pauses.
    private var shortAudio: [Float]? = []
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

    // names: what the speaker is likely to name. The recognizer leans towards them.
    init(model: SpeechModel, beam: UInt32 = 1, names: String = "") throws {
        self.model = model
        self.names = names
        var error = [CChar](repeating: 0, count: 512)
        guard let f = tinyasr_file_new(model.handle, "en", beam, &error, 512) else {
            throw Problem(String(cString: error))
        }
        tinyasr_file_set_context(f, names, nil, nil, 0)
        file = f
    }

    deinit { tinyasr_file_free(file) }

    private func drain(_ decoder: OpaquePointer) throws {
        while let p = tinyasr_file_next(decoder) {
            let words = try JSONDecoder().decode([Word].self, from: Data(bytes: p, count: strlen(p)))
            for w in words { w.append(to: &result) }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws {
        tinyasr_file_push(file, buffer.floatChannelData![0], Int(buffer.frameLength))
        if let count = shortAudio?.count {
            if count + Int(buffer.frameLength) <= 16000 {
                shortAudio?.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            } else { shortAudio = nil }
        }
        try drain(file)
    }

    func finish() throws -> String {
        tinyasr_file_finish(file)
        try drain(file)
        if result.isEmpty, let samples = shortAudio, !samples.isEmpty {
            // Silero and the encoder can miss a word at the very start
            // of a recording. Re-align with silence without sleeping.
            for beam: UInt32 in [1, 4] {
                guard let alt = tinyasr_file_new(model.handle, "en", beam, nil, 0) else { break }
                defer { tinyasr_file_free(alt) }
                tinyasr_file_set_context(alt, names, nil, nil, 0)
                let lead = [Float](repeating: 0, count: beam == 1 ? 3648 : 6400)
                tinyasr_file_push(alt, lead, lead.count)
                tinyasr_file_push(alt, samples, samples.count)
                tinyasr_file_finish(alt)
                try drain(alt)
                if !result.isEmpty { break }
            }
        }
        guard !result.isEmpty else { throw Problem("No speech detected") }
        return result
    }

    static func transcribe(_ path: String) throws -> String {
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let speech = try Speech(model: SpeechModel())
        let converter = try Resampler(f.processingFormat, to: format)
        let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8192)!
        while f.framePosition < f.length {
            try f.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try speech.feed(converter.convert(buffer))
        }
        return try speech.finish()
    }
}

// TinyASR owns endpoint detection. A commit can also be a prefix of a
// longer sentence, so wait for an empty open region before emitting a turn.
// Hands-free, Smart Turn decides at each short pause whether the turn is over.
final class LiveSpeech {
    private struct Event: Decodable {
        let type: String
        let words, open, tail: [Word]?
    }
    private let model: SpeechModel
    private var decoder: OpaquePointer
    private var quietSamples = 0
    private var heardPause = false
    private var emptySamples = 0
    private var preRoll: [Float] = []
    private var skipping = false
    private let beam: UInt32
    private let names: String
    private let partial: (String) -> Void
    private let turn: ((String) -> Void)?
    private var committed = ""
    private var draft = ""
    private var shortAudio: [Float]? = []
    private var emitted = false
    private let endpoint: SmartTurn?
    private let detector: SpeechDetector?
    private var unheard: [Float] = [] // less than the detector's next 32 ms
    private var away = false          // nobody near has spoken for 200 ms
    private var onset: [Float] = []   // the last 160 ms of that, as a word can start softly
    private let own: () -> String?
    private var voice: [Float] = [] // the last 8 s of the open turn
    private var loud = 0            // samples of speech in it
    private var asked = false       // once per pause
    private var holding = false     // the pause was mid-sentence
    private var unchanged = 0       // samples since the last new word
    private var heard: String?      // what Tern was saying while this turn arrived
    private static let pause = 3200, patience = 25600

    // More is coming after "and", and after letters: "K E L", "D R A dot".
    private static func unfinished(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.suffix(2)
        return ["a", "an", "and", "but", "my", "of", "or", "the", "then", "to", "with", "your"].contains(words.last ?? "")
            || words.count == 2 && words.allSatisfy { $0.count == 1 || $0 == "dot" }
    }

    // own: what Tern is saying or just said, so it never obeys itself.
    init(model: SpeechModel, accurate: Bool, names: String = "", endpoint: SmartTurn? = nil, own: @escaping () -> String? = { nil },
         partial: @escaping (String) -> Void, turn: ((String) -> Void)?) throws {
        self.model = model
        self.names = names
        self.endpoint = turn == nil ? nil : endpoint
        detector = turn == nil ? nil : try SpeechDetector(root: model.root)
        self.own = turn == nil ? { nil } : own // hold-to-talk is as before
        self.partial = partial
        self.turn = turn
        beam = accurate ? 4 : 1
        decoder = try Self.session(model, beam, names)
        // Give the first word the same onset context as speech after a pause.
        // Feed one silent chunk immediately, without delaying the microphone.
        if turn != nil { try silence(5120) }
    }

    private func silence(_ count: Int) throws {
        let zeros = [Float](repeating: 0, count: count)
        try consume(tinyasr_session_push(decoder, zeros, count), final: false)
    }

    private static func session(_ model: SpeechModel, _ beam: UInt32, _ names: String) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 512)
        guard let session = tinyasr_session_new(model.handle, "en", nil, beam, 1, &error, 512) else {
            throw Problem(String(cString: error))
        }
        tinyasr_session_set_context(session, names, nil, nil, 0)
        return session
    }
    deinit { tinyasr_session_free(decoder) }

    private func consume(_ p: UnsafePointer<CChar>?, final: Bool) throws {
        guard let p else { throw Problem("Speech decoding failed") }
        if p[1] == 93 && !final { return } // empty event array
        let events = try JSONDecoder().decode([Event].self, from: Data(bytes: p, count: strlen(p)))
        for event in events {
            switch event.type {
            case "eou": heardPause = true
            case "commit":
                for word in event.words ?? [] { word.append(to: &committed) }
                draft = ""
                unchanged = 0
            case "partial":
                let before = draft
                draft = ""
                for word in (event.open ?? []) + (event.tail ?? []) { word.append(to: &draft) }
                if draft != before { unchanged = 0 }
            default: break
            }
        }
        // A commit inside a short pause waits for Smart Turn's answer.
        let waiting = holding || (endpoint != nil && quietSamples > 0 && !asked)
        if let turn, !committed.isEmpty && (final || (draft.isEmpty && !waiting)) {
            if !isEcho(committed) {
                turn(committed)
                emitted = true
            }
            emptySamples = 0
            preRoll.removeAll(keepingCapacity: true)
            heardPause = false
            committed = ""
            endTurn()
        } else if !final && (!draft.isEmpty || !committed.isEmpty) {
            let text = [committed, draft].filter { !$0.isEmpty }.joined(separator: " ")
            if !isEcho(text) { partial(text) }
        }
    }

    private func isEcho(_ text: String) -> Bool {
        heard = own() ?? heard
        return heard.map { Voice.repeats(text, of: $0) } ?? false
    }

    private func endTurn() {
        voice.removeAll(keepingCapacity: true)
        holding = false
        heard = nil
        loud = 0
    }

    private func restart() throws {
        let next = try Self.session(model, beam, names)
        tinyasr_session_free(decoder)
        decoder = next
        draft = ""
        endTurn()
        heardPause = false
        quietSamples = 0
        emptySamples = 0
    }

    // What the recognizer gets to hear. Between the speaker's words that is silence,
    // so that a voice across the room adds none of its own. Hold-to-talk passes everything.
    private func near(_ pcm: UnsafeBufferPointer<Float>) -> [Float] {
        guard let detector else { return Array(pcm) }
        unheard.append(contentsOf: pcm)
        var sound: [Float] = []
        while unheard.count >= SpeechDetector.chunk {
            let chunk = Array(unheard.prefix(SpeechDetector.chunk))
            unheard.removeFirst(SpeechDetector.chunk)
            if detector.speaking(chunk) {
                sound += onset + chunk
                onset = []
                away = false
                quietSamples = 0
                loud += SpeechDetector.chunk
                asked = false
                // Noted at the sound, since words can surface after Tern stops.
                heard = own() ?? heard
                continue
            }
            quietSamples += SpeechDetector.chunk
            if !away { sound += chunk; away = quietSamples >= Self.pause; continue }
            onset += chunk
            if onset.count > 2560 {
                onset.removeFirst(SpeechDetector.chunk)
                sound += [Float](repeating: 0, count: SpeechDetector.chunk)
            }
        }
        return sound
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws -> Double {
        let raw = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        guard !raw.isEmpty else { return 0 }
        if let n = shortAudio?.count {
            if n + raw.count <= 16000 { shortAudio?.append(contentsOf: raw) }
            else { shortAudio = nil }
        }
        let rms = sqrt(Double(raw.reduce(Float.zero) { $0 + $1 * $1 }) / Double(raw.count))
        let pcm = near(raw)
        unchanged += pcm.count
        // TinyASR keeps audio since the last commit. Park the encoder while
        // nobody speaks and keep two streaming chunks of onset.
        if turn != nil && committed.isEmpty && draft.isEmpty {
            if (skipping || quietSamples >= 48000) && quietSamples > 0 {
                skipping = true
                preRoll.append(contentsOf: pcm)
                if preRoll.count > 10240 { preRoll.removeFirst(preRoll.count - 10240) }
                return 0
            }
            if skipping || emptySamples >= 160000 {
                let sound = loud
                try restart()
                loud = sound
                if !preRoll.isEmpty {
                    voice = preRoll
                    try consume(tinyasr_session_push(decoder, preRoll, preRoll.count), final: false)
                    preRoll.removeAll(keepingCapacity: true)
                }
                skipping = false
            }
            // Talk in another room may never give a word.
            // Preserve the onset across the decoder refresh in that case too.
            emptySamples += pcm.count
            if emptySamples > 149760 { preRoll.append(contentsOf: pcm) }
        }
        if !pcm.isEmpty { try consume(tinyasr_session_push(decoder, pcm, pcm.count), final: false) }
        if !draft.isEmpty || !committed.isEmpty {
            emptySamples = 0
            preRoll.removeAll(keepingCapacity: true)
        }
        if turn != nil {
            if quietSamples == 0 { heardPause = false }
            let open = !draft.isEmpty || !committed.isEmpty
            var done = false
            voice.append(contentsOf: pcm)
            if voice.count > SmartTurn.samples { voice.removeFirst(voice.count - SmartTurn.samples) }
            // Keep only a second of silence ahead of the first word.
            if !open && loud == 0 && voice.count > 16000 { voice.removeFirst(voice.count - 16000) }
            if let endpoint {
                if open && !asked && quietSamples >= Self.pause {
                    asked = true
                    done = try endpoint.probability(voice) > 0.5
                    holding = true
                    if done {
                        // Finishing this early can drop the last word, so let
                        // the recognizer hear more of the pause ahead of time.
                        try silence(5120)
                        // Its own end-of-turn head marks an open sentence.
                        let said = [committed, draft].filter { !$0.isEmpty }.joined(separator: " ")
                        done = !said.hasSuffix("...") && !Self.unfinished(said)
                        holding = !done
                    }
                }
            }
            // TinyASR can hold an uncertain sentence for three seconds. Use its
            // normal 1.6 s silence boundary instead, also when Smart Turn waits.
            // Without new words for 3 s, even a noisy room cannot hold a turn.
            if open && (done || (quietSamples >= Self.patience && (heardPause || holding)) || (holding && unchanged >= 48000)) {
                try consume(tinyasr_session_finish(decoder), final: true)
                try secondChance() // finishing can yield nothing for a short word
                try restart()
                try silence(5120)
            }
            // A lone word such as "Stop" can leave the live session with nothing.
            // Give a short sound the same second chance as hold-to-talk, at once
            // when Smart Turn hears a complete turn and after 0.8 s otherwise.
            if !open && loud > 0 && loud <= 16000 && quietSamples >= Self.pause,
               try quietSamples >= 12800 || (endpoint?.probability(voice) ?? 0) > 0.5 {
                if try secondChance() {
                    try restart()
                    try silence(5120)
                }
                loud = 0
            }
            if !open && quietSamples >= 48000 { heard = nil; loud = 0 }
        }
        return min(1, sqrt(rms * 6))
    }

    // Run a short sound through the whole-file recognizer. Emitting a turn
    // resets `loud`, so this only ever follows a turn that produced nothing.
    @discardableResult private func secondChance() throws -> Bool {
        // Its retries apply to a second or less, so leave the pause out.
        guard loud > 0 && loud <= 16000,
              let text = try? transcribe(Array(voice.dropLast(max(0, quietSamples - onset.count - Self.pause)))),
              !isEcho(text) else { return false }
        partial(text)
        turn?(text)
        emitted = true
        return true
    }

    private func transcribe(_ samples: [Float]) throws -> String {
        let whole = try Speech(model: model, beam: beam, names: names)
        let buffer = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        try whole.feed(buffer)
        return try whole.finish()
    }

    func finish() throws -> String {
        try consume(tinyasr_session_finish(decoder), final: true)
        if !emitted && committed.isEmpty, let samples = shortAudio, !samples.isEmpty {
            committed = try transcribe(samples)
            if isEcho(committed) { committed = "" } else { turn?(committed) }
        }
        guard emitted || !committed.isEmpty else { throw Problem("No speech detected") }
        return committed
    }
}

// A session kept on this Mac so that it can be played back to Tern later. Only Labs turns this on.
final class Recording {
    private let audio: AVAudioFile, notes: FileHandle
    private let queue = DispatchQueue(label: "recording", qos: .utility)
    private var frames = 0, quiet = 0

    init(in folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                    timeZone: .current, calendar: .current))
        let file = folder.appendingPathComponent(name)
        // CAF can still be read if Tern ends before the file is closed.
        audio = try AVAudioFile(forWriting: file.appendingPathExtension("caf"), settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        let log = file.appendingPathExtension("jsonl")
        guard fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Problem("Couldn’t save a recording.") }
        notes = try FileHandle(forWritingTo: log)
    }

    // A silence is cut to four seconds, longer than any pause that matters to Tern.
    func add(_ buffer: AVAudioPCMBuffer) {
        queue.async { [self] in
            let pcm = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            quiet = pcm.contains { abs($0) > 0.003 } ? 0 : quiet + pcm.count
            guard quiet <= 64000 else { return }
            try? audio.write(from: buffer)
            frames += pcm.count
        }
    }

    func note(_ what: String, _ text: String) {
        queue.async { [self] in
            guard let line = try? JSONEncoder().encode(["at": String(format: "%.1f", Double(frames) / 16000), what: text]) else { return }
            try? notes.write(contentsOf: line + Data("\n".utf8))
        }
    }
}

final class Microphone {
    // Tests play a file here in place of the real microphone. Returns how to stop it.
    static var source: ((@escaping (Result<AVAudioPCMBuffer, Error>) -> Void) -> () -> Void)?
    private var halt: (() -> Void)?
    private var engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "speech", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var speech: LiveSpeech?
    private var accepting = true

    init(accurate: Bool, names: @escaping () -> String = { "" }, recording: Recording? = nil, level: @escaping (Double) -> Void, partial: @escaping (String) -> Void,
         turn: ((String) -> Void)?, failure: @escaping (Error) -> Void) throws {
        let live = turn != nil
        queue.async {
            // The user talking over Tern stops it, before the words go on.
            let cut: (String, (String) -> Void) -> Void = { text, deliver in
                if live { Voice.shared.stop() }
                deliver(text)
            }
            do {
                // The turn model lives only as long as this live session.
                self.speech = try LiveSpeech(model: SpeechModel(), accurate: accurate, names: names(),
                    endpoint: live ? try? SmartTurn() : nil, own: { Voice.shared.recent() },
                    partial: { cut($0, partial) },
                    turn: turn.map { deliver in { cut($0, deliver) } })
            } catch { self.accepting = false; failure(error) }
        }
        let receive: (Result<AVAudioPCMBuffer, Error>) -> Void = { [weak self] converted in
            self?.queue.async {
                guard let self, self.accepting, let speech = self.speech else { return }
                do {
                    let buffer = try converted.get()
                    recording?.add(buffer)
                    level(try speech.feed(buffer))
                }
                catch { self.accepting = false; failure(error) }
            }
        }
        if let source = Self.source { halt = source(receive); return }
        // Echo cancellation can refuse some devices; listening must not.
        if live {
            do { try start(cancelling: true, live: true, receive); return }
            catch {
                Voice.shared.detach()
                engine.inputNode.removeTap(onBus: 0)
                engine = AVAudioEngine()
            }
        }
        try start(cancelling: false, live: live, receive)
    }

    private func start(cancelling: Bool, live: Bool, _ receive: @escaping (Result<AVAudioPCMBuffer, Error>) -> Void) throws {
        let input = engine.inputNode
        if cancelling {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem("No microphone available") }
        // Voice processing can deliver many channels; the first is the cleaned voice.
        let mono = cancelling ? AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) : nil
        let resampler = try Resampler(mono ?? format, to: Speech.format)
        if live { Voice.shared.attach(engine) }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { b, _ in
            receive(Result { try resampler.convert(mono.map { Self.first(b, $0) } ?? b) })
        }
        do { try engine.start() } catch {
            Voice.shared.detach()
            input.removeTap(onBus: 0)
            throw error
        }
    }

    static func first(_ buffer: AVAudioPCMBuffer, _ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength)!
        out.frameLength = buffer.frameLength
        let source = buffer.floatChannelData![0], step = buffer.stride
        for i in 0..<Int(buffer.frameLength) { out.floatChannelData![0][i] = source[i * step] }
        return out
    }

    func stop(cancel: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        Voice.shared.detach()
        if let halt { halt() }
        else {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        queue.async {
            self.accepting = false
            if cancel { return }
            let result = Result { () -> String in
                guard let speech = self.speech else { throw Problem("Speech model unavailable") }
                return try speech.finish()
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
