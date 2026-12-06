import CoreGraphics
import Foundation
import LuttyCore
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func shortcutProfilesRoundTripDisabledAndScopedBindings() throws {
    var profile = ShortcutProfile()
    profile.set(nil, for: .playPause)
    profile.set(ShortcutChord("r", .option), for: .disableStyle)
    profile.set(ShortcutChord("r", .option), for: .addTitle)
    #expect(profile.validationProblems().isEmpty)
    let encoded = try JSONEncoder().encode(profile)
    let saved = try JSONDecoder().decode(ShortcutProfile.self, from: encoded)
    #expect(saved == profile)
    #expect(saved.matching(.init("space"), in: [.video]) == nil)
    #expect(saved.matching(.init("r", .option), in: [.styles]) == .disableStyle)
    #expect(saved.matching(.init("r", .option), in: [.text]) == .addTitle)
    profile.reset(.playPause)
    #expect(profile.matching(.init("space"), in: [.video]) == .playPause)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func shortcutValidationChecksOverlappingScopesAndReservedKeys() {
    var profile = ShortcutProfile()
    let arrow = ShortcutChord("left")
    #expect(profile.matching(arrow, in: [.picture, .crop, .asset]) == .cropLeft)
    #expect(profile.matching(arrow, in: [.media, .asset]) == .previousMedia)
    #expect(profile.conflicts(for: arrow, assigning: .resetPicture) == [.cropLeft])
    #expect(profile.conflicts(for: arrow, assigning: .quickExport) == [.previousMedia, .cropLeft])
    profile.set(arrow, for: .resetPicture)
    profile.set(.init("w", .command), for: .showHistory)
    #expect(profile.validationProblems().count == 2)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func browserSelectionShortcutsOverlapAllEditingTabs() {
    var profile = ShortcutProfile()
    let chord = ShortcutChord("b", .command)
    profile.set(chord, for: .selectVisible)
    #expect(profile.matching(chord, in: [.browser, .batch]) == .selectVisible)
    #expect(profile.conflicts(for: chord, assigning: .exportBatch).contains(.selectVisible))
    #expect(profile.conflicts(for: chord, assigning: .previousMedia).contains(.selectVisible))
    #expect(profile.conflicts(for: chord, assigning: .resetPicture).contains(.selectVisible))
    #expect(profile.conflicts(for: chord, assigning: .nextRetouchSource).contains(.selectVisible))
    #expect(ShortcutAction.selectVisible.defaults.isEmpty && ShortcutAction.clearSelection.defaults.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func browserScopeMigrationPreservesExistingPictureShortcuts() throws {
    let chord = ShortcutChord("h")
    let previous = ShortcutProfile(overrides: ["clearSelection": .init(chord: chord), "retouch": .init(chord: chord)])
    let saved = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(saved.bindings(for: .clearSelection).isEmpty)
    #expect(saved.matching(chord, in: [.picture, .browser]) == .retouch)
    #expect(saved.validationProblems().isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func newNavigationDefaultsPreserveExistingCustomBindings() throws {
    var previous = ShortcutProfile()
    let workflowsDefault = ShortcutChord("9", .command)
    let importDefault = ShortcutChord("i", [.command, .shift])
    previous.set(workflowsDefault, for: .quickExport)
    previous.set(importDefault, for: .openFolder)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .quickExport) == [workflowsDefault])
    #expect(migrated.bindings(for: .openFolder) == [importDefault])
    #expect(migrated.bindings(for: .workflowsTab).isEmpty)
    #expect(migrated.bindings(for: .importMedia).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyTabDefaultYieldsToExistingCustomBinding() throws {
    let unifyDefault = ShortcutChord("u", [.command, .shift])
    #expect(ShortcutAction.unifyTab.defaults == [unifyDefault])
    #expect(ShortcutProfile().conflicts(for: unifyDefault, assigning: .unifyTab).isEmpty)
    var previous = ShortcutProfile()
    previous.set(unifyDefault, for: .addTitle)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .addTitle) == [unifyDefault])
    #expect(migrated.bindings(for: .unifyTab).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func paletteDefaultYieldsToAnExistingCustomBinding() throws {
    let paletteDefault = ShortcutChord("k", .command)
    #expect(ShortcutAction.commandPalette.defaults == [paletteDefault])
    #expect(!ShortcutAction.commandPalette.worksWhileTyping)
    var previous = ShortcutProfile()
    previous.set(paletteDefault, for: .openFolder)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .openFolder) == [paletteDefault])
    #expect(migrated.bindings(for: .commandPalette).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func retouchShortcutsKeepExistingProfilesAndVideoSpeed() throws {
    let open = ShortcutChord("h")
    let smaller = ShortcutChord("[")
    var profile = ShortcutProfile()
    #expect(profile.matching(open, in: [.picture, .asset]) == .retouch)
    #expect(profile.matching(smaller, in: [.picture, .retouch, .asset]) == .smallerRetouchBrush)
    #expect(profile.matching(smaller, in: [.picture, .video, .asset]) == .slower)
    #expect(profile.conflicts(for: smaller, assigning: .smallerRetouchBrush).isEmpty)
    profile.set(open, for: .resetGeometry)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(profile))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .retouch).isEmpty)
    #expect(migrated.matching(open, in: [.picture, .asset]) == .resetGeometry)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func tooltipStaysLeftOfTabRailAndShrinksOrHidesAtScreenEdge() throws {
    let screen = CGRect(x: -1900, y: 12, width: 1800, height: 920)
    let railButton = CGRect(x: -147, y: 500, width: 36, height: 36)
    let width = try #require(TooltipLayout.maxWidth(for: railButton, in: screen, placement: .left))
    let frame = try #require(TooltipLayout.frame(size: CGSize(width: width, height: 60),
                                                 for: railButton, in: screen, placement: .left))
    #expect(frame.maxX == railButton.minX - 12)
    #expect(screen.contains(frame))
    #expect(!railButton.intersects(frame))

    let narrowAnchor = CGRect(x: -1700, y: 16, width: 36, height: 36)
    let narrowWidth = try #require(TooltipLayout.maxWidth(for: narrowAnchor, in: screen, placement: .left))
    #expect(narrowWidth < width)
    let narrowFrame = try #require(TooltipLayout.frame(size: CGSize(width: narrowWidth, height: 90),
          for: narrowAnchor, in: screen, placement: .left))
    #expect(screen.contains(narrowFrame))
    #expect(narrowAnchor.minX - narrowFrame.maxX >= 12)

    let nearEdge = CGRect(x: -1790, y: 860, width: 36, height: 36)
    #expect(TooltipLayout.maxWidth(for: nearEdge, in: screen, placement: .left) == nil)
    #expect(TooltipLayout.frame(size: CGSize(width: 124, height: 40),
          for: nearEdge, in: screen, placement: .left) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func detectShotsUsesTheVideoScopeAndPreservesCustomBindings() throws {
    let profile = ShortcutProfile()
    let chord = ShortcutChord("b", .shift)
    #expect(profile.matching(chord, in: [.video]) == .detectShots)
    #expect(profile.matching(chord, in: [.picture, .asset]) == nil)
    let legacy = try JSONEncoder().encode(ShortcutProfile(overrides: ["split": .init(chord: chord)]))
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: legacy)
    #expect(migrated.bindings(for: .detectShots).isEmpty)
    #expect(migrated.matching(chord, in: [.video]) == .split)
}

