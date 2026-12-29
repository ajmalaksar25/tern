import AVFoundation
import Foundation

// One decoder per utterance. Push float samples directly from Core Audio,
// never a compressed file or a second copy of the whole recording.
final class Speech {
    private let model: OpaquePointer
    private let file: OpaquePointer
    private var result = ""
    private struct Word: Decodable { var text: String; var join: Bool? }
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

    init() throws {
        let root = Bundle.main.resourceURL!
        var error = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file(root.appendingPathComponent("en.tzf").path,
                                        root.appendingPathComponent("vad.onnx").path, &error, 512) else {
            throw Problem(String(cString: error))
        }
        tinyasr_set_threads(m, 1)
        guard let f = tinyasr_file_new(m, "en", 1, &error, 512) else {
            tinyasr_free(m)
            throw Problem(String(cString: error))
        }
        model = m
        file = f
    }

    deinit { tinyasr_file_free(file); tinyasr_free(model) }

    private func drain() throws {
        while let p = tinyasr_file_next(file) {
            let words = try JSONDecoder().decode([Word].self, from: Data(bytes: p, count: strlen(p)))
            for w in words {
                if !result.isEmpty && w.join != true { result += " " }
                result += w.text
            }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) throws {
        tinyasr_file_push(file, buffer.floatChannelData![0], Int(buffer.frameLength))
        try drain()
    }

    func finish() throws -> String {
        tinyasr_file_finish(file)
        try drain()
        guard !result.isEmpty else { throw Problem("No speech detected") }
        return result
    }

    static func transcribe(_ path: String) throws -> String {
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let speech = try Speech()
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

private final class Resampler {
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

final class Microphone {
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "speech", qos: .userInitiated)
    private var failure: Error?
    private var accepting = true
    private let speech: Speech

    init() throws {
        speech = try Speech()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem("No microphone available") }
        let resampler = try Resampler(format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] b, _ in
            guard let self else { return }
            // Conversion completes before the tap buffer can be recycled.
            let converted = Result { try resampler.convert(b) }
            self.queue.async {
                guard self.accepting, self.failure == nil else { return }
                do { try self.speech.feed(converted.get()) } catch { self.failure = error }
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
                if let error = self.failure { throw error }
                return try self.speech.finish()
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
