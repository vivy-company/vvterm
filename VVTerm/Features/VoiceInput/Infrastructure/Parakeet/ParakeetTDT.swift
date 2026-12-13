import Foundation
#if arch(arm64)
import MLX
@preconcurrency import MLXNN

// MARK: - Main Parakeet Model

@preconcurrency nonisolated public class ParakeetTDT: Module, @unchecked Sendable {
    public let preprocessConfig: PreprocessConfig
    public let encoderConfig: ConformerConfig
    public let vocabulary: [String]
    public let durations: [Int]
    public let blankTokenId: Int
    public let numClasses: Int
    public let numExtraOutputs: Int

    let encoder: Conformer
    let decoder: PredictNetwork
    let joint: JointNetwork

    public init(config: ParakeetTDTConfig) throws {
        try MLXModelConfigurationValidator.validateParakeet(config)
        guard config.decoding.modelType == "tdt" else {
            throw ParakeetError.invalidModelType("Model must be a TDT model")
        }

        self.preprocessConfig = config.preprocessor
        self.encoderConfig = config.encoder
        self.vocabulary = config.joint.vocabulary
        self.durations = config.decoding.durations
        let vocabSize = config.decoder.vocabSize
        self.numClasses = config.joint.numClasses > 0 ? config.joint.numClasses : vocabSize
        self.numExtraOutputs = config.joint.numExtraOutputs > 0 ? config.joint.numExtraOutputs : config.decoding.durations.count
        self.blankTokenId = vocabSize

        self.encoder = Conformer(config: config.encoder)
        self.decoder = PredictNetwork(config: config.decoder)
        self.joint = JointNetwork(config: config.joint)

        super.init()
    }

    public func transcribe(
        audioData: MLXArray,
        dtype: DType = .float32,
        chunkDuration: Float? = nil,
        overlapDuration: Float = 15.0,
        chunkCallback: ((Float, Float) -> Void)? = nil
    ) throws -> AlignedResult {

        let processedAudio = audioData.dtype == dtype ? audioData : audioData.asType(dtype)

        if let chunkDuration = chunkDuration {
            let audioLengthSeconds = Float(audioData.shape[0]) / Float(preprocessConfig.sampleRate)

            if audioLengthSeconds <= chunkDuration {
                let mel = try getLogMel(processedAudio, config: preprocessConfig)
                return try generate(mel: mel)[0]
            }

            return try transcribeChunked(
                audio: processedAudio,
                chunkDuration: chunkDuration,
                overlapDuration: overlapDuration,
                chunkCallback: chunkCallback
            )
        } else {
            let mel = try getLogMel(processedAudio, config: preprocessConfig)
            return try generate(mel: mel)[0]
        }
    }

    private func transcribeChunked(
        audio: MLXArray,
        chunkDuration: Float,
        overlapDuration: Float,
        chunkCallback: ((Float, Float) -> Void)?
    ) throws -> AlignedResult {

        let chunkSamples = Int(chunkDuration * Float(preprocessConfig.sampleRate))
        let overlapSamples = Int(overlapDuration * Float(preprocessConfig.sampleRate))
        let audioLength = audio.shape[0]

        var allTokens: [AlignedToken] = []
        var start = 0

        while start < audioLength {
            let end = min(start + chunkSamples, audioLength)

            chunkCallback?(Float(end), Float(audioLength))

            if end - start < preprocessConfig.hopLength {
                break
            }

            let chunkAudio = audio[start..<end]
            let chunkMel = try getLogMel(chunkAudio, config: preprocessConfig)
            let chunkResult = try generate(mel: chunkMel)[0]

            let chunkOffset = Float(start) / Float(preprocessConfig.sampleRate)
            var chunkTokens: [AlignedToken] = []

            for sentence in chunkResult.sentences {
                for var token in sentence.tokens {
                    token.start += chunkOffset
                    chunkTokens.append(token)
                }
            }

            if !allTokens.isEmpty {
                allTokens = try mergeLongestContiguous(
                    allTokens,
                    chunkTokens,
                    overlapDuration: overlapDuration
                )
            } else {
                allTokens = chunkTokens
            }

            start += chunkSamples - overlapSamples
        }

        return sentencesToResult(tokensToSentences(allTokens))
    }

    public func generate(mel: MLXArray) throws -> [AlignedResult] {
        let inputMel = mel.ndim == 2 ? mel.expandedDimensions(axis: 0) : mel

        let (features, lengths) = encoder(inputMel)

        let (results, _) = try decode(
            features: features,
            lengths: lengths,
            config: DecodingConfig()
        )

        return results.map { tokens in
            sentencesToResult(tokensToSentences(tokens))
        }
    }

    public func decode(
        features: MLXArray,
        lengths: MLXArray? = nil,
        lastToken: [Int?]? = nil,
        hiddenState: [(MLXArray, MLXArray)?]? = nil,
        config: DecodingConfig = DecodingConfig()
    ) throws -> ([[AlignedToken]], [(MLXArray, MLXArray)?]) {

        guard config.decoding == "greedy" else {
            throw ParakeetError.unsupportedDecoding(
                "Only greedy decoding is supported for TDT decoder")
        }

        let (B, S) = (features.shape[0], features.shape[1])
        let actualLengths = lengths ?? MLXArray(Array(repeating: S, count: B))
        let actualLastToken = lastToken ?? Array(repeating: nil, count: B)
        var actualHiddenState = hiddenState ?? Array(repeating: nil, count: B)

        var results: [[AlignedToken]] = []

        for batch in 0..<B {
            var hypothesis: [AlignedToken] = []
            let feature = features[batch].expandedDimensions(axis: 0)
            let length = Int(actualLengths[batch].item(Int32.self))

            var step = 0
            var currentLastToken = actualLastToken[batch]
            var decodeIterations = 0
            let scaledIterationLimit = length.multipliedReportingOverflow(by: 4)
            let maximumDecodeIterations = min(
                max(scaledIterationLimit.overflow ? 10_000_000 : scaledIterationLimit.partialValue, 1_024),
                10_000_000
            )

            while step < length {
                decodeIterations += 1
                guard decodeIterations <= maximumDecodeIterations else {
                    throw ParakeetError.audioProcessingError("Decode iteration limit exceeded")
                }
                let decoderInput = currentLastToken.map { token in
                    MLXArray([token]).expandedDimensions(axis: 0)
                }

                let (decoderOut, newHidden) = decoder(decoderInput, actualHiddenState[batch])

                let decoderOutput = decoderOut.asType(feature.dtype)
                let decoderHidden = (
                    newHidden.0.asType(feature.dtype), newHidden.1.asType(feature.dtype)
                )

                let jointOut = joint(
                    feature[0..., step..<(step + 1)],
                    decoderOutput
                )

                MLX.eval(jointOut)

                let jointOutNaNCheck = jointOut.max().item(Float.self)
                if jointOutNaNCheck.isNaN {
                    break
                }

                let tokenCount = numClasses + 1
                let extraOutputs = numExtraOutputs

                guard jointOut.shape.count >= 4 else {
                    throw ParakeetError.audioProcessingError(
                        "Joint output has insufficient dimensions: \(jointOut.shape)")
                }

                let lastDim = jointOut.shape[jointOut.shape.count - 1]

                guard lastDim >= tokenCount + extraOutputs else {
                    throw ParakeetError.audioProcessingError(
                        "Joint output last dimension (\(lastDim)) is smaller than tokens+extra (\(tokenCount)+\(extraOutputs))"
                    )
                }

                let vocabSlice = jointOut[0, 0, 0..., 0..<tokenCount]
                let decisionSlice = jointOut[0, 0, 0..., tokenCount..<(tokenCount + extraOutputs)]

                guard vocabSlice.shape[0] > 0 && decisionSlice.shape[0] > 0 else {
                    throw ParakeetError.audioProcessingError(
                        "Empty slices: vocab=\(vocabSlice.shape), decision=\(decisionSlice.shape)")
                }

                let predToken = Int(vocabSlice.argMax(axis: -1).item(Int32.self))
                let decision = Int(decisionSlice.argMax(axis: -1).item(Int32.self))

                if predToken != blankTokenId, predToken >= 0, predToken < vocabulary.count {
                    let tokenText = ParakeetTokenizer.decode([predToken], vocabulary)
                    if tokenText.isEmpty == false {
                        let decisionIndex = min(decision, max(durations.count - 1, 0))
                        let startTime =
                            Float(step * encoderConfig.subsamplingFactor)
                            / Float(preprocessConfig.sampleRate) * Float(preprocessConfig.hopLength)
                        let duration =
                            Float(durations[decisionIndex] * encoderConfig.subsamplingFactor)
                            / Float(preprocessConfig.sampleRate) * Float(preprocessConfig.hopLength)

                        hypothesis.append(
                            AlignedToken(
                                id: predToken,
                                start: startTime,
                                duration: duration,
                                text: tokenText
                            ))

                        currentLastToken = predToken
                        actualHiddenState[batch] = decoderHidden
                    }
                }

                let stepDuration = max(durations[min(decision, durations.count - 1)], 1)
                let nextStep = step.addingReportingOverflow(stepDuration)
                guard !nextStep.overflow else {
                    throw ParakeetError.audioProcessingError("Decode step overflow")
                }
                step = nextStep.partialValue
            }

            results.append(hypothesis)
        }

        return (results, actualHiddenState)
    }
}
#endif