/// Repeat and Workflows merged into one Workflows page. ⌘8 and ⌘9 both stay, so saved profiles still resolve, and
/// neither title names the old pages.
@Test(.fastTest, .timeLimit(.minutes(1))) func bothWorkflowsTabActionsSurviveTheMerge() {
    #expect(ShortcutAction.automationTab.defaults == [ShortcutChord("8", .command)])
    #expect(ShortcutAction.workflowsTab.defaults == [ShortcutChord("9", .command)])
    for action in [ShortcutAction.automationTab, .workflowsTab] {
        #expect(action.title.hasPrefix("Go to Workflows"))
        #expect(action.group == .navigation)
    }
    #expect(!ShortcutAction.allCases.contains { $0.title.contains("Repeat") || $0.title.contains("Automation") })
}

/// The media selector's shortcuts work on every tab, take free chords and yield to a saved custom binding.
@Test(.fastTest, .timeLimit(.minutes(1))) func mediaSelectorShortcutsAreGlobalAndYieldToCustomBindings() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    for action in [ShortcutAction.cycleMediaSelector, .toggleMediaSelector] {
        #expect(action.scope == .global)
        #expect(action.group == .media)
        #expect(!action.defaults.isEmpty)
        for chord in action.defaults {
            #expect(chord.isValid && !chord.isReserved)
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            #expect(profile.matching(chord, in: [.browser, .video, .asset, .media]) == action)
        }
    }
    let cycleDefault = ShortcutChord("m", [.command, .shift])
    var previous = ShortcutProfile()
    previous.set(cycleDefault, for: .addTitle)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .addTitle) == [cycleDefault])
    #expect(migrated.bindings(for: .cycleMediaSelector).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func mediaSelectorSizesCycleAndHide() {
    #expect(SelectorSize.strip.cycled == .rows)
    #expect(SelectorSize.rows.cycled == .grid)
    #expect(SelectorSize.grid.cycled == .strip)
    #expect(SelectorSize.hidden.cycled == .strip)
    #expect(SelectorSize.grid.toggledVisibility == .hidden)
    #expect(SelectorSize.hidden.toggledVisibility == .strip)
}

