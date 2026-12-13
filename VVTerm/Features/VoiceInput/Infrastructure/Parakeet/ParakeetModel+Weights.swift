import Foundation
#if arch(arm64)
import MLX
@preconcurrency import MLXNN

nonisolated extension ParakeetTDT {
    public func loadWeights(from urls: [URL]) throws {
        var mappedWeights: [String: MLXArray] = [:]

        for url in urls {
            let weights = try MLX.loadArrays(url: url)
            for (safetensorsKey, weight) in weights {
                if let swiftKey = mapSafetensorsKeyToSwiftPath(safetensorsKey) {
                    mappedWeights[swiftKey] = weight
                }
            }
        }

        let flatWeights = ModuleParameters.unflattened(mappedWeights)
        self.update(parameters: flatWeights)
    }

    public func loadWeights(from arrays: [String: MLXArray]) throws {
        var mappedWeights: [String: MLXArray] = [:]
        for (key, weight) in arrays {
            if let swiftKey = mapSafetensorsKeyToSwiftPath(key) {
                mappedWeights[swiftKey] = weight
            }
        }
        let flatWeights = ModuleParameters.unflattened(mappedWeights)
        self.update(parameters: flatWeights)
    }

    public func loadWeights(from url: URL) throws {
        try loadWeights(from: [url])
    }

    private func mapSafetensorsKeyToSwiftPath(_ safetensorsKey: String) -> String? {
        if safetensorsKey.hasPrefix("encoder.") {
            let encoderKey = String(safetensorsKey.dropFirst("encoder.".count))

            if encoderKey.hasPrefix("pre_encode.") {
                let preEncodeKey = String(encoderKey.dropFirst("pre_encode.".count))

                if preEncodeKey.hasPrefix("conv.") {
                    return "encoder.preEncode.\(preEncodeKey)"
                }

                if preEncodeKey.hasPrefix("out.") {
                    return "encoder.preEncode.\(preEncodeKey)"
                }
            }

            if encoderKey.hasPrefix("layers.") {
                var layerKey = encoderKey

                layerKey = layerKey.replacingOccurrences(of: "norm_self_att", with: "normSelfAtt")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.linear_q", with: "selfAttn.linearQ")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.linear_k", with: "selfAttn.linearK")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.linear_v", with: "selfAttn.linearV")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.linear_out", with: "selfAttn.linearOut")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.linear_pos", with: "selfAttn.linearPos")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.pos_bias_u", with: "selfAttn.posBiasU")
                layerKey = layerKey.replacingOccurrences(
                    of: "self_attn.pos_bias_v", with: "selfAttn.posBiasV")
                layerKey = layerKey.replacingOccurrences(of: "norm_conv", with: "normConv")
                layerKey = layerKey.replacingOccurrences(
                    of: "conv.pointwise_conv1", with: "conv.pointwiseConv1")
                layerKey = layerKey.replacingOccurrences(
                    of: "conv.depthwise_conv", with: "conv.depthwiseConv")
                layerKey = layerKey.replacingOccurrences(
                    of: "conv.batch_norm", with: "conv.batchNorm")
                layerKey = layerKey.replacingOccurrences(
                    of: "conv.pointwise_conv2", with: "conv.pointwiseConv2")
                layerKey = layerKey.replacingOccurrences(
                    of: "norm_feed_forward1", with: "normFeedForward1")
                layerKey = layerKey.replacingOccurrences(of: "feed_forward1", with: "feedForward1")
                layerKey = layerKey.replacingOccurrences(
                    of: "norm_feed_forward2", with: "normFeedForward2")
                layerKey = layerKey.replacingOccurrences(of: "feed_forward2", with: "feedForward2")
                layerKey = layerKey.replacingOccurrences(of: "norm_out", with: "normOut")

                return "encoder.\(layerKey)"
            }
        }

        if safetensorsKey.hasPrefix("decoder.") {
            var decoderKey = String(safetensorsKey.dropFirst("decoder.".count))

            decoderKey = decoderKey.replacingOccurrences(of: "prediction.embed", with: "embed")
            decoderKey = decoderKey.replacingOccurrences(
                of: "prediction.dec_rnn.lstm", with: "decRNN.lstmLayers")

            return "decoder.\(decoderKey)"
        }

        if safetensorsKey.hasPrefix("joint.") {
            var jointKey = String(safetensorsKey.dropFirst("joint.".count))

            jointKey = jointKey.replacingOccurrences(of: "enc_proj", with: "encLinear")
            jointKey = jointKey.replacingOccurrences(of: "pred_proj", with: "predLinear")
            jointKey = jointKey.replacingOccurrences(of: "joint_proj", with: "jointLinear")

            jointKey = jointKey.replacingOccurrences(of: "enc.", with: "encLinear.")
            jointKey = jointKey.replacingOccurrences(of: "pred.", with: "predLinear.")

            if jointKey.hasPrefix("joint_net.") {
                let jointNetKey = String(jointKey.dropFirst("joint_net.".count))
                if jointNetKey.hasPrefix("2.") {
                    let layerParam = String(jointNetKey.dropFirst("2.".count))
                    jointKey = "jointLinear.\(layerParam)"
                } else {
                    return nil
                }
            }

            return "joint.\(jointKey)"
        }

        return nil
    }

    public func encode(_ input: MLXArray, cache: [ConformerCache?]? = nil) -> (MLXArray, MLXArray) {
        return encoder(input, cache: cache)
    }

}

