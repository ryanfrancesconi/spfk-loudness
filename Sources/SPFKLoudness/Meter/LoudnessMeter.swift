// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import Foundation
import simd

/// EBU R128 measurement of Float32 audio, one buffer per channel: integrated loudness, loudness range, true
/// peak, and the maximum momentary and short-term loudness.
///
/// Measures on libebur128's schedule: 100 ms blocks, a gating block of the last 4 from the fourth
/// on, and a loudness-range block of the last 30 every 10 from the thirtieth. A trailing partial
/// block counts toward the peaks only. Feed it from one task.
struct LoudnessMeter {
    static let shortTermBlocks = 30

    let channelCount: Int
    /// Frames in a 100 ms block, rounded as libebur128 rounds it.
    let blockFrames: Int
    /// Weighted channels filtered two at a time; a lone one fills both lanes and weights the second 0.
    private var filterPairs: [FilterPair]
    private var truePeakDetectors: [TruePeakDetector]
    private var samplePeak: Float = 0

    /// Weighted sum of squares of the block being filled, and its frames so far.
    private var blockSum = 0.0
    private var blockFill = 0
    /// Weighted sums of squares of the last 30 blocks, at `blocksCompleted % 30`; zero before the first.
    private var blockSums = [Double](repeating: 0, count: shortTermBlocks)
    private var blocksCompleted = 0

    private(set) var gatingBlocks = LoudnessGatingBlocks()
    private var shortTermBlockEnergies: [Double] = []
    private(set) var maxMomentary: Double?
    private(set) var maxShortTerm: Double?

    /// - Parameter weights: Each channel's BS.1770 weight, 0 to leave one out; `nil` for the
    ///   default by channel count.
    init(channelCount: Int, sampleRate: Double, weights: [Double]? = nil) {
        self.channelCount = channelCount
        blockFrames = (Int(sampleRate) + 5) / 10
        let weights = weights ?? ChannelMap.defaultWeights(channelCount: channelCount)
        let coefficients = KWeightingCoefficients(sampleRate: sampleRate)
        let weighted = (0 ..< channelCount).filter { weights[$0] > 0 }

        filterPairs = stride(from: 0, to: weighted.count, by: 2).map { index in
            let first = weighted[index]
            let second = index + 1 < weighted.count ? weighted[index + 1] : nil

            return FilterPair(
                filter: KWeightingFilter(coefficients),
                channels: (first, second ?? first),
                weights: SIMD2(weights[first], second.map { weights[$0] } ?? 0)
            )
        }

        truePeakDetectors = TruePeakDetector(sampleRate: sampleRate).map { Array(repeating: $0, count: channelCount) } ?? []
    }

    /// Measures `frames` frames, `channels[c]` holding channel `c`'s samples.
    mutating func add(_ channels: [UnsafePointer<Float>], frames: Int) {
        guard frames > 0, channels.count == channelCount else { return }

        for channel in 0 ..< channelCount {
            samplePeak = max(samplePeak, Self.peakMagnitude(channels[channel], count: frames))
        }

        // The result is never below the sample peak, so nothing under it needs interpolating.
        for channel in truePeakDetectors.indices {
            truePeakDetectors[channel].scan(channels[channel], count: frames, floor: samplePeak)
        }

        let pairInputs = filterPairs.map { [channels[$0.channels.0], channels[$0.channels.1]] }
        var start = 0

        while start < frames {
            let length = min(frames - start, blockFrames - blockFill)

            for index in filterPairs.indices {
                let sums = pairInputs[index].withUnsafeBufferPointer { inputs -> SIMD2<Double> in
                    guard let inputs = inputs.baseAddress else { return .zero }
                    return filterPairs[index].filter.sumOfSquares(inputs, offset: start, count: length)
                }
                blockSum += (filterPairs[index].weights * sums).sum()
            }

            blockFill += length
            start += length

            if blockFill == blockFrames {
                completeBlock()
            }
        }
    }

    /// The largest of the channels' true peaks, never below the sample peak, as a linear magnitude.
    var truePeak: Double {
        Double(truePeakDetectors.reduce(samplePeak) { max($0, $1.peak) })
    }

    var integratedLoudness: Double? {
        LoudnessGatingBlocks.integratedLoudness(of: [gatingBlocks])
    }

    /// libebur128's loudness range: the spread from the 10th to the 95th percentile of the
    /// short-term blocks within 20 LU of their mean.
    var loudnessRange: Double {
        guard !shortTermBlockEnergies.isEmpty else { return 0 }

        let sorted = shortTermBlockEnergies.sorted()
        let gate = sorted.reduce(0, +) / Double(sorted.count) * 0.01
        let gated = sorted.drop { $0 < gate }

        guard !gated.isEmpty else { return 0 }

        let high = gated[gated.startIndex + Int(Double(gated.count - 1) * 0.95 + 0.5)]
        let low = gated[gated.startIndex + Int(Double(gated.count - 1) * 0.1 + 0.5)]

        return Self.loudness(energy: high) - Self.loudness(energy: low)
    }

    static func loudness(energy: Double) -> Double {
        10 * log10(energy) - 0.691
    }

    private struct FilterPair {
        var filter: KWeightingFilter<SIMD2<Double>>
        let channels: (Int, Int)
        let weights: SIMD2<Double>
    }

    // MARK: - Blocks

    private mutating func completeBlock() {
        blockSums[blocksCompleted % Self.shortTermBlocks] = blockSum
        blocksCompleted += 1
        blockSum = 0
        blockFill = 0

        var momentarySum = 0.0
        for back in 1 ... 4 {
            momentarySum += blockSums[(blocksCompleted - back + Self.shortTermBlocks) % Self.shortTermBlocks]
        }

        let momentary = momentarySum / Double(4 * blockFrames)
        let shortTerm = blockSums.reduce(0, +) / Double(Self.shortTermBlocks * blockFrames)

        if blocksCompleted >= 4, momentary >= LoudnessGatingBlocks.absoluteGate {
            gatingBlocks.energies.append(momentary)
        }

        if blocksCompleted >= Self.shortTermBlocks, (blocksCompleted - Self.shortTermBlocks) % 10 == 0,
           shortTerm >= LoudnessGatingBlocks.absoluteGate
        {
            shortTermBlockEnergies.append(shortTerm)
        }

        if momentary > 0 {
            let loudness = Self.loudness(energy: momentary)
            if loudness <= 0 { maxMomentary = max(maxMomentary ?? loudness, loudness) }
        }

        if shortTerm > 0 {
            let loudness = Self.loudness(energy: shortTerm)
            if loudness <= 0 { maxShortTerm = max(maxShortTerm ?? loudness, loudness) }
        }
    }

    // MARK: - Samples

    private typealias Vector = SIMD8<Float>

    private static func peakMagnitude(_ x: UnsafePointer<Float>, count: Int) -> Float {
        var peak = Vector()
        var i = 0

        while i + Vector.scalarCount <= count {
            let v = UnsafeRawPointer(x + i).loadUnaligned(as: Vector.self)
            peak = simd_max(peak, simd_abs(v))
            i += Vector.scalarCount
        }

        var result = simd_reduce_max(peak)

        while i < count {
            result = max(result, abs(x[i]))
            i += 1
        }

        return result
    }
}
