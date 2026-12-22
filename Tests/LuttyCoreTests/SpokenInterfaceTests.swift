import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpokenInterfaceTests {
    // MARK: - Shortcuts in words

    @Test func shortcutSymbolsBecomeWords() {
        #expect(SpokenShortcut.words(for: "B") == "B")
        #expect(SpokenShortcut.words(for: "b") == "B")
        #expect(SpokenShortcut.words(for: "⇧⌘B") == "Shift Command B")
        #expect(SpokenShortcut.words(for: "⌃⌥⌫") == "Control Option Delete")
        #expect(SpokenShortcut.words(for: "⌘,") == "Command Comma")
        #expect(SpokenShortcut.words(for: "Space") == "Space")
        #expect(SpokenShortcut.words(for: "⌥F5") == "Option F5")
    }

    @Test func emptyShortcutSaysNothing() {
        #expect(SpokenShortcut.words(for: "") == nil)
        #expect(SpokenShortcut.words(for: "  ") == nil)
    }

    @Test func hintEndsWithTheShortcutAsItsOwnSentence() {
        #expect(SpokenShortcut.hint("Splits the clip.", shortcut: "B") == "Splits the clip. Shortcut: B.")
        #expect(SpokenShortcut.hint("Splits the clip", shortcut: "⇧B") == "Splits the clip. Shortcut: Shift B.")
        #expect(SpokenShortcut.hint("", shortcut: "B") == "Shortcut: B.")
        #expect(SpokenShortcut.hint("Splits the clip.", shortcut: nil) == "Splits the clip.")
        #expect(SpokenShortcut.hint("Splits the clip.", shortcut: "") == "Splits the clip.")
    }

    // MARK: - Status bar hints

    @Test func theInnermostHintWinsAndLeavingItBringsBackTheOuterOne() {
        var hints = HoverHints()
        hints.enter("panel", "Panel")
        hints.enter("slider", "Slider")
        #expect(hints.current == "Slider")
        hints.enter("slider", "Slider now")
        hints.leave("slider")
        #expect(hints.current == "Panel")
        hints.leave("missing")
        hints.leave("panel")
        #expect(hints.current == nil)
        #expect(HoverHints.line("Drag to trim", nil, "B splits") == "Drag to trim · B splits")
        #expect(HoverHints.line(nil, nil) == nil)
    }

    // MARK: - Announcements

    @Test func theSameMessageFromTwoPlacesIsSpokenOnce() {
        var queue = AnnouncementQueue()
        let first = queue.add("Clip deleted")
        let second = queue.add(" Clip deleted ")
        #expect(first)
        #expect(!second)
        #expect(queue.take()?.text == "Clip deleted.")
        #expect(queue.take() == nil)
    }

    @Test func blankMessagesAreIgnored() {
        var queue = AnnouncementQueue()
        let added = queue.add("  \n")
        #expect(!added)
        #expect(queue.take() == nil)
    }

    @Test func failuresAreSpokenFirstAndMakeTheAnnouncementUrgent() {
        var queue = AnnouncementQueue()
        queue.add("Export finished")
        queue.add("Problem: the disk is full.", urgent: true)
        let spoken = queue.take()
        #expect(spoken?.text == "Problem: the disk is full. Export finished.")
        #expect(spoken?.urgent == true)
    }

    @Test func aRepeatCanRaiseAMessageToUrgent() {
        var queue = AnnouncementQueue()
        queue.add("Export failed")
        queue.add("Export failed", urgent: true)
        #expect(queue.take()?.urgent == true)
    }

    @Test func aBurstKeepsTheNewestMessagesAndNeverDropsAFailureForNews() {
        var queue = AnnouncementQueue()
        queue.add("Export failed", urgent: true)
        for index in 1...5 { queue.add("Step \(index)") }
        #expect(queue.take()?.text == "Export failed. Step 4. Step 5.")
    }

    @Test func aBannerAndTheStatusBarSayingOneFailureAreHeardOnce() {
        var queue = AnnouncementQueue()
        queue.add("Couldn’t save the project. The disk is full.")
        queue.add("Problem: Couldn’t save the project. The disk is full.", urgent: true)
        let spoken = queue.take()
        #expect(spoken?.text == "Problem: Couldn’t save the project. The disk is full.")
        #expect(spoken?.urgent == true)
    }

    @Test func onlyTheNewestOfAGroupIsSpoken() {
        var queue = AnnouncementQueue()
        for index in 1...3 { queue.add("Row \(index)", group: "rows") }
        queue.add("Saved")
        #expect(queue.take()?.text == "Row 3. Saved.")
    }
}
