import Foundation
import Testing
import LuttyCore
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NewReelTests {
    private func item(_ name: String, _ width: Int, _ height: Int) -> UnifyItem {
        UnifyItem(url: URL(fileURLWithPath: "/media/\(name).jpg"), kind: .photo, width: width, height: height)
    }

    @Test func aNewReelTakesTheShapeOfMostOfItsMedia() {
        let upright = item("a", 1080, 1920), wide = item("b", 1920, 1080), square = item("c", 1000, 1000)
        #expect(UnifyPlan.canvasFollowing([upright]) == .portrait1080)
        #expect(UnifyPlan.canvasFollowing([upright, upright, wide]) == .portrait1080)
        #expect(UnifyPlan.canvasFollowing([wide, wide, upright]) == .landscape1080)
        #expect(UnifyPlan.canvasFollowing([wide, upright]) == nil)
        #expect(UnifyPlan.canvasFollowing([square]) == nil)
        #expect(UnifyPlan.canvasFollowing([]) == nil)
        #expect(UnifyPlan.canvasFollowing([item("unread", 0, 0)]) == nil)
    }

    @Test func onlyNewProjectsStartUpright() throws {
        #expect(UnifyCanvas.newProject == .portrait1080)
        #expect(UnifyCanvas.newProjectChoices == [.portrait1080, .square1080, .landscape1080])
        // A saved reel, workflow or CLI options file without a canvas still means 16:9.
        #expect(UnifyOptions().canvas == .landscape1080)
        #expect(try JSONDecoder().decode(UnifyOptions.self, from: Data("{}".utf8)).canvas == .landscape1080)
    }

    @Test func idlePreviewsWaitForAQuietCoolMac() {
        let quiet = UnifyIdlePreview(isOn: true, reelIsVisible: true, lowPowerMode: false, thermalState: .nominal,
                                     isExporting: false)
        #expect(quiet.isAllowed)
        func with(_ change: (inout UnifyIdlePreview) -> Void) -> Bool {
            var next = quiet
            change(&next)
            return next.isAllowed
        }
        #expect(with { $0.thermalState = .fair })
        #expect(!with { $0.isOn = false })
        #expect(!with { $0.reelIsVisible = false })
        #expect(!with { $0.lowPowerMode = true })
        #expect(!with { $0.thermalState = .serious })
        #expect(!with { $0.thermalState = .critical })
        #expect(!with { $0.isExporting = true })
    }
}
