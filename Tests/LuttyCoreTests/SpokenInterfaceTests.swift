import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpokenInterfaceTests {
    // MARK: - Announcements

    @Test func aBurstKeepsTheNewestMessagesAndNeverDropsAFailureForNews() {
        var queue = AnnouncementQueue()
        queue.add("Export failed", urgent: true)
        for index in 1...5 { queue.add("Step \(index)") }
        #expect(queue.take()?.text == "Export failed. Step 4. Step 5.")
    }
}
