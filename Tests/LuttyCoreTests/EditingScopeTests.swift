import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditingScopeTests {
    @Test func saysNothingWhenTheNameIsEnough() {
        #expect(EditingScope.detail(part: nil, selectedCount: 0, includesCurrent: false) == nil)
        #expect(EditingScope.detail(part: nil, selectedCount: 1, includesCurrent: true) == nil)
        #expect(EditingScope.detail(part: "", selectedCount: 0, includesCurrent: false) == nil)
    }

    @Test func namesTheShotAndTheSelection() {
        #expect(EditingScope.detail(part: "Shot 2", selectedCount: 0, includesCurrent: false) == "Shot 2")
        #expect(EditingScope.detail(part: nil, selectedCount: 3, includesCurrent: true)
            == "3 selected, changes this file only")
        #expect(EditingScope.detail(part: "Shot 2", selectedCount: 3, includesCurrent: true)
            == "Shot 2 · 3 selected, changes this shot only")
    }

    @Test func oneSelectedFileThatIsNotOnScreenIsWorthSaying() {
        #expect(EditingScope.detail(part: nil, selectedCount: 1, includesCurrent: false)
            == "1 selected, changes this file only")
    }
}
