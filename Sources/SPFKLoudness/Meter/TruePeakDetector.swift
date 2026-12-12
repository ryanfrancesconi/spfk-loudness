// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import Foundation
import simd

/// BS.1770-4 true peak for one channel: the largest magnitude between samples, interpolated by a
/// 49-tap Hann-windowed sinc, 4x below 96 kHz and 2x below 192 kHz.
///
/// Only the phases between samples are computed; the samples themselves are the sample peak, which
/// the meter takes separately. Above 192 kHz there is nothing to compute. Like libebur128, the
/// outputs that would need samples after the last are never computed.
struct TruePeakDetector {
    static let taps = 49

    /// Samples each output reaches back over.
    private let history: Int
    private let factor: Int
    /// `coefficients[(phase - 1) * history + k]` weights the sample `k` frames back.
    private let coefficients: [Float]
    /// The last ``history`` samples scanned, ahead of the next scan's first; zeros at the start.
    /// The second half is room for that scan's first ``history`` samples.
    private var stitch: [Float]
    /// The most any output can exceed the largest sample in its window by: the largest sum of one
    /// phase's coefficient magnitudes, with a margin for Float rounding.
    private let gain: Float
    private(set) var peak: Float = 0

    init?(sampleRate: Double) {
        if sampleRate < 96000 {
            factor = 4
        } else if sampleRate < 192_000 {
            factor = 2
        } else {
            return nil
        }

        history = (Self.taps + factor - 1) / factor
        var coefficients = [Float](repeating: 0, count: (factor - 1) * history)

        for j in 0 ..< Self.taps {
            let phase = j % factor
            guard phase > 0 else { continue }

            let m = Double(j) - Double(Self.taps - 1) / 2
            let x = m * Double.pi / Double(factor)
            let window = 0.5 * (1 - cos(2 * Double.pi * Double(j) / Double(Self.taps - 1)))
            let c = sin(x) / x * window

            if abs(c) > 0.000001 {
                coefficients[(phase - 1) * history + j / factor] = Float(c)
            }
        }

        self.coefficients = coefficients
        stitch = [Float](repeating: 0, count: 2 * history)

        let history = history
        gain = (0 ..< factor - 1).map { phase in
            coefficients[phase * history ..< (phase + 1) * history].reduce(0) { $0 + abs($1) }
        }.max().map { $0 * 1.0001 } ?? 0
    }

    /// Raises ``peak`` to the largest interpolated magnitude between `count` samples, continuing
    /// from the previous scan.
    ///
    /// Outputs that cannot exceed `floor` are skipped, so ``peak`` is exact only above it: pass a
    /// value the caller takes the maximum with anyway, such as the sample peak.
    mutating func scan(_ samples: UnsafePointer<Float>, count: Int, floor: Float) {
        guard count > 0 else { return }

        let history = history
        let factor = factor
        let gain = gain
        let head = min(count, history)
        let floor = max(floor, peak)

        let found = coefficients.withUnsafeBufferPointer { c -> Float in
            guard let c = c.baseAddress else { return 0 }

            return stitch.withUnsafeMutableBufferPointer { stitch -> Float in
                guard let stitch = stitch.baseAddress else { return 0 }

                (stitch + history).update(from: samples, count: head)
                var found = Self.scan(stitch + history, count: head, factor: factor, coefficients: c, history: history, gain: gain, floor: floor)

                if count > history {
                    found = max(found, Self.scan(
                        samples + history, count: count - history, factor: factor, coefficients: c, history: history,
                        gain: gain, floor: max(floor, found)
                    ))
                }

                // The last `history` samples of what came before and what was just scanned.
                if count >= history {
                    stitch.update(from: samples + count - history, count: history)
                } else {
                    stitch.update(from: stitch + count, count: history)
                }

                return found
            }
        }

        peak = max(peak, found)
    }

    /// The largest interpolated magnitude for outputs at `x[0 ..< count]`, each reading back
    /// `history - 1` samples before it.
    private static func scan(
        _ x: UnsafePointer<Float>, count: Int, factor: Int, coefficients c: UnsafePointer<Float>, history: Int,
        gain: Float, floor: Float
    ) -> Float {
        factor == 4
            ? scan4(x, count: count, coefficients: c, history: history, gain: gain, floor: floor)
            : scan2(x, count: count, coefficients: c, history: history, gain: gain, floor: floor)
    }

    /// Whether the outputs at `x[n ..< n + 8]` can exceed `floor`: the largest sample they read
    /// times ``gain``.
    @inline(__always)
    private static func canExceed(_ x: UnsafePointer<Float>, at n: Int, history: Int, gain: Float, floor: Float) -> Bool {
        var window = simd_abs(load(x + n))
        var start = n - (history - 1)

        while start < n {
            window = simd_max(window, simd_abs(load(x + start)))
            start += Vector.scalarCount
        }

        return simd_reduce_max(window) * gain > floor
    }

    private typealias Vector = SIMD8<Float>

    private static func load(_ pointer: UnsafePointer<Float>) -> Vector {
        UnsafeRawPointer(pointer).loadUnaligned(as: Vector.self)
    }

    /// Three phases between each pair of samples, sharing each loaded window.
    private static func scan4(
        _ x: UnsafePointer<Float>, count: Int, coefficients c: UnsafePointer<Float>, history: Int, gain: Float, floor: Float
    ) -> Float {
        var peak = Vector()
        var floor = floor
        var n = 0

        while n + Vector.scalarCount <= count {
            guard canExceed(x, at: n, history: history, gain: gain, floor: floor) else {
                n += Vector.scalarCount
                continue
            }

            var y1 = Vector(), y2 = Vector(), y3 = Vector()

            for k in 0 ..< history {
                let v = load(x + n - k)
                y1 += c[k] * v
                y2 += c[history + k] * v
                y3 += c[2 * history + k] * v
            }

            peak = simd_max(peak, simd_max(simd_abs(y1), simd_max(simd_abs(y2), simd_abs(y3))))
            floor = max(floor, simd_reduce_max(peak))
            n += Vector.scalarCount
        }

        var tail = simd_reduce_max(peak)

        while n < count {
            for phase in 0 ..< 3 {
                var y: Float = 0
                for k in 0 ..< history {
                    y += c[phase * history + k] * x[n - k]
                }
                tail = max(tail, abs(y))
            }
            n += 1
        }

        return tail
    }

    private static func scan2(
        _ x: UnsafePointer<Float>, count: Int, coefficients c: UnsafePointer<Float>, history: Int, gain: Float, floor: Float
    ) -> Float {
        var peak = Vector()
        var floor = floor
        var n = 0

        while n + Vector.scalarCount <= count {
            guard canExceed(x, at: n, history: history, gain: gain, floor: floor) else {
                n += Vector.scalarCount
                continue
            }

            var y = Vector()

            for k in 0 ..< history {
                y += c[k] * load(x + n - k)
            }

            peak = simd_max(peak, simd_abs(y))
            floor = max(floor, simd_reduce_max(peak))
            n += Vector.scalarCount
        }

        var tail = simd_reduce_max(peak)

        while n < count {
            var y: Float = 0
            for k in 0 ..< history {
                y += c[k] * x[n - k]
            }
            tail = max(tail, abs(y))
            n += 1
        }

        return tail
    }
}
