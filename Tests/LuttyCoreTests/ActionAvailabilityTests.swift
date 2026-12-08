import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ActionAvailabilityTests {
    // MARK: - ActionAvailability core invariants (UX-010 / UXP-9)

    @Test func enabledAndDisabledInvariantsAndPredicateHelpers() {
        let enabled = ActionAvailability.enabled
        #expect(enabled.isEnabled && !enabled.isDisabled)
        #expect(enabled.disabledReason == nil && enabled.menuHelpTag == nil)
        #expect(enabled.tooltip(whenEnabled: "Copy edits.") == "Copy edits.")

        let disabled = ActionAvailability.disabled(item: "Paste Edits", requirement: "copy edits first")
        #expect(!disabled.isEnabled && disabled.isDisabled)
        #expect(disabled.disabledReason == "Paste Edits — copy edits first")
        #expect(disabled.menuHelpTag == disabled.disabledReason)
        #expect(disabled.tooltip(whenEnabled: "Paste edits.") == disabled.disabledReason)

        // Blank reason input still enforces non-empty invariant.
        let blankDisabled = ActionAvailability.disabled("   \n ")
        #expect(!blankDisabled.isEnabled)
        #expect(blankDisabled.disabledReason == ActionAvailability.fallbackReason)
        #expect(!(blankDisabled.disabledReason ?? "").isEmpty)

        // Single-predicate and firstBlocker helpers.
        #expect(ActionAvailability.when(true, item: "Save", requirement: "move a slider") == .enabled)
        #expect(!ActionAvailability.when(false, item: "Save", requirement: "move a slider").isEnabled)
        #expect(ActionAvailability.from(disabledReason: nil) == .enabled)
        #expect(ActionAvailability.from(disabledReason: "   ") == .enabled)
        #expect(ActionAvailability.from(disabledReason: "Video only").disabledReason == "Video only")

        let first = ActionAvailability.firstBlocker([
            .enabled,
            .disabled(item: "First", requirement: "must win"),
            .disabled(item: "Second", requirement: "should not win"),
        ])
        #expect(first.disabledReason == "First — must win")
        #expect(ActionAvailability.firstBlocker([.enabled, .enabled]) == .enabled)
    }

    @Test func inlineParentheticalGroupHeaderAndMenuVisibilityHelpers() {
        #expect(ActionAvailability.reason(item: "Font", requirement: "add text") == "Font — add text")
        #expect(ActionAvailability.inlineParenthetical(label: "Keep", reason: "none") == "Keep (none)")
        #expect(ActionAvailability.groupHeader(state: "Empty", guidance: "Add media") == "Empty — Add media")
        #expect(ActionAvailability.groupHeader(state: "No audio") == "No audio")

        // Instance inlineLabel extracts requirement clause after " — " or uses raw reason.
        #expect(ActionAvailability.enabled.inlineLabel("Keep") == "Keep")
        let noMoments = ActionAvailability.disabled(item: "Keep", requirement: "no moments yet")
        #expect(noMoments.inlineLabel("Keep") == "Keep (no moments yet)")
        #expect(noMoments.inlineLabel("Keep", shortReason: "none yet") == "Keep (none yet)")
        #expect(ActionAvailability.disabled("Video only").inlineLabel("Stabilise") == "Stabilise (Video only)")

        // Instance groupHeader.
        #expect(ActionAvailability.enabled.groupHeader(guidance: "Run") == nil)
        #expect(ActionAvailability.disabled("Empty").groupHeader(guidance: "Run") == "Empty — Run")
        #expect(ActionAvailability.disabled("No audio").groupHeader() == "No audio")

        // Menu visibility rejects empty and single-disabled-item menus.
        #expect(!ActionAvailability.shouldShowMenu(items: []))
        #expect(!ActionAvailability.shouldShowMenu(items: [.disabled("Nothing to reset")]))
        #expect(ActionAvailability.shouldShowMenu(items: [.enabled]))
        #expect(ActionAvailability.shouldShowMenu(items: [.disabled("Reason 1"), .enabled]))
        #expect(ActionAvailability.shouldShowMenu(items: [.disabled("Reason 1"), .disabled("Reason 2")]))
    }

    // MARK: - FileScope & FileScopeLabel (UX-007 / UXP-5)

    @Test func fileScopeLabelsAvailabilityAndZeroCountTransitions() {
        let counts = FileScopeCounts(hasCurrent: true, selected: 3, shown: 12, picked: 5, total: 240)
        #expect(FileScopeLabel.label(for: .selected, counts: counts).contains("3"))
        #expect(FileScopeLabel.label(for: .shown, counts: counts).contains("12 of 240"))
        #expect(FileScopeLabel.label(for: .picked, counts: counts).contains("5"))

        for scope in FileScope.allCases {
            let availability = FileScopeLabel.availability(for: scope, counts: counts)
            #expect(availability.isEnabled, "scope \(scope)")
            #expect(availability.disabledReason == nil, "scope \(scope)")
            #expect(FileScopeLabel.disabledReason(for: scope, counts: counts) == nil, "scope \(scope)")
        }

        // Retired scope nouns never appear in any formatted phrase.
        let retired = ["Current Media", "Selected Media", "Filtered Media", "Picked Media", "Entire Folder"]
        let allLabels = FileScope.allCases.map { FileScopeLabel.label(for: $0, counts: counts) }.joined(separator: " | ")
        for term in retired {
            #expect(!allLabels.contains(term), "Found retired scope phrase '\(term)'")
        }

        // Empty library: every scope is disabled with a formatted non-empty reason.
        let empty = FileScopeCounts(hasCurrent: false, selected: 0, shown: 0, picked: 0, total: 0)
        for scope in FileScope.allCases {
            let availability = FileScopeLabel.availability(for: scope, counts: empty)
            #expect(!availability.isEnabled, "empty scope \(scope)")
            let reason = availability.disabledReason ?? ""
            #expect(!reason.isEmpty && reason.contains(ActionAvailability.reasonSeparator), "scope \(scope): \(reason)")
        }

        // Filtered library hiding all items: .current and .wholeFolder stay enabled; .shown/.selected/.picked disabled.
        let filteredEmpty = FileScopeCounts(hasCurrent: true, selected: 0, shown: 0, picked: 0, total: 24)
        #expect(FileScopeLabel.availability(for: .current, counts: filteredEmpty).isEnabled)
        #expect(FileScopeLabel.availability(for: .wholeFolder, counts: filteredEmpty).isEnabled)
        #expect(!FileScopeLabel.availability(for: .selected, counts: filteredEmpty).isEnabled)
        #expect(!FileScopeLabel.availability(for: .picked, counts: filteredEmpty).isEnabled)
        #expect(FileScopeLabel.disabledReason(for: .shown, counts: filteredEmpty)?.localizedCaseInsensitiveContains("filter") == true)
        #expect(FileScopeLabel.disabledReason(for: .picked, counts: filteredEmpty)?.localizedCaseInsensitiveContains("pick") == true)
    }

    @Test func pointOfActionPluralisationAndShotScopeHelpers() {
        #expect(FileScopeLabel.applyActionTitle(selectedCount: 3, currentIsInSelection: true) == "Apply to 3 selected files")
        #expect(FileScopeLabel.applyActionTitle(selectedCount: 1, currentIsInSelection: true) == "Apply to 1 selected file")
        #expect(FileScopeLabel.applyActionTitle(selectedCount: 3, currentIsInSelection: false).contains("not in selection"))
        #expect(FileScopeLabel.applyActionTitle(selectedCount: 0, currentIsInSelection: false) == "Apply to current file")

        #expect(FileScopeLabel.actionTargetLabel(verb: "Find Moments in", count: 3, singular: "video", plural: "videos") == "Find Moments in 3 selected videos")
        #expect(FileScopeLabel.actionTargetLabel(verb: "Find Moments in", count: 1, singular: "video", plural: "videos") == "Find Moments in 1 selected video")

        #expect(FileScopeLabel.filterStateBadge(shown: 6, of: 240, isFiltered: true) == "Filtered · 6 of 240 shown")
        #expect(FileScopeLabel.filterStateBadge(shown: 240, of: 240, isFiltered: false) == "Showing all files")

        #expect(FileScopeLabel.shotLabel(index: 3) == "Shot 3")
        #expect(FileScopeLabel.shotLabel(index: nil) == "Current shot")
        #expect(FileScopeLabel.shotsLabel(count: 1) == "Current shot")
        #expect(FileScopeLabel.shotsLabel(count: 4) == "4 shots")
        #expect(FileScopeLabel.shotAvailability(selectedCount: 1, hasCurrentShot: false).isEnabled)
        #expect(FileScopeLabel.shotAvailability(selectedCount: 0, hasCurrentShot: true).isEnabled)
        let noShot = FileScopeLabel.shotAvailability(selectedCount: 0, hasCurrentShot: false)
        #expect(!noShot.isEnabled && (noShot.disabledReason?.contains(ActionAvailability.reasonSeparator) == true))
    }
}
