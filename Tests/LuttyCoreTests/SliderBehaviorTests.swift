import Foundation
import LuttyCore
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

    // MARK: - Rule 3: Unit inference, numeric parsing, and clamping cue

    @Test func unitInferenceRecognisesCommonSliderUnits() {
        #expect(SliderValueUnit.infer(fromSampleReadout: "4.5%", range: 0.005...0.2) == .percent(displayScale: 100))
        #expect(SliderValueUnit.infer(fromSampleReadout: "50%", range: 0...100) == .percent(displayScale: 1))
        #expect(SliderValueUnit.infer(fromSampleReadout: "0.0 dB", range: -12...12) == .decibels)
        #expect(SliderValueUnit.infer(fromSampleReadout: "15°", range: -45...45) == .degrees)
        #expect(SliderValueUnit.infer(fromSampleReadout: "2.0 s", range: 0...10) == .seconds)
        #expect(SliderValueUnit.infer(fromSampleReadout: "+0.5 EV", range: -4...4) == .ev)
        #expect(SliderValueUnit.infer(fromSampleReadout: "12 px", range: 0...100) == .pixels)
        #expect(SliderValueUnit.infer(fromSampleReadout: "2.0×", range: 0.25...8) == .multiplier)
        #expect(SliderValueUnit.infer(fromSampleReadout: "Mixed", range: -12...12) == .plain)
    }

    @Test func numericParsingHandlesUnitsLocaleCommasAndClampingFeedback() {
        let percentRange = 0.005...0.2
        #expect(SliderBehavior.parse("4.5%", unit: .percent(), range: percentRange) == .exact(0.045))
        #expect(SliderBehavior.parse("4.5", unit: .percent(), range: percentRange) == .exact(0.045))
        #expect(SliderBehavior.parse("4,5%", unit: .percent(), range: percentRange) == .exact(0.045))
        #expect(SliderBehavior.parse("50%", unit: .percent(), range: percentRange) == .clamped(value: 0.2, bound: .upper))
        #expect(SliderBehavior.parse("-2%", unit: .percent(), range: percentRange) == .clamped(value: 0.005, bound: .lower))

        // Unicode minus and Audio EQ 0.5 dB quantization.
        let eqQuantize: (Double) -> Double = { ($0 * 2.0).rounded() / 2.0 }
        #expect(SliderBehavior.parse("−3.5 dB", unit: .decibels, range: -12...12, quantize: eqQuantize) == .exact(-3.5))
        #expect(SliderBehavior.parse("+20 dB", unit: .decibels, range: -12...12, quantize: eqQuantize) == .clamped(value: 12.0, bound: .upper))

        // Seconds accepts both s and ms.
        #expect(SliderBehavior.parse("500 ms", unit: .seconds, range: 0...10) == .exact(0.5))
        #expect(SliderBehavior.parse("1.25 s", unit: .seconds, range: 0...10) == .exact(1.25))

        // Rejects invalid / non-finite / hex literals.
        for bad in ["", "   ", "abc", "%", "NaN", "inf", "1.2.3", "0x10"] {
            #expect(SliderBehavior.parse(bad, unit: .percent(), range: 0...1) == .invalid)
        }

        #expect(SliderBehavior.clampCueMessage(bound: .lower, formattedLimit: "0.5%") == "Clamped to minimum 0.5%")
        #expect(SliderBehavior.clampCueMessage(bound: .upper, formattedLimit: "20%") == "Clamped to maximum 20%")
    }

    // MARK: - Rule 2: Step resolution, keyboard nudging, and scroll accumulation

    @Test func stepResolutionHonoursExplicitQuantizeAndLinearFallback() {
        #expect(SliderBehavior.resolveStep(explicit: 0.005, range: 0.005...0.2, resetTo: 0.05) == 0.005)

        let eqStep = SliderBehavior.resolveStep(explicit: nil, range: -12...12, resetTo: 0) { ($0 * 2.0).rounded() / 2.0 }
        #expect(eqStep == 0.5)

        let denoiseStep = SliderBehavior.resolveStep(explicit: nil, range: 0...1, resetTo: 0) { ($0 * 100.0).rounded() / 100.0 }
        #expect(denoiseStep == 0.01)

        // Identity quantizer must fall back to a sensible linear step instead of 0.0005.
        let identityFallback = SliderBehavior.resolveStep(explicit: nil, range: 0...1, resetTo: 0) { $0 }
        #expect(identityFallback == 0.01)
    }

    @Test func nudgeStepsAccuratelyWithoutDriftAndClampsAtBounds() {
        let range = 0.005...0.2
        let step = 0.005
        let anchor = 0.045

        #expect(SliderBehavior.nudge(0.045, by: 1, step: step, in: range, anchor: anchor) == 0.05)
        #expect(SliderBehavior.nudge(0.045, by: -1, step: step, in: range, anchor: anchor) == 0.04)
        #expect(SliderBehavior.nudge(0.045, by: 10, step: step, in: range, anchor: anchor) == 0.095)
        #expect(SliderBehavior.nudge(0.045, by: -10, step: step, in: range, anchor: anchor) == 0.005)
        #expect(SliderBehavior.nudge(0.19, by: 10, step: step, in: range, anchor: anchor) == 0.2)

        // Value slightly above anchor snaps back onto the exact configured default when nudged down.
        #expect(SliderBehavior.nudge(0.047, by: -1, step: step, in: range, anchor: anchor) == 0.045)
    }

    @Test func scrollAccumulatorSupportsWheelShiftAxisSwapAndTrackpadDeltas() {
        var accumulator = SliderScrollAccumulator(preciseThreshold: 10.0)

        // Discrete mouse wheel: 1 notch = 1 step, Shift = 10 steps (including macOS Shift+wheel deltaX swap).
        #expect(accumulator.consume(deltaX: 0, deltaY: 1, isPrecise: false, shiftHeld: false) == 1)
        #expect(accumulator.consume(deltaX: 0, deltaY: -1, isPrecise: false, shiftHeld: false) == -1)
        #expect(accumulator.consume(deltaX: 1, deltaY: 0, isPrecise: false, shiftHeld: true) == 10)
        #expect(accumulator.consume(deltaX: -1, deltaY: 0, isPrecise: false, shiftHeld: true) == -10)

        // Precise trackpad accumulates smoothly across sub-threshold events.
        #expect(accumulator.consume(deltaX: 0, deltaY: 4, isPrecise: true, shiftHeld: false) == 0)
        #expect(accumulator.consume(deltaX: 0, deltaY: 4, isPrecise: true, shiftHeld: false) == 0)
        #expect(accumulator.consume(deltaX: 0, deltaY: 4, isPrecise: true, shiftHeld: false) == 1) // 12 -> 1 step, 2 remainder

        // Reversing direction clears positive remainder immediately.
        #expect(accumulator.consume(deltaX: 0, deltaY: -10, isPrecise: true, shiftHeld: true) == -10)
    }

    // MARK: - Rule 6: Option-drag fine precision

    @Test func dragMapperAppliesTenXFinePrecisionWithoutMidDragJump() {
        var mapper = SliderDragMapper(range: 0...1, fineFactor: 0.1)
        mapper.begin(currentValue: 0.5)

        // Option held from start: initial press does not jump; dragging +0.20 moves +0.02.
        let initial = mapper.update(proposed: 0.5, currentValue: 0.5, optionHeld: true)
        #expect(abs(initial - 0.5) < 1e-12)
        let fineMoved = mapper.update(proposed: 0.7, currentValue: initial, optionHeld: true)
        #expect(abs(fineMoved - 0.52) < 1e-12)

        // Releasing Option mid-drag continues 1:1 from 0.52 without jumping to 0.75.
        let released = mapper.update(proposed: 0.75, currentValue: fineMoved, optionHeld: false)
        #expect(abs(released - 0.57) < 1e-12)

        mapper.end()

        // Normal drag without Option tracks pointer 1:1.
        mapper.begin(currentValue: 0.2)
        #expect(mapper.update(proposed: 0.8, currentValue: 0.2, optionHeld: false) == 0.8)
    }

    // MARK: - Rule 4: Knob double-click hit-testing

    @Test func knobHitTestMatchesKnobPositionInLTRAndRTL() {
        // Track width 100, inset 9 -> usable 82; midpoint at x = 50.
        #expect(SliderBehavior.isPointOnKnob(x: 50, trackWidth: 100, value: 0.5, range: 0...1))
        #expect(!SliderBehavior.isPointOnKnob(x: 10, trackWidth: 100, value: 0.5, range: 0...1))

        // Lower bound sits at x = 9 in LTR, x = 91 in RTL.
        #expect(SliderBehavior.isPointOnKnob(x: 9, trackWidth: 100, value: 0.0, range: 0...1, isRightToLeft: false))
        #expect(!SliderBehavior.isPointOnKnob(x: 91, trackWidth: 100, value: 0.0, range: 0...1, isRightToLeft: false))
        #expect(SliderBehavior.isPointOnKnob(x: 91, trackWidth: 100, value: 0.0, range: 0...1, isRightToLeft: true))

        // Degenerate inputs never hit.
        #expect(!SliderBehavior.isPointOnKnob(x: 0, trackWidth: 0, value: 0.5, range: 0...1))
        #expect(!SliderBehavior.isPointOnKnob(x: 50, trackWidth: 100, value: 0.5, range: 1...1))
    }
}
