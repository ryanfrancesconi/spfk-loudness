// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import Accelerate
import AVFAudio
import Foundation
import SPFKBase
import SPFKBaseTesting
import Testing

@testable import SPFKLoudness

@Suite(.tags(.file))
final class LoudnessTruePeakTests: BinTestCase {
    enum Signal: String, CaseIterable, CustomTestStringConvertible {
        /// One sample at 0.9, the rest silence.
        case click
        /// A linear sweep at 0.9 from 20 Hz to 95% of Nyquist.
        case sweep
        /// A sine at fs/4 with a 45° phase offset: every sample lands at 0.707 of the amplitude.
        case quarterRateSine

        var testDescription: String { rawValue }
    }

    static let amplitude: Float = 0.9
    static let duration: Double = 2

    static func samples(_ signal: Signal, sampleRate: Double) -> [Float] {
        let count = Int(duration * sampleRate)

        switch signal {
        case .click:
            var samples = [Float](repeating: 0, count: count)
            samples[count / 2] = amplitude
            return samples

        case .sweep:
            let start = 20.0
            let end = 0.95 * sampleRate / 2
            return (0 ..< count).map { n in
                let t = Double(n) / sampleRate
                let phase = 2 * Double.pi * (start * t + (end - start) * t * t / (2 * duration))
                return amplitude * Float(sin(phase))
            }

        case .quarterRateSine:
            return (0 ..< count).map { n in
                amplitude * Float(sin(Double.pi / 2 * Double(n) + Double.pi / 4))
            }
        }
    }

    /// Writes `samples` as a mono 16-bit WAV and returns its URL and the peak of what was written.
    func write(_ samples: [Float], sampleRate: Double, name: String) throws -> (url: URL, samplePeakdB: Float) {
        let url = bin.appendingPathComponent("\(name).wav")

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]

        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        let channel = try #require(buffer.floatChannelData?[0])
        samples.withUnsafeBufferPointer {
            guard let base = $0.baseAddress else { return }
            channel.update(from: base, count: samples.count)
        }

        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        }

        let readBack = try AVAudioFile(forReading: url)
        let readBuffer = try #require(AVAudioPCMBuffer(pcmFormat: readBack.processingFormat, frameCapacity: AVAudioFrameCount(readBack.length)))
        try readBack.read(into: readBuffer)
        let readChannel = try #require(readBuffer.floatChannelData?[0])

        var peak: Float = 0
        vDSP_maxmgv(readChannel, 1, &peak, vDSP_Length(readBuffer.frameLength))

        return (url, 20 * log10(peak))
    }

    @Test(arguments: Signal.allCases, [44100.0, 48000.0])
    func truePeakIsNeverBelowTheSamplePeak(signal: Signal, sampleRate: Double) throws {
        let (url, samplePeakdB) = try write(Self.samples(signal, sampleRate: sampleRate), sampleRate: sampleRate, name: "\(signal)-\(Int(sampleRate))")

        let truePeak = try #require(LoudnessAnalyzer.analyze(url: url).maxTruePeakLevel)

        #expect(truePeak >= samplePeakdB - 0.01, "true peak \(truePeak) dBTP, sample peak \(samplePeakdB) dBFS")
    }

    /// EBU Tech 3341 V4, Table 1: the true-peak reading is within +0.2/-0.4 dB.
    @Test(arguments: [44100.0, 48000.0])
    func findsTheInterSamplePeakOfAQuarterRateSine(sampleRate: Double) throws {
        let (url, samplePeakdB) = try write(Self.samples(.quarterRateSine, sampleRate: sampleRate), sampleRate: sampleRate, name: "sine-\(Int(sampleRate))")

        let truePeak = try #require(LoudnessAnalyzer.analyze(url: url).maxTruePeakLevel)
        let expected = 20 * log10(Self.amplitude)

        #expect(samplePeakdB < expected - 2.9)
        #expect(truePeak <= expected + 0.2, "true peak \(truePeak) dBTP, amplitude \(expected) dBFS")
        #expect(truePeak >= expected - 0.4, "true peak \(truePeak) dBTP, amplitude \(expected) dBFS")
    }
}
