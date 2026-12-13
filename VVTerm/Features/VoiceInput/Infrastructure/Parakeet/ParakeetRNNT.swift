import Foundation
#if arch(arm64)
import MLX
@preconcurrency import MLXNN

// MARK: - Prediction Network

@preconcurrency nonisolated public class PredictNetwork: Module {
    let config: PredictConfig
    let predHidden: Int
    let embed: Embedding
    let decRNN: CustomLSTM

    public init(config: PredictConfig) {
        self.config = config
        self.predHidden = config.prednet.predHidden

        let vocabSize = config.blankAsPad ? config.vocabSize + 1 : config.vocabSize
        self.embed = Embedding(
            embeddingCount: vocabSize,
            dimensions: config.prednet.predHidden
        )

        let hiddenSize = config.prednet.rnnHiddenSize ?? config.prednet.predHidden
        let numLayers = config.prednet.predRNNLayers

        // Always use CustomLSTM to match Python implementation
        self.decRNN = CustomLSTM(
            inputSize: config.prednet.predHidden,
            hiddenSize: hiddenSize,
            numLayers: numLayers,
            bias: true,
            batchFirst: true
        )

        super.init()
    }

    public func callAsFunction(
        _ input: MLXArray?,
        _ hiddenState: (MLXArray, MLXArray)?
    ) -> (MLXArray, (MLXArray, MLXArray)) {

        let embeddedInput: MLXArray
        if let input = input {
            embeddedInput = embed(input)
        } else {
            // When no input, determine batch size from hidden state
            // Python: batch = 1 if h_c is None else h_c[0].shape[1]
            let batchSize: Int
            if let hiddenState = hiddenState {
                // Python: h_c[0].shape[1] - hidden state is [num_layers, batch, hidden]
                batchSize = hiddenState.0.shape[1]
            } else {
                batchSize = 1
            }
            // Python: mx.zeros((batch, 1, self.pred_hidden))
            embeddedInput = MLXArray.zeros([batchSize, 1, predHidden])
        }

        // Use CustomLSTM consistently
        let (outputs, finalState) = decRNN(embeddedInput, hiddenState: hiddenState)

        return (outputs, finalState)
    }
}

// MARK: - Joint Network

@preconcurrency nonisolated public class JointNetwork: Module {
    let config: JointConfig
    let numClasses: Int
    let encLinear: Linear
    let predLinear: Linear
    let activation: Module
    let jointLinear: Linear

    public init(config: JointConfig) {
        self.config = config
        self.numClasses = config.numClasses + 1 + config.numExtraOutputs

        self.encLinear = Linear(config.jointnet.encoderHidden, config.jointnet.jointHidden)
        self.predLinear = Linear(config.jointnet.predHidden, config.jointnet.jointHidden)

        // Set activation function to match Python
        switch config.jointnet.activation.lowercased() {
        case "relu":
            self.activation = ReLU()
        case "sigmoid":
            self.activation = Sigmoid()
        case "tanh":
            self.activation = Tanh()
        default:
            fatalError(
                "Unsupported activation for joint step - please pass one of [relu, sigmoid, tanh]")
        }

        self.jointLinear = Linear(config.jointnet.jointHidden, numClasses)

        super.init()
    }

    public func callAsFunction(
        _ encoderOutput: MLXArray,
        _ predictionOutput: MLXArray
    ) -> MLXArray {

        // Project encoder and prediction outputs - matching Python exactly
        let encProj = encLinear(encoderOutput)
        let predProj = predLinear(predictionOutput)

        // Combine encoder and prediction features - match Python exactly:
        // x = mx.expand_dims(enc, 2) + mx.expand_dims(pred, 1)
        let encExpanded = encProj.expandedDimensions(axis: 2)
        let predExpanded = predProj.expandedDimensions(axis: 1)

        var x = encExpanded + predExpanded

        // Apply joint network layers exactly as Python does:
        // for layer in self.joint_net: x = layer(x)
        // Python has: [activation, nn.Identity(), nn.Linear(...)]

        // First: activation
        if let relu = activation as? ReLU {
            x = relu.callAsFunction(x)
        } else if let sigmoid = activation as? Sigmoid {
            x = sigmoid.callAsFunction(x)
        } else if let tanh = activation as? Tanh {
            x = tanh.callAsFunction(x)
        }
        // Second: Identity (no-op) - skip

        // Third: Linear layer
        x = jointLinear(x)

        return x
    }
}

// MARK: - Activation Modules

@preconcurrency nonisolated public class ReLU: Module {
    public override init() {
        super.init()
    }

    public func callAsFunction(_ x: MLXArray) -> MLXArray {
        return MLX.maximum(x, MLXArray(0.0))
    }
}

@preconcurrency nonisolated public class Sigmoid: Module {
    public override init() {
        super.init()
    }

    public func callAsFunction(_ x: MLXArray) -> MLXArray {
        return MLX.sigmoid(x)
    }
}

@preconcurrency nonisolated public class Tanh: Module {
    public override init() {
        super.init()
    }

    public func callAsFunction(_ x: MLXArray) -> MLXArray {
        return MLX.tanh(x)
    }
}
#endif
