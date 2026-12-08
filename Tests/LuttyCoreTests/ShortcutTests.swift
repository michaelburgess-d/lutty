import CoreGraphics
import Foundation
import LuttyCore
import Testing
import LuttyUnify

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
    #expect(ShortcutAction.selectVisible.defaults == [ShortcutChord("a", [.command, .option])])
    #expect(ShortcutAction.clearSelection.defaults == [ShortcutChord("a", [.command, .shift])])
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
    // Legacy scheme-1 profile: custom ⌘9 and ⇧⌘I bindings win over legacy workflowsTab / importMedia defaults.
    var previous = ShortcutProfile(schemeVersion: 1)
    let workflowsDefault = ShortcutChord("9", .command)
    let importDefault = ShortcutChord("i", [.command, .shift])
    previous.set(workflowsDefault, for: .quickExport)
    previous.set(importDefault, for: .openFolder)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.schemeVersion == 1)
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .quickExport) == [workflowsDefault])
    #expect(migrated.bindings(for: .openFolder) == [importDefault])
    #expect(migrated.bindings(for: .workflowsTab).isEmpty)
    #expect(migrated.bindings(for: .importMedia).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyTabDefaultYieldsToExistingCustomBinding() throws {
    let unifyDefault = ShortcutChord("7", .command)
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

/// Repeat and Workflows merged into one Workflows page. In scheme 2 (Plan 57 UX-024), Workflows uses ⌥⌘8,
/// the duplicate ⌘9 default on `workflowsTab` is removed (freeing ⌘9 for Export), and `workflowsTab` stays
/// as a legacy decode alias so saved profiles still load and resolve cleanly.
@Test(.fastTest, .timeLimit(.minutes(1))) func bothWorkflowsTabActionsSurviveTheMerge() {
    #expect(ShortcutAction.automationTab.defaults == [ShortcutChord("8", [.command, .option])])
    #expect(ShortcutAction.workflowsTab.defaults.isEmpty)
    #expect(ShortcutAction.workflowsTab.defaults(forScheme: 1) == [ShortcutChord("9", .command)])
    for action in [ShortcutAction.automationTab, .workflowsTab] {
        #expect(action.title.hasPrefix("Go to Workflows"))
        #expect(action.group == .navigation)
        #expect(ShortcutContext.shortcutPages[action] == "automation")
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

/// Plan 82 + Plan 57 UX-024: Go to Record (⌘6, with hidden ⇧⌘R compatibility alias) works everywhere;
/// ⌘Return, ⌃1, and ⌃3 act only on the Record tab while ⌃2 (Show Composite) is global so it works from Compose and Record.
@Test(.fastTest, .timeLimit(.minutes(1))) func recordShortcutsTakeFreeChordsScopedToTheRecordTab() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.recordTab.defaults == [ShortcutChord("6", .command)])
    #expect(ShortcutAction.recordTab.scope == .global && ShortcutAction.recordTab.group == .navigation)
    #expect(ShortcutAction.startRecording.defaults == [ShortcutChord("return", .command)])
    for action in [ShortcutAction.startRecording, .recordCaptureTab, .recordStreamTab] {
        #expect(action.scope == .record && action.group == .record)
        for chord in action.defaults {
            #expect(chord.isValid && !chord.isReserved)
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            #expect(profile.matching(chord, in: [.record, .browser, .video]) == action)
            #expect(profile.matching(chord, in: [.media, .browser, .video, .asset]) == nil)
        }
    }
    #expect(ShortcutAction.recordCompositeTab.scope == .global && ShortcutAction.recordCompositeTab.group == .record)
    for chord in ShortcutAction.recordCompositeTab.defaults {
        #expect(chord.isValid && !chord.isReserved)
        #expect(profile.conflicts(for: chord, assigning: .recordCompositeTab).isEmpty)
        #expect(profile.matching(chord, in: [.record, .browser, .video]) == .recordCompositeTab)
        #expect(profile.matching(chord, in: [.global, .browser]) == .recordCompositeTab)
    }
    for action in [ShortcutAction.recordTab] {
        for chord in action.defaults { #expect(profile.conflicts(for: chord, assigning: action).isEmpty) }
    }
    // A saved profile that already used ⌘6 keeps it; Go to Record then yields cleanly.
    var previous = ShortcutProfile()
    previous.set(ShortcutChord("6", .command), for: .resetGeometry)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .resetGeometry) == [ShortcutChord("6", .command)])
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

    // Compose › Composite (`page == "unify"` + `recordCompositeActive == true`) resolves `.composite` transport & scope.
    let composeComposite = ShortcutContext(
        page: "unify",
        unifyHasPlan: true,
        recordCompositeActive: true,
        compositeHasDuration: true,
        hasCompositeReturnTarget: true
    )
    #expect(composeComposite.activeTrayTransport == .composite)
    let composeCompositeScopes = composeComposite.activeScopes()
    #expect(composeCompositeScopes.contains(.composite))
    #expect(!composeCompositeScopes.contains(.video))
    for (action, key) in expected {
        #expect(profile.matching(ShortcutChord(key), in: composeCompositeScopes) == action)
    }
    #expect(composeComposite.canPerformHeadlessShortcut(.returnToComposite) == false)
    #expect(composeComposite.canPerformAppShortcut(.returnToComposite) == false)
    #expect(composeComposite.canPerformHeadlessShortcut(.switchTrayToTakes) == true)
    #expect(composeComposite.canPerformAppShortcut(.switchTrayToTakes) == true)

    let composeUnify = ShortcutContext(
        page: "unify",
        unifyHasPlan: true,
        recordCompositeActive: false,
        hasCompositeReturnTarget: true
    )
    #expect(composeUnify.activeTrayTransport == .storyboard)
    #expect(!composeUnify.activeScopes().contains(.composite))
    #expect(composeUnify.canPerformHeadlessShortcut(.returnToComposite) == true)
    #expect(composeUnify.canPerformAppShortcut(.returnToComposite) == true)
    #expect(composeUnify.canPerformHeadlessShortcut(.switchTrayToTakes) == false)
    #expect(composeUnify.canPerformAppShortcut(.switchTrayToTakes) == false)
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

