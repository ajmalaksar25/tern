import CoreML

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
