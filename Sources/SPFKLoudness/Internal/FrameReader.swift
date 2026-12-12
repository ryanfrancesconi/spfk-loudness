// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AudioToolbox
import Foundation

/// Supplies Float32 frames, one buffer per channel, to an ``AnalysisSession``.
protocol FrameReader: AnyObject {
    /// Frames in the source, or 0 when it cannot be known before reading.
    var lengthInFrames: Int64 { get }

    /// The label of each channel, in order, or `nil` when the source declares no layout.
    var channelLabels: [AudioChannelLabel]? { get }

    /// Reads up to `frameCount` frames, channel `c` into `channels[c]`, and returns how many were
    /// written; 0 at the end, or when ``isStarved``.
    func read(into channels: [UnsafeMutablePointer<Float32>], frameCount: UInt32) throws -> UInt32

    /// Whether a read returned 0 only because the reader must be refilled, which is awaited between
    /// reads.
    var isStarved: Bool { get }

    /// Restarts reading from the first frame, for a short file that is looped.
    func rewind() throws
}
