// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AVFAudio
import Foundation
import SPFKAudioBase
import SPFKBase

/// Reads a ``SequentialPCMSource`` as Float32 frames, one buffer per channel.
///
/// The source is awaited in ``refill()``; ``read(into:frameCount:)`` serves what that fetched, and
/// reports ``isStarved`` once it is spent. The source cannot seek, so a looped file is replayed
/// from the frames kept on its first pass. Only a short file is looped, which is what bounds that
/// copy.
final class PCMSourceFrameReader: FrameReader {
    /// Frames asked of the source per refill.
    static let refillFrames: UInt32 = 1 << 16

    private let source: any SequentialPCMSource
    private let channelCount: Int
    private let retainsFrames: Bool
    private var chunk: AVAudioPCMBuffer?
    private var chunkFrames = 0
    private var chunkOffset = 0
    private var reachedEnd = false
    /// Each channel's frames from the first pass, for a looped source.
    private var retained: [[Float32]]
    private var replayPosition: Int?

    let lengthInFrames: Int64
    let channelLabels: [AudioChannelLabel]?

    var isStarved: Bool {
        replayPosition == nil && !reachedEnd && chunkOffset >= chunkFrames
    }

    init(source: any SequentialPCMSource, retainsFramesForLooping: Bool) throws {
        let format = source.processingFormat

        guard format.commonFormat == .pcmFormatFloat32 else {
            throw NSError(description: "A PCM source must deliver Float32 samples, not \(format)")
        }

        self.source = source
        channelCount = Int(format.channelCount)
        retainsFrames = retainsFramesForLooping
        retained = Array(repeating: [], count: channelCount)
        lengthInFrames = max(0, source.totalFrameCount)
        channelLabels = format.channelLayout.flatMap { ChannelMap.labels(of: $0.layout) }
    }

    /// Fetches the source's next chunk, or marks its end.
    func refill() async throws {
        let chunk = try chunkBuffer(capacity: Self.refillFrames)
        let frames = try await Int(source.readNextChunk(into: chunk, frameCount: Self.refillFrames))

        chunkFrames = frames
        chunkOffset = 0

        guard frames > 0 else {
            reachedEnd = true
            return
        }

        if retainsFrames {
            for channel in 0 ..< channelCount {
                try copy(channel: channel, from: 0, frames: frames) { source in
                    retained[channel].append(contentsOf: UnsafeBufferPointer(start: source, count: frames))
                }
            }
        }
    }

    func read(into channels: [UnsafeMutablePointer<Float32>], frameCount: UInt32) throws -> UInt32 {
        if let replayPosition {
            return replay(into: channels, frameCount: frameCount, from: replayPosition)
        }

        let frames = min(Int(frameCount), chunkFrames - chunkOffset)

        guard frames > 0 else { return 0 }

        for channel in 0 ..< channelCount {
            try copy(channel: channel, from: chunkOffset, frames: frames) { source in
                channels[channel].update(from: source, count: frames)
            }
        }

        chunkOffset += frames
        return UInt32(frames)
    }

    func rewind() throws {
        guard retainsFrames else {
            throw NSError(description: "A sequential PCM source cannot be rewound")
        }

        replayPosition = 0
    }

    private func replay(into channels: [UnsafeMutablePointer<Float32>], frameCount: UInt32, from position: Int) -> UInt32 {
        let frames = min(Int(frameCount), (retained.first?.count ?? 0) - position)

        guard frames > 0 else { return 0 }

        for channel in 0 ..< channelCount {
            retained[channel].withUnsafeBufferPointer {
                guard let base = $0.baseAddress else { return }
                channels[channel].update(from: base + position, count: frames)
            }
        }

        replayPosition = position + frames
        return UInt32(frames)
    }

    /// Hands `body` one channel's `frames` samples of the current chunk from `offset`, contiguous:
    /// in place for a deinterleaved chunk, gathered for an interleaved one.
    private func copy(channel: Int, from offset: Int, frames: Int, _ body: (UnsafePointer<Float32>) throws -> Void) throws {
        guard let chunk, let data = chunk.floatChannelData else {
            throw NSError(description: "A PCM source delivered no float channel data")
        }

        guard chunk.format.isInterleaved else {
            try body(data[channel] + offset)
            return
        }

        let gathered = UnsafeMutablePointer<Float32>.allocate(capacity: frames)
        defer { gathered.deallocate() }

        var source = data[0] + offset * channelCount + channel
        for i in 0 ..< frames {
            gathered[i] = source.pointee
            source += channelCount
        }

        try body(gathered)
    }

    private func chunkBuffer(capacity: UInt32) throws -> AVAudioPCMBuffer {
        if let chunk, chunk.frameCapacity >= capacity {
            return chunk
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: capacity) else {
            throw NSError(description: "Failed to allocate a \(capacity)-frame PCM buffer")
        }

        chunk = buffer
        return buffer
    }
}
