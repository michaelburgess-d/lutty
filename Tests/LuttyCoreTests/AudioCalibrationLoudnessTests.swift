import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 2, outputChannels: 2,
                                           ceilingDB: -2, sourceLayout: nil, aac: nil)

/// Scripted encoder: the decoded loudness sits `offset` below the reference and moves `response` LU per
/// decibel of gain. The decoded peak sits `crest` above it until the limiter, which lets the encoder
/// overshoot its ceiling by 0.3 dB, holds it lower at a cost of `loss` LU per decibel held.
private func search(offset: Double, response: Double = 1, crest: Double, loss: Double = 0.8, reference: Double)
    async throws -> (chosen: AudioCodecCeiling.Candidate?, tried: Int, shortfall: Double?) {
    var tried = 0
    var shortfall: Double?
    let chosen = try await AudioCodecCeiling.selectCandidate(
        delivery: delivery, gain: 1, referenceLUFS: reference, loudnessShortfall: { shortfall = $0 }
    ) { candidate, _ in
        tried += 1
        let gainDB = 20 * log10(candidate.gain)
        // The limiter holds peaks 0.3 dB over its ceiling, the encoder's overshoot, and each decibel
        // of peak reduction costs `loss` dB of loudness.
        let raw = reference - offset + response * gainDB
        let held = max(0, raw + crest - (candidate.limiterCeilingDB + 0.3))
        let lufs = raw - loss * held
        return (raw + crest - held, lufs)
    }
    return (chosen, tried, shortfall)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func calibrationCorrectsCodecLoudnessBeyondOneDecibel() async throws {
    // A 2 LU codec shortfall with ample headroom, as 96 kbps AAC measured on broadband noise.
    let broadband = try await search(offset: 2, crest: -12, reference: -14)
    let gain = try #require(broadband.chosen?.gain)
    #expect(abs(20 * log10(gain) - 2) < AudioCodecCeiling.loudnessTolerance)
    #expect(broadband.tried <= 3 && broadband.shortfall == nil)

    // A response below one decibel per decibel takes the measured slope, still within the attempts.
    let shallow = try await search(offset: 1.5, response: 0.7, crest: -12, reference: -14)
    #expect(shallow.chosen != nil && shallow.tried <= 4 && shallow.shortfall == nil, "took \(shallow.tried) encodes")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func calibrationReportsALoudnessTargetTheCeilingPrevents() async throws {
    // Peaks 13 dB above the loudness, as after an SBR overshoot, and a −2 dBTP ceiling: −14 LUFS would
    // need −1 dBTP. The ceiling wins, the verified candidate is used, and the shortfall is reported.
    // The programme's loudness lives in those peaks, so each decibel the limiter holds costs a full LU.
    let blocked = try await search(offset: 3, crest: 13, loss: 1, reference: -14)
    #expect(blocked.chosen != nil)
    #expect(blocked.tried <= AudioCodecCeiling.attempts)
    let shortfall = try #require(blocked.shortfall)
    #expect(shortfall > AudioCodecCeiling.loudnessReachedLU)
}
