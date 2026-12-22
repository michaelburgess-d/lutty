import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct KeyframesAndMotionTests {
    @Test func easingCurvesEvaluateDeterministicallyAndRespectEndpoints() {
        for easing in KeyframeEasing.allCases {
            var track = KeyframedTrack()
            track.setKeyframe(at: 1.0, value: 10.0, easing: easing)
            track.setKeyframe(at: 3.0, value: 20.0, easing: easing)

            #expect(track.evaluate(at: 0.0, defaultValue: -1) == 10.0)
            #expect(track.evaluate(at: 1.0, defaultValue: -1) == 10.0)
            #expect(track.evaluate(at: 3.0, defaultValue: -1) == 20.0)
            #expect(track.evaluate(at: 5.0, defaultValue: -1) == 20.0)

            let mid = track.evaluate(at: 2.0, defaultValue: -1)
            switch easing {
            case .hold:
                #expect(mid == 10.0)
            case .linear, .easeInOut, .smooth:
                #expect(abs(mid - 15.0) < 1e-6)
            case .easeIn:
                #expect(mid < 12.0 && mid > 10.0)
            case .easeOut:
                #expect(mid > 18.0 && mid < 20.0)
            }
        }

        #expect(KeyframedTrack().evaluate(at: 1.5, defaultValue: 42) == 42)

        // Rising, flat, then falling: a smooth curve must not swing past the flat part.
        var plateau = KeyframedTrack()
        for (time, value) in [(0.0, 0.0), (1, 1), (2, 1), (3, 0)] {
            plateau.setKeyframe(at: time, value: value, easing: .smooth)
        }
        let steps = (0...300).map { plateau.evaluate(at: Double($0) / 100, defaultValue: -1) }
        #expect(steps.allSatisfy { $0 >= -1e-9 && $0 <= 1 + 1e-9 })
        #expect(steps[100...200].allSatisfy { abs($0 - 1) < 1e-9 })
        #expect(zip(steps[0...100], steps[1...101]).allSatisfy { $0 <= $1 + 1e-9 })
        #expect(zip(steps[200...299], steps[201...300]).allSatisfy { $0 >= $1 - 1e-9 })
    }

    @Test func changingAKeyframeKeepsTheOthers() throws {
        var track = KeyframedTrack()
        track.setKeyframe(at: 1, value: 1, easing: .linear)
        let id = try #require(track.keyframes.first?.id)
        track.setKeyframe(at: 1.01, value: 1.5, easing: .easeOut, tolerance: 0.02)
        #expect(track.keyframes.map(\.id) == [id])
        #expect(track.keyframes[0].value == 1.5 && track.keyframes[0].easing == .easeOut)
        track.setKeyframe(at: 2, value: 2, easing: .smooth)
        track.setKeyframe(at: 4, value: 3, easing: .smooth)

        // Cut off the first 1.5 seconds and play the rest twice as fast.
        track.retime { $0 < 1.5 ? nil : ($0 - 1.5) * 0.5 }
        #expect(track.keyframes.map(\.time) == [0.25, 1.25])
        #expect(track.keyframes.map(\.value) == [2, 3])

        track.removeKeyframe(near: 0.26, tolerance: 0.02)
        #expect(track.keyframes.map(\.value) == [3])
        track.removeKeyframe(id: track.keyframes[0].id)
        #expect(track.isEmpty)
    }
}