/// Plan 57 UX-024: `⌘1`–`⌘9` walk straight down the rail from Media to Export, `⌘,` opens Settings,
/// `⌘?` opens Help, header sub-pages add `⌥` (`⌥⌘1` AI Generation, `⌥⌘8` Workflows, `⌥⌘?` Updates),
/// and one-release compatibility aliases (`⇧⌘R`, `⇧⌘U`, `⌘0`) work only as unobtrusive fallbacks.
@Test(.fastTest, .timeLimit(.minutes(1))) func railAlignedTabShortcutsWalkRailOrderAndSubPages() {
    let profile = ShortcutProfile()
    #expect(profile.schemeVersion == ShortcutProfile.currentSchemeVersion)
    #expect(profile.usesCurrentScheme)
    #expect(profile.validationProblems().isEmpty)

    let railOrder: [(key: String, action: ShortcutAction, page: String)] = [
        ("1", .mediaTab, "media"),
        ("2", .stylesTab, "looks"),
        ("3", .pictureTab, "picture"),
        ("4", .audioTab, "audio"),
        ("5", .textTab, "text"),
        ("6", .recordTab, "record"),
        ("7", .unifyTab, "unify"),
        ("8", .batchTab, "batch"),
        ("9", .exportTab, "export"),
    ]
    for entry in railOrder {
        let chord = ShortcutChord(entry.key, .command)
        #expect(entry.action.defaults == [chord])
        #expect(profile.bindings(for: entry.action) == [chord])
        #expect(profile.matching(chord, in: [.media, .asset, .video]) == entry.action)
        #expect(ShortcutContext.shortcutPages[entry.action] == entry.page)
        #expect(entry.action.scope == .global && entry.action.group == .navigation && entry.action.worksWhileTyping)
    }

    // Bottom-pinned App tabs and header sub-pages.
    let extraTabs: [(chord: ShortcutChord, display: String, action: ShortcutAction, page: String)] = [
        (ShortcutChord(",", .command), "⌘,", .settingsTab, "settings"),
        (ShortcutChord("?", .command), "⌘?", .helpTab, "help"),
        (ShortcutChord("1", [.command, .option]), "⌥⌘1", .generationTab, "generation"),
        (ShortcutChord("8", [.command, .option]), "⌥⌘8", .automationTab, "automation"),
        (ShortcutChord("?", [.command, .option]), "⌥⌘?", .updatesTab, "updates"),
    ]
    for entry in extraTabs {
        #expect(entry.chord.isValid && !entry.chord.isReserved)
        #expect(entry.chord.display == entry.display)
        #expect(entry.action.defaults == [entry.chord])
        #expect(profile.bindings(for: entry.action) == [entry.chord])
        #expect(profile.matching(entry.chord, in: [.media, .asset, .video]) == entry.action)
        #expect(ShortcutContext.shortcutPages[entry.action] == entry.page)
        #expect(entry.action.scope == .global && entry.action.group == .navigation && entry.action.worksWhileTyping)
    }

    // Duplicate ⌘9 default on workflowsTab is deleted; ⌘9 belongs exclusively to Export.
    #expect(ShortcutAction.workflowsTab.defaults.isEmpty)
    #expect(profile.bindings(for: .workflowsTab).isEmpty)
    #expect(profile.matching(ShortcutChord("9", .command), in: [.media]) == .exportTab)

    // Hidden compatibility aliases match on fresh scheme-2 profiles without appearing in primary bindings.
    let compatPairs: [(chord: ShortcutChord, action: ShortcutAction)] = [
        (ShortcutChord("r", [.command, .shift]), .recordTab),
        (ShortcutChord("u", [.command, .shift]), .unifyTab),
        (ShortcutChord("0", .command), .audioTab),
    ]
    for pair in compatPairs {
        #expect(!profile.bindings(for: pair.action).contains(pair.chord))
        #expect(profile.matching(pair.chord, in: [.media, .asset]) == pair.action)
        #expect(profile.conflicts(for: pair.chord, assigning: .addTitle).isEmpty)
    }

    // User-remapped primary binding takes precedence over a hidden compatibility alias.
    var remapped = ShortcutProfile()
    remapped.set(ShortcutChord("r", [.command, .shift]), for: .addTitle)
    #expect(remapped.validationProblems().isEmpty)
    #expect(remapped.matching(ShortcutChord("r", [.command, .shift]), in: [.text]) == .addTitle)

    // Explicitly disabling or rebinding a tab suppresses its hidden compatibility alias.
    var disabledRecord = ShortcutProfile()
    disabledRecord.set(nil, for: .recordTab)
    #expect(disabledRecord.matching(ShortcutChord("r", [.command, .shift]), in: [.media]) == nil)
}

