import Accelerate
import CoreML

// Silero VAD v6.3 (MIT): is somebody speaking right now? The recognizer listens with the same
// model but does not tell, so this reads the same file. Loudness cannot answer it: a fan is as
// loud as a voice, and with one running no pause was ever noticed.
final class SpeechDetector {
    static let chunk = 512 // 32 ms
    private struct Layer { let weights: [Float], bias: [Float], inputs: Int, outputs: Int, stride: Int }
    private let waves: [Float], layers: [Layer], fromInput: [Float], fromState: [Float], gates: [Float], last: [Float], offset: Float
    private var state = [Float](repeating: 0, count: 128), cell = [Float](repeating: 0, count: 128)
    private var before = [Float](repeating: 0, count: 64)
    private var on = false, top: Float = -100

    init(root: URL = Bundle.main.resourceURL!) throws {
        let file = try Data(contentsOf: root.appendingPathComponent("vad.onnx"), options: .mappedIfSafe)
        // In the file, a weight's name is followed by 0x4A, its size in bytes and its values.
        func weights(_ name: String, _ count: Int) throws -> [Float] {
            let key = Data("16k/\(name)".utf8) + [0x4A]
            guard let found = file.range(of: key) else { throw Problem("The speech detector is incomplete") }
            var at = found.upperBound, size = 0, shift = 0
            while at < file.endIndex, shift < 32 {
                let byte = Int(file[at])
                at += 1
                size |= (byte & 127) << shift
                shift += 7
                if byte < 128 { break }
            }
            guard size == count * 4, at + size <= file.endIndex else { throw Problem("The speech detector is incomplete") }
            return [Float](unsafeUninitializedCapacity: count) { into, used in
                file.copyBytes(to: UnsafeMutableRawBufferPointer(into), from: at..<at + size)
                used = count
            }
        }
        // One column for each output.
        func matrix(_ name: String, _ outputs: Int, _ inputs: Int) throws -> [Float] {
            let rows = try weights(name, outputs * inputs)
            var columns = rows
            vDSP_mtrans(rows, 1, &columns, 1, vDSP_Length(inputs), vDSP_Length(outputs))
            return columns
        }
        waves = try matrix("stft.forward_basis_buffer", 258, 256)
        layers = try [(129, 128, 1), (128, 64, 2), (64, 64, 2), (64, 128, 1)].enumerated().map { index, size in
            Layer(weights: try matrix("encoder.\(index).reparam_conv.weight", size.1, size.0 * 3),
                  bias: try weights("encoder.\(index).reparam_conv.bias", size.1), inputs: size.0, outputs: size.1, stride: size.2)
        }
        fromInput = try matrix("decoder.rnn.weight_ih", 512, 128)
        fromState = try matrix("decoder.rnn.weight_hh", 512, 128)
        gates = vDSP.add(try weights("decoder.rnn.bias_ih", 512), try weights("decoder.rnn.bias_hh", 512))
        last = try weights("decoder.decoder.2.weight", 128)
        offset = try weights("decoder.decoder.2.bias", 1)[0]
    }

    private static func multiply(_ a: [Float], _ rows: Int, _ b: [Float], _ columns: Int) -> [Float] {
        var out = [Float](repeating: 0, count: rows * columns)
        vDSP_mmul(a, 1, b, 1, &out, 1, vDSP_Length(rows), vDSP_Length(columns), vDSP_Length(a.count / rows))
        return out
    }

    // How likely the next 512 samples are speech.
    func probability(_ sound: [Float]) -> Float {
        var padded = before + sound
        before = Array(sound.suffix(64))
        padded += padded.dropLast().suffix(64).reversed()
        let spectrum = Self.multiply((0..<4).flatMap { padded[$0 * 128..<$0 * 128 + 256] }, 4, waves, 258)
        var frames = 4, x = [Float](repeating: 0, count: 4 * 129)
        for t in 0..<4 { for k in 0..<129 { x[t * 129 + k] = hypotf(spectrum[t * 258 + k], spectrum[t * 258 + 129 + k]) } }
        for layer in layers {
            let next = (frames - 1) / layer.stride + 1
            // Each frame with the one before and after it.
            var near = [Float](repeating: 0, count: next * layer.inputs * 3)
            for t in 0..<next {
                for tap in 0..<3 {
                    let from = t * layer.stride + tap - 1
                    guard from >= 0, from < frames else { continue }
                    for i in 0..<layer.inputs { near[(t * layer.inputs + i) * 3 + tap] = x[from * layer.inputs + i] }
                }
            }
            x = Self.multiply(near, next, layer.weights, layer.outputs)
            for i in x.indices { x[i] = max(0, x[i] + layer.bias[i % layer.outputs]) }
            frames = next
        }
        let gate = vDSP.add(vDSP.add(Self.multiply(x, 1, fromInput, 512), Self.multiply(state, 1, fromState, 512)), gates)
        func sigmoid(_ v: Float) -> Float { 1 / (1 + expf(-v)) }
        for i in 0..<128 {
            cell[i] = sigmoid(gate[128 + i]) * cell[i] + sigmoid(gate[i]) * tanhf(gate[256 + i])
            state[i] = sigmoid(gate[384 + i]) * tanhf(cell[i])
        }
        return sigmoid(vDSP.dot(state.map { max(0, $0) }, last) + offset)
    }

    // Whether the person at the microphone is speaking. Someone across the room is much quieter than
    // they are, so a voice 18 dB below the last loud one counts as a pause. That fades in a few seconds.
    func speaking(_ sound: [Float]) -> Bool {
        let p = probability(sound), level = 10 * log10f(vDSP.meanSquare(sound) + 1e-10)
        on = p > 0.5 || (on && p > 0.35)
        top -= 0.1
        if on { top = max(top, level) }
        return on && level > top - 18
    }
}

// Smart Turn v3.2 (Pipecat, BSD-2): has the speaker finished? It hears the
// intonation, so a pause mid-sentence does not end the turn. The log-mel
// front end is inside the Core ML model; it takes the last 8 s of 16 kHz audio.
final class SmartTurn {
    static let samples = 128000
    private let model: MLModel

    init(root: URL = Bundle.main.resourceURL!) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: root.appendingPathComponent("smart_turn.mlmodelc"), configuration: config)
    }

    // Above 0.5 the turn is complete.
    func probability(_ audio: [Float]) throws -> Float {
        let tail = audio.suffix(Self.samples)
        let window = MLShapedArray<Float>(scalars: [Float](repeating: 0, count: Self.samples - tail.count) + tail,
                                          shape: [1, Self.samples])
        let input = try MLDictionaryFeatureProvider(dictionary: ["audio": MLMultiArray(window)])
        guard let output = try model.prediction(from: input).featureValue(for: "probability")?.multiArrayValue
        else { throw Problem("Turn detection failed") }
        return output[0].floatValue
    }
}
