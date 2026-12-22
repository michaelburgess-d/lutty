import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct OneTimeChoiceTests {
    @Test func goesBackToThePersonsOwnChoice() {
        let handoff = OneTimeChoice.starting("picked", over: "current", active: nil)
        #expect(handoff?.restored(over: "picked") == "current")
        // The person chose something else in the meantime, so that stays.
        #expect(handoff?.restored(over: "shown") == nil)
    }

    @Test func aSecondHandoffKeepsTheFirstOriginal() {
        let first = OneTimeChoice.starting("picked", over: "current", active: nil)
        let second = OneTimeChoice.starting("selected", over: "picked", active: first)
        #expect(second?.restored(over: "selected") == "current")
        // After a choice of their own, the next hand-off goes back to that one.
        let third = OneTimeChoice.starting("selected", over: "shown", active: first)
        #expect(third?.restored(over: "selected") == "shown")
    }

    @Test func nothingToRestoreWhenAlreadyChosen() {
        #expect(OneTimeChoice.starting("picked", over: "picked", active: nil) == nil)
    }
}