/// Plan 57 UX-024: verify zero unintended collisions via `ShortcutScope.canOverlap` across EVERY action
/// in both the current scheme (v2) and the legacy scheme (v1).
@Test(.fastTest, .timeLimit(.minutes(1))) func allDefaultShortcutsHaveZeroUnintendedCollisions() {
    for scheme in [1, ShortcutProfile.currentSchemeVersion] {
        let profile = ShortcutProfile(schemeVersion: scheme)
        #expect(profile.validationProblems().isEmpty)
        for action in ShortcutAction.allCases {
            for chord in profile.bindings(for: action) {
                #expect(chord.isValid && !chord.isReserved,
                        "Scheme \(scheme) \(action.rawValue) has invalid/reserved default \(chord.display)")
                let conflicts = profile.conflicts(for: chord, assigning: action)
                #expect(conflicts.isEmpty,
                        "Scheme \(scheme) \(action.rawValue) (\(chord.display)) conflicts with \(conflicts.map(\.rawValue))")
            }
        }
    }
}

/// Plan 57 UX-024: legacy saved user profiles load untouched (including legacy `workflowsTab` key),
/// while unmodified legacy factory profiles and fresh profiles receive scheme 2.
@Test(.fastTest, .timeLimit(.minutes(1))) func legacyUserProfileMigrationPreservesCustomizationsAndUpgradesUnmodifiedFactory() throws {
    // 1. Unmodified legacy JSON (no `schemeVersion`, empty overrides) upgrades cleanly to scheme 2.
    let unmodifiedLegacyJSON = Data(#"{"version":1,"overrides":{}}"#.utf8)
    let upgraded = try JSONDecoder().decode(ShortcutProfile.self, from: unmodifiedLegacyJSON)
    #expect(upgraded.schemeVersion == ShortcutProfile.currentSchemeVersion)
    #expect(upgraded.usesCurrentScheme)
    #expect(upgraded.validationProblems().isEmpty)
    #expect(upgraded.bindings(for: .audioTab) == [ShortcutChord("4", .command)])
    #expect(upgraded.bindings(for: .exportTab) == [ShortcutChord("9", .command)])
    #expect(upgraded.bindings(for: .helpTab) == [ShortcutChord("?", .command)])
    #expect(upgraded.bindings(for: .generationTab) == [ShortcutChord("1", [.command, .option])])
    #expect(upgraded.bindings(for: .automationTab) == [ShortcutChord("8", [.command, .option])])
    #expect(upgraded.bindings(for: .updatesTab) == [ShortcutChord("?", [.command, .option])])

    // 2. Customized legacy JSON (no `schemeVersion`, custom overrides including `workflowsTab`)
    //    stays on scheme 1 and never overwrites user-remapped chords.
    let customLegacyJSON = Data(#"""
    {
      "version": 1,
      "overrides": {
        "workflowsTab": { "chord": { "key": "w", "modifiers": 3 } },
        "exportTab": { "chord": { "key": "e", "modifiers": 3 } },
        "playPause": { "chord": null }
      }
    }
    """#.utf8)
    let preserved = try JSONDecoder().decode(ShortcutProfile.self, from: customLegacyJSON)
    #expect(preserved.schemeVersion == 1)
    #expect(!preserved.usesCurrentScheme)
    #expect(preserved.validationProblems().isEmpty)
    #expect(preserved.bindings(for: .workflowsTab) == [ShortcutChord("w", [.command, .option])])
    #expect(preserved.bindings(for: .exportTab) == [ShortcutChord("e", [.command, .option])])
    #expect(preserved.bindings(for: .playPause).isEmpty)
    // Non-overridden bindings in a customised legacy profile stay on scheme 1 (no surprise remaps).
    #expect(preserved.bindings(for: .audioTab) == [ShortcutChord("0", .command)])
    #expect(preserved.bindings(for: .textTab) == [ShortcutChord("4", .command)])
    #expect(preserved.bindings(for: .batchTab) == [ShortcutChord("6", .command)])
    #expect(preserved.bindings(for: .recordTab) == [ShortcutChord("r", [.command, .shift])])
    #expect(preserved.bindings(for: .unifyTab) == [ShortcutChord("u", [.command, .shift])])

    // Round-tripping the preserved legacy profile keeps scheme 1 and all custom overrides intact.
    let reencoded = try JSONEncoder().encode(preserved)
    let reloaded = try JSONDecoder().decode(ShortcutProfile.self, from: reencoded)
    #expect(reloaded == preserved)
    #expect(reloaded.schemeVersion == 1)

    // 3. Explicit factory reset produces a fresh scheme-2 profile.
    let fresh = ShortcutProfile()
    #expect(fresh.schemeVersion == ShortcutProfile.currentSchemeVersion)
    #expect(fresh.overrides.isEmpty)

    // 4. Unsupported schemeVersion is flagged by validationProblems().
    let futureJSON = Data(#"{"version":1,"schemeVersion":99,"overrides":{}}"#.utf8)
    let futureProfile = try JSONDecoder().decode(ShortcutProfile.self, from: futureJSON)
    #expect(!futureProfile.validationProblems().isEmpty)
}

/// Plan 57 UX-024: newly assigned required defaults (Revert Edits, Save Frame, Copy Frame, Show History,
/// Select Shown, Clear Selection) and clean candidates (Segment Speed, Add Text) are non-empty,
/// conflict-free, scope-accurate, and yield cleanly to existing custom bindings on decode.
@Test(.fastTest, .timeLimit(.minutes(1))) func newlyAssignedDefaultsAreNonEmptyConflictFreeAndYieldOnMigration() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)

    let expected: [(action: ShortcutAction, chord: ShortcutChord, activeScopes: Set<ShortcutScope>, inactiveScopes: Set<ShortcutScope>?)] = [
        (.resetEdits, ShortcutChord("r", [.command, .option, .shift]), [.global], nil),
        (.grabFrame, ShortcutChord("s", [.command, .shift]), [.video, .asset], [.picture, .asset]),
        (.copyFrame, ShortcutChord("c", [.command, .option, .shift]), [.video, .asset], [.picture, .asset]),
        (.showHistory, ShortcutChord("h", [.command, .shift]), [.global], nil),
        (.selectVisible, ShortcutChord("a", [.command, .option]), [.browser, .media], nil),
        (.clearSelection, ShortcutChord("a", [.command, .shift]), [.browser, .media], nil),
        (.openSegmentSpeed, ShortcutChord("s"), [.video, .timelineSelection], [.video, .asset]),
        (.addText, ShortcutChord("t"), [.text, .asset], [.picture, .asset]),
    ]
    for item in expected {
        #expect(!item.action.defaults.isEmpty)
        #expect(item.action.defaults == [item.chord])
        #expect(item.chord.isValid && !item.chord.isReserved)
        #expect(profile.conflicts(for: item.chord, assigning: item.action).isEmpty)
        #expect(profile.matching(item.chord, in: item.activeScopes) == item.action)
        if let inactive = item.inactiveScopes {
            #expect(profile.matching(item.chord, in: inactive) != item.action)
        }
    }

    // Existing custom bindings win during migration when they already use one of the new defaults.
    var custom = ShortcutProfile()
    custom.set(ShortcutChord("s", [.command, .shift]), for: .quickExport)
    custom.set(ShortcutChord("r", [.command, .option, .shift]), for: .openFolder)
    custom.set(ShortcutChord("s"), for: .split)
    custom.set(ShortcutChord("t"), for: .addTitle)
    let encodedCustom = try JSONEncoder().encode(custom)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: encodedCustom)
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .quickExport) == [ShortcutChord("s", [.command, .shift])])
    #expect(migrated.bindings(for: .openFolder) == [ShortcutChord("r", [.command, .option, .shift])])
    #expect(migrated.bindings(for: .split) == [ShortcutChord("s")])
    #expect(migrated.bindings(for: .addTitle) == [ShortcutChord("t")])
    #expect(migrated.bindings(for: .grabFrame).isEmpty)
    #expect(migrated.bindings(for: .resetEdits).isEmpty)
    #expect(migrated.bindings(for: .openSegmentSpeed).isEmpty)
    #expect(migrated.bindings(for: .addText).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func openModelsShortcutIsGlobalUnboundAndAvailableEverywhere() {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.openModels.scope == .global)
    #expect(ShortcutAction.openModels.group == .navigation)
    #expect(ShortcutAction.openModels.worksWhileTyping)
    #expect(ShortcutAction.openModels.title == "Open On-Device Models")
    #expect(ShortcutAction.openModels.defaults.isEmpty)
    #expect(profile.bindings(for: .openModels).isEmpty)

    let context = ShortcutContext(page: "media", hasSelection: false, isVideo: false)
    #expect(context.canPerformAppShortcut(.openModels) == true)
    #expect(context.canPerformHeadlessShortcut(.openModels) == true)
    #expect(context.headlessPaletteUnavailableReason(for: .openModels) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStoryboardSupportsFullTransportAndTimelineLanesShortcuts() {
    let planned = ShortcutContext(page: "unify", unifyHasPlan: true, recordCompositeActive: false)
    #expect(planned.activeTrayTransport == .storyboard)
    #expect(planned.activeScopes().contains(.video))
    #expect(planned.canPerformHeadlessShortcut(.toggleTimelineLanes))
    #expect(planned.canPerformAppShortcut(.toggleTimelineLanes) == true)
    #expect(planned.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == nil)

    for action in ShortcutContext.orderedTransportActions {
        #expect(planned.canPerformHeadlessShortcut(action), "Expected \(action.rawValue) available on planned Unify")
        #expect(planned.canPerformAppShortcut(action) == nil, "Expected \(action.rawValue) deferred to live Unify check")
    }
    #expect(planned.headlessPaletteUnavailableReason(for: .playPause) == nil)
    #expect(planned.headlessPaletteUnavailableReason(for: .stop) == nil)
    // Non-transport clip editing actions remain disallowed on Unify.
    #expect(!planned.canPerformHeadlessShortcut(.split))
    #expect(planned.canPerformAppShortcut(.split) == false)

    let empty = ShortcutContext(page: "unify", unifyHasPlan: false, recordCompositeActive: false)
    #expect(empty.canPerformHeadlessShortcut(.toggleTimelineLanes))
    #expect(empty.canPerformAppShortcut(.toggleTimelineLanes) == true)
    for action in ShortcutContext.orderedTransportActions {
        #expect(!empty.canPerformHeadlessShortcut(action))
        #expect(empty.canPerformAppShortcut(action) == false)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func findSimilarShortcutMirrorsFocusSearchAndMigratesSafely() throws {
    let profile = ShortcutProfile()
    let chord = ShortcutChord("f", [.command, .shift])
    #expect(profile.validationProblems().isEmpty)
    #expect(ShortcutAction.findSimilar.title == "Find Similar Media")
    #expect(ShortcutAction.findSimilar.scope == ShortcutAction.focusSearch.scope)
    #expect(ShortcutAction.findSimilar.group == ShortcutAction.focusSearch.group)
    #expect(ShortcutAction.findSimilar.defaults == [chord])
    #expect(chord.isValid && !chord.isReserved)
    #expect(profile.conflicts(for: chord, assigning: .findSimilar).isEmpty)
    #expect(profile.matching(chord, in: [.media]) == .findSimilar)

    // Older saved profile that already bound ⇧⌘F keeps its custom mapping; findSimilar yields cleanly.
    var legacy = ShortcutProfile()
    legacy.set(chord, for: .quickExport)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(legacy))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .quickExport) == [chord])
    #expect(migrated.bindings(for: .findSimilar).isEmpty)

    let withoutSelection = ShortcutContext(page: "media", hasSelection: false, isVideo: false)
    let withSelection = ShortcutContext(page: "media", hasSelection: true, isVideo: false)
    #expect(withoutSelection.canPerformAppShortcut(.findSimilar) == false)
    #expect(withSelection.canPerformAppShortcut(.findSimilar) == true)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func objectTrackingShortcutsScopeDefaultsAndLegacyDecode() throws {
    let profile = ShortcutProfile()
    #expect(profile.validationProblems().isEmpty)

    let objectActions: [ShortcutAction] = [.findObjects, .toggleStickyBrush, .correctObjectTrack]
    #expect(objectActions.allSatisfy { $0.group == .styles && $0.scope == .styles && !$0.worksWhileTyping })

    let findChord = ShortcutChord("o", [.option, .shift])
    #expect(ShortcutAction.findObjects.defaults == [findChord])
    #expect(ShortcutAction.toggleStickyBrush.defaults.isEmpty)
    #expect(ShortcutAction.correctObjectTrack.defaults.isEmpty)
    #expect(findChord.isValid && !findChord.isReserved)
    #expect(profile.conflicts(for: findChord, assigning: .findObjects).isEmpty)
    #expect(profile.matching(findChord, in: [.styles, .asset, .video]) == .findObjects)
    #expect(profile.matching(findChord, in: [.picture, .asset]) == nil)

    // Older profile JSON without the new action keys decodes cleanly with zero validation problems.
    let legacyJSON = Data(#"{"version":1,"schemeVersion":2,"overrides":{"invertMask":{"chord":{"key":"i","modifiers":8}}}}"#.utf8)
    let decodedLegacy = try JSONDecoder().decode(ShortcutProfile.self, from: legacyJSON)
    #expect(decodedLegacy.validationProblems().isEmpty)
    #expect(decodedLegacy.bindings(for: .findObjects) == [findChord])
    #expect(decodedLegacy.bindings(for: .toggleStickyBrush).isEmpty)
    #expect(decodedLegacy.bindings(for: .correctObjectTrack).isEmpty)

    // Saved custom ⇧⌥O binding in an overlapping scope wins on migration; findObjects yields cleanly.
    var custom = ShortcutProfile()
    custom.set(findChord, for: .disableStyle)
    let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(custom))
    #expect(migrated.validationProblems().isEmpty)
    #expect(migrated.bindings(for: .disableStyle) == [findChord])
    #expect(migrated.bindings(for: .findObjects).isEmpty)

    let stylesContext = ShortcutContext(page: "looks", hasSelection: true, isVideo: true)
    #expect(objectActions.allSatisfy { stylesContext.canPerformAppShortcut($0) == nil })
}
