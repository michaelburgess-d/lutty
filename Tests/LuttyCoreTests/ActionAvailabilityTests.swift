import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ActionAvailabilityTests {
    // MARK: - ActionAvailability core invariants (UX-010 / UXP-9)

    @Test func enabledStateHasNilReasonAndDisabledStateAlwaysHasNonEmptyReason() {
        let enabled = ActionAvailability.enabled
        #expect(enabled.isEnabled)
        #expect(!enabled.isDisabled)
        #expect(enabled.disabledReason == nil)
        #expect(enabled.menuHelpTag == nil)
        #expect(enabled.tooltip(whenEnabled: "Copy edits.") == "Copy edits.")

        let disabled = ActionAvailability.disabled(item: "Paste Edits", requirement: "copy edits first")
        #expect(!disabled.isEnabled)
        #expect(disabled.isDisabled)
        #expect(disabled.disabledReason == "Paste Edits — copy edits first")
        #expect(disabled.menuHelpTag == "Paste Edits — copy edits first")
        #expect(disabled.tooltip(whenEnabled: "Paste edits.") == "Paste Edits — copy edits first")

        // Blank reason input still enforces non-empty invariant
        let blankDisabled = ActionAvailability.disabled("   \n ")
        #expect(!blankDisabled.isEnabled)
        #expect(blankDisabled.disabledReason == ActionAvailability.fallbackReason)
        #expect(!(blankDisabled.disabledReason ?? "").isEmpty)
    }

    @Test func singlePredicateHelpersKeepEnabledAndReasonInSync() {
        let canSave = ActionAvailability.when(true, item: "Save as Custom Style", requirement: "move a slider first")
        #expect(canSave == .enabled)

        let cannotSave = ActionAvailability.when(false, item: "Save as Custom Style", requirement: "move a slider first")
        #expect(!cannotSave.isEnabled)
        #expect(cannotSave.disabledReason == "Save as Custom Style — move a slider first")

        let fromNil = ActionAvailability.from(disabledReason: nil)
        #expect(fromNil == .enabled)

        let fromWhitespace = ActionAvailability.from(disabledReason: "   ")
        #expect(fromWhitespace == .enabled)

        let fromReason = ActionAvailability.from(disabledReason: "Video only")
        #expect(!fromReason.isEnabled)
        #expect(fromReason.disabledReason == "Video only")

        let first = ActionAvailability.firstBlocker([
            .enabled,
            .disabled(item: "Remember My Tweaks", requirement: "turn on Normalise Source, then tweak a slider"),
            .disabled(item: "Secondary", requirement: "should not win"),
        ])
        #expect(!first.isEnabled)
        #expect(first.disabledReason == "Remember My Tweaks — turn on Normalise Source, then tweak a slider")
        #expect(ActionAvailability.firstBlocker([.enabled, .enabled]) == .enabled)
    }

    @Test func inlineParentheticalAndGroupHeaderPureStringHelpers() {
        // Direct pure string helpers
        #expect(
            ActionAvailability.reason(item: "Font", requirement: "add or select text first")
                == "Font — add or select text first"
        )
        #expect(
            ActionAvailability.inlineParenthetical(label: "Keep Only Moments", reason: "no moments yet")
                == "Keep Only Moments (no moments yet)"
        )
        #expect(
            ActionAvailability.groupHeader(
                state: "No moments yet",
                guidance: "Find Moments analyses sound and motion"
            ) == "No moments yet — Find Moments analyses sound and motion"
        )
        #expect(ActionAvailability.groupHeader(state: "No audio track") == "No audio track")

        // Instance inlineLabel extracts requirement clause after " — " or uses raw reason
        #expect(ActionAvailability.enabled.inlineLabel("Keep Only Moments") == "Keep Only Moments")

        let noMoments = ActionAvailability.disabled(item: "Keep Only Moments", requirement: "no moments yet")
        #expect(noMoments.inlineLabel("Keep Only Moments") == "Keep Only Moments (no moments yet)")
        #expect(noMoments.inlineLabel("Keep Only Moments", shortReason: "none yet") == "Keep Only Moments (none yet)")

        let videoOnly = ActionAvailability.disabled("Video only")
        #expect(videoOnly.inlineLabel("Stabilisation") == "Stabilisation (Video only)")

        // Instance groupHeader
        #expect(ActionAvailability.enabled.groupHeader(guidance: "Run Find Moments") == nil)
        #expect(
            ActionAvailability.disabled("No moments yet")
                .groupHeader(guidance: "Find Moments analyses sound and motion")
                == "No moments yet — Find Moments analyses sound and motion"
        )
        #expect(ActionAvailability.disabled("No audio track").groupHeader() == "No audio track")
    }

    @Test func menuVisibilityRejectsEmptyAndSingleDisabledItemMenus() {
        #expect(!ActionAvailability.shouldShowMenu(items: []))
        #expect(!ActionAvailability.shouldShowMenu(items: [.disabled("Nothing to reset")]))
        #expect(ActionAvailability.shouldShowMenu(items: [.enabled]))
        #expect(ActionAvailability.shouldShowMenu(items: [.disabled("Reason 1"), .enabled]))
        #expect(ActionAvailability.shouldShowMenu(items: [.disabled("Reason 1"), .disabled("Reason 2")]))
    }

    // MARK: - FileScope & FileScopeLabel (UX-007 / UXP-5)

    @Test func fileScopeRawValuesStayCLIStable() {
        #expect(FileScope.current.rawValue == "current")
        #expect(FileScope.selected.rawValue == "selection")
        #expect(FileScope.shown.rawValue == "filtered")
        #expect(FileScope.picked.rawValue == "picked")
        #expect(FileScope.wholeFolder.rawValue == "all")
    }

    @Test func fileScopeLabelEmitsExactFiveApprovedPhrases() {
        let counts = FileScopeCounts(hasCurrent: true, selected: 3, shown: 12, picked: 5, total: 240)

        #expect(FileScopeLabel.label(for: .current, counts: counts) == "Current file")
        #expect(FileScopeLabel.label(for: .selected, counts: counts) == "Selected files (3)")
        #expect(FileScopeLabel.label(for: .shown, counts: counts) == "Shown files (12 of 240)")
        #expect(FileScopeLabel.label(for: .picked, counts: counts) == "Picked files (5)")
        #expect(FileScopeLabel.label(for: .wholeFolder, counts: counts) == "Whole folder")

        // All non-zero scopes are enabled with nil disabledReason
        for scope in FileScope.allCases {
            let availability = FileScopeLabel.availability(for: scope, counts: counts)
            #expect(availability.isEnabled, "scope \(scope)")
            #expect(availability.disabledReason == nil, "scope \(scope)")
            #expect(FileScopeLabel.disabledReason(for: scope, counts: counts) == nil, "scope \(scope)")
        }

        // Retired scope nouns never appear in any formatted phrase
        let retired = ["Current Media", "Selected Media", "Filtered Media", "Picked Media", "Entire Folder"]
        let allLabels = FileScope.allCases.map { FileScopeLabel.label(for: $0, counts: counts) }.joined(separator: " | ")
        for term in retired {
            #expect(!allLabels.contains(term), "Found retired scope phrase '\(term)'")
        }
    }

    @Test func fileScopeZeroCountCasesAreDisabledWithActionableReasons() {
        // Empty library: every scope has count 0 and a non-empty disabled reason
        let empty = FileScopeCounts(hasCurrent: false, selected: 0, shown: 0, picked: 0, total: 0)
        for scope in FileScope.allCases {
            let availability = FileScopeLabel.availability(for: scope, counts: empty)
            #expect(!availability.isEnabled, "empty scope \(scope)")
            let reason = availability.disabledReason ?? ""
            #expect(!reason.isEmpty, "empty reason for \(scope)")
            #expect(reason.contains(ActionAvailability.reasonSeparator), "grammar for \(scope): \(reason)")
        }
        #expect(
            FileScopeLabel.disabledReason(for: .selected, counts: empty)
                == "Selected files (0) — select files in the tray or open Batch"
        )
        #expect(
            FileScopeLabel.disabledReason(for: .shown, counts: empty)
                == "Shown files (0 of 0) — open a folder or add files first"
        )
        #expect(
            FileScopeLabel.disabledReason(for: .wholeFolder, counts: empty)
                == "Whole folder — open a folder or add files first"
        )

        // Filtered library hiding all items: .shown tells the user to clear filters; .wholeFolder stays enabled
        let filteredEmpty = FileScopeCounts(hasCurrent: true, selected: 0, shown: 0, picked: 0, total: 24)
        #expect(FileScopeLabel.availability(for: .current, counts: filteredEmpty).isEnabled)
        #expect(FileScopeLabel.availability(for: .wholeFolder, counts: filteredEmpty).isEnabled)
        #expect(!FileScopeLabel.availability(for: .selected, counts: filteredEmpty).isEnabled)
        #expect(!FileScopeLabel.availability(for: .picked, counts: filteredEmpty).isEnabled)
        #expect(
            FileScopeLabel.disabledReason(for: .shown, counts: filteredEmpty)
                == "Shown files (0 of 24) — clear filters to show files"
        )
        #expect(
            FileScopeLabel.disabledReason(for: .picked, counts: filteredEmpty)
                == "Picked files (0) — mark files as Pick first"
        )
    }

    @Test func pointOfActionAndShotScopeHelpersMatchGrammar() {
        // Bulk apply labels (Plan 55 / UX-007)
        #expect(
            FileScopeLabel.applyActionTitle(selectedCount: 3, currentIsInSelection: true)
                == "Apply to 3 selected files"
        )
        #expect(
            FileScopeLabel.applyActionTitle(selectedCount: 1, currentIsInSelection: true)
                == "Apply to 1 selected file"
        )
        #expect(
            FileScopeLabel.applyActionTitle(selectedCount: 3, currentIsInSelection: false)
                == "Apply to current file only (not in selection)"
        )
        #expect(
            FileScopeLabel.applyActionTitle(selectedCount: 0, currentIsInSelection: false)
                == "Apply to current file"
        )

        // Action target count label
        #expect(
            FileScopeLabel.actionTargetLabel(verb: "Find Moments in", count: 3, singular: "video", plural: "videos")
                == "Find Moments in 3 selected videos"
        )
        #expect(
            FileScopeLabel.actionTargetLabel(verb: "Find Moments in", count: 1, singular: "video", plural: "videos")
                == "Find Moments in 1 selected video"
        )

        // Filter state badge
        #expect(FileScopeLabel.filterStateBadge(shown: 6, of: 240, isFiltered: true) == "Filtered · 6 of 240 shown")
        #expect(FileScopeLabel.filterStateBadge(shown: 240, of: 240, isFiltered: false) == "Showing all files")

        // Single/multi shot helpers
        #expect(FileScopeLabel.shotLabel(index: 3) == "Shot 3")
        #expect(FileScopeLabel.shotLabel(index: nil) == "Current shot")
        #expect(FileScopeLabel.shotsLabel(count: 1) == "Current shot")
        #expect(FileScopeLabel.shotsLabel(count: 4) == "4 shots")
        #expect(FileScopeLabel.shotAvailability(selectedCount: 1, hasCurrentShot: false).isEnabled)
        #expect(FileScopeLabel.shotAvailability(selectedCount: 0, hasCurrentShot: true).isEnabled)
        let noShot = FileScopeLabel.shotAvailability(selectedCount: 0, hasCurrentShot: false)
        #expect(!noShot.isEnabled)
        #expect(noShot.disabledReason == "Shot — select a shot on the timeline first")
    }
}
