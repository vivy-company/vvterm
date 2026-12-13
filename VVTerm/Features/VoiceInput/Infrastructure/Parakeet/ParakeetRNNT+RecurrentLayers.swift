import Foundation
#if arch(arm64)
import MLX
@preconcurrency import MLXNN

// MARK: - Custom LSTM Implementation

@preconcurrency nonisolated public class LSTMLayer: Module {
    public var Wx: MLXArray
    public var Wh: MLXArray
    public var bias: MLXArray?

    public init(inputSize: Int, hiddenSize: Int, bias: Bool = true) {
        let scale = 1 / sqrt(Float(hiddenSize))
        self.Wx = MLXRandom.uniform(
            low: -scale, high: scale, [4 * hiddenSize, inputSize]
        )
        self.Wh = MLXRandom.uniform(
            low: -scale, high: scale, [4 * hiddenSize, hiddenSize]
        )
        if bias {
            self.bias = MLXRandom.uniform(
                low: -scale, high: scale, [4 * hiddenSize]
            )
        } else {
            self.bias = nil
        }

        super.init()
    }

    public func callAsFunction(
        _ x: MLXArray,
        hidden: MLXArray? = nil,
        cell: MLXArray? = nil
    ) -> (MLXArray, MLXArray) {
        var x = x

        if let bias {
            x = addMM(bias, x, Wx.T)
        } else {
            x = matmul(x, Wx.T)
        }

        var hidden: MLXArray! = hidden
        var cell: MLXArray! = cell
        var allHidden = [MLXArray]()
        var allCell = [MLXArray]()

        for index in 0..<x.dim(-2) {
            var ifgo = x[.ellipsis, index, 0...]
            if hidden != nil {
                ifgo = addMM(ifgo, hidden, Wh.T)
            }

            let pieces = split(ifgo, parts: 4, axis: -1)

            let i = sigmoid(pieces[0])
            let f = sigmoid(pieces[1])
            let g = tanh(pieces[2])
            let o = sigmoid(pieces[3])

            if cell != nil {
                cell = f * cell + i * g
            } else {
                cell = i * g
            }

            hidden = o * tanh(cell)

            allHidden.append(hidden)
            allCell.append(cell)
        }

        // Keep batch-first output: [batch, time, hidden]
        return (stacked(allHidden, axis: 1), stacked(allCell, axis: 1))
    }
}

@preconcurrency nonisolated public class CustomLSTM: Module {
    let inputSize: Int
    let hiddenSize: Int
    let numLayers: Int
    let batchFirst: Bool
    let lstmLayers: [LSTMLayer]

    public init(
        inputSize: Int,
        hiddenSize: Int,
        numLayers: Int = 1,
        bias: Bool = true,
        batchFirst: Bool = true
    ) {
        self.inputSize = inputSize
        self.hiddenSize = hiddenSize
        self.numLayers = numLayers
        self.batchFirst = batchFirst

        // Create LSTM layers
        var layers: [LSTMLayer] = []
        for i in 0..<numLayers {
            let layerInputSize = (i == 0) ? inputSize : hiddenSize
            layers.append(
                LSTMLayer(
                    inputSize: layerInputSize,
                    hiddenSize: hiddenSize,
                    bias: bias
                )
            )
        }
        self.lstmLayers = layers

        super.init()
    }

    public func callAsFunction(
        _ input: MLXArray,
        hiddenState: (MLXArray, MLXArray)?
    ) -> (MLXArray, (MLXArray, MLXArray)) {

        let x = input

        // Keep batch-first layout to match MLXNN expectations and the rest of the model.

        // Initialize hidden states if not provided
        let h: [MLXArray?]
        let c: [MLXArray?]

        if let hiddenState = hiddenState {
            // Split the stacked hidden states into individual layer states
            // hiddenState.0 and hiddenState.1 are [num_layers, batch, hidden]
            h = (0..<numLayers).map { i in
                hiddenState.0[i]  // [batch, hidden]
            }
            c = (0..<numLayers).map { i in
                hiddenState.1[i]  // [batch, hidden]
            }
        } else {
            h = Array(repeating: nil, count: numLayers)
            c = Array(repeating: nil, count: numLayers)
        }

        var outputs = x
        var nextH: [MLXArray] = []
        var nextC: [MLXArray] = []

        // Process through each LSTM layer (matching Python logic exactly)
        for i in 0..<numLayers {
            let layer = lstmLayers[i]

            // LSTMLayer returns (allHidden, allCell) with batch-first layout
            let (allHidden, allCell) = layer(outputs, hidden: h[i], cell: c[i])

            // Use allHidden as outputs for next layer
            outputs = allHidden

            // Extract final states (last time step) for this layer
            // Python: next_h.append(all_h_steps[-1])
            let finalHidden = allHidden[0..., -1, 0...]  // Last time step: [batch, hidden]
            let finalCell = allCell[0..., -1, 0...]  // Last time step: [batch, hidden]

            nextH.append(finalHidden)
            nextC.append(finalCell)
        }

        // Convert back to batch-first if needed (matching Python)
        if batchFirst {
            outputs = outputs.transposed(axes: [1, 0, 2])  // [seq, batch, features] -> [batch, seq, features]
        }

        // Stack the final states: [num_layers, batch, hidden] (matching Python)
        // Python: final_h = mx.stack(next_h, axis=0)
        let finalH = MLX.stacked(nextH, axis: 0)
        let finalC = MLX.stacked(nextC, axis: 0)

        return (outputs, (finalH, finalC))
    }
}

// MARK: - Helper RNN Implementations (if needed for GRU)

@preconcurrency nonisolated public class GRU: Module {
    let inputSize: Int
    let hiddenSize: Int
    let Wih: Linear  // input to hidden
    let Whh: Linear  // hidden to hidden

    public init(inputSize: Int, hiddenSize: Int) {
        self.inputSize = inputSize
        self.hiddenSize = hiddenSize

        // GRU has 3 gates: reset, update, new
        self.Wih = Linear(inputSize, 3 * hiddenSize, bias: true)
        self.Whh = Linear(hiddenSize, 3 * hiddenSize, bias: false)

        super.init()
    }

    public func callAsFunction(
        _ input: MLXArray,
        hidden: MLXArray? = nil
    ) -> (MLXArray, MLXArray) {

        let batchSize = input.shape[0]
        let seqLen = input.shape[1]

        let h0 = hidden ?? MLXArray.zeros([batchSize, hiddenSize])

        var outputs: [MLXArray] = []
        var ht = h0

        for t in 0..<seqLen {
            let xt = input[0..., t]

            // Compute reset and update gates
            let ihGates = Wih(xt)
            let hhGates = Whh(ht)

            let ihChunks = ihGates.split(parts: 3, axis: 1)
            let hhChunks = hhGates.split(parts: 3, axis: 1)

            let resetGate = sigmoid(ihChunks[0] + hhChunks[0])
            let updateGate = sigmoid(ihChunks[1] + hhChunks[1])
            let newGate = tanh(ihChunks[2] + resetGate * hhChunks[2])

            // Update hidden state
            ht = (1.0 - updateGate) * newGate + updateGate * ht

            outputs.append(ht.expandedDimensions(axis: 1))
        }

        let output = MLX.concatenated(outputs, axis: 1)
        return (output, ht)
    }
}
#endif
