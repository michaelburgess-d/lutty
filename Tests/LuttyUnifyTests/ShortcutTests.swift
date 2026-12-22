import CoreGraphics
import Foundation
import LuttyCamera
@testable import LuttyCore
import Testing
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShortcutTests {
    @Test func shortcutProfilesRoundTripDisabledAndScopedBindings() throws {
        var profile = ShortcutProfile()
        profile.set(nil, for: .playPause)
        profile.set(ShortcutChord("r", .option), for: .disableStyle)
        profile.set(ShortcutChord("r", .option), for: .addText)
        #expect(profile.validationProblems().isEmpty)
        let encoded = try JSONEncoder().encode(profile)
        let saved = try JSONDecoder().decode(ShortcutProfile.self, from: encoded)
        #expect(saved == profile)
        #expect(saved.matching(.init("space"), in: [.video]) == nil)
        #expect(saved.matching(.init("r", .option), in: [.styles]) == .disableStyle)
        #expect(saved.matching(.init("r", .option), in: [.text]) == .addText)
        profile.reset(.playPause)
        #expect(profile.matching(.init("space"), in: [.video]) == .playPause)
    }

    @Test func addTitleTakesTWhereverAPhotoOrVideoIsOpen() throws {
        #expect(ShortcutProfile().matching(.init("t"), in: [.global, .asset]) == .addTitle)
        #expect(ShortcutProfile().bindings(for: .addText).isEmpty)
        #expect(ShortcutProfile().validationProblems().isEmpty)

        // A key chosen for the Text tab's Add Title can be another tab's too. That tab keeps it.
        var older = ShortcutProfile()
        older.set(ShortcutChord("r", .option), for: .disableStyle)
        older.set(ShortcutChord("r", .option), for: .addTitle)
        let opened = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(older))
        #expect(opened.validationProblems().isEmpty)
        #expect(opened.bindings(for: .disableStyle) == [ShortcutChord("r", .option)])
        #expect(opened.bindings(for: .addTitle).isEmpty)
    }

    @Test func shortcutValidationChecksOverlappingScopesAndReservedKeys() {
        var profile = ShortcutProfile()
        let arrow = ShortcutChord("left")
        #expect(profile.matching(arrow, in: [.picture, .crop, .asset]) == .cropLeft)
        #expect(profile.matching(arrow, in: [.media, .asset]) == .previousMedia)
        #expect(profile.conflicts(for: arrow, assigning: .resetPicture) == [.previousFrame, .cropLeft])
        #expect(profile.conflicts(for: arrow, assigning: .quickExport) == [.previousMedia, .previousFrame, .cropLeft])
        profile.set(arrow, for: .resetPicture)
        profile.set(.init("w", .command), for: .showHistory)
        // The arrow clashes twice, and only Close Project may use ⌘W.
        #expect(profile.validationProblems().count == 3)
        #expect(ShortcutChord("w", .command).isReserved(for: .showHistory))
        #expect(!ShortcutChord("w", .command).isReserved(for: .closeProject))
    }

    /// Settings and the command palette set shortcuts with these rules.
    @Test func choosingKeysAsksBeforeTakingThemFromAnotherCommand() {
        var profile = ShortcutProfile()
        let undo = ShortcutChord("z", .command)
        let before = profile
        #expect(profile.assign(undo, to: .showHistory) == .overlaps([.undo]))
        #expect(profile.assign(.init("w", .command), to: .showHistory) == .reserved)
        #expect(profile == before)
        #expect(ShortcutProfile.Assignment.overlaps([.undo]).message(for: undo) == "⌘Z overlaps Undo.")

        #expect(profile.assign(undo, to: .showHistory, replacing: true) == .assigned)
        #expect(profile.bindings(for: .showHistory) == [undo])
        #expect(profile.bindings(for: .undo).isEmpty)
        #expect(profile.validationProblems().isEmpty)
    }

    /// One key, one command: Save As and Save Frame, and the Media menu's Open Folder, each keep their own.
    @Test func fileShortcutsHaveOneMeaning() {
        let profile = ShortcutProfile()
        func owners(_ chord: ShortcutChord) -> [ShortcutAction] {
            ShortcutAction.allCases.filter { profile.bindings(for: $0).contains(chord) }
        }
        #expect(owners(.init("s", [.command, .shift])) == [.saveProjectAs])
        #expect(owners(.init("s", [.command, .option])) == [.grabFrame])
        #expect(owners(.init("o", .command)) == [.openFolder])
        #expect(owners(.init("w", .command)) == [.closeProject])
        #expect(profile.matching(.init("s", .command), in: [.video, .asset]) == .saveProject)
    }

    @Test func timelineKeysFollowTheirScopes() {
        let profile = ShortcutProfile()
        let video: Set<ShortcutScope> = [.global, .browser, .asset, .video, .videoArrows]
        #expect(profile.matching(.init("left"), in: video) == .previousFrame)
        #expect(profile.matching(.init("right", .shift), in: video) == .forwardTenFrames)
        #expect(profile.matching(.init("up"), in: video) == .previousEdit)
        #expect(profile.matching(.init("home"), in: video) == .goToStart)
        #expect(profile.matching(.init("q"), in: video) == .trimStartToPlayhead)
        #expect(profile.matching(.init("b", .command), in: video) == .split)
        // `,` and `.` always step a frame, whatever is selected.
        #expect(profile.matching(.init(","), in: video.union([.timelineSelection])) == .previousFrame)
        // Media and Crop keep the arrows.
        #expect(profile.matching(.init("left"), in: [.global, .browser, .asset, .media, .video]) == .previousMedia)
        #expect(profile.matching(.init("left"), in: [.global, .browser, .asset, .picture, .crop, .video]) == .cropLeft)
        // Compare's key matches its button: held alone it shows the original.
        #expect(profile.matching(.init("`"), in: video) == .compareNormalized)
        #expect(profile.matching(.init("`", .shift), in: video) == .compareCreative)
        // Live Stream's plain N cycles focus, so Snapping must not answer there.
        let stream = ShortcutContext(page: "record", hasSelection: true, isVideo: true, recordSection: .stream)
        #expect(profile.matching(.init("n"), in: stream.activeScopes()) == nil)
    }

    @Test func savedCustomKeysWinOverNewDefaults() throws {
        let previous = ShortcutProfile(overrides: [
            "freezeFrame": .init(chord: .init("q")),
            "detectShots": .init(chord: .init("b", .command)),
            "grabFrame": .init(chord: .init("s", [.command, .shift])),
        ])
        let saved = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
        #expect(saved.validationProblems().isEmpty)
        #expect(saved.bindings(for: .freezeFrame) == [.init("q")])
        #expect(saved.bindings(for: .trimStartToPlayhead).isEmpty)
        #expect(saved.bindings(for: .detectShots) == [.init("b", .command)])
        #expect(saved.bindings(for: .split) == [.init("b")])
        #expect(saved.bindings(for: .grabFrame) == [.init("s", [.command, .shift])])
        #expect(saved.bindings(for: .saveProjectAs).isEmpty)
    }

    @Test func browserSelectionShortcutsOverlapAllEditingTabsAndYieldOnMigration() throws {
        var profile = ShortcutProfile()
        let chord = ShortcutChord("b", .command)
        profile.set(chord, for: .selectVisible)
        #expect(profile.matching(chord, in: [.browser, .batch]) == .selectVisible)
        #expect(profile.conflicts(for: chord, assigning: .exportBatch).contains(.selectVisible))
        #expect(profile.conflicts(for: chord, assigning: .previousMedia).contains(.selectVisible))
        #expect(profile.conflicts(for: chord, assigning: .resetPicture).contains(.selectVisible))
        #expect(profile.conflicts(for: chord, assigning: .nextRetouchSource).contains(.selectVisible))

        // Browser scope migration drops a conflicting custom browser binding in favour of a page-specific one.
        for browserAction in ["selectVisible", "clearSelection", "toggleGroupStacks"] {
            let clash = ShortcutChord("h")
            let previous = ShortcutProfile(overrides: [browserAction: .init(chord: clash), "retouch": .init(chord: clash)])
            let saved = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
            #expect(saved.validationProblems().isEmpty)
            let action = try #require(ShortcutAction(rawValue: browserAction))
            #expect(saved.bindings(for: action).isEmpty)
            #expect(saved.matching(clash, in: [.picture, .browser]) == .retouch)
        }
    }

    /// The camera desk covers the project and has its own keys. No default of the project's may get past it, or a key
    /// would do one thing in the desk and another underneath, unseen.
    @Test func theCameraDeskLetsNoProjectShortcutThrough() {
        for action in ShortcutAction.allCases {
            for chord in action.defaults {
                let key = DeskKey(code: .max, character: chord.key, command: chord.modifiers.contains(.command),
                                  shift: chord.modifiers.contains(.shift), option: chord.modifiers.contains(.option),
                                  control: chord.modifiers.contains(.control))
                #expect(!key.isForSystem, "\(action.title) would run under the desk with \(chord.display)")
            }
        }
        let owners = ShortcutAction.allCases.filter { $0.defaults.contains(ShortcutChord("k", [.command, .shift])) }
        #expect(owners == [.openCamera])
    }

    /// Data-driven property test: zero unintended collisions via `ShortcutScope.canOverlap` across EVERY
    /// `ShortcutAction.allCases` in both the legacy scheme (v1) and current scheme (v2).
    @Test func allDefaultShortcutsHaveZeroUnintendedCollisions() {
        for scheme in [1, ShortcutProfile.currentSchemeVersion] {
            let profile = ShortcutProfile(schemeVersion: scheme)
            #expect(profile.validationProblems().isEmpty, "Scheme \(scheme) has validation problems")
            for action in ShortcutAction.allCases {
                for chord in profile.bindings(for: action) {
                    #expect(chord.isValid && !chord.isReserved(for: action),
                            "Scheme \(scheme) \(action.rawValue) has invalid/reserved default \(chord.display)")
                    let conflicts = profile.conflicts(for: chord, assigning: action)
                    #expect(conflicts.isEmpty,
                            "Scheme \(scheme) \(action.rawValue) (\(chord.display)) conflicts with \(conflicts.map(\.rawValue))")
                    #expect(profile.matching(chord, in: [action.scope(for: chord)]) == action,
                            "Scheme \(scheme) \(action.rawValue) (\(chord.display)) did not match in its own scope \(action.scope(for: chord))")
                }
            }
        }
    }

    /// Data-driven property test: every post-v1 action with a factory default yields cleanly to a
    /// preexisting custom user binding on decode, leaving the migrated profile conflict-free.
    @Test func migratedFactoryDefaultsYieldToPreexistingCustomBindings() throws {
        let migratedActions: [ShortcutAction] = [
            .importMedia, .workflowsTab, .rotateLeft, .rotateRight, .autoFrame, .unifyTab,
            .copyEdits, .pasteEdits, .pasteEditsSpecial, .sameAsPrevious, .commandPalette,
            .addMoment, .findMoments, .previousMoment, .nextMoment, .dismissMoment, .enhance,
            .retouch, .nextRetouchSource, .smallerRetouchBrush, .largerRetouchBrush,
            .retouchSofterBrush, .retouchHarderBrush, .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool,
            .freezeFrame, .detectShots,
            .cycleMediaSelector, .toggleMediaSelector, .toggleInspector, .toggleTimelineLanes,
            .markPick, .markReject, .clearMark,
            .recordTab, .startRecording, .recordCaptureTab, .recordCompositeTab, .recordStreamTab,
            .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
            .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
            .compositeNextFocus, .compositeCutScene,
            .toggleCullMode, .toggleGroupStacks, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
            .previousInGroup, .nextInGroup,
            .matchToReference, .toggleMatchReference, .quickLookOriginal,
            .toggleMaskOverlay, .invertMask, .toggleBrush,
            .findObjects, .toggleStickyBrush, .correctObjectTrack,
            .pickFocusPoint, .toggleDepthOverlay,
            .generationTab, .automationTab, .helpTab, .updatesTab,
            .resetEdits, .grabFrame, .copyFrame, .showHistory,
            .selectVisible, .clearSelection, .openSegmentSpeed, .addTitle,
            .findSimilar, .quickCaptureLast,
            .newProject, .openProject, .saveProject, .saveProjectAs, .projectSettings, .videoTab,
            .goToStart, .goToEnd, .previousEdit, .nextEdit, .backTenFrames, .forwardTenFrames,
            .trimStartToPlayhead, .trimEndToPlayhead,
            .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater,
            .toggleSnapping, .timelineZoomIn, .timelineZoomOut, .timelineFit, .expandPreview, .fullScreenPreview,
            .openCamera,
        ]
        let browserYieldActions: Set<ShortcutAction> = [.selectVisible, .clearSelection, .toggleGroupStacks]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for scheme in [1, ShortcutProfile.currentSchemeVersion] {
            for action in migratedActions {
                let defaults = action.defaults(forScheme: scheme)
                guard let chord = defaults.first else { continue }
                // Pick an overlapping peer outside `browserYieldActions` (preferring the same scope so
                // unrelated scopes don't collide), and clear any unrelated collateral conflict so `previous`
                // represents a valid user profile saved before `action`'s default existed.
                let customOwner = ShortcutAction.allCases.first {
                    $0 != action && !browserYieldActions.contains($0) && $0.scope == action.scope
                } ?? ShortcutAction.allCases.first {
                    $0 != action && !browserYieldActions.contains($0) && $0.scope.canOverlap(action.scope)
                }!
                var previous = ShortcutProfile(schemeVersion: scheme)
                for other in previous.conflicts(for: chord, assigning: customOwner) where other != action {
                    previous.set(nil, for: other)
                }
                previous.set(chord, for: customOwner)
                let migrated = try decoder.decode(ShortcutProfile.self, from: encoder.encode(previous))
                #expect(migrated.validationProblems().isEmpty,
                        "Scheme \(scheme) migration conflict for \(action.rawValue) (\(chord.display))")
                #expect(migrated.bindings(for: customOwner) == [chord],
                        "Scheme \(scheme) custom binding lost for \(action.rawValue)")
                #expect(migrated.bindings(for: action).isEmpty,
                        "Scheme \(scheme) \(action.rawValue) did not yield to preexisting custom binding \(chord.display)")
            }
        }
    }

    /// Plan 57 UX-024: `⌘1`–`⌘9` walk straight down the rail from Media to Export, `⌘,` opens Settings,
    /// `⌘?` opens Help, header sub-pages add `⌥`, and one-release compatibility aliases work only as fallbacks.
    @Test func railAlignedTabShortcutsWalkRailOrderAndSubPages() {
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
            #expect(profile.matching(chord, in: [.media, .asset, .video]) == entry.action)
            #expect(ShortcutContext.shortcutPages[entry.action] == entry.page)
            #expect(entry.action.scope == .global && entry.action.group == .navigation && entry.action.worksWhileTyping)
        }

        let extraTabs: [(chord: ShortcutChord, display: String, action: ShortcutAction, page: String)] = [
            (ShortcutChord(",", .command), "⌘,", .settingsTab, "settings"),
            (ShortcutChord("?", .command), "⌘?", .helpTab, "help"),
            (ShortcutChord("1", [.command, .option]), "⌥⌘1", .generationTab, "generation"),
            (ShortcutChord("4", [.command, .option]), "⌥⌘4", .videoTab, "video"),
            (ShortcutChord("8", [.command, .option]), "⌥⌘8", .automationTab, "automation"),
            (ShortcutChord("?", [.command, .option]), "⌥⌘?", .updatesTab, "updates"),
        ]
        for entry in extraTabs {
            #expect(entry.chord.display == entry.display)
            #expect(entry.action.defaults == [entry.chord])
            #expect(ShortcutContext.shortcutPages[entry.action] == entry.page)
            #expect(entry.action.scope == .global && entry.action.group == .navigation && entry.action.worksWhileTyping)
        }

        // Legacy `workflowsTab` remains a decode alias for "automation" without claiming ⌘9.
        #expect(ShortcutAction.workflowsTab.defaults.isEmpty)
        #expect(ShortcutAction.workflowsTab.defaults(forScheme: 1) == [ShortcutChord("9", .command)])
        #expect(ShortcutContext.shortcutPages[.workflowsTab] == "automation")
        #expect(!ShortcutAction.allCases.contains { $0.title.contains("Repeat") || $0.title.contains("Automation") })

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
        #expect(remapped.matching(ShortcutChord("r", [.command, .shift]), in: [.asset]) == .addTitle)

        // Explicitly disabling a tab suppresses its hidden compatibility alias.
        var disabledRecord = ShortcutProfile()
        disabledRecord.set(nil, for: .recordTab)
        #expect(disabledRecord.matching(ShortcutChord("r", [.command, .shift]), in: [.media]) == nil)
    }

    /// Legacy saved user profiles load untouched, while unmodified legacy factory profiles receive scheme 2.
    @Test func legacyUserProfileMigrationPreservesCustomizationsAndUpgradesUnmodifiedFactory() throws {
        let unmodifiedLegacyJSON = Data(#"{"version":1,"overrides":{}}"#.utf8)
        let upgraded = try JSONDecoder().decode(ShortcutProfile.self, from: unmodifiedLegacyJSON)
        #expect(upgraded.schemeVersion == ShortcutProfile.currentSchemeVersion)
        #expect(upgraded.usesCurrentScheme)
        #expect(upgraded.validationProblems().isEmpty)
        #expect(upgraded.bindings(for: .exportTab) == [ShortcutChord("9", .command)])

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
        // Non-overridden bindings in a customised legacy profile stay on scheme 1.
        #expect(preserved.bindings(for: .audioTab) == [ShortcutChord("0", .command)])
        #expect(preserved.bindings(for: .recordTab) == [ShortcutChord("r", [.command, .shift])])

        let reloaded = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(preserved))
        #expect(reloaded == preserved && reloaded.schemeVersion == 1)

        // Unsupported schemeVersion is flagged by validationProblems().
        let futureJSON = Data(#"{"version":1,"schemeVersion":99,"overrides":{}}"#.utf8)
        let futureProfile = try JSONDecoder().decode(ShortcutProfile.self, from: futureJSON)
        #expect(!futureProfile.validationProblems().isEmpty)
    }

    @Test func scopeIsolationAndContextAvailabilityForCompositeUnifyAndAssetShortcuts() throws {
        let profile = ShortcutProfile()
        // Same keys resolve to distinct scoped actions on editing vs composite/retouch/media scopes.
        #expect(profile.matching(.init("["), in: [.picture, .retouch, .asset]) == .smallerRetouchBrush)
        #expect(profile.matching(.init("["), in: [.picture, .video, .asset]) == .slower)
        #expect(profile.matching(.init("1"), in: [.picture, .asset, .video]) == .zoomFit)
        #expect(profile.matching(.init("b"), in: [.picture, .asset, .video]) == .split)
        #expect(profile.matching(.init("f"), in: [.browser, .asset, .video, .picture]) == .pickFocusPoint)
        #expect(profile.matching(.init("f"), in: [.browser, .asset, .video, .media]) == .toggleFaceLoupe)

        // HistoryDocument Codable round-trip.
        for doc in [HistoryDocument.composite, .recordCapture, .workflowGraph] {
            let decoded = try JSONDecoder().decode(HistoryDocument.self, from: JSONEncoder().encode(doc))
            #expect(decoded == doc)
        }

        // Compose › Composite resolves `.composite` transport & scope; Compose › Storyboard resolves `.storyboard`.
        let composeComposite = ShortcutContext(
            page: "unify", unifyHasPlan: true, recordCompositeActive: true,
            compositeHasDuration: true, hasCompositeReturnTarget: true
        )
        #expect(composeComposite.activeTrayTransport == .composite)
        #expect(composeComposite.activeScopes().contains(.composite))
        #expect(!composeComposite.activeScopes().contains(.video))
        #expect(composeComposite.canPerformHeadlessShortcut(.returnToComposite) == false)
        #expect(composeComposite.canPerformHeadlessShortcut(.switchTrayToTakes) == true)

        let planned = ShortcutContext(
            page: "unify", unifyHasPlan: true, recordCompositeActive: false, hasCompositeReturnTarget: true
        )
        #expect(planned.activeTrayTransport == .storyboard)
        #expect(planned.activeScopes().contains(.video))
        #expect(!planned.activeScopes().contains(.composite))
        #expect(planned.canPerformHeadlessShortcut(.returnToComposite) == true)
        #expect(planned.canPerformHeadlessShortcut(.toggleTimelineLanes))
        #expect(!planned.canPerformHeadlessShortcut(.split))
        for action in ShortcutContext.orderedTransportActions {
            #expect(planned.canPerformHeadlessShortcut(action))
            #expect(planned.canPerformAppShortcut(action) == nil)
        }

        let emptyUnify = ShortcutContext(page: "unify", unifyHasPlan: false, recordCompositeActive: false)
        #expect(emptyUnify.canPerformHeadlessShortcut(.toggleTimelineLanes))
        for action in ShortcutContext.orderedTransportActions {
            #expect(!emptyUnify.canPerformHeadlessShortcut(action))
            #expect(emptyUnify.canPerformAppShortcut(action) == false)
        }

        // Global unbound action (`openModels`) vs selection-gated (`findSimilar`) vs Styles-deferred object actions.
        let noSelection = ShortcutContext(page: "media", hasSelection: false, isVideo: false)
        let withSelection = ShortcutContext(page: "media", hasSelection: true, isVideo: false)
        #expect(noSelection.canPerformAppShortcut(.openModels) == true)
        #expect(noSelection.canPerformHeadlessShortcut(.openModels) == true)
        #expect(noSelection.canPerformAppShortcut(.findSimilar) == false)
        #expect(withSelection.canPerformAppShortcut(.findSimilar) == true)

        let stylesContext = ShortcutContext(page: "looks", hasSelection: true, isVideo: true)
        for action in [ShortcutAction.findObjects, .toggleStickyBrush, .correctObjectTrack] {
            #expect(stylesContext.canPerformAppShortcut(action) == nil)
        }
    }

    @Test func tooltipStaysLeftOfTabRailAndShrinksOrHidesAtScreenEdge() throws {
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

    @Test func mediaSelectorSizesCycleAndHide() {
        #expect(SelectorSize.strip.cycled == .grid)
        #expect(SelectorSize.rows.cycled == .grid)
        #expect(SelectorSize.grid.cycled == .strip)
        #expect(SelectorSize.hidden.cycled == .strip)
        #expect(SelectorSize.grid.toggledVisibility == .hidden)
        #expect(SelectorSize.hidden.toggledVisibility == .strip)
    }
}
