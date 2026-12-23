import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceNavigationReducerTests {
    @Test func navigationStateHistoryDocumentTracksPageRecordSectionAndPhase() {
        var state = WorkspaceNavigationState(page: "media")
        #expect(state.historyDocument == .edits)

        state.page = "unify"
        #expect(state.historyDocument == .reel)

        state.page = "record"
        state.recordSection = .capture
        state.recordPhase = .idle
        #expect(state.historyDocument == .recordCapture)

        state.recordPhase = nil
        #expect(state.historyDocument == .recordCapture)

        for phase in [RecordPhaseKind.countdown, .recording, .finalising, .review] {
            state.recordPhase = phase
            #expect(state.historyDocument == .edits, "phase \(phase)")
        }

        state.recordSection = .composite
        state.recordPhase = .idle
        #expect(state.historyDocument == .composite)

        state.recordSection = .stream
        state.recordPhase = .idle
        #expect(state.historyDocument == .recordCapture)

        state.recordPhase = nil
        #expect(state.historyDocument == .recordCapture)

        for phase in [RecordPhaseKind.countdown, .recording, .finalising, .review] {
            state.recordPhase = phase
            #expect(state.historyDocument == .edits, "stream phase \(phase)")
        }
    }
}
