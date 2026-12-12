// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import Foundation
import Testing

@testable import SPFKLoudness

/// The meter against libebur128 1.2.4's results for the same generated signals, fed in uneven
/// chunks so blocks and the true-peak history are split across calls.
@Suite
final class LoudnessMeterReferenceTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let sampleRate: Double
        let channels: Int
        let seconds: Double
        /// libebur128's integrated loudness, loudness range, true peak (linear, the largest channel's),
        /// and the largest momentary and short-term loudness read at each 100 ms boundary.
        let integrated: Double
        let range: Double
        let truePeak: Double
        let maxMomentary: Double
        let maxShortTerm: Double

        var testDescription: String { "\(Int(sampleRate)) Hz, \(channels) ch, \(seconds) s" }
    }

    static let cases = [
        Case(sampleRate: 44100, channels: 2, seconds: 12, integrated: -2.8789121861239027, range: 0.67682113992633264,
             truePeak: 1.4519788026809692, maxMomentary: -0.2836537982034753, maxShortTerm: -3.5482020548730602),
        Case(sampleRate: 48000, channels: 1, seconds: 7.35, integrated: -6.0933439621064753, range: 2.0766361476322359,
             truePeak: 1.4855263233184814, maxMomentary: -2.4985302399288307, maxShortTerm: -6.5366688117544767),
        Case(sampleRate: 11025, channels: 2, seconds: 9, integrated: -3.336097102984577, range: 0.68406150206132654,
             truePeak: 1.4499222040176392, maxMomentary: -0.09334927558075759, maxShortTerm: -3.953545923363837),
        Case(sampleRate: 88200, channels: 2, seconds: 5, integrated: -2.5004778800058869, range: 0.2089826034730029,
             truePeak: 1.5129020214080811, maxMomentary: -0.19535026548226947, maxShortTerm: -3.5088054879885244),
        Case(sampleRate: 96000, channels: 2, seconds: 5, integrated: -2.4984579256254662, range: 0.20846678820858155,
             truePeak: 1.6582158803939819, maxMomentary: -0.17261848062897678, maxShortTerm: -3.5084162460598782),
        Case(sampleRate: 192_000, channels: 1, seconds: 4, integrated: -5.6598178920939883, range: 0.041551361152850852,
             truePeak: 0.89999812841415405, maxMomentary: -2.4151482300723934, maxShortTerm: -7.2528267654415925),
        Case(sampleRate: 48000, channels: 6, seconds: 6, integrated: 1.5811228329266145, range: 0.50397134394243825,
             truePeak: 1.500688910484314, maxMomentary: -0.24430019269330161, maxShortTerm: -0.039854423395045691),
        Case(sampleRate: 44100, channels: 2, seconds: 0.25, integrated: -.infinity, range: 0,
             truePeak: 1.3880379199981689, maxMomentary: -2.5760307892508445, maxShortTerm: -11.326643423167845),
    ]

    /// Bursts of noise and tones at varying levels, with silences, so gates, maxima and
    /// inter-sample peaks all have something to find. Deterministic.
    static func signal(_ c: Case) -> [[Float]] {
        let frames = Int(c.seconds * c.sampleRate)
        var channels = [[Float]](repeating: [Float](repeating: 0, count: frames), count: c.channels)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15

        func noise() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: seed >> 11) % 2_000_000) / 1_000_000 - 1
        }

        for frame in 0 ..< frames {
            let t = Double(frame) / c.sampleRate
            let section = Int(t / 0.7) % 5
            let level: Float = [0.9, 0.05, 0.4, 0, 0.7][section]

            for channel in 0 ..< c.channels {
                let tone = Float(sin(2 * Double.pi * (c.sampleRate / 4.1) * t + Double(channel)))
                let value = section == 2 ? tone : (section == 4 ? 0.5 * tone + 0.5 * noise() : noise())
                channels[channel][frame] = level * value
            }
        }

        return channels
    }

    static let chunkSizes = [1000, 7777, 4410, 123, 19200]

    /// Equal, or within summation-order rounding of each other.
    static func close(_ a: Double, _ b: Double) -> Bool {
        a == b || abs(a - b) < 1e-9
    }

    @Test(arguments: cases)
    func matchesLibebur128(_ c: Case) {
        let signal = Self.signal(c)
        let frames = signal[0].count

        let channels = signal.map { samples in
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            buffer.initialize(from: samples, count: frames)
            return buffer
        }
        defer { channels.forEach { $0.deallocate() } }

        var meter = LoudnessMeter(channelCount: c.channels, sampleRate: c.sampleRate)
        var position = 0
        var chunk = 0

        while position < frames {
            let length = min(Self.chunkSizes[chunk % Self.chunkSizes.count], frames - position)
            meter.add(channels.map { UnsafePointer($0 + position) }, frames: length)
            position += length
            chunk += 1
        }

        let integrated = meter.integratedLoudness ?? -.infinity

        #expect(integrated == rint(100 * c.integrated) / 100, "integrated \(integrated) vs \(c.integrated)")
        #expect(Self.close(meter.loudnessRange, c.range), "range \(meter.loudnessRange) vs \(c.range)")
        #expect(abs(meter.truePeak - c.truePeak) <= 1e-6 * c.truePeak, "true peak \(meter.truePeak) vs \(c.truePeak)")
        #expect(Self.close(meter.maxMomentary ?? -.infinity, c.maxMomentary), "momentary \(String(describing: meter.maxMomentary)) vs \(c.maxMomentary)")
        #expect(Self.close(meter.maxShortTerm ?? -.infinity, c.maxShortTerm), "short-term \(String(describing: meter.maxShortTerm)) vs \(c.maxShortTerm)")
    }
}
