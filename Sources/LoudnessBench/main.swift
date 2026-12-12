// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AVFAudio
import Foundation
import SPFKAudioBase
import SPFKBase
import SPFKBench
import SPFKLoudness

// Times the loudness meter alone: each file is decoded into memory once, then measured through
// `LoudnessAnalyzer.analyze(pcmSource:)` from that buffer. Build in release.
//
//   spfk-loudness-bench <list of paths> [--iterations N] [--tsv <out.tsv>]
//
// The TSV holds each file's results, so two builds' outputs can be diffed for parity.

/// Serves a decoded buffer in chunks, the way a file reader would.
final class MemoryPCMSource: SequentialPCMSource {
    let buffer: AVAudioPCMBuffer
    private var position: AVAudioFrameCount = 0

    var processingFormat: AVAudioFormat { buffer.format }
    var totalFrameCount: AVAudioFramePosition { AVAudioFramePosition(buffer.frameLength) }

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func readNextChunk(into chunk: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws -> AVAudioFrameCount {
        let frames = min(frameCount, chunk.frameCapacity, buffer.frameLength - position)

        guard frames > 0, let from = buffer.floatChannelData, let to = chunk.floatChannelData else { return 0 }

        for channel in 0 ..< Int(buffer.format.channelCount) {
            to[channel].update(from: from[channel] + Int(position), count: Int(frames))
        }

        chunk.frameLength = frames
        position += frames
        return frames
    }
}

func decode(_ url: URL) throws -> AVAudioPCMBuffer {
    let file = try AVAudioFile(forReading: url)

    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw NSError(description: "Failed to allocate a \(file.length)-frame buffer")
    }

    try file.read(into: buffer)
    return buffer
}

func value(_ number: (some BinaryFloatingPoint)?) -> String {
    guard let number, number.isFinite else { return "" }
    return String(format: "%.2f", Double(number))
}

/// Decodes `path` and times the meter on it, all within one isolation domain.
nonisolated func measureFile(path: String, iterations: Int) async throws -> (seconds: Double, meterMs: Double, row: String) {
    let decodeStart = DispatchTime.now().uptimeNanoseconds
    let buffer = try decode(URL(fileURLWithPath: path))
    let decodeMs = Double(DispatchTime.now().uptimeNanoseconds - decodeStart) / 1_000_000

    var result: LoudnessDescription?

    let samples = try await sample(iterations: iterations, prepare: { MemoryPCMSource(buffer: buffer) }) { source in
        result = try await LoudnessAnalyzer.analyze(pcmSource: source)
    }

    let seconds = Double(buffer.frameLength) / buffer.format.sampleRate

    let row = [
        path, String(format: "%.3f", seconds), "\(buffer.format.channelCount)", "\(Int(buffer.format.sampleRate))",
        String(format: "%.1f", decodeMs), String(format: "%.2f", samples.median),
        value(result?.loudnessIntegrated), value(result?.loudnessRange), value(result?.maxTruePeakLevel),
        value(result?.maxMomentaryLoudness), value(result?.maxShortTermLoudness),
    ].joined(separator: "\t")

    return (seconds, samples.median, row)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var iterations = 3
var tsvPath: String?

while let flag = arguments.firstIndex(where: { $0.hasPrefix("--") }), flag + 1 < arguments.count {
    switch arguments[flag] {
    case "--iterations": iterations = Int(arguments[flag + 1]) ?? iterations
    case "--tsv": tsvPath = arguments[flag + 1]
    default: break
    }

    arguments.removeSubrange(flag ... flag + 1)
}

guard let listPath = arguments.first else {
    print("usage: spfk-loudness-bench <list of paths> [--iterations N] [--tsv <out.tsv>]")
    exit(2)
}

let paths = try String(contentsOfFile: listPath, encoding: .utf8)
    .split(separator: "\n").map(String.init).filter { !$0.isEmpty }

var rows = ["path\tseconds\tchannels\trate\tdecode_ms\tmeter_ms\tI\tLRA\tTP\tmaxM\tmaxS"]
var meterMedians: [Double] = []
var audioSeconds = 0.0
var failures = 0

section("Loudness meter, \(paths.count) files, median of \(iterations)")

for path in paths {
    do {
        let file = try await measureFile(path: path, iterations: iterations)
        audioSeconds += file.seconds
        meterMedians.append(file.meterMs)
        rows.append(file.row)
    } catch {
        failures += 1
        print("  failed: \(path): \(error)")
    }
}

if let tsvPath {
    try (rows.joined(separator: "\n") + "\n").write(toFile: tsvPath, atomically: true, encoding: .utf8)
}

let total = meterMedians.reduce(0, +)
let sorted = meterMedians.sorted()

print(String(format: "  files %d (failed %d), audio %.0f s", meterMedians.count, failures, audioSeconds))
print(String(format: "  meter total %.0f ms, median per file %.2f ms, %.0fx real time", total, sorted.isEmpty ? 0 : sorted[sorted.count / 2], audioSeconds * 1000 / max(total, 1)))
