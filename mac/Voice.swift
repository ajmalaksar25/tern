import AVFoundation

// What Tern says aloud. In live mode the speech plays through the microphone's
// own engine, which gives Apple's echo canceller its reference.
final class Voice {
    static let shared = Voice()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSRecursiveLock()
    private var player: AVAudioPlayerNode?
    private var pending = 0 // utterances still synthesizing plus buffers still playing
    private var generation = 0
    private var said = ""
    private var quietSince = Date.distantPast

    var speaking: Bool { locked { pending > 0 || synthesizer.isSpeaking } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // Live mode attaches before its engine starts and detaches when it ends.
    func attach(_ engine: AVAudioEngine) {
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        locked { player = node }
    }

    func detach() {
        stop()
        locked { player = nil }
    }

    func say(_ text: String) {
        locked {
            said = pending > 0 ? said + " " + text : text
            let utterance = AVSpeechUtterance(string: text)
            // Without a live microphone there is nothing to cancel against.
            guard player?.engine?.isRunning == true else { synthesizer.speak(utterance); return }
            pending += 1
            let current = generation
            var resampler: Resampler?
            synthesizer.write(utterance) { [weak self] buffer in
                guard let self, let buffer = buffer as? AVAudioPCMBuffer else { return }
                self.locked {
                    guard current == self.generation, let player = self.player, player.engine?.isRunning == true else { return }
                    // The last callback is an empty marker, one frame long at most.
                    if buffer.frameLength <= 1 { self.played(current); return }
                    if resampler == nil { resampler = try? Resampler(buffer.format, to: self.format) }
                    guard let converted = try? resampler?.convert(buffer) else { return }
                    self.pending += 1
                    player.scheduleBuffer(converted, completionCallbackType: .dataRendered) { [weak self] _ in
                        // Stopping the player calls this too, from inside stop().
                        DispatchQueue.global().async { self?.played(current) }
                    }
                    if !player.isPlaying { player.play() }
                }
            }
        }
    }

    private func played(_ current: Int) {
        locked {
            guard current == generation, pending > 0 else { return }
            pending -= 1
            if pending == 0 { quietSince = Date() }
        }
    }

    // Safe from any thread, so the decoder queue can cut Tern off at once.
    func stop() {
        locked {
            if pending > 0 || synthesizer.isSpeaking { quietSince = Date() }
            generation += 1
            pending = 0
            player?.stop()
        }
        // Outside the lock: the synthesizer's callbacks take it.
        synthesizer.stopSpeaking(at: .immediate)
    }

    // What the microphone may still be hearing: speech now or in the last second.
    func recent() -> String? {
        locked {
            if pending > 0 || synthesizer.isSpeaking { return said }
            return Date().timeIntervalSince(quietSince) < 1 ? said : nil
        }
    }

    // True when the heard words are only a stretch of Tern's own sentence. The
    // recognizer may get one word in four wrong. A bare stop is always the user.
    static func repeats(_ heard: String, of said: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let h = words(heard), s = words(said)
        guard !h.isEmpty, !s.isEmpty,
              !["stop", "cancel", "stop listening", "end live mode"].contains(h.joined(separator: " ")) else { return false }
        // Edit distance against the closest stretch of the sentence.
        var row = [Int](repeating: 0, count: s.count + 1)
        for (i, word) in h.enumerated() {
            var next = [i + 1]
            for (j, own) in s.enumerated() {
                // A partial can end halfway through a word.
                let same = word == own || (i == h.count - 1 && word.count > 2 && own.hasPrefix(word))
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (same ? 0 : 1)))
            }
            row = next
        }
        return row.min()! <= h.count / 4
    }
}

final class Resampler {
    private let c: AVAudioConverter
    private let format: AVAudioFormat
    init(_ source: AVAudioFormat, to format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: source, to: format) else { throw Problem("Cannot convert audio") }
        c = converter
        self.format = format
    }

    func convert(_ b: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(ceil(Double(b.frameLength) * format.sampleRate / b.format.sampleRate)) + 64
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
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
