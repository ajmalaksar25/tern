import AVFoundation
import Foundation

final class SpeechModel {
    let handle: OpaquePointer
    init(root: URL = Bundle.main.resourceURL!) throws {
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
    private let file: OpaquePointer
    private var result = ""
    // Only short utterances need a second chance. The recognizer itself
    // keeps one second of leading context and compresses longer pauses.
    private var shortAudio: [Float]? = []
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

    init(model: SpeechModel, beam: UInt32 = 1) throws {
        self.model = model
        var error = [CChar](repeating: 0, count: 512)
        guard let f = tinyasr_file_new(model.handle, "en", beam, &error, 512) else {
            throw Problem(String(cString: error))
        }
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
        let converter = try Resampler(f.processingFormat)
        let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8192)!
        while f.framePosition < f.length {
            try f.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try speech.feed(converter.convert(buffer))
        }
        return try speech.finish()
    }
}

final class Resampler {
    let c: AVAudioConverter
    init(_ format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: format, to: Speech.format) else { throw Problem("Cannot convert audio") }
        c = converter
    }

    func convert(_ b: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(ceil(Double(b.frameLength) * 16000 / b.format.sampleRate)) + 64
        let out = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: frames)!
        var fed = false
        var error: NSError?
        c.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return b
        }
        if let error { throw error }
        return out
    }
}

// TinyASR owns endpoint detection. A commit can also be a prefix of a
// longer sentence, so wait for an empty open region before emitting a turn.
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
    private let partial: (String) -> Void
    private let turn: ((String) -> Void)?
    private var committed = ""
    private var draft = ""
    private var shortAudio: [Float]? = []
    private var emitted = false

    init(model: SpeechModel, accurate: Bool, partial: @escaping (String) -> Void,
         turn: ((String) -> Void)?) throws {
        self.model = model
        self.partial = partial
        self.turn = turn
        beam = accurate ? 4 : 1
        decoder = try Self.session(model, beam)
        // Give the first word the same onset context as speech after a pause.
        // Feed one silent chunk immediately, without delaying the microphone.
        if turn != nil {
            let lead = [Float](repeating: 0, count: 5120)
            try consume(tinyasr_session_push(decoder, lead, lead.count), final: false)
        }
    }

    private static func session(_ model: SpeechModel, _ beam: UInt32) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 512)
        guard let session = tinyasr_session_new(model.handle, "en", nil, beam, 1, &error, 512) else {
            throw Problem(String(cString: error))
        }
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
            case "partial":
                draft = ""
                for word in (event.open ?? []) + (event.tail ?? []) { word.append(to: &draft) }
            default: break
            }
        }
        if let turn, !committed.isEmpty && (draft.isEmpty || final) {
            turn(committed)
            emptySamples = 0
            preRoll.removeAll(keepingCapacity: true)
            heardPause = false
            emitted = true
            committed = ""
        } else if !final && (!draft.isEmpty || !committed.isEmpty) {
            partial([committed, draft].filter { !$0.isEmpty }.joined(separator: " "))
        }
    }

    private func restart() throws {
        let next = try Self.session(model, beam)
        tinyasr_session_free(decoder)
        decoder = next
        draft = ""
        heardPause = false
        quietSamples = 0
        emptySamples = 0
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws -> Double {
        let pcm = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        guard !pcm.isEmpty else { return 0 }
        if let n = shortAudio?.count {
            if n + pcm.count <= 16000 { shortAudio?.append(contentsOf: pcm) }
            else { shortAudio = nil }
        }
        let rms = sqrt(Double(pcm.reduce(Float.zero) { $0 + $1 * $1 }) / Double(pcm.count))
        // TinyASR keeps audio since the last commit. Park the encoder
        // during sustained silence and keep two streaming chunks of onset.
        if turn != nil && committed.isEmpty && draft.isEmpty {
            if (skipping || quietSamples >= 48000) && rms < 0.001 {
                skipping = true
                preRoll.append(contentsOf: pcm)
                if preRoll.count > 10240 { preRoll.removeFirst(preRoll.count - 10240) }
                return 0
            }
            if skipping || emptySamples >= 160000 {
                try restart()
                if !preRoll.isEmpty {
                    try consume(tinyasr_session_push(decoder, preRoll, preRoll.count), final: false)
                    preRoll.removeAll(keepingCapacity: true)
                }
                skipping = false
            }
            // In steady background noise the VAD may never emit a word.
            // Preserve the onset across the decoder refresh in that case too.
            emptySamples += pcm.count
            if emptySamples > 149760 { preRoll.append(contentsOf: pcm) }
        }
        try consume(tinyasr_session_push(decoder, pcm.baseAddress, pcm.count), final: false)
        if !draft.isEmpty || !committed.isEmpty {
            emptySamples = 0
            preRoll.removeAll(keepingCapacity: true)
        }
        // TinyASR can hold an uncertain sentence for three seconds. In
        // hands-free mode use its normal 1.6 s silence boundary when the
        // end-of-turn head heard a pause and audio stays below -50 dBFS.
        if turn != nil {
            if rms < 0.00316 { quietSamples += pcm.count }
            else { quietSamples = 0; heardPause = false }
            if heardPause && quietSamples >= 25600 && !draft.isEmpty {
                try consume(tinyasr_session_finish(decoder), final: true)
                try restart()
            }
        }
        return min(1, sqrt(rms * 6))
    }

    func finish() throws -> String {
        try consume(tinyasr_session_finish(decoder), final: true)
        if !emitted && committed.isEmpty, let samples = shortAudio, !samples.isEmpty {
            let fallback = try Speech(model: model, beam: beam)
            let buffer = AVAudioPCMBuffer(pcmFormat: Speech.format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: samples, count: samples.count)
            try fallback.feed(buffer)
            committed = try fallback.finish()
            turn?(committed)
        }
        guard emitted || !committed.isEmpty else { throw Problem("No speech detected") }
        return committed
    }
}

final class Microphone {
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "speech", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var speech: LiveSpeech?
    private var accepting = true

    init(accurate: Bool, level: @escaping (Double) -> Void, partial: @escaping (String) -> Void,
         turn: ((String) -> Void)?, failure: @escaping (Error) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem("No microphone available") }
        let resampler = try Resampler(format)
        queue.async {
            do {
                self.speech = try LiveSpeech(model: SpeechModel(), accurate: accurate, partial: partial, turn: turn)
            } catch { self.accepting = false; failure(error) }
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] b, _ in
            guard let self else { return }
            let converted = Result { try resampler.convert(b) }
            self.queue.async {
                guard self.accepting, let speech = self.speech else { return }
                do { level(try speech.feed(converted.get())) }
                catch { self.accepting = false; failure(error) }
            }
        }
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
    }

    func stop(cancel: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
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
