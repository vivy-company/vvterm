import Foundation
#if arch(arm64)
import MLX
@preconcurrency import MLXNN

// MARK: - Multi-Head Attention

@preconcurrency nonisolated public class MultiHeadAttention: Module {
    let nHeads: Int
    let nFeat: Int
    let headDim: Int
    let scale: Float

    let linearQ: Linear
    let linearK: Linear
    let linearV: Linear
    let linearOut: Linear

    public init(nHeads: Int, nFeat: Int, bias: Bool = true) {
        self.nHeads = nHeads
        self.nFeat = nFeat
        self.headDim = nFeat / nHeads
        self.scale = 1.0 / sqrt(Float(headDim))

        self.linearQ = Linear(nFeat, nFeat, bias: bias)
        self.linearK = Linear(nFeat, nFeat, bias: bias)
        self.linearV = Linear(nFeat, nFeat, bias: bias)
        self.linearOut = Linear(nFeat, nFeat, bias: bias)

        super.init()
    }

    public func callAsFunction(
        _ q: MLXArray,
        _ k: MLXArray,
        _ v: MLXArray,
        posEmb: MLXArray? = nil,
        mask: MLXArray? = nil,
        cache: ConformerCache? = nil
    ) -> MLXArray {
        let q = linearQ(q)
        let k = linearK(k)
        let v = linearV(v)

        let batch = q.shape[0]
        let qSeq = q.shape[1]
        let kSeq = k.shape[1]

        let qReshaped = q.reshaped([batch, qSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        let kReshaped = k.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        let vReshaped = v.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])

        let o = MLX.scaledDotProductAttention(
            queries: qReshaped,
            keys: kReshaped,
            values: vReshaped,
            scale: scale,
            mask: mask
        )

        let output = o.transposed(axes: [0, 2, 1, 3]).reshaped([batch, qSeq, nFeat])

        return linearOut(output)
    }
}

// MARK: - Relative Position Multi-Head Attention

@preconcurrency nonisolated public class RelPositionMultiHeadAttention: MultiHeadAttention {
    var linearPos: Linear
    public var posBiasU: MLXArray
    public var posBiasV: MLXArray

    public init(
        nHeads: Int,
        nFeat: Int,
        bias: Bool = true,
        posBiasU: MLXArray? = nil,
        posBiasV: MLXArray? = nil
    ) {
        // Initialize properties before calling super.init()
        self.linearPos = Linear(nFeat, nFeat, bias: false)

        if let posBiasU = posBiasU {
            self.posBiasU = posBiasU
        } else {
            self.posBiasU = MLXArray.zeros([nHeads, nFeat / nHeads])
        }

        if let posBiasV = posBiasV {
            self.posBiasV = posBiasV
        } else {
            self.posBiasV = MLXArray.zeros([nHeads, nFeat / nHeads])
        }

        super.init(nHeads: nHeads, nFeat: nFeat, bias: bias)
    }

    private func relShift(_ x: MLXArray) -> MLXArray {
        let B = x.shape[0]
        let H = x.shape[1]
        let Tq = x.shape[2]
        let posLen = x.shape[3]

        // Pad on the last dimension: (0, 0), (0, 0), (0, 0), (1, 0)
        let padded = MLX.padded(
            x,
            widths: [(0, 0), (0, 0), (0, 0), (1, 0)].map { IntOrPair($0) },
            mode: .constant,
            value: MLXArray(0.0)
        )

        let reshaped = padded.reshaped([B, H, posLen + 1, Tq])
        let sliced = reshaped[0..., 0..., 1..., 0...]
        let result = sliced.reshaped([B, H, Tq, posLen])

        return result
    }

    override public func callAsFunction(
        _ q: MLXArray,
        _ k: MLXArray,
        _ v: MLXArray,
        posEmb: MLXArray? = nil,
        mask: MLXArray? = nil,
        cache: ConformerCache? = nil
    ) -> MLXArray {
        guard let posEmb = posEmb else {
            fatalError("pos_emb is necessary for RelPositionMultiHeadAttention!")
        }

        let q = linearQ(q)
        let k = linearK(k)
        let v = linearV(v)
        let p = linearPos(posEmb)  // p stands for position

        let batch = q.shape[0]
        let qSeq = q.shape[1]
        let kSeq = k.shape[1]
        let posLen = p.shape[1]

        let qReshaped = q.reshaped([batch, qSeq, nHeads, headDim])
        let qU = (qReshaped + posBiasU).transposed(axes: [0, 2, 1, 3])
        let qV = (qReshaped + posBiasV).transposed(axes: [0, 2, 1, 3])

        let kReshaped = k.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        let vReshaped = v.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        let pReshaped = p.reshaped([batch, posLen, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])

        let matrixBD = MLX.matmul(qV, pReshaped.swappedAxes(-2, -1))
        let matrixBDShifted = self.relShift(matrixBD)

        // Match Python exactly: matrix_bd[:, :, :, : k.shape[-2]] * self.scale
        // k.shape[-2] is the sequence length dimension
        let kSeqLen = kReshaped.shape[2]  // sequence length dimension

        // Add bounds checking to prevent crash
        let matrixBDLastDim = matrixBDShifted.shape[3]
        guard kSeqLen <= matrixBDLastDim else {
            fatalError(
                "kSeqLen (\(kSeqLen)) > matrixBDLastDim (\(matrixBDLastDim)). Shapes: matrixBDShifted=\(matrixBDShifted.shape), kReshaped=\(kReshaped.shape)"
            )
        }

        let matrixBDScaled = matrixBDShifted[0..., 0..., 0..., 0..<kSeqLen] * scale

        var finalMatrixBD = matrixBDScaled
        if let mask = mask {
            let expandedMask = mask.expandedDimensions(axis: 0)
            finalMatrixBD = MLX.which(expandedMask, MLXArray(-Float.infinity), finalMatrixBD)
        }

        let o = MLX.scaledDotProductAttention(
            queries: qU,
            keys: kReshaped,
            values: vReshaped,
            scale: scale,
            mask: finalMatrixBD
        )

        let output = o.transposed(axes: [0, 2, 1, 3]).reshaped([batch, qSeq, -1])

        return linearOut(output)
    }
}