// MARK: - Error Types

nonisolated public enum ParakeetError: Error, LocalizedError {
    case invalidModelType(String)
    case unsupportedDecoding(String)
    case audioProcessingError(String)
    case modelLoadingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidModelType(let message):
            return "Invalid model type: \(message)"
        case .unsupportedDecoding(let message):
            return "Unsupported decoding: \(message)"
        case .audioProcessingError(let message):
            return "Audio processing error: \(message)"
        case .modelLoadingError(let message):
            return "Model loading error: \(message)"
        }
    }
}

// MARK: - Utility Functions

nonisolated func tokensToSentences(_ tokens: [AlignedToken]) -> [AlignedSentence] {
    guard !tokens.isEmpty else { return [] }

    var sentences: [AlignedSentence] = []
    var currentTokens: [AlignedToken] = []

    for token in tokens {
        currentTokens.append(token)

        if token.text.contains(".") || token.text.contains("!") || token.text.contains("?") {
            sentences.append(AlignedSentence(tokens: currentTokens))
            currentTokens = []
        }
    }

    if !currentTokens.isEmpty {
        sentences.append(AlignedSentence(tokens: currentTokens))
    }

    return sentences
}

nonisolated func sentencesToResult(_ sentences: [AlignedSentence]) -> AlignedResult {
    return AlignedResult(sentences: sentences)
}

nonisolated func mergeLongestContiguous(
    _ tokens1: [AlignedToken],
    _ tokens2: [AlignedToken],
    overlapDuration: Float
) throws -> [AlignedToken] {
    let cutoffTime = tokens1.last?.end ?? 0.0 - overlapDuration
    let filteredTokens1 = tokens1.filter { $0.end <= cutoffTime }
    let filteredTokens2 = tokens2.filter { $0.start >= cutoffTime }

    return filteredTokens1 + filteredTokens2
}

// MARK: - Streaming Support

nonisolated public class StreamingParakeet {
    let model: ParakeetTDT
    let contextSize: (Int, Int)
    let depth: Int
    let decodingConfig: DecodingConfig

    private var audioBuffer: MLXArray
    private var decoderHidden: (MLXArray, MLXArray)?
    private var lastToken: Int?
    private var cleanTokens: [AlignedToken] = []
    private var dirtyTokens: [AlignedToken] = []
    private var cache: [ConformerCache]

    public init(
        model: ParakeetTDT,
        contextSize: (Int, Int),
        depth: Int = 1,
        decodingConfig: DecodingConfig = DecodingConfig()
    ) {
        self.model = model
        self.contextSize = contextSize
        self.depth = depth
        self.decodingConfig = decodingConfig

        self.audioBuffer = MLXArray([])
        self.cache = Array(
            repeating: RotatingConformerCache(
                contextSize: contextSize.0,
                cacheDropSize: contextSize.1 * depth
            ), count: model.encoderConfig.nLayers)
    }

    public var dropSize: Int {
        contextSize.1 * depth
    }

    public var result: AlignedResult {
        sentencesToResult(tokensToSentences(cleanTokens + dirtyTokens))
    }

    public func addAudio(_ audio: MLXArray) throws {
        audioBuffer = MLX.concatenated([audioBuffer, audio], axis: 0)

        let mel = try getLogMel(audioBuffer, config: model.preprocessConfig)

        let (features, lengths) = model.encode(mel, cache: cache)
        let length = Int(lengths[0].item(Int32.self))

        let samplesToKeep =
            dropSize * model.encoderConfig.subsamplingFactor * model.preprocessConfig.hopLength
        if audioBuffer.shape[0] > samplesToKeep {
            audioBuffer = audioBuffer[(audioBuffer.shape[0] - samplesToKeep)...]
        }

        let cleanLength = max(0, length - dropSize)

        if cleanLength > 0 {
            let (cleanResult, cleanState) = try model.decode(
                features: features[0..., 0..<cleanLength],
                lengths: MLXArray([cleanLength]),
                lastToken: lastToken.map { [$0] },
                hiddenState: decoderHidden.map { [$0] },
                config: decodingConfig
            )

            decoderHidden = cleanState[0]
            lastToken = cleanResult[0].last?.id
            cleanTokens.append(contentsOf: cleanResult[0])
        }

        if length > cleanLength {
            let (dirtyResult, _) = try model.decode(
                features: features[0..., cleanLength...],
                lengths: MLXArray([Int(length - cleanLength)]),
                lastToken: lastToken.map { [$0] },
                hiddenState: decoderHidden.map { [$0] },
                config: decodingConfig
            )

            dirtyTokens = dirtyResult[0]
        }
    }
}

nonisolated extension ParakeetTDT {
    public func transcribeStream(
        contextSize: (Int, Int) = (256, 256),
        depth: Int = 1
    ) -> StreamingParakeet {
        return StreamingParakeet(
            model: self,
            contextSize: contextSize,
            depth: depth
        )
    }
}
#endif