/// Hide or Show Inspector (⌥⌘I) and Hide or Show Timeline Lanes (⌥⌘L) work on every tab, take free chords and
/// yield to a saved binding that already uses one.
@Test(.fastTest, .timeLimit(.minutes(1))) func layoutToggleShortcutsAreGlobalAndYieldToCustomBindings() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.toggleInspector.defaults == [ShortcutChord("i", [.command, .option])])
    #expect(ShortcutAction.toggleTimelineLanes.defaults == [ShortcutChord("l", [.command, .option])])
    #expect(ShortcutAction.toggleInspector.group == .navigation)
    #expect(ShortcutAction.toggleTimelineLanes.group == .timeline)
    for action in [ShortcutAction.toggleInspector, .toggleTimelineLanes] {
        #expect(action.scope == .global)
        for chord in action.defaults {
            #expect(chord.isValid && !chord.isReserved)
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            #expect(profile.matching(chord, in: [.browser, .video, .asset, .media, .text, .picture]) == action)
        }
    }
    let inspectorDefault = ShortcutChord("i", [.command, .option])
    var previous = ShortcutProfile()
    previous.set(inspectorDefault, for: .addText)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .addText) == [inspectorDefault])
    #expect(migrated.bindings(for: .toggleInspector).isEmpty)
    #expect(migrated.bindings(for: .toggleTimelineLanes) == ShortcutAction.toggleTimelineLanes.defaults)
}

/// Plan 82: Go to Record (⇧⌘R) works everywhere; ⌘Return and ⌃1–⌃3 act only on the Record tab and take free chords.
@Test(.fastTest, .timeLimit(.minutes(1))) func recordShortcutsTakeFreeChordsScopedToTheRecordTab() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.recordTab.defaults == [ShortcutChord("r", [.command, .shift])])
    #expect(ShortcutAction.recordTab.scope == .global && ShortcutAction.recordTab.group == .navigation)
    #expect(ShortcutAction.startRecording.defaults == [ShortcutChord("return", .command)])
    for action in [ShortcutAction.startRecording, .recordCaptureTab, .recordCompositeTab, .recordStreamTab] {
        #expect(action.scope == .record && action.group == .record)
        for chord in action.defaults {
            #expect(chord.isValid && !chord.isReserved)
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            #expect(profile.matching(chord, in: [.record, .browser, .video]) == action)
            #expect(profile.matching(chord, in: [.media, .browser, .video, .asset]) == nil)
        }
    }
    for action in [ShortcutAction.recordTab] {
        for chord in action.defaults { #expect(profile.conflicts(for: chord, assigning: action).isEmpty) }
    }
    // A saved profile that already used ⇧⌘R keeps it; Go to Record then has no chord.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("r", [.command, .shift]), for: .resetGeometry)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .resetGeometry) == [ShortcutChord("r", [.command, .shift])])
    #expect(migrated.bindings(for: .recordTab).isEmpty)
}