// MARK: - Local Relative Position Multi-Head Attention

@preconcurrency nonisolated public class RelPositionMultiHeadLocalAttention: RelPositionMultiHeadAttention {
    var contextSize: (Int, Int)

    public init(
        nHeads: Int,
        nFeat: Int,
        bias: Bool = true,
        posBiasU: MLXArray? = nil,
        posBiasV: MLXArray? = nil,
        contextSize: (Int, Int) = (256, 256)
    ) {
        // Initialize contextSize before calling super.init()
        self.contextSize = contextSize

        super.init(
            nHeads: nHeads,
            nFeat: nFeat,
            bias: bias,
            posBiasU: posBiasU,
            posBiasV: posBiasV
        )

        if min(contextSize.0, contextSize.1) <= 0 {
            fatalError("Context size for RelPositionMultiHeadLocalAttention must be > 0.")
        }
    }

    public override func callAsFunction(
        _ q: MLXArray,
        _ k: MLXArray,
        _ v: MLXArray,
        posEmb: MLXArray? = nil,
        mask: MLXArray? = nil,
        cache: ConformerCache? = nil
    ) -> MLXArray {
        guard let posEmb = posEmb else {
            fatalError("pos_emb is necessary for RelPositionMultiHeadLocalAttention!")
        }

        let originalQSeq = q.shape[1]

        var actualMask = mask
        if actualMask == nil {
            actualMask = MLXArray.zeros([q.shape[0], q.shape[1]]).asType(.bool)
        }

        let q = linearQ(q)
        let k = linearK(k)
        let v = linearV(v)
        let p = linearPos(posEmb)

        let batch = q.shape[0]
        let qSeq = q.shape[1]
        let kSeq = k.shape[1]
        let posLen = p.shape[1]

        var qReshaped = q.reshaped([batch, qSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        var kReshaped = k.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        var vReshaped = v.reshaped([batch, kSeq, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])
        let pReshaped = p.reshaped([batch, posLen, nHeads, headDim]).transposed(axes: [0, 2, 1, 3])

        // Pad to fit context size
        let w = max(contextSize.0, contextSize.1)
        let padLen = (2 * w - qReshaped.shape[2] % (2 * w)) % (2 * w)

        qReshaped = MLX.padded(
            qReshaped,
            widths: [(0, 0), (0, 0), (0, padLen), (0, 0)].map { IntOrPair($0) },
            mode: .constant,
            value: MLXArray(0.0)
        )

        kReshaped = MLX.padded(
            kReshaped,
            widths: [(0, 0), (0, 0), (0, padLen), (0, 0)].map { IntOrPair($0) },
            mode: .constant,
            value: MLXArray(0.0)
        )

        vReshaped = MLX.padded(
            vReshaped,
            widths: [(0, 0), (0, 0), (0, padLen), (0, 0)].map { IntOrPair($0) },
            mode: .constant,
            value: MLXArray(0.0)
        )

        actualMask = MLX.padded(
            actualMask!,
            widths: [(0, 0), (0, padLen)].map { IntOrPair($0) },
            mode: .constant,
            value: MLXArray(true)
        )

        let qU = qReshaped + posBiasU.expandedDimensions(axis: 1)
        let qV = qReshaped + posBiasV.expandedDimensions(axis: 1)

        let matrixAC = self.matmulQK(qU, kReshaped, w: w)  // (batch, head, seq, 2w + 1)
        let matrixBD = MLX.matmul(qV, pReshaped.swappedAxes(-2, -1))  // (batch, head, seq, 2w + 1)

        // We only add stuff in range and mask off unnecessaries
        // Add bounds checking to prevent index out of range
        let matrixACLastDim = matrixAC.shape[3]
        let matrixBDLastDim = matrixBD.shape[3]
        let leftContextSize = min(contextSize.0, matrixACLastDim, matrixBDLastDim)

        if leftContextSize > 0 {
            matrixAC[0..., 0..., 0..., 0..<leftContextSize] =
                matrixAC[0..., 0..., 0..., 0..<leftContextSize]
                + matrixBD[0..., 0..., 0..., 0..<leftContextSize]
        }

        let rightStartIdx = max(0, 2 * w + 1 - (contextSize.1 + 1))
        let rightContextStart = min(contextSize.0, matrixBDLastDim)

        if rightStartIdx < matrixACLastDim && rightContextStart < matrixBDLastDim {
            matrixAC[0..., 0..., 0..., rightStartIdx...] =
                matrixAC[0..., 0..., 0..., rightStartIdx...]
                + matrixBD[0..., 0..., 0..., rightContextStart...]
        }

        // Add bounds checking for masking operations
        let leftMaskEnd = min(w - contextSize.0, matrixACLastDim)
        let rightMaskStart = min(w + contextSize.1 + 1, matrixACLastDim)

        if leftMaskEnd > 0 {
            matrixAC[0..., 0..., 0..., 0..<leftMaskEnd] = MLXArray(-Float.infinity)
        }
        if rightMaskStart < matrixACLastDim {
            matrixAC[0..., 0..., 0..., rightMaskStart...] = MLXArray(-Float.infinity)
        }

        let scores = matrixAC * scale

        let mask = actualMask!.expandedDimensions(axis: 1).expandedDimensions(axis: -1)
        let floatMask = MLX.which(mask, MLXArray(-Float.infinity), MLXArray(0.0)).asType(
            matrixAC.dtype)
        let ones = MLXArray.ones(like: floatMask)
        let dMask = self.matmulQK(ones, floatMask, w: w)

        let finalScores = scores + dMask

        let attn = MLX.softmax(finalScores, axis: -1)
        let maskedAttn = MLX.which(mask, MLXArray(0.0), attn)
        let out = self.matmulPV(maskedAttn, vReshaped, w: w)

        let reshapedOut = out.reshaped([batch, -1, nHeads * headDim])
        let actualSeqLen = min(originalQSeq, reshapedOut.shape[1])
        let output = reshapedOut[0..., 0..<actualSeqLen]

        return linearOut(output)
    }
}
#endif
