// Copyright Ryan Francesconi. All Rights Reserved.

import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKBase
import SPFKBaseTesting
import SPFKTesting
import Testing

@testable import SPFKLoudness

@Suite(.tags(.file))
final class LoudnessCancellationTests: TestCaseModel {
    @Test("analyze throws CancellationError on a later poll, not only the first")
    func analyzeHonorsCancellation() throws {
        let url = TestBundleResources.shared.tabla_wav

        // Looping the fixture guarantees several decode iterations whatever its own length,
        // so firing on the third poll proves the check runs per iteration rather than once.
        let minimumDuration = try AVAudioFile(forReading: url).duration * 4
        let counter = Locked(0)

        #expect(throws: CancellationError.self) {
            try LoudnessAnalyzer.analyze(
                url: url,
                minimumDuration: minimumDuration,
                isCancelled: { counter.increment() >= 3 }
            )
        }

        #expect(counter.value == 3)
    }

    @Test("analyze completes normally when isCancelled never fires")
    func analyzeCompletesWhenNotCancelled() throws {
        let result = try LoudnessAnalyzer.analyze(
            url: TestBundleResources.shared.tabla_wav,
            minimumDuration: nil,
            isCancelled: { false }
        )
        #expect(result.isValid)
    }

    @Test("NormalizeAnalyzer throws CancellationError for a cancelled run, and another error for an unreadable file")
    func normalizeDistinguishesCancellation() async throws {
        let missing = URL(fileURLWithPath: "/tmp/does_not_exist_\(UUID().uuidString).wav")
        await #expect {
            try await NormalizeAnalyzer.analyze(url: missing, options: NormalizeOptions())
        } throws: { !($0 is CancellationError) }

        // A cancelled task must not be reported as a measurement of unity gain.
        let url = TestBundleResources.shared.tabla_wav
        let task = Task {
            try await NormalizeAnalyzer.analyze(url: url, options: NormalizeOptions(mode: .lufs))
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}

