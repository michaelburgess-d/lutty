import Foundation
import LuttyCore
import Testing

private func near(_ lhs: Double, _ rhs: Double, _ tolerance: Double = 1e-9) -> Bool { abs(lhs - rhs) <= tolerance }

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueTrackTests {
    @Test func everyCurveMeetsItsEndsAndRoundTrips() {
        let tracks = [
            ValueTrack(range: -12...12, neutral: 0),
            ValueTrack(range: 0.25...8, neutral: 1, curve: .logarithmic),
            ValueTrack(.exposure),
        ]
        for track in tracks {
            #expect(track.value(at: 0) == track.range.lowerBound)
            #expect(track.value(at: 1) == track.range.upperBound)
            #expect(track.value(at: -3) == track.range.lowerBound)
            #expect(track.value(at: 3) == track.range.upperBound)
            for fraction in stride(from: 0.05, through: 0.95, by: 0.15) {
                #expect(near(track.fraction(for: track.value(at: fraction)), fraction, 1e-6))
            }
        }
    }

    @Test func logarithmicTravelMultipliesEvenly() {
        let speed = ValueTrack(range: 0.25...4, neutral: 1, curve: .logarithmic)
        #expect(near(speed.fraction(for: 1), 0.5))
        #expect(near(speed.value(at: 0.75), 2))
        #expect(ValueTrack(range: 0...4, curve: .logarithmic).curve == .linear)
    }

    @Test func snappingCountsFromNeutralAndKeepsTheEnds() {
        let track = ValueTrack(range: 0.25...16, neutral: 1)
        #expect(track.snapped(1.07, step: 0.05) == 1.05)
        #expect(track.snapped(0.25, step: 0.1) == 0.25)
        #expect(track.snapped(1.2345, step: nil) == 1.2345)
        #expect(ValueTrack(range: -1...1, neutral: 0).snapped(0.5700001, step: 0.01) == 0.57)
        #expect(ValueTrack(range: 0...1).snapped(.nan, step: 0.1) == 0)
    }

    @Test func anEmptyRangeIsHarmless() {
        let track = ValueTrack(range: 2...2)
        #expect(track.fraction(for: 2) == 0)
        #expect(track.value(at: 0.5) == 2)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueDragTests {
    private let track = ValueTrack(range: 0...100)

    @Test func aPlainDragFollowsThePointer() {
        var drag = ValueDrag(track: track, from: 20)
        #expect(near(drag.move(to: 0.3, fine: false), 50))
        #expect(near(drag.move(to: -0.1, fine: false), 10))
    }

    @Test func fineMovementCountsFromWhenTheKeyGoesDown() {
        var drag = ValueDrag(track: track, from: 20)
        #expect(near(drag.move(to: 0.3, fine: false), 50))
        // Pressing the key without moving changes nothing.
        #expect(near(drag.move(to: 0.3, fine: true), 50))
        #expect(near(drag.move(to: 0.4, fine: true), 51))
        // Letting go changes nothing either, then movement is full speed again.
        #expect(near(drag.move(to: 0.4, fine: false), 51))
        #expect(near(drag.move(to: 0.5, fine: false), 61))
    }

    @Test func fineFromTheStartDoesNotJump() {
        var drag = ValueDrag(track: track, from: 50)
        #expect(near(drag.move(to: 0, fine: true), 50))
        #expect(near(drag.move(to: 0.2, fine: true), 52))
    }

    @Test func draggingPastTheEndStopsThere() {
        var drag = ValueDrag(track: track, fromFraction: 0.9)
        #expect(drag.move(to: 0.8, fine: false) == 100)
        #expect(near(drag.move(to: 0, fine: false), 90))
    }

    @Test func aDoubleClickIsTwoQuickPressesInOnePlace() {
        var presses = ValuePressTracker()
        let first = presses.press(x: 10, y: 10, time: 0, interval: 0.5)
        let second = presses.press(x: 12, y: 10, time: 0.3, interval: 0.5)
        let third = presses.press(x: 12, y: 10, time: 0.5, interval: 0.5)
        #expect(!first && second)
        #expect(!third, "A third press starts again.")
        let elsewhere = presses.press(x: 60, y: 10, time: 0.6, interval: 0.5)
        let late = presses.press(x: 60, y: 10, time: 1.5, interval: 0.5)
        #expect(!elsewhere && !late)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueGestureGroupTests {
    @Test func aBurstIsOnePair() {
        var group = ValueGestureGroup()
        var reported = group.begin(.keyboard)
        reported += group.begin(.keyboard)
        reported += group.begin(.keyboard)
        reported += group.end()
        reported += group.end()
        #expect(reported == [true, false])
    }

    @Test func anotherKindOfInputEndsTheFirst() {
        var group = ValueGestureGroup()
        let reported = group.begin(.scroll) + group.begin(.pointer) + group.end()
        #expect(reported == [true, false, true, false])
        #expect(group.open == nil)
    }

    @Test func onlyBurstsEndOnTheirOwn() {
        #expect(ValueGestureGroup.Source.keyboard.pause > 0)
        #expect(ValueGestureGroup.Source.scroll.pause > 0)
        #expect(ValueGestureGroup.Source.assistive.pause > 0)
        #expect(ValueGestureGroup.Source.pointer.pause == 0)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueKeyTests {
    @Test func arrowsStepAndShiftStepsTen() {
        #expect(ValueKeyCommand.command(for: .right, shift: false, range: 0...1) == .step(1))
        #expect(ValueKeyCommand.command(for: .up, shift: true, range: 0...1) == .step(10))
        #expect(ValueKeyCommand.command(for: .left, shift: true, range: 0...1) == .step(-10))
        #expect(ValueKeyCommand.command(for: .home, shift: false, range: 0...1) == .lowest)
        #expect(ValueKeyCommand.command(for: .end, shift: false, range: 0...1) == .highest)
    }

    @Test func returnAndDigitsOpenTheField() {
        #expect(ValueKeyCommand.command(for: .returnKey, shift: false, range: 0...1) == .type(""))
        #expect(ValueKeyCommand.command(for: .character("7"), shift: false, range: 0...1) == .type("7"))
        #expect(ValueKeyCommand.command(for: .character("-"), shift: false, range: -1...1) == .type("-"))
        #expect(ValueKeyCommand.command(for: .character("-"), shift: false, range: 0...1) == nil)
    }

    @Test func spaceAndLettersAreLeftForTheApp() {
        #expect(ValueKeyCommand.command(for: .character(" "), shift: false, range: 0...1) == nil)
        #expect(ValueKeyCommand.command(for: .character("b"), shift: false, range: 0...1) == nil)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueScrollRouterTests {
    @Test func verticalTrackpadScrollingMovesThePanelToTheEnd() {
        var router = ValueScrollRouter()
        #expect(router.route(ValueScrollEvent(deltaY: 1, phase: .began), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaY: 20), focused: false) == .scrollsPanel)
        // Drifting sideways later doesn't grab the value.
        #expect(router.route(ValueScrollEvent(deltaX: 30, deltaY: 1), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(phase: .ended), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaY: 20, isMomentum: true), focused: false) == .scrollsPanel)
    }

    @Test func sidewaysTrackpadScrollingFollowsTheFingersAndNeverCoasts() {
        var router = ValueScrollRouter()
        _ = router.route(ValueScrollEvent(deltaX: 1, phase: .began), focused: false)
        #expect(router.route(ValueScrollEvent(deltaX: 12), focused: false) == .changesValue(steps: 2))
        #expect(router.route(ValueScrollEvent(deltaX: 12, isDirectionInverted: false), focused: false)
            == .changesValue(steps: -2))
        // The scroll view saw this gesture begin, so it also sees it end.
        #expect(router.route(ValueScrollEvent(phase: .ended), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaX: 40, isMomentum: true), focused: false)
            == .changesValue(steps: 0))
    }

    @Test func optionOrFocusMakesVerticalScrollingChangeTheValue() {
        var option = ValueScrollRouter()
        #expect(option.route(ValueScrollEvent(deltaY: 6, phase: .began, optionHeld: true), focused: false)
            == .changesValue(steps: 1))
        var focused = ValueScrollRouter()
        #expect(focused.route(ValueScrollEvent(deltaY: -6, phase: .began), focused: true) == .changesValue(steps: -1))
    }

    @Test func aGestureBegunElsewhereStaysWithThePanel() {
        var router = ValueScrollRouter()
        router.pointerArrived(at: 10)
        #expect(router.route(ValueScrollEvent(deltaX: 40, time: 10.1), focused: true) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaY: 40, isMomentum: true, time: 10.2), focused: true)
            == .scrollsPanel)
    }

    @Test func aMouseWheelScrollsThePanelUnlessAskedNotTo() {
        var router = ValueScrollRouter()
        func wheel(x: Double = 0, y: Double = 0, option: Bool = false, at time: TimeInterval) -> ValueScrollEvent {
            ValueScrollEvent(deltaX: x, deltaY: y, isPrecise: false, phase: .none, optionHeld: option, time: time)
        }
        #expect(router.route(wheel(y: 1, at: 1), focused: false) == .scrollsPanel)
        #expect(router.route(wheel(y: 1, option: true, at: 1.1), focused: false) == .changesValue(steps: 1))
        #expect(router.route(wheel(x: -1, at: 2), focused: false) == .changesValue(steps: -1))
        #expect(router.route(wheel(y: 1, at: 5), focused: true) == .changesValue(steps: 1))
    }

    @Test func aPanelScrolledUnderAFocusedControlKeepsScrolling() {
        var router = ValueScrollRouter()
        let wheel = { ValueScrollEvent(deltaY: 1, isPrecise: false, phase: .none, time: $0) }
        router.pointerArrived(at: 1)
        #expect(router.route(wheel(1.1), focused: true) == .scrollsPanel)
        #expect(router.route(wheel(1.35), focused: true) == .scrollsPanel)
        #expect(router.route(wheel(2), focused: true) == .changesValue(steps: 1))
    }

    @Test func theSettingCanMakeScrollingChangeTheValue() {
        let wheel = { ValueScrollEvent(deltaY: 1, isPrecise: false, phase: .none, time: $0) }
        var mouse = ValueScrollRouter()
        #expect(mouse.route(wheel(1), focused: false, overControl: .panel) == .scrollsPanel)
        #expect(mouse.route(wheel(5), focused: false, overControl: .value) == .changesValue(steps: 1))

        var trackpad = ValueScrollRouter()
        #expect(trackpad.route(ValueScrollEvent(deltaY: 6, phase: .began), focused: false, overControl: .value)
            == .changesValue(steps: 1))
        #expect(trackpad.route(ValueScrollEvent(deltaY: 40, isMomentum: true), focused: false, overControl: .value)
            == .changesValue(steps: 0))

        // A panel that is already moving keeps moving, so controls passing under the pointer don't change.
        var moving = ValueScrollRouter()
        moving.pointerArrived(at: 1)
        #expect(moving.route(wheel(1.1), focused: false, overControl: .value) == .scrollsPanel)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueEntryFormatTests {
    private func format(_ readout: String, _ value: Double, _ range: ClosedRange<Double>) -> ValueEntryFormat? {
        ValueEntryFormat.infer(readout: readout, value: value, range: range)
    }

    @Test func theUnitComesFromWhatTheControlShows() {
        #expect(format("35%", 0.35, 0...1)?.unit == .percent(displayScale: 100))
        // A fraction whose range goes past 200% is told apart by its value.
        #expect(format("150%", 1.5, 0.5...4)?.unit == .percent(displayScale: 100))
        #expect(format("50%", 50, 0...100)?.unit == .percent(displayScale: 1))
        #expect(format("+0.50 EV", 0.5, -4...4)?.unit == .ev)
        #expect(format("\u{2212}12 dB", -12, -60...0)?.unit == .decibels)
        #expect(format("1.5 s (Start)", 1.5, 0...10)?.unit == .seconds)
        #expect(format("6 dB below speech", 6, 0...30)?.unit == .custom(suffix: " dB below speech"))
        #expect(format("f/2.8", 2.8, 1.4...16)?.unit == .plain)
        #expect(format("Off", 0, 0...1) == nil)
        #expect(format("Mixed", 0, 0...1) == nil)
    }

    @Test func theFieldStartsWithTheNumberAlone() {
        #expect(format("35%", 0.35, 0...1)?.startingText(readout: "35%", value: 0.35) == "35")
        #expect(format("f/2.8", 2.8, 1.4...16)?.startingText(readout: "f/2.8", value: 2.8) == "2.8")
        #expect(format("\u{2212}12 dB", -12, -60...0)?.startingText(readout: "\u{2212}12 dB", value: -12)
            == "\u{2212}12")
        #expect(ValueEntryFormat(unit: .percent()).startingText(readout: "Off", value: 0) == "0")
    }

    @Test func typedTextIsReadWithOrWithoutItsUnit() {
        let percent = ValueEntryFormat(unit: .percent())
        #expect(percent.parse("4.5%", range: 0.005...0.2) == .value(0.045))
        #expect(percent.parse("4,5", range: 0.005...0.2) == .value(0.045))
        let decibels = ValueEntryFormat(unit: .decibels)
        #expect(decibels.parse("\u{2212}3.4 dB", range: -12...12, quantize: { ($0 * 2).rounded() / 2 }) == .value(-3.5))
        #expect(ValueEntryFormat(unit: .seconds).parse("500 ms", range: 0...10) == .value(0.5))
        let below = ValueEntryFormat(unit: .custom(suffix: " dB below speech"))
        #expect(below.parse("6", range: 0...30) == .value(6))
        #expect(below.parse("6 dB", range: 0...30) == .value(6))
        #expect(ValueEntryFormat(unit: .plain).parse("f/4", range: 1.4...16) == .value(4))
    }

    @Test func outOfRangeTextIsRefusedWithTheRange() {
        let percent = ValueEntryFormat(unit: .percent())
        let message = "Enter a number from \u{2212}100 to 100."
        for text in ["250", "-101%", "abc", "", "1.2.3", "NaN", "0x10"] {
            #expect(percent.parse(text, range: -1...1) == .rejected(message: message))
        }
        #expect(percent.parse("100", range: -1...1) == .value(1))
        #expect(ValueEntryFormat(unit: .ev).rangeMessage(-4...4) == "Enter a number from \u{2212}4 to 4 EV.")
        #expect(ValueEntryFormat(unit: .degrees).rangeMessage(-45...45)
            == "Enter a number from \u{2212}45° to 45°.")
    }

    @Test func aLimitCanBeTypedAsTheMessageWritesIt() {
        // The message rounds a third to 0.333.
        let plain = ValueEntryFormat(unit: .plain)
        let range = (1.0 / 3)...2.0
        #expect(plain.rangeMessage(range) == "Enter a number from 0.333 to 2.")
        #expect(plain.parse("0.333", range: range) == .value(1.0 / 3))
    }

    @Test func clockTimesAreReadAsTimes() throws {
        let clock = try #require(format("1:23.4", 83.4, 0...600))
        #expect(clock.isClock)
        #expect(clock.startingText(readout: "1:23.4", value: 83.4) == "1:23.4")
        #expect(clock.parse("2:05", range: 0...600) == .value(125))
        #expect(clock.parse("90", range: 0...600) == .value(90))
        #expect(clock.parse("1:75", range: 0...600) == .rejected(message: "Enter a time from 0:00 to 10:00."))
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ColourBalanceTests {
    @Test func theWheelAndTheChannelsAgree() {
        for degrees in stride(from: 0.0, to: 360, by: 30) {
            let angle = degrees * .pi / 180
            let point = ColourWheelPoint(x: cos(angle) * 0.6, y: -sin(angle) * 0.6)
            let back = ColourBalance(point).point
            #expect(near(back.x, point.x, 0.01))
            #expect(near(back.y, point.y, 0.01))
        }
        #expect(ColourBalance(ColourWheelPoint(x: 0, y: 0)) == ColourBalance(red: 0, green: 0, blue: 0))
        #expect(ColourWheelPoint(x: 3, y: 4).onWheel == ColourWheelPoint(x: 0.6, y: 0.8))
    }

    @Test func theTintIsSpokenInWords() {
        #expect(ColourBalance(red: 0, green: 0, blue: 0).spoken == "Neutral")
        let warm = ColourWheelPoint(x: 0, y: 0).moved(toward: .warmer, by: 0.35)
        #expect(ColourBalance(warm).spoken == "Orange, 35%")
        let cool = ColourWheelPoint(x: 0, y: 0).moved(toward: .cooler, by: 0.2)
        #expect(ColourBalance(cool).spoken == "Sky blue, 20%")
    }

    @Test func strengthChangesWithoutChangingTheTint() {
        let point = ColourWheelPoint(x: 0.3, y: -0.4)
        let stronger = point.strengthened(by: 0.25)
        #expect(near(stronger.strength, 0.75))
        #expect(near(stronger.x / stronger.y, point.x / point.y))
        #expect(point.strengthened(by: -2).strength == 0)
        #expect(ColourWheelPoint(x: 0, y: 0).strengthened(by: -0.1).strength == 0)
    }

    @Test func fineMovementNeverJumps() {
        var drag = ColourWheelDrag(from: ColourWheelPoint(x: 0.5, y: 0))
        #expect(drag.move(to: ColourWheelPoint(x: 0.1, y: 0), fine: false) == ColourWheelPoint(x: 0.1, y: 0))
        #expect(drag.move(to: ColourWheelPoint(x: 0.1, y: 0), fine: true) == ColourWheelPoint(x: 0.1, y: 0))
        #expect(near(drag.move(to: ColourWheelPoint(x: 0.3, y: 0), fine: true).x, 0.12))
        #expect(near(drag.move(to: ColourWheelPoint(x: 0.4, y: 0), fine: false).x, 0.22))
    }

    @Test func pickingUpThePuckOffCentreDoesNotMoveIt() {
        let puck = ColourWheelPoint(x: 0.5, y: 0)
        let pointer = ColourWheelPoint(x: 0.55, y: 0.05)
        var drag = ColourWheelDrag(from: puck, grabbedAt: pointer)
        let unmoved = drag.move(to: pointer, fine: false)
        #expect(near(unmoved.x, 0.5) && near(unmoved.y, 0))
        var fine = ColourWheelDrag(from: puck)
        #expect(fine.move(to: pointer, fine: true) == puck)
    }
}
