import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

/// Sliders and number fields: dragging, scrolling, typing and what the readout says.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ValueInteractionTests {
    private func near(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) <= 1e-9 }

    // MARK: - Dragging

    @Test func fineMovementCountsFromWhenTheKeyGoesDown() {
        let track = ValueTrack(range: 0...100)
        var drag = ValueDrag(track: track, from: 20)
        #expect(near(drag.move(to: 0.3, fine: false), 50))
        // Pressing the key without moving changes nothing.
        #expect(near(drag.move(to: 0.3, fine: true), 50))
        #expect(near(drag.move(to: 0.4, fine: true), 51))
        // Letting go changes nothing either, then movement is full speed again.
        #expect(near(drag.move(to: 0.4, fine: false), 51))
        #expect(near(drag.move(to: 0.5, fine: false), 61))

        var fineFromTheStart = ValueDrag(track: track, from: 50)
        #expect(near(fineFromTheStart.move(to: 0, fine: true), 50))
        #expect(near(fineFromTheStart.move(to: 0.2, fine: true), 52))

        // Dragging past the end stops there, and coming back starts from the pointer.
        var pastTheEnd = ValueDrag(track: track, fromFraction: 0.9)
        #expect(pastTheEnd.move(to: 0.8, fine: false) == 100)
        #expect(near(pastTheEnd.move(to: 0, fine: false), 90))
    }

    /// The app records one undo for each begin and end it is told about.
    @Test func aBurstIsOnePair() {
        var burst = ValueGestureGroup()
        var reported = burst.begin(.keyboard)
        reported += burst.begin(.keyboard)
        reported += burst.begin(.keyboard)
        reported += burst.end()
        reported += burst.end()
        #expect(reported == [true, false])

        // Another kind of input ends the first.
        var mixed = ValueGestureGroup()
        #expect(mixed.begin(.scroll) + mixed.begin(.pointer) + mixed.end() == [true, false, true, false])
        #expect(mixed.open == nil)

        // Bursts end after a pause. A drag ends when the button is released.
        for source in [ValueGestureGroup.Source.keyboard, .scroll, .assistive] { #expect(source.pause > 0, "\(source)") }
        #expect(ValueGestureGroup.Source.pointer.pause == 0)
    }

    // MARK: - Scrolling

    @Test func verticalTrackpadScrollingMovesThePanelToTheEnd() {
        var router = ValueScrollRouter()
        #expect(router.route(ValueScrollEvent(deltaY: 1, phase: .began), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaY: 20), focused: false) == .scrollsPanel)
        // Drifting sideways later doesn't grab the value.
        #expect(router.route(ValueScrollEvent(deltaX: 30, deltaY: 1), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(phase: .ended), focused: false) == .scrollsPanel)
        #expect(router.route(ValueScrollEvent(deltaY: 20, isMomentum: true), focused: false) == .scrollsPanel)

        // Sideways changes the value while the fingers move, and never coasts.
        var sideways = ValueScrollRouter()
        _ = sideways.route(ValueScrollEvent(deltaX: 1, phase: .began), focused: false)
        #expect(sideways.route(ValueScrollEvent(deltaX: 12), focused: false) == .changesValue(steps: 2))
        #expect(sideways.route(ValueScrollEvent(deltaX: 12, isDirectionInverted: false), focused: false)
            == .changesValue(steps: -2))
        // The scroll view saw this gesture begin, so it also sees it end.
        #expect(sideways.route(ValueScrollEvent(phase: .ended), focused: false) == .scrollsPanel)
        #expect(sideways.route(ValueScrollEvent(deltaX: 40, isMomentum: true), focused: false) == .changesValue(steps: 0))

        // Option, or a focused control, makes vertical scrolling change the value.
        var option = ValueScrollRouter()
        #expect(option.route(ValueScrollEvent(deltaY: 6, phase: .began, optionHeld: true), focused: false)
            == .changesValue(steps: 1))
        var focused = ValueScrollRouter()
        #expect(focused.route(ValueScrollEvent(deltaY: -6, phase: .began), focused: true) == .changesValue(steps: -1))

        // A gesture that began before the pointer reached the control stays with the panel.
        var arriving = ValueScrollRouter()
        arriving.pointerArrived(at: 10)
        #expect(arriving.route(ValueScrollEvent(deltaX: 40, time: 10.1), focused: true) == .scrollsPanel)
        #expect(arriving.route(ValueScrollEvent(deltaY: 40, isMomentum: true, time: 10.2), focused: true) == .scrollsPanel)

        func wheel(x: Double = 0, y: Double = 0, option: Bool = false, at time: TimeInterval) -> ValueScrollEvent {
            ValueScrollEvent(deltaX: x, deltaY: y, isPrecise: false, phase: .none, optionHeld: option, time: time)
        }
        // So does a mouse wheel, unless asked not to.
        var mouse = ValueScrollRouter()
        #expect(mouse.route(wheel(y: 1, at: 1), focused: false) == .scrollsPanel)
        #expect(mouse.route(wheel(y: 1, option: true, at: 1.1), focused: false) == .changesValue(steps: 1))
        #expect(mouse.route(wheel(x: -1, at: 2), focused: false) == .changesValue(steps: -1))
        #expect(mouse.route(wheel(y: 1, at: 5), focused: true) == .changesValue(steps: 1))

        // A panel that is already moving keeps moving when a focused control passes under the pointer.
        var passing = ValueScrollRouter()
        passing.pointerArrived(at: 1)
        #expect(passing.route(wheel(y: 1, at: 1.1), focused: true) == .scrollsPanel)
        #expect(passing.route(wheel(y: 1, at: 1.35), focused: true) == .scrollsPanel)
        #expect(passing.route(wheel(y: 1, at: 2), focused: true) == .changesValue(steps: 1))

        // The setting that lets scrolling over a control change it follows the same rules.
        var setting = ValueScrollRouter()
        #expect(setting.route(wheel(y: 1, at: 1), focused: false, overControl: .panel) == .scrollsPanel)
        #expect(setting.route(wheel(y: 1, at: 5), focused: false, overControl: .value) == .changesValue(steps: 1))
        var trackpad = ValueScrollRouter()
        #expect(trackpad.route(ValueScrollEvent(deltaY: 6, phase: .began), focused: false, overControl: .value)
            == .changesValue(steps: 1))
        #expect(trackpad.route(ValueScrollEvent(deltaY: 40, isMomentum: true), focused: false, overControl: .value)
            == .changesValue(steps: 0))
        var moving = ValueScrollRouter()
        moving.pointerArrived(at: 1)
        #expect(moving.route(wheel(y: 1, at: 1.1), focused: false, overControl: .value) == .scrollsPanel)
    }

    // MARK: - Typing and reading

    @Test func typedTextIsReadWithOrWithoutItsUnit() throws {
        let percentRange = "Enter a number from \u{2212}100 to 100."
        let clockRange = "Enter a time from 0:00 to 10:00."
        // The unit comes from the control's readout, then the text is read in that unit.
        let rows: [(readout: String, shown: Double, range: ClosedRange<Double>, typed: String, result: ValueEntryResult)] = [
            ("4%", 0.04, 0.005...0.2, "4.5%", .value(0.045)),
            ("4%", 0.04, 0.005...0.2, "4,5", .value(0.045)),
            // A fraction whose range goes past 200% is told apart by its value.
            ("150%", 1.5, 0.5...4, "250", .value(2.5)),
            ("50%", 50, 0...100, "60", .value(60)),
            ("\u{2212}12 dB", -12, -60...0, "\u{2212}3.5 dB", .value(-3.5)),
            ("1.5 s (Start)", 1.5, 0...10, "500 ms", .value(0.5)),
            ("6 dB below speech", 6, 0...30, "8", .value(8)),
            ("6 dB below speech", 6, 0...30, "8 dB", .value(8)),
            ("f/2.8", 2.8, 1.4...16, "f/4", .value(4)),
            ("0%", 0, -1...1, "100", .value(1)),
            ("0%", 0, -1...1, "250", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "-101%", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "abc", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "1.2.3", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "NaN", .rejected(message: percentRange)),
            ("0%", 0, -1...1, "0x10", .rejected(message: percentRange)),
            ("+0.50 EV", 0.5, -4...4, "9", .rejected(message: "Enter a number from \u{2212}4 to 4 EV.")),
            // The message rounds a third to 0.333, which can be typed back.
            ("1", 1, (1.0 / 3)...2, "3", .rejected(message: "Enter a number from 0.333 to 2.")),
            ("1", 1, (1.0 / 3)...2, "0.333", .value(1.0 / 3)),
            ("1:23.4", 83.4, 0...600, "2:05", .value(125)),
            ("1:23.4", 83.4, 0...600, "90", .value(90)),
            ("1:23.4", 83.4, 0...600, "1:75", .rejected(message: clockRange)),
        ]
        for row in rows {
            let format = try #require(ValueEntryFormat.infer(readout: row.readout, value: row.shown, range: row.range),
                                      "\(row.readout)")
            #expect(format.parse(row.typed, range: row.range) == row.result, "\(row.typed) in \(row.readout)")
        }
        // A control that snaps rounds what was typed.
        let decibels = ValueEntryFormat(unit: .decibels)
        #expect(decibels.parse("\u{2212}3.4 dB", range: -12...12, quantize: { ($0 * 2).rounded() / 2 }) == .value(-3.5))

        // The field starts with the number alone. A readout without a number has no unit to offer.
        for (readout, value, start) in [("35%", 0.35, "35"), ("f/2.8", 2.8, "2.8"), ("1:23.4", 83.4, "1:23.4")] {
            let format = ValueEntryFormat.infer(readout: readout, value: value, range: 0...600)
            #expect(format?.startingText(readout: readout, value: value) == start, "\(readout)")
        }
        #expect(ValueEntryFormat(unit: .percent()).startingText(readout: "Off", value: 0) == "0")
        #expect(ValueEntryFormat.infer(readout: "Mixed", value: 0, range: 0...1) == nil)
    }

    @Test func honestReadoutNeverRoundsFourPointFivePercentToFivePercent() {
        typealias Row = (value: Double, caller: String, resetTo: Double, step: Double, range: ClosedRange<Double>,
                         extraDigits: Int, shown: String)
        let rows: [Row] = [
            // A caller that rounds to whole percents doesn't hide the real value.
            (0.045, "5%", 0.045, 0.005, 0.005...0.2, 0, "4.5%"),
            (0.05, "5%", 0.045, 0.005, 0.005...0.2, 0, "5%"),
            (0.0425, "4.3%", 0.0425, 0.01, 0...1, 0, "4.25%"),
            // An ordinary drag lands between steps and keeps the short readout. A fine one shows its extra digit.
            (0.423718, "42%", 1, 0.01, 0...1, 0, "42%"),
            (0.425, "43%", 1, 0.01, 0...1, 1, "42.5%"),
            (0, "Mixed", 0, 0.01, 0...1, 0, "Mixed"),
        ]
        for row in rows {
            let shown = SliderBehavior.honestReadout(
                value: row.value, callerReadout: row.caller, unit: .percent(displayScale: 100), resetTo: row.resetTo,
                step: row.step, range: row.range, extraFractionDigits: row.extraDigits)
            #expect(shown == row.shown, "\(row.value) shown as \(row.caller)")
        }
        #expect(SliderBehavior.formatValue(-0.00001, unit: .percent(displayScale: 100), minFractionDigits: 0,
                                           maxFractionDigits: 1) == "0%")
    }
}
