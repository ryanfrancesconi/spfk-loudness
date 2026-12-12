// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AudioToolbox
import Foundation
import SPFKAudioBase

/// One analysis: a reader, the meter it feeds, and how much of the source to read.
///
/// Driven one ``advance()`` at a time, so a caller whose reader starves can await a refill between
/// reads.
final class AnalysisSession {
    enum Step {
        /// Frames were measured and more remain.
        case produced
        /// The reader must be refilled before the next read.
        case starved
        case finished
    }

    private let reader: any FrameReader
    private var meter: LoudnessMeter
    /// One allocation, ``channels`` pointing at each channel's stretch of it.
    private let buffer: UnsafeMutablePointer<Float32>
    private let channels: [UnsafeMutablePointer<Float32>]
    private let usesDeclaredChannelLayout: Bool
    private let loops: Bool
    /// Frames to read: the source's length, the looped length, or `.max` for an unknown length.
    private let targetFrames: Int64
    private var framesRead: Int64 = 0

    init(
        reader: any FrameReader,
        clientASBD: AudioStreamBasicDescription,
        loops: Bool,
        minimumDuration: TimeInterval?
    ) {
        let channelCount = Int(clientASBD.mChannelsPerFrame)

        let weights = reader.channelLabels
            .flatMap(ChannelMap.weights(for:))
            .flatMap { $0.count == channelCount ? $0 : nil }

        self.reader = reader
        self.loops = loops
        meter = LoudnessMeter(channelCount: channelCount, sampleRate: clientASBD.mSampleRate, weights: weights)
        usesDeclaredChannelLayout = weights != nil
        let bufferFrames = Int(LoudnessAnalyzer.defaultBufferSize)
        let buffer = UnsafeMutablePointer<Float32>.allocate(capacity: bufferFrames * channelCount)
        self.buffer = buffer
        channels = (0 ..< channelCount).map { buffer + $0 * bufferFrames }

        targetFrames = if loops, let minimumDuration {
            Int64(minimumDuration * clientASBD.mSampleRate)
        } else if reader.lengthInFrames > 0 {
            reader.lengthInFrames
        } else {
            .max
        }
    }

    deinit {
        buffer.deallocate()
    }

    /// Reads one buffer from the source, rewinding a looped source at its end, and measures it.
    func advance() throws -> Step {
        var frames = try reader.read(into: channels, frameCount: LoudnessAnalyzer.defaultBufferSize)

        // A starved read says nothing about the end: the source is read until it is empty.
        if frames == 0, reader.isStarved { return .starved }

        if frames == 0, loops, framesRead < targetFrames {
            try reader.rewind()
            frames = try reader.read(into: channels, frameCount: LoudnessAnalyzer.defaultBufferSize)
        }

        guard frames > 0 else { return .finished }

        framesRead += Int64(frames)
        meter.add(channels.map { UnsafePointer($0) }, frames: Int(frames))

        return framesRead < targetFrames ? .produced : .finished
    }

    var measurement: LoudnessMeasurement {
        LoudnessMeasurement(
            description: LoudnessDescription(
                loudnessIntegrated: meter.integratedLoudness ?? -.infinity,
                loudnessRange: rint(100 * meter.loudnessRange) / 100,
                maxTruePeakLevel: Float32(rint(100 * 20 * log10(meter.truePeak)) / 100),
                maxMomentaryLoudness: meter.maxMomentary.map { rint(100 * $0) / 100 } ?? .nan,
                maxShortTermLoudness: meter.maxShortTerm.map { rint(100 * $0) / 100 } ?? .nan
            ),
            gatingBlocks: meter.gatingBlocks,
            usesDeclaredChannelLayout: usesDeclaredChannelLayout
        )
    }
}
