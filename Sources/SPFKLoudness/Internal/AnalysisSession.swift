// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AudioToolbox
import Foundation
import SPFKAudioBase
import SPFKLoudnessC

/// One analysis: the libebur128 state and what it has measured.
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
    private let state: UnsafeMutablePointer<ebur128_state>
    private let buffer: UnsafeMutablePointer<Float32>
    private let channelCount: UInt32
    private let usesDeclaredChannelLayout: Bool
    private let loops: Bool
    /// Frames to read: the source's length, the looped length, or `.max` for an unknown length.
    private let targetFrames: Int64
    /// libebur128's own rounding of 100 ms, so each interval ends on one of its block boundaries.
    private let reportIntervalFrames: UInt32

    private var framesRead: Int64 = 0
    /// Frames remaining before the next 100 ms boundary.
    private var neededFrames: UInt32
    /// 100 ms intervals fed so far. From the fourth on, each completes a gating block.
    private var intervalsCompleted = 0
    private var maxMomentary: Float64?
    private var maxShortTerm: Float64?
    private var gatingBlocks = LoudnessGatingBlocks()

    init(
        reader: any FrameReader,
        clientASBD: AudioStreamBasicDescription,
        loops: Bool,
        minimumDuration: TimeInterval?
    ) throws {
        state = try LoudnessAnalyzer.createEBUR128State(
            channelCount: clientASBD.mChannelsPerFrame,
            sampleRate: clientASBD.mSampleRate
        )

        let channelMap = reader.channelLabels
            .flatMap(ChannelMap.ebur128Channels(for:))
            .flatMap { $0.count == Int(clientASBD.mChannelsPerFrame) ? $0 : nil }

        for (index, channel) in (channelMap ?? []).enumerated() {
            ebur128_set_channel(state, UInt32(index), channel)
        }

        self.reader = reader
        self.loops = loops
        channelCount = clientASBD.mChannelsPerFrame
        usesDeclaredChannelLayout = channelMap != nil
        buffer = .allocate(capacity: Int(LoudnessAnalyzer.defaultBufferSize * clientASBD.mChannelsPerFrame))

        reportIntervalFrames = (UInt32(clientASBD.mSampleRate) + 5) / 10
        neededFrames = reportIntervalFrames

        targetFrames = if loops, let minimumDuration {
            Int64(minimumDuration * clientASBD.mSampleRate)
        } else if reader.lengthInFrames > 0 {
            reader.lengthInFrames
        } else {
            .max
        }
    }

    deinit {
        var state: UnsafeMutablePointer<ebur128_state>? = state
        ebur128_destroy(&state)
        buffer.deallocate()
    }

    /// Reads one buffer from the source, rewinding a looped source at its end, and measures it.
    func advance() throws -> Step {
        var frames = try reader.read(into: buffer, frameCount: LoudnessAnalyzer.defaultBufferSize)

        // A starved read says nothing about the end: the source is read until it is empty.
        if frames == 0, reader.isStarved { return .starved }

        if frames == 0, loops, framesRead < targetFrames {
            try reader.rewind()
            frames = try reader.read(into: buffer, frameCount: LoudnessAnalyzer.defaultBufferSize)
        }

        guard frames > 0 else { return .finished }

        framesRead += Int64(frames)
        measure(frames: frames)

        return framesRead < targetFrames ? .produced : .finished
    }

    /// Feeds `frames` from ``buffer`` to libebur128 in 100 ms segments, reading momentary and
    /// short-term loudness at each boundary.
    private func measure(frames: UInt32) {
        var remaining = frames
        var pushed: UInt32 = 0

        while remaining >= neededFrames {
            ebur128_add_frames_float(state, buffer + Int(pushed * channelCount), Int(neededFrames))

            var momentary: Float64 = 0
            ebur128_loudness_momentary(state, &momentary)

            // The momentary window is the gating block libebur128 has just computed, over the same
            // 400 ms, so it is kept on the same absolute gate.
            intervalsCompleted += 1

            if intervalsCompleted >= 4, momentary.isFinite {
                let energy = LoudnessGatingBlocks.energy(loudness: momentary)

                if energy >= LoudnessGatingBlocks.absoluteGate {
                    gatingBlocks.energies.append(energy)
                }
            }

            if !momentary.isInfinite, momentary <= 0 {
                maxMomentary = max(maxMomentary ?? momentary, momentary)
            }

            var shortTerm: Float64 = 0
            ebur128_loudness_shortterm(state, &shortTerm)

            if !shortTerm.isInfinite, shortTerm <= 0 {
                maxShortTerm = max(maxShortTerm ?? shortTerm, shortTerm)
            }

            remaining -= neededFrames
            pushed += neededFrames
            neededFrames = reportIntervalFrames
        }

        if remaining > 0 {
            ebur128_add_frames_float(state, buffer + Int(pushed * channelCount), Int(remaining))
            neededFrames -= remaining
        }
    }

    var measurement: LoudnessMeasurement {
        LoudnessMeasurement(
            description: description,
            gatingBlocks: gatingBlocks,
            usesDeclaredChannelLayout: usesDeclaredChannelLayout
        )
    }

    /// The highest of libebur128's per-channel true peaks, each never below that channel's sample peak.
    private var truePeak: Float64 {
        var peak: Float64 = 0

        for channel in 0 ..< channelCount {
            var value: Float64 = 0

            if ebur128_true_peak(state, channel, &value) == Int32(EBUR128_SUCCESS.rawValue) {
                peak = max(peak, value)
            }
        }

        return peak
    }

    private var description: LoudnessDescription {
        var il: Float64 = 0
        ebur128_loudness_global(state, &il)
        il = rint(100 * il) / 100

        var lra: Float64 = 0
        ebur128_loudness_range(state, &lra)
        lra = rint(100 * lra) / 100

        return LoudnessDescription(
            loudnessIntegrated: il,
            loudnessRange: lra,
            maxTruePeakLevel: Float32(rint(100 * 20 * log10(truePeak)) / 100),
            maxMomentaryLoudness: maxMomentary.map { rint(100 * $0) / 100 } ?? .nan,
            maxShortTermLoudness: maxShortTerm.map { rint(100 * $0) / 100 } ?? .nan
        )
    }
}
