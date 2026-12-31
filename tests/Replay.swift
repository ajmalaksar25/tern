import AVFoundation
import Foundation

// This executable links speech recognition and optional local corrections. No desktop, history or planner.
struct Problem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

@main struct Replay {
    static func main() throws {
        let model = try SpeechModel(root: URL(fileURLWithPath: "models"))
        let accurate = CommandLine.arguments.contains("--accurate")
        let continuous = CommandLine.arguments.contains("--continuous")
        let vocabulary = CommandLine.arguments.contains("--dictionary") ?
            Vocabulary(Vocabulary.load(UserDefaults(suiteName: "local.slipstream.agent")!)) : nil
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
        let input = FileHandle.standardInput
        while let header = try input.read(upToCount: 4), header.count == 4 {
            try autoreleasepool {
                var bytes = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                var turns: [String] = [], drafts = 0, levels = 0
                let converter = try Resampler(format, to: Speech.format)
                let start = CFAbsoluteTimeGetCurrent()
                let emit: ((String) -> Void)? = continuous ? { turns.append($0) } : nil
                let session = try LiveSpeech(model: model, accurate: accurate, partial: { _ in drafts += 1 }, turn: emit)
                let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1280)!
                while bytes > 0 {
                    try autoreleasepool {
                        let n = min(bytes, Int(audio.frameCapacity) * 2)
                        let data = input.readData(ofLength: n)
                        guard data.count == n && n % 2 == 0 else { throw Problem("Bad PCM") }
                        audio.frameLength = AVAudioFrameCount(n / 2)
                        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: audio.int16ChannelData![0], count: n))
                        if try session.feed(converter.convert(audio)) > 0 { levels += 1 }
                        bytes -= n
                    }
                }
                let emitted = turns.count
                do {
                    let text = try session.finish()
                    if !continuous { turns = [text] }
                } catch let error as Problem where error.message == "No speech detected" {}
                var result: [String: Any] = ["turns": turns, "emitted": emitted, "partials": drafts, "levels": levels,
                                             "elapsed": CFAbsoluteTimeGetCurrent() - start]
                if let vocabulary {
                    let start = CFAbsoluteTimeGetCurrent()
                    result["corrected"] = turns.map(vocabulary.apply)
                    result["correction_time"] = CFAbsoluteTimeGetCurrent() - start
                }
                var line = try JSONSerialization.data(withJSONObject: result)
                line.append(10)
                FileHandle.standardOutput.write(line)
            }
        }
    }
}
