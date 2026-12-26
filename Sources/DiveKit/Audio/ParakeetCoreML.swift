import CoreML
import Foundation

/// How Parakeet runs on a Mac: FluidInference's Core ML conversion.
extension Parakeet {
    static let parts = ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"]
    static let vocabulary = "parakeet_vocab.json"

    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/parakeet")

    static func home() -> URL? {
        let files = parts.map { $0 + ".mlmodelc" } + [vocabulary]
        return files.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) } ? directory : nil
    }

    struct Network {
        let preprocessor, encoder, decoder, joint: MLModel
        /// Word pieces by token; the token after the last one is the blank.
        let pieces: [String]
    }

    static func load() -> Network? {
        guard let home = home() else { return nil }
        func model(_ name: String) -> MLModel? {
            try? MLModel(contentsOf: home.appendingPathComponent(name + ".mlmodelc"), configuration: MLModelConfiguration())
        }
        guard let data = try? Data(contentsOf: home.appendingPathComponent(vocabulary)),
            let table = try? JSONDecoder().decode([String: String].self, from: data), !table.isEmpty,
            let preprocessor = model(parts[0]), let encoder = model(parts[1]),
            let decoder = model(parts[2]), let joint = model(parts[3])
        else { return nil }
        return Network(
            preprocessor: preprocessor, encoder: encoder, decoder: decoder, joint: joint, pieces: (0..<table.count).map { table[String($0)] ?? "" })
    }

    /// Greedy token-and-duration decoding of one window: on each frame the joint network ranks its best
    /// tokens (the blank among them) and says how many frames to skip; the first one the speech language
    /// is written with is taken, and a token moves the prediction network forward.
    static func tokens(_ samples: ArraySlice<Float>, _ network: Network, _ alphabet: [Bool]) throws -> [Int] {
        let audio = try MLMultiArray(shape: [1, NSNumber(value: window)], dataType: .float32)
        audio.withUnsafeMutableBufferPointer(ofType: Float32.self) { out, _ in
            out.initialize(repeating: 0)
            for (i, sample) in samples.enumerated() { out[i] = sample }
        }
        let mel = try network.preprocessor.prediction(
            from: MLDictionaryFeatureProvider(dictionary: [
                "audio_signal": audio, "audio_length": try scalar(samples.count, shape: [1]),
            ]))
        guard let spectrum = mel.featureValue(for: "mel"), let spectrumLength = mel.featureValue(for: "mel_length") else { throw Failure.output }
        let encoded = try network.encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mel": spectrum, "mel_length": spectrumLength]))
        guard let frames = encoded.featureValue(for: "encoder")?.multiArrayValue, frames.dataType == .float32, frames.shape.count == 3,
            let length = encoded.featureValue(for: "encoder_length")?.multiArrayValue, length.count > 0
        else { throw Failure.output }
        let size = frames.shape[1].intValue, count = min(length[0].intValue, frames.shape[2].intValue)
        let across = frames.strides[1].intValue, along = frames.strides[2].intValue
        let frame = try MLMultiArray(shape: [1, NSNumber(value: size), 1], dataType: .float32)

        let blank = network.pieces.count
        var state = try (h: zeros([2, 1, 640]), c: zeros([2, 1, 640]))
        func predict(_ token: Int) throws -> MLFeatureValue {
            let out = try network.decoder.prediction(
                from: MLDictionaryFeatureProvider(dictionary: [
                    "targets": try scalar(token, shape: [1, 1]), "target_length": try scalar(1, shape: [1]), "h_in": state.h, "c_in": state.c,
                ]))
            guard let prediction = out.featureValue(for: "decoder"), let h = out.featureValue(for: "h_out")?.multiArrayValue,
                let c = out.featureValue(for: "c_out")?.multiArrayValue
            else { throw Failure.output }
            state = (h, c)
            return prediction
        }
        var prediction = try predict(blank)
        var tokens: [Int] = [], at = 0, onFrame = 0
        while at < count {
            frames.withUnsafeBufferPointer(ofType: Float32.self) { source in
                frame.withUnsafeMutableBufferPointer(ofType: Float32.self) { out, _ in
                    for i in 0..<size { out[i] = source[i * across + at * along] }
                }
            }
            let decision = try network.joint.prediction(
                from: MLDictionaryFeatureProvider(dictionary: [
                    "encoder_step": frame, "decoder_step": prediction,
                ]))
            guard let ranked = decision.featureValue(for: "top_k_ids")?.multiArrayValue,
                let scores = decision.featureValue(for: "top_k_logits")?.multiArrayValue, scores.count == ranked.count,
                let duration = decision.featureValue(for: "duration")?.multiArrayValue, duration.count > 0
            else { throw Failure.output }
            var token = blank, best = -Float.infinity
            for k in 0..<ranked.count {
                let candidate = ranked[k].intValue, score = scores[k].floatValue
                guard score > best, candidate == blank || (alphabet.indices.contains(candidate) && alphabet[candidate]) else { continue }
                token = candidate; best = score
            }
            var skip = duration[0].intValue
            if token != blank {
                tokens.append(token)
                prediction = try predict(token)
                onFrame += 1
            }
            // A blank, or too many tokens on one frame, always moves on.
            if skip == 0, token == blank || onFrame >= tokensPerFrame { skip = 1 }
            if skip > 0 { onFrame = 0 }
            at += skip
        }
        return tokens
    }

    private enum Failure: Error { case output }

    private static func scalar(_ value: Int, shape: [NSNumber]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape, dataType: .int32)
        array[0] = NSNumber(value: value)
        return array
    }

    private static func zeros(_ shape: [NSNumber]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape, dataType: .float32)
        array.withUnsafeMutableBufferPointer(ofType: Float32.self) { out, _ in out.initialize(repeating: 0) }
        return array
    }
}
