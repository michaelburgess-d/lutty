import Foundation
import LuttyFoundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FrameSamplingTests {
    @Test func pointTargetReturnsExactTargetTime() throws {
        let point = FrameTarget(time: 42.375, start: nil, end: nil, cueIDs: [], label: nil, sourceTime: true)
        let options = FrameOptions()
        let result = try FrameSampling.times(target: point, options: options)
        #expect(result == [42.375])
    }

    @Test func rejectsInvalidTargetsAndOptions() {
        let validRange = FrameTarget(time: 5.0, start: 0.0, end: 10.0, cueIDs: [], label: nil, sourceTime: true)
        let defaultOptions = FrameOptions()

        let badTargets = [
            FrameTarget(time: .nan, start: nil, end: nil, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: .infinity, start: 0.0, end: 10.0, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: 0.0, end: nil, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: nil, end: 10.0, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: 10.0, end: 10.0, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: 12.0, end: 10.0, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: .nan, end: 10.0, cueIDs: [], label: nil, sourceTime: false),
            FrameTarget(time: 5.0, start: 0.0, end: .infinity, cueIDs: [], label: nil, sourceTime: false),
        ]
        for target in badTargets {
            #expect(throws: LuttyError.self) {
                _ = try FrameSampling.times(target: target, options: defaultOptions)
            }
        }

        var zeroCount = FrameOptions()
        zeroCount.count = 0
        #expect(throws: LuttyError.self) {
            _ = try FrameSampling.times(target: validRange, options: zeroCount)
        }

        var unknownDist = FrameOptions()
        unknownDist.distribution = "exponential"
        #expect(throws: LuttyError.self) {
            _ = try FrameSampling.times(target: validRange, options: unknownDist)
        }

        for badSigma in [0.0, -0.5, Double.nan, Double.infinity] {
            var options = FrameOptions()
            options.distribution = "normal"
            options.sigma = badSigma
            #expect(throws: LuttyError.self) {
                _ = try FrameSampling.times(target: validRange, options: options)
            }
        }
    }

    @Test func deterministicUniformMatchesBinMidpoints() throws {
        // Sintel Cue 19: midpoint 340.375, around 2.5 -> [337.875, 342.875), count 5.
        let target = FrameTarget(
            time: 340.375,
            start: 337.875,
            end: 342.875,
            cueIDs: [19],
            label: nil,
            sourceTime: true
        )
        var options = FrameOptions()
        options.count = 5
        options.distribution = "uniform"

        let times = try FrameSampling.times(target: target, options: options)
        let expected = [338.375, 339.375, 340.375, 341.375, 342.375]
        #expect(times.count == expected.count)
        for (actual, want) in zip(times, expected) {
            #expect(abs(actual - want) < 1e-12)
        }

        options.count = 1
        let single = try FrameSampling.times(target: target, options: options)
        #expect(single.count == 1)
        #expect(abs(single[0] - 340.375) < 1e-12)
    }

    @Test func deterministicTruncatedNormalMatchesSymmetricQuantilesAndCustomSigma() throws {
        // Sintel Cue 19: midpoint 340.375, around 2.5 -> [337.875, 342.875), count 5, default sigma = 5 / 6.
        let target = FrameTarget(
            time: 340.375,
            start: 337.875,
            end: 342.875,
            cueIDs: [19],
            label: nil,
            sourceTime: true
        )
        var options = FrameOptions()
        options.count = 5
        options.distribution = "normal"

        let times = try FrameSampling.times(target: target, options: options)
        #expect(times.count == 5)
        // Odd count on symmetric window includes exact centre.
        #expect(times[2] == 340.375)
        // Symmetry around centre.
        #expect(abs((times[0] + times[4]) - 2.0 * 340.375) < 1e-12)
        #expect(abs((times[1] + times[3]) - 2.0 * 340.375) < 1e-12)
        // Strictly inside [start, end) and strictly ascending.
        #expect(times.allSatisfy { $0 >= 337.875 && $0 < 342.875 })
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        // Matches expected continuous quantiles (and 24fps rounded reference values).
        let expectedContinuous = [339.3121, 339.9393, 340.375, 340.8107, 341.4379]
        for (actual, want) in zip(times, expectedContinuous) {
            #expect(abs(actual - want) < 1e-3)
        }

        // Smaller sigma pulls outer picks closer to centre than default sigma.
        var tight = options
        tight.sigma = 0.25
        let tightTimes = try FrameSampling.times(target: target, options: tight)
        #expect(tightTimes[2] == 340.375)
        #expect(abs(tightTimes[0] - 340.375) < abs(times[0] - 340.375))
        #expect(abs(tightTimes[4] - 340.375) < abs(times[4] - 340.375))

        // Extreme wide sigma converges smoothly to uniform bin midpoints without numerical breakdown.
        var wide = options
        wide.sigma = 1e6
        let wideTimes = try FrameSampling.times(target: target, options: wide)
        var uniformOptions = FrameOptions()
        uniformOptions.count = 5
        uniformOptions.distribution = "uniform"
        let uniformTimes = try FrameSampling.times(target: target, options: uniformOptions)
        for (w, u) in zip(wideTimes, uniformTimes) {
            #expect(abs(w - u) < 1e-6)
        }

        // Extreme small sigma stays finite and inside [start, end).
        var tiny = options
        tiny.sigma = 1e-6
        let tinyTimes = try FrameSampling.times(target: target, options: tiny)
        #expect(tinyTimes.allSatisfy { $0.isFinite && $0 >= 337.875 && $0 < 342.875 })
        #expect(abs(tinyTimes[0] - 340.375) < 1e-4)
        #expect(abs(tinyTimes[4] - 340.375) < 1e-4)
    }

    @Test func truncatedNormalRespectsAsymmetricAndClippedWindows() throws {
        // Clipped at zero: point at 1.0, window clipped to [0.0, 3.5).
        let clipped = FrameTarget(time: 1.0, start: 0.0, end: 3.5, cueIDs: [], label: nil, sourceTime: true)
        var options = FrameOptions()
        options.count = 5
        options.distribution = "normal"

        let clippedTimes = try FrameSampling.times(target: clipped, options: options)
        #expect(clippedTimes.count == 5)
        #expect(clippedTimes.allSatisfy { $0 >= 0.0 && $0 < 3.5 })
        #expect(zip(clippedTimes, clippedTimes.dropFirst()).allSatisfy { $0 < $1 })
        // Median pick is pulled toward 1.0 rather than the geometric midpoint 1.75.
        #expect(clippedTimes[2] < 1.5)

        // Half-normal reaction window: anchor at start (10.0), range [10.0, 12.0).
        let reaction = FrameTarget(time: 10.0, start: 10.0, end: 12.0, cueIDs: [], label: nil, sourceTime: true)
        let reactionTimes = try FrameSampling.times(target: reaction, options: options)
        #expect(reactionTimes.allSatisfy { $0 >= 10.0 && $0 < 12.0 })
        #expect(reactionTimes[2] < 10.75)

        // Target time outside [start, end] gracefully centres on midpoint.
        let rangeOnly = FrameTarget(time: 0.0, start: 60.0, end: 120.0, cueIDs: [], label: nil, sourceTime: true)
        let rangeTimes = try FrameSampling.times(target: rangeOnly, options: options)
        #expect(rangeTimes[2] == 90.0)
    }

    @Test func seededRandomSamplingIsRepeatableSortedAndDistributionAware() throws {
        let target = FrameTarget(time: 50.0, start: 40.0, end: 60.0, cueIDs: [], label: nil, sourceTime: true)

        for distribution in ["uniform", "normal"] {
            var seededA = FrameOptions()
            seededA.count = 12
            seededA.distribution = distribution
            seededA.seed = 42

            var seededB = seededA
            seededB.seed = 43

            var seedZero = seededA
            seedZero.seed = 0

            var deterministic = seededA
            deterministic.seed = nil

            let first = try FrameSampling.times(target: target, options: seededA)
            let replay = try FrameSampling.times(target: target, options: seededA)
            let otherSeed = try FrameSampling.times(target: target, options: seededB)
            let zeroResult = try FrameSampling.times(target: target, options: seedZero)
            let detResult = try FrameSampling.times(target: target, options: deterministic)

            #expect(first == replay)
            #expect(first != otherSeed)
            #expect(first != detResult)
            #expect(zeroResult.count == 12)
            #expect(first.allSatisfy { $0 >= 40.0 && $0 < 60.0 })
            #expect(first == first.sorted())
            #expect(zeroResult.allSatisfy { $0 >= 40.0 && $0 < 60.0 })
            #expect(zeroResult == zeroResult.sorted())
        }

        // Seeded normal draws concentrate closer to the centre than seeded uniform draws.
        var manyUniform = FrameOptions()
        manyUniform.count = 200
        manyUniform.distribution = "uniform"
        manyUniform.seed = 777

        var manyNormal = manyUniform
        manyNormal.distribution = "normal"

        let uniformSamples = try FrameSampling.times(target: target, options: manyUniform)
        let normalSamples = try FrameSampling.times(target: target, options: manyNormal)
        let meanUniformDist = uniformSamples.map { abs($0 - 50.0) }.reduce(0, +) / Double(uniformSamples.count)
        let meanNormalDist = normalSamples.map { abs($0 - 50.0) }.reduce(0, +) / Double(normalSamples.count)
        #expect(meanNormalDist < meanUniformDist * 0.7)
    }
}
