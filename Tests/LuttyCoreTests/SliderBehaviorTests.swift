import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SliderBehaviorTests {
    // MARK: - Rule 5: Honest readout precision

    @Test func honestReadoutNeverRoundsFourPointFivePercentToFivePercent() {
        let range = StyleBrushDefaults.sizeRange // 0.005...0.2
        let resetTo = 0.045 // 4.5%
        let step = 0.005 // 0.5%
        let unit = SliderValueUnit.infer(fromSampleReadout: "5%", range: range)
        #expect(unit == .percent(displayScale: 100))

        // Even if a caller passes a whole-percent readout ("5%"), honestReadout preserves 4.5%.
        let rendered = SliderBehavior.honestReadout(
            value: 0.045,
            callerReadout: "5%",
            unit: unit,
            resetTo: resetTo,
            step: step,
            range: range
        )
        #expect(rendered == "4.5%")

        // Exact integer values stay clean without spurious trailing zeros when caller formats "5%".
        let exactFive = SliderBehavior.honestReadout(
            value: 0.05,
            callerReadout: "5%",
            unit: unit,
            resetTo: resetTo,
            step: step,
            range: range
        )
        #expect(exactFive == "5%")
    }

    @Test func honestReadoutPreservesConfiguredTwoDecimalDefaultAndNormalisesNegativeZero() {
        let range = 0.0...1.0
        let resetTo = 0.0425 // 4.25%
        let rendered = SliderBehavior.honestReadout(
            value: 0.0425,
            callerReadout: "4.3%",
            unit: .percent(displayScale: 100),
            resetTo: resetTo,
            step: 0.01,
            range: range
        )
        #expect(rendered == "4.25%")

        let zero = SliderBehavior.formatValue(-0.00001, unit: .percent(displayScale: 100), minFractionDigits: 0, maxFractionDigits: 1)
        #expect(zero == "0%")
    }

    @Test func honestReadoutPassesThroughNonNumericAndAccurateCallerStrings() {
        let mixed = SliderBehavior.honestReadout(
            value: 0,
            callerReadout: "Mixed",
            unit: .decibels,
            resetTo: 0,
            step: 0.5,
            range: -12...12
        )
        #expect(mixed == "Mixed")

        let db = SliderBehavior.honestReadout(
            value: 0.0,
            callerReadout: "0.0 dB",
            unit: .decibels,
            resetTo: 0,
            step: 0.5,
            range: -12...12
        )
        #expect(db == "0.0 dB")

        // Ordinary noisy continuous drag on 0...1 (required=0) keeps caller's whole-percent readout.
        let ordinaryDrag = SliderBehavior.honestReadout(
            value: 0.423718,
            callerReadout: "42%",
            unit: .percent(displayScale: 100),
            resetTo: 1.0,
            step: 0.01,
            range: 0...1
        )
        #expect(ordinaryDrag == "42%")

        // With extra precision (Option-drag or typed entry), 42.5% is shown honestly instead of 43%.
        let fineValue = SliderBehavior.honestReadout(
            value: 0.425,
            callerReadout: "43%",
            unit: .percent(displayScale: 100),
            resetTo: 1.0,
            step: 0.01,
            range: 0...1,
            extraFractionDigits: 1
        )
        #expect(fineValue == "42.5%")
    }
}