/// Cull mode's shortcuts (plan 51) are Media-scoped, take free chords next to Freeze Frame, Focus Search, the
/// arrows and Play, never work while typing, and yield to a saved binding that already uses one.
@Test(.fastTest, .timeLimit(.minutes(1))) func cullShortcutsAreMediaScopedFreeAndYieldToCustomBindings() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    let mediaScoped: [ShortcutAction: ShortcutChord] = [
        .toggleCullMode: .init("c", .option), .toggleFaceLoupe: .init("f"),
        .toggleCullOverlay: .init("i"), .compareGroupBest: .init("space", .option),
        .previousInGroup: .init("left", .option), .nextInGroup: .init("right", .option),
    ]
    for (action, chord) in mediaScoped {
        #expect(action.defaults == [chord])
        #expect(action.scope == .media)
        #expect(action.group == .media)
        #expect(!action.worksWhileTyping)
        #expect(chord.isValid && !chord.isReserved)
        #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
        #expect(profile.matching(chord, in: [.browser, .asset, .video, .media]) == action)
        // Media scope only: the same key never fires the Cull action on another tab.
        #expect(profile.matching(chord, in: [.browser, .asset, .video, .picture]) != action)
        #expect(profile.matching(chord, in: [.browser, .asset, .video, .styles]) == nil)
    }
    // Group Burst / Version Stacks (G) is browser-scoped so it works on Media, Batch, and Grid without leaking Media scope.
    let stackChord = ShortcutChord("g")
    #expect(ShortcutAction.toggleGroupStacks.defaults == [stackChord])
    #expect(ShortcutAction.toggleGroupStacks.scope == .browser)
    #expect(ShortcutAction.toggleGroupStacks.group == .media)
    #expect(!ShortcutAction.toggleGroupStacks.worksWhileTyping)
    #expect(profile.conflicts(for: stackChord, assigning: .toggleGroupStacks).isEmpty)
    #expect(profile.matching(stackChord, in: [.browser, .batch]) == .toggleGroupStacks)
    #expect(profile.matching(stackChord, in: [.browser, .media]) == .toggleGroupStacks)
    // Browser scope migration drops a conflicting custom toggleGroupStacks binding in favor of a page-specific one.
    let customStackConflict = ShortcutProfile(overrides: [
        "toggleGroupStacks": .init(chord: .init("h")),
        "retouch": .init(chord: .init("h")),
    ])
    let migratedCustomStack = try JSONDecoder().decode(
        ShortcutProfile.self,
        from: JSONEncoder().encode(customStackConflict)
    )
    #expect(migratedCustomStack.validationProblems().isEmpty)
    #expect(migratedCustomStack.bindings(for: .toggleGroupStacks).isEmpty)
    #expect(migratedCustomStack.matching(.init("h"), in: [.picture, .browser]) == .retouch)
    #expect(ShortcutAction.previousInGroup.repeats && ShortcutAction.nextInGroup.repeats)
    #expect(profile.matching(.init("f", .shift), in: [.video, .media, .asset]) == .freezeFrame)
    #expect(profile.matching(.init("f", .command), in: [.media]) == .focusSearch)
    #expect(profile.matching(.init("space"), in: [.video, .media]) == .playPause)
    #expect(profile.matching(.init("left"), in: [.media, .asset]) == .previousMedia)

    var previous = ShortcutProfile()
    previous.set(ShortcutChord("g"), for: .quickExport)
    previous.set(ShortcutChord("left", .option), for: .zoomFit)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .quickExport) == [ShortcutChord("g")])
    #expect(migrated.bindings(for: .toggleGroupStacks).isEmpty)
    #expect(migrated.bindings(for: .previousInGroup).isEmpty)
    #expect(migrated.bindings(for: .toggleFaceLoupe) == [ShortcutChord("f")])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func shotMatchShortcutsUseOptionMAndVWithoutConflicts() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.matchToReference.defaults == [ShortcutChord("m", .option)])
    #expect(ShortcutAction.toggleMatchReference.defaults == [ShortcutChord("v", .option)])
    #expect(ShortcutAction.matchToReference.title == "Match to Reference")
    #expect(ShortcutAction.toggleMatchReference.title == "Toggle Match Reference View")
    // No default chord anywhere else uses either key, in any scope.
    let taken = ShortcutAction.allCases.filter { ![.matchToReference, .toggleMatchReference].contains($0) }
        .flatMap(\.defaults)
    for action in [ShortcutAction.matchToReference, .toggleMatchReference] {
        #expect(action.scope == .asset && action.group == .styles)
        for chord in action.defaults {
            #expect(chord.isValid && !chord.isReserved && !taken.contains(chord))
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            #expect(profile.matching(chord, in: [.browser, .video, .asset, .styles]) == action)
        }
    }
    // A saved profile that already gave ⌥M to another asset action keeps it; Match to Reference loses its default.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("m", .option), for: .markPick)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .markPick) == [ShortcutChord("m", .option)])
    #expect(migrated.bindings(for: .matchToReference).isEmpty)
    #expect(migrated.bindings(for: .toggleMatchReference) == ShortcutAction.toggleMatchReference.defaults)
}

