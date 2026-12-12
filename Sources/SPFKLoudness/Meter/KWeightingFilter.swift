// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import Foundation

/// BS.1770's K-weighting, the high-shelf pre-filter and RLB high-pass, as one fourth-order filter.
///
/// Coefficients follow libebur128's derivation from the sample rate, so any rate is weighted.
struct KWeightingCoefficients {
    let b0, b1, b2, b3, b4: Double
    let a1, a2, a3, a4: Double
    /// The feedback of the sample after next, from the same state: two steps of the recursion in one.
    let p1, p2, p3, p4: Double

    init(sampleRate: Double) {
        var f0 = 1681.974450955533
        let gain = 3.999843853973347
        var q = 0.7071752369554196

        var k = tan(Double.pi * f0 / sampleRate)
        let vh = pow(10.0, gain / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1.0 + k / q + k * k

        let pb0 = (vh + vb * k / q + k * k) / a0
        let pb1 = 2.0 * (k * k - vh) / a0
        let pb2 = (vh - vb * k / q + k * k) / a0
        let pa1 = 2.0 * (k * k - 1.0) / a0
        let pa2 = (1.0 - k / q + k * k) / a0

        f0 = 38.13547087602444
        q = 0.5003270373238773
        k = tan(Double.pi * f0 / sampleRate)
        a0 = 1.0 + k / q + k * k

        let ra1 = 2.0 * (k * k - 1.0) / a0
        let ra2 = (1.0 - k / q + k * k) / a0

        // The high-pass numerator is (1, -2, 1); both sections multiplied into one.
        b0 = pb0
        b1 = -2.0 * pb0 + pb1
        b2 = pb0 - 2.0 * pb1 + pb2
        b3 = pb1 - 2.0 * pb2
        b4 = pb2

        a1 = ra1 + pa1
        a2 = ra2 + pa1 * ra1 + pa2
        a3 = pa1 * ra2 + pa2 * ra1
        a4 = pa2 * ra2

        p1 = a1 * a1 - a2
        p2 = a1 * a2 - a3
        p3 = a1 * a3 - a4
        p4 = a1 * a4
    }
}

/// K-weighting for `Lanes.scalarCount` channels in step, one per lane.
///
/// The recursion is latency-bound, so channels filtered together cost about what one does alone.
/// Samples are taken in pairs, the second computed from the same state as the first, and feedback
/// terms are summed oldest first, so little waits on the previous pair.
struct KWeightingFilter<Lanes: SIMD> where Lanes.Scalar == Double {
    private let c: KWeightingCoefficients
    private var v1 = Lanes(), v2 = Lanes(), v3 = Lanes(), v4 = Lanes()

    init(_ coefficients: KWeightingCoefficients) {
        c = coefficients
    }

    /// Filters `count` frames, lane `l` reading `channels[l]`, and returns each lane's sum of the
    /// squares of the output.
    @inline(__always)
    mutating func sumOfSquares(_ channels: UnsafePointer<UnsafePointer<Float>>, offset: Int, count: Int) -> Lanes {
        var v1 = v1, v2 = v2, v3 = v3, v4 = v4
        var even = Lanes(), odd = Lanes()
        var i = offset
        let end = offset + count

        @inline(__always)
        func input(_ index: Int) -> Lanes {
            var x = Lanes()
            for lane in 0 ..< Lanes.scalarCount {
                x[lane] = Double(channels[lane][index])
            }
            return x
        }

        while i + 1 < end {
            let x0 = input(i)
            let first = x0 - c.a4 * v4 - c.a3 * v3 - c.a2 * v2 - c.a1 * v1
            let y0 = c.b4 * v4 + c.b3 * v3 + c.b2 * v2 + c.b1 * v1 + c.b0 * first
            even += y0 * y0

            let second = input(i + 1) - c.a1 * x0 + c.p4 * v4 + c.p3 * v3 + c.p2 * v2 + c.p1 * v1
            let y1 = c.b4 * v3 + c.b3 * v2 + c.b2 * v1 + c.b1 * first + c.b0 * second
            odd += y1 * y1

            v4 = v2
            v3 = v1
            v2 = first
            v1 = second
            i += 2
        }

        if i < end {
            let v0 = input(i) - c.a4 * v4 - c.a3 * v3 - c.a2 * v2 - c.a1 * v1
            let y = c.b4 * v4 + c.b3 * v3 + c.b2 * v2 + c.b1 * v1 + c.b0 * v0
            even += y * y
            v4 = v3
            v3 = v2
            v2 = v1
            v1 = v0
        }

        self.v1 = Self.flushed(v1)
        self.v2 = Self.flushed(v2)
        self.v3 = Self.flushed(v3)
        self.v4 = Self.flushed(v4)
        return even + odd
    }

    /// Denormal state left by silence after sound is flushed to zero, as libebur128 does.
    private static func flushed(_ value: Lanes) -> Lanes {
        var value = value
        for lane in 0 ..< Lanes.scalarCount where abs(value[lane]) < Double.leastNormalMagnitude {
            value[lane] = 0
        }
        return value
    }
}
