# SPFKLoudness

[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-loudness)](https://github.com/ryanfrancesconi/spfk-loudness/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-loudness%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-loudness)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-loudness%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-loudness)

Loudness measurement to the [EBU R128](https://tech.ebu.ch/docs/r/r128.pdf) standard for audio
files: integrated loudness, loudness range, true peak, and maximum momentary and short-term
loudness. Measurement is pure Swift, a port of the parts of
[libebur128](https://github.com/jiixyj/libebur128) (MIT) it needs, with Core Audio decoding, so any
format Core Audio reads can be measured.

## Features

- Measure a file with `LoudnessDescription(parsing:)`
- Measure decoded audio from a `SequentialPCMSource`, for containers Core Audio cannot open or
  tracks other than the first
- Measure a set of files as one program, such as an album, with `LoudnessGatingBlocks`
- Compute the gain that brings a file to a LUFS or peak target with `NormalizeAnalyzer`, optionally
  limited by a true-peak ceiling and a maximum gain
- Channels are weighted by the file's declared channel layout

## Usage

```swift
import SPFKAudioBase
import SPFKLoudness

let loudness = try await LoudnessDescription(parsing: url)
// loudness.loudnessIntegrated (LUFS), loudness.maxTruePeakLevel (dBTP), ...
```

```swift
let tracks = try urls.map { try LoudnessAnalyzer.measure(url: $0, minimumDuration: 5) }
let albumLUFS = LoudnessGatingBlocks.integratedLoudness(of: tracks.map(\.gatingBlocks))
```

```swift
let normalize = try await NormalizeAnalyzer.analyze(url: url, options: NormalizeOptions(mode: .lufs))
// normalize.gain is a linear multiplier
```

## Concurrency

Swift 6 language mode with strict concurrency checking. Decoding is synchronous: the URL entry
points, `async` ones included, block their thread for the whole decode, so call them from a task
off the main actor. The `SequentialPCMSource` entry points suspend only to await the source between
reads. Cancellation is polled in the decode loop, from the calling task by default or from an
`isCancelled` closure passed in, and throws `CancellationError`.

## Notes

- Values outside the representable range are returned as `nil`.
- Files shorter than 2.5 seconds are looped in memory so the integrated measurement is stable.
- With no channel layout declared, WAV channel order is assumed.
- `NormalizeAnalyzer` throws when a file cannot be read. A silent file returns unity gain.
- `LoudnessDescription` is declared in spfk-audio-base, so code that only stores or displays
  loudness does not need this package.
- A benchmark executable times the meter on decoded audio and writes each file's results, so two
  builds can be compared for speed and agreement. Build it in release.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