/// Plan 80: Composite layout keys (`1`–`9`), cut (`b`), and next focus (`n`) live in `.composite` scope
/// without conflicting with `.asset` (`1`/`2`/`0`) or `.video` (`b`/`k`/`l`/`,`/`.`), yield cleanly during
/// profile migration, and `HistoryDocument.composite` round-trips through Codable.
@Test(.fastTest, .timeLimit(.minutes(1))) func compositeShortcutsAvoidAssetAndVideoConflictsAndMigrate() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)

    let expected: [(ShortcutAction, String)] = [
        (.compositeLayout1, "1"), (.compositeLayout2, "2"), (.compositeLayout3, "3"),
        (.compositeLayout4, "4"), (.compositeLayout5, "5"), (.compositeLayout6, "6"),
        (.compositeLayout7, "7"), (.compositeLayout8, "8"), (.compositeLayout9, "9"),
        (.compositeNextFocus, "n"), (.compositeCutScene, "b"),
    ]
    for (action, key) in expected {
        #expect(action.scope == .composite)
        #expect(action.group == .record)
        #expect(!action.worksWhileTyping)
        let chord = ShortcutChord(key)
        #expect(action.defaults == [chord])
        #expect(chord.isValid && !chord.isReserved)
        #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
        #expect(profile.matching(chord, in: [.record, .composite, .browser]) == action)
        // Does not leak onto editing tabs where 1/2 are zoom and b is split.
        #expect(profile.matching(chord, in: [.picture, .asset, .video, .browser]) != action)
    }

    // Verify existing .asset (`1`, `2`) and .video (`b`) bindings still match on editing tabs without conflict.
    #expect(profile.matching(.init("1"), in: [.picture, .asset, .video]) == .zoomFit)
    #expect(profile.matching(.init("2"), in: [.picture, .asset, .video]) == .zoomActual)
    #expect(profile.matching(.init("b"), in: [.picture, .asset, .video]) == .split)
    #expect(profile.conflicts(for: .init("1"), assigning: .zoomFit).isEmpty)
    #expect(profile.conflicts(for: .init("2"), assigning: .zoomActual).isEmpty)
    #expect(profile.conflicts(for: .init("b"), assigning: .split).isEmpty)

    // Saved custom binding on Record or Global using "n" wins over newly introduced compositeNextFocus default.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("n"), for: .startRecording)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .startRecording) == [ShortcutChord("n")])
    #expect(migrated.bindings(for: .compositeNextFocus).isEmpty)
    #expect(migrated.bindings(for: .compositeCutScene) == [ShortcutChord("b")])

    // HistoryDocument.composite & HistoryDocument.recordCapture Codable round-trip.
    let encodedDoc = try JSONEncoder().encode(HistoryDocument.composite)
    let decodedDoc = try JSONDecoder().decode(HistoryDocument.self, from: encodedDoc)
    #expect(decodedDoc == .composite)

    let encodedCaptureDoc = try JSONEncoder().encode(HistoryDocument.recordCapture)
    let decodedCaptureDoc = try JSONDecoder().decode(HistoryDocument.self, from: encodedCaptureDoc)
    #expect(decodedCaptureDoc == .recordCapture)

    let encodedGraphDoc = try JSONEncoder().encode(HistoryDocument.workflowGraph)
    let decodedGraphDoc = try JSONDecoder().decode(HistoryDocument.self, from: encodedGraphDoc)
    #expect(decodedGraphDoc == .workflowGraph)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoMomentsShortcutsHaveNoConflictsAndRespectMigrationGuard() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.findMoments.defaults == [ShortcutChord("m", .shift)])
    #expect(ShortcutAction.findMoments.scope == .video && ShortcutAction.findMoments.group == .timeline)
    #expect(ShortcutAction.keepMoment.defaults.isEmpty && ShortcutAction.keepMoment.scope == .momentSelection)
    #expect(ShortcutAction.keepOnlyMoments.defaults.isEmpty && ShortcutAction.keepOnlyMoments.scope == .video)
    #expect(profile.conflicts(for: ShortcutChord("m", .shift), assigning: .findMoments).isEmpty)
    #expect(profile.matching(ShortcutChord("m", .shift), in: [.video, .asset]) == .findMoments)

    // Saved custom ⇧M binding wins on migration; findMoments loses its default.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("m", .shift), for: .split)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .split) == [ShortcutChord("m", .shift)])
    #expect(migrated.bindings(for: .findMoments).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func depthShortcutsArePictureScopedFreeAndYieldToCustomBindings() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.pickFocusPoint.defaults == [ShortcutChord("f")])
    #expect(ShortcutAction.toggleDepthOverlay.defaults == [ShortcutChord("d")])
    #expect(ShortcutAction.pickFocusPoint.scope == .picture && ShortcutAction.pickFocusPoint.group == .picture)
    #expect(ShortcutAction.toggleDepthOverlay.scope == .picture && ShortcutAction.toggleDepthOverlay.group == .picture)
    #expect(!ShortcutAction.pickFocusPoint.worksWhileTyping && !ShortcutAction.toggleDepthOverlay.worksWhileTyping)
    #expect(profile.conflicts(for: ShortcutChord("f"), assigning: .pickFocusPoint).isEmpty)
    #expect(profile.conflicts(for: ShortcutChord("d"), assigning: .toggleDepthOverlay).isEmpty)
    #expect(profile.matching(ShortcutChord("f"), in: [.browser, .asset, .video, .picture]) == .pickFocusPoint)
    #expect(profile.matching(ShortcutChord("d"), in: [.browser, .asset, .video, .picture]) == .toggleDepthOverlay)
    // Does not conflict with Cull's F (.toggleFaceLoupe) in .media scope or ⌘D (.sameAsPrevious).
    #expect(profile.matching(ShortcutChord("f"), in: [.browser, .asset, .video, .media]) == .toggleFaceLoupe)
    #expect(profile.matching(ShortcutChord("d", .command), in: [.browser, .asset, .video, .picture]) == .sameAsPrevious)

    // Saved custom F/D binding in Picture or Asset scope wins on migration; depth defaults yield cleanly.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("f"), for: .resetPicture)
    previous.set(ShortcutChord("d"), for: .zoomFit)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .resetPicture) == [ShortcutChord("f")])
    #expect(migrated.bindings(for: .zoomFit) == [ShortcutChord("d")])
    #expect(migrated.bindings(for: .pickFocusPoint).isEmpty)
    #expect(migrated.bindings(for: .toggleDepthOverlay).isEmpty)
}
