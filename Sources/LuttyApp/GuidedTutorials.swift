import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

typealias TutorialExample = TutorialExampleKind

enum TutorialArea: Hashable {
    /// The navigation rail's scroll view.
    case rail
    /// The inspector pane's scroll view.
    case inspector
    /// The stage and the tray: the viewer, transport, timeline and the media selector.
    case preview
    /// A control outside every scrolling pane, such as a grouped page's section title or the recording badge.
    /// It is never clipped to a viewport or scrolled to.
    case window
}

/// One control a tutorial step highlights and waits for. Each case maps one to one onto a `TutorialAction`.
///
/// To wire a step, mark its control with `.tutorialTarget(...)` and call `GuidedTutorials.perform(_:source:)` with the
/// same target when the user uses it. Only the step the tutorial expects advances, so a call at any other time is a
/// no-op. Count-valued targets (`select`, `reelAdd`) and the export completions have their own calls; see
/// `GuidedTutorials`.
enum TutorialTarget: Hashable {
    case tab(Page)
    case example(TutorialExample)
    case play, scrub, split, speed, freeze
    case style(StockLook)
    case crop(FrameCrop)
    case applyCrop
    case preset(ExportTarget)
    case exportScope, export
    /// The shared selection holds at least this many of the step's samples. Mark the tray; the coach emits it.
    case select(Int)
    /// Batch's Apply picker (`Workspace.batchApplyKind`) is set to this kind.
    case applyKind(BatchApplyKind)
    /// A Batch Apply on the tutorial's samples has committed. Mark Apply to N.
    case apply
    /// Batch's Export preset (`Workspace.batchTarget`) is set to this preset.
    case batchPreset(ExportTarget)
    /// Batch's Export N. `Workspace.exportBatch()` reports the queued jobs with `exportsQueued(_:)`.
    case batchExport
    /// The Unify reel holds at least this many of the step's samples. Mark the tray; the coach emits it.
    case reelAdd(Int)
    /// The Unify style is set to this style.
    case reelStyle(UnifyStyle)
    /// Play Draft or Render and Play Draft started.
    case reelDraft
    /// Export Reel on Reel. Report the export with `reelExportStarted(destination:)` and
    /// `reelExportFinished(success:message:)`.
    case reelExport
    /// Workflow recording started on the tutorial's source.
    case record
    /// Workflow recording paused. Mark the recording badge, which shows on every tab.
    case pause
    /// The workflow draft was saved.
    case saveWorkflow
    /// Apply ▸ Selection committed on the tutorial's samples. As the last step, it finishes the tutorial.
    case runWorkflow
    /// Cull mode entered (`cull:enter`).
    case cullEnter
    /// Media marked (`mark:pick`, etc.).
    case mark(MediaMark)
    /// Style Photos clicked in Cull (`cull:select-picks`). As the last step, it finishes the tutorial.
    case cullSelectPicks
    /// Styles' Match to… opened its reference picker. Mark the Match to… button.
    case openMatchPicker
    /// A Shot Match reference was chosen and the match started. The picker is a popover, so the Match to… button
    /// carries the marker; the reference's tile in the tray is highlighted as a sample.
    case selectMatchReference
    /// A Strength drag on the Match Layer card ended. As the last step, it finishes the tutorial.
    case adjustMatchStrength
    /// Video stabilisation enabled in Video › Effects › Stabilisation.
    case stabilise
    /// A new style layer added in Styles › Style Layers (`UX-218`).
    case addStyleLayer
    /// Subject smart mask chosen on a style layer (`UX-218`).
    case maskSubject
    /// Mask preview overlay turned on for a style layer (`UX-218`).
    case maskOverlay
    /// Selected style layer duplicated with an inverted mask (`UX-218`).
    case duplicateInvertedMask
    /// Focus point picked in Styles › TouchUp › Depth Effects (`UX-218`).
    case depthPickFocus
    /// Background / Lens Blur raised in Styles › TouchUp › Depth Effects (`UX-218`).
    case depthBlur
    /// Atmospheric Haze raised in Styles › TouchUp › Depth Effects (`UX-218`).
    case depthHaze
    /// Object mask chosen or Find Objects run on a style layer (Plan 15).
    case maskObjects
    /// Detected object bound from a viewer box or the Objects strip (Plan 15).
    case maskObjectSelect
    /// Object mask seeded or refined with the Sticky Object brush (Plan 15).
    case maskSticky
    /// Motion Blur raised in Video › Effects › Frame Processing (`Plans/40-frame-processing-NEXT.md`).
    case motionBlur
    /// Preview 2 s launched for Frame FX (`Plans/40-frame-processing-NEXT.md`).
    case previewFrameFX
    /// Enhance Resolution turned on in Export › Frame Processing (`Plans/40-frame-processing-NEXT.md`).
    case enhanceResolution
    // MEDIA, PROJECTS & EXPORT tutorials
    /// The open project closed by the person. Mark the project menu in the preview's top strip.
    case closeProject
    /// A new Photo & Video project started. Mark the Project Hub's Start button.
    case newProject
    /// The open project saved as a `.luttyproj` package. Mark the project menu; the save panel is its own window.
    case saveProject
    /// A saved project opened. Mark the Project Hub's Recent Projects list.
    case openProject
    /// Media › Selection › Copy Edits on the tutorial source.
    case copyEdits
    /// Copied edits pasted onto the step's samples. As the last step, it finishes the tutorial.
    case pasteEdits
    /// Media › Search & Filter › Find Similar on the tutorial source.
    case findSimilar
    /// The Find Similar chip's clear button. As the last step, it finishes the tutorial.
    case clearSimilar
    /// Enhance ran on the tutorial source and changed it. Mark the Enhance button; its first-run card is a popover.
    case enhance
    /// One Enhance result switched off or on. Mark the Enhance results arrow; the results are a popover.
    case enhanceResult
    /// Export's deliverable switched to Sets. Mark the Export title's deliverable switcher.
    case exportSets
    // STYLES & TOUCHUP tutorials
    /// Start Retouching in Styles › TouchUp › Retouch.
    case startRetouch
    /// A retouch edit committed on the canvas. Mark the Retouch tool picker; the canvas click is the action.
    case retouchHeal
    /// A section's Before/After compare turned on. Mark the section header's compare icon.
    case sectionCompare
    /// A Brush local mask added from Local Masks › Add Mask (the chooser is a popover).
    case addBrushMask
    /// A stroke painted into a Brush local mask. Mark the drilled-in Mask section; the canvas drag is the action.
    case brushStroke
    /// A local mask's adjustment sliders changed. Mark Adjustments on Mask.
    case localAdjust
    /// This stock look stacked on the base look with + Stack. Mark its Style Library tile.
    case stackLook(StockLook)
    /// A look's Strength changed in Active Looks.
    case lookStrength
    // VIDEO, AUDIO & TEXT tutorials
    /// Denoise raised in Video › Audio › Cleanup.
    case audioDenoise
    /// Reduce Rumble turned on in Video › Audio › Cleanup.
    case audioRumble
    /// Normalise Loudness turned on in Video › Audio › Loudness.
    case audioNormalize
    /// A text layer added from this Add Text preset on the Text tab.
    case addText(TextPreset)
    /// A text layer's placeholder words replaced. Mark the inline text box.
    case editText
    /// A text layer moved in the preview or by its position. Mark Adjust Text…, which also sets the position.
    case moveText
    /// A text layer's In/Out timing changed. Mark the Video Timing & Animation buttons.
    case textTiming
    /// A Video FX span of this kind added in Video › Effects.
    case addVideoFX(VideoFXKind)
    /// A Video FX span's Intensity changed.
    case videoFXIntensity
    // VIDEO tutorials (round 2)
    /// A cut boundary's transition set to this kind in Video › Edit › Transitions. Mark its Style tile.
    case addTransition(TimelineTransitionKind)
    /// An active transition's Duration changed.
    case transitionDuration
    /// This Clip Motion preset applied in Video › Effects › Clip Motion. Mark its preset tile.
    case clipMotionPreset(ClipMotionPreset)
    /// A Clip Motion keyframe added or changed. Mark the Scale row; any channel's keyframe counts.
    case clipMotionKeyframe
    /// A moment added at the playhead. Mark Add Moment beside the timeline.
    case addMoment
    /// The clip cut down to its moments. Mark Keep Only Moments in Video › Edit › Moments.
    case keepOnlyMoments
    // PICTURE tutorials (round 2)
    /// Auto Adjust finished on the tutorial's photo. Mark the Auto Adjust button in Styles › Look › Adjustments.
    case autoAdjust
    /// A Whole Picture Light slider changed. Mark the Light group of Adjustments.
    case adjustLight
    /// A Whole Picture Colour slider changed. Mark the Colour group of Adjustments.
    case adjustColour
    /// Straighten changed in Styles › Frame › Crop & Framing.
    case straighten
    /// Vertical or Horizontal perspective changed in Styles › Frame › Perspective & Lens.
    case perspective
    /// A Lens Correction control changed in Styles › Frame › Perspective & Lens.
    case lensCorrection
    /// The Whole Picture edits saved as a Custom Style. Mark Save as Custom Style…; the name sheet is its own window.
    case saveCustomStyle
    /// A saved Custom Style applied from the Style Library. Mark the newest Custom Style tile.
    case applyCustomStyle
    // Whole-job scenario tutorials
    /// Trimmed the start of a clip (`Q` or dragging the left edge).
    case trimStart
    /// Trimmed the end of a clip (`W` or dragging the right edge).
    case trimEnd
    /// Revealed a finished export in Finder (`Show in Finder` or the Reveal Output shortcut).
    case revealExport
    /// Chose a meeting app under Record › Stream › Connect to….
    case streamConnectApp
    /// Chose an Output Display size preset under Record › Stream › Output Display.
    case streamDisplayPreset
    /// Toggled the preview-only Safe Area guide on Record › Stream.
    case streamSafeArea
    /// Rehearsed switching Stream layouts off air (`1`–`9` or the Layout picker).
    case streamLayout
    /// Rehearsed cycling Stream focus off air (`N` or the Focus button).
    case streamFocus
    /// Toggled Record while on air off air under Record › Stream › Layout & Recording.
    case streamRecordToo
    /// Copy for WhatsApp on the tutorial's source. It has no button, so the Media Tray is marked, whose menu offers it.
    case copyForWhatsApp
    /// Made the frame at the playhead the Reel cover. Mark Use This Frame.
    case reelCover
    /// Copied the source's caption under Export › Post Notes. Mark the caption, which has to be written first.
    case copyCaption
    /// Export's deliverable switched to Carousel. Mark the Export title's deliverable switcher.
    case exportCarousel
    /// Slides reordered in Export › Carousel or Profile Grid. Mark the slide strip.
    case reorderCarousel
    /// Shots reordered in a Reel. Mark the Reel timeline.
    case reelReorder
    /// A clip swapped in a Reel (removed one and added another). Mark the Media Tray.
    case reelSwap
    /// A Reel's transition or transition length changed. Mark the Transition picker.
    case reelTransition
    /// A Reel's sound changed (Original sound, Normalise loudness, Noise reduction, mute, or Soundtrack). Mark Original sound.
    case reelAudio

    var area: TutorialArea {
        switch self {
        // A section reached from a grouped title, such as Workflows under Batch, has no rail icon of its own.
        case .tab(let page): page.railPage == page ? .rail : .window
        case .play, .scrub, .split, .speed, .freeze, .select, .reelAdd, .reelReorder, .reelSwap, .trimStart, .trimEnd,
             .streamSafeArea, .streamLayout, .streamFocus, .copyForWhatsApp: .preview
        case .addMoment: .preview // VIDEO tutorials (round 2): Add Moment sits beside the timeline.
        case .pause: .window
        // MEDIA, PROJECTS & EXPORT tutorials: the project menu, the Project Hub and Enhance sit on the stage; the
        // Export deliverable switcher is a grouped page's title.
        case .closeProject, .newProject, .saveProject, .openProject, .enhance, .enhanceResult: .preview
        case .exportSets, .exportCarousel, .cullEnter: .window
        default: .inspector
        }
    }

    /// Whether the step acts on the tutorial's source file (set by its `example` step). Its control is highlighted
    /// only while that file is current, and Find Control reopens it.
    var followsSource: Bool {
        switch self {
        case .select, .applyKind, .apply, .batchPreset, .batchExport, .reelAdd, .reelStyle, .reelDraft, .reelExport,
             .reelReorder, .reelSwap, .reelTransition, .reelAudio, .exportCarousel, .reorderCarousel,
             .pause, .saveWorkflow, .runWorkflow, .cullEnter, .mark, .cullSelectPicks:
            false
        // MEDIA, PROJECTS & EXPORT tutorials: project steps close and reopen the library, and the ranking chip
        // stays while other files are shown.
        case .closeProject, .newProject, .saveProject, .openProject, .clearSimilar, .revealExport,
             .streamConnectApp, .streamDisplayPreset, .streamSafeArea, .streamLayout, .streamFocus, .streamRecordToo:
            false
        default:
            true
        }
    }

    /// Whether the spotlight blocks clicks outside the highlighted control. Steps that need several clicks across
    /// the tray, canvas picks, inline model cards, or background work leave the rest of the window usable.
    var blocksOtherControls: Bool {
        switch self {
        // The Match picker is a popover in its own window, which the spotlight would otherwise cover.
        // Interactive/canvas/model steps (`depthPickFocus`, `maskSubject`, etc.) leave canvas & model cards usable.
        case .split, .speed, .freeze, .export, .select, .reelAdd, .batchExport, .reelExport, .mark,
             .selectMatchReference, .stabilise, .addStyleLayer, .maskSubject, .maskOverlay,
             .duplicateInvertedMask, .depthPickFocus, .depthBlur, .depthHaze,
             .maskObjects, .maskObjectSelect, .maskSticky,
             .motionBlur, .previewFrameFX, .enhanceResolution: false
        // STYLES & TOUCHUP tutorials: canvas clicks and strokes, the Add Mask popover, hover-revealed + Stack,
        // and slider drags need the rest of the window.
        case .retouchHeal, .sectionCompare, .addBrushMask, .brushStroke, .localAdjust, .stackLook, .lookStrength: false
        // VIDEO, AUDIO & TEXT tutorials: sliders, typing, preview drags and playhead moves need the rest of the window.
        case .audioDenoise, .editText, .moveText, .textTiming, .videoFXIntensity: false
        // VIDEO tutorials (round 2): slider drags, and playhead moves before a keyframe or moment, need the window.
        case .transitionDuration, .clipMotionKeyframe, .addMoment: false
        // PICTURE tutorials (round 2): slider drags, the Colour group's disclosure, the save sheet and the Style
        // Library's Collection picker need the rest of the window.
        case .adjustLight, .adjustColour, .straighten, .perspective, .lensCorrection,
             .saveCustomStyle, .applyCustomStyle: false
        // MEDIA, PROJECTS & EXPORT tutorials: save panels, the Project Hub's kind cards and scrolling list, and
        // Enhance's popovers need the rest of the window.
        case .closeProject, .newProject, .saveProject, .openProject, .enhance, .enhanceResult: false
        // The crop is moved on the picture before it is applied.
        case .applyCrop: false
        // Whole-job scenario tutorials: scrubbing before Q/W or a cover, edge drags, typing, menus, Show in Finder, Carousel/Reel editing, and Stream off-air rehearsal keys need the window.
        case .trimStart, .trimEnd, .revealExport, .copyForWhatsApp, .reelCover, .copyCaption,
             .reorderCarousel, .reelReorder, .reelSwap, .reelTransition, .reelAudio,
             .streamConnectApp, .streamDisplayPreset, .streamSafeArea, .streamLayout, .streamFocus, .streamRecordToo: false
        default: true
        }
    }

    /// Steps that finish the tutorial only when their render is done, rather than when they are performed.
    var completesWithRender: Bool {
        switch self {
        case .export, .batchExport, .reelExport, .copyForWhatsApp: true
        default: false
        }
    }
}

extension TutorialTarget {
    var action: TutorialAction {
        switch self {
        case .tab(let page): .init(.tab, page.automationName)
        case .example(let kind): .init(.example, kind.rawValue)
        case .play: .init(.play)
        case .scrub: .init(.scrub)
        case .split: .init(.split)
        case .speed: .init(.speed)
        case .freeze: .init(.freeze)
        case .style(let look): .init(.style, look.rawValue)
        case .crop(let crop): .init(.crop, crop.rawValue)
        case .applyCrop: .init(.applyCrop)
        case .preset(let preset): .init(.preset, preset.rawValue)
        case .exportScope: .init(.exportScope)
        case .export: .init(.export)
        case .select(let count): .init(.select, String(count))
        case .applyKind(let kind): .init(.applyKind, kind.rawValue)
        case .apply: .init(.apply)
        case .batchPreset(let preset): .init(.batchPreset, preset.rawValue)
        case .batchExport: .init(.batchExport)
        case .reelAdd(let count): .init(.reelAdd, String(count))
        case .reelStyle(let style): .init(.reelStyle, style.rawValue)
        case .reelDraft: .init(.reelDraft)
        case .reelExport: .init(.reelExport)
        case .record: .init(.record)
        case .pause: .init(.pause)
        case .saveWorkflow: .init(.saveWorkflow)
        case .runWorkflow: .init(.runWorkflow)
        case .cullEnter: .init(.cull, "enter")
        case .mark(let mark): .init(.mark, mark.rawValue)
        case .cullSelectPicks: .init(.cull, "select-picks")
        case .openMatchPicker: .init(.openMatchPicker)
        case .selectMatchReference: .init(.selectMatchReference)
        case .adjustMatchStrength: .init(.adjustMatchStrength)
        case .stabilise: .init(.stabilise)
        case .addStyleLayer: .init(.addStyleLayer)
        case .maskSubject: .init(.maskSubject)
        case .maskOverlay: .init(.maskOverlay)
        case .duplicateInvertedMask: .init(.duplicateInvertedMask)
        case .depthPickFocus: .init(.depthPickFocus)
        case .depthBlur: .init(.depthBlur)
        case .depthHaze: .init(.depthHaze)
        case .maskObjects: .init(.maskObjects)
        case .maskObjectSelect: .init(.maskObjectSelect)
        case .maskSticky: .init(.maskSticky)
        case .motionBlur: .init(.motionBlur)
        case .previewFrameFX: .init(.previewFrameFX)
        case .enhanceResolution: .init(.enhanceResolution)
        // MEDIA, PROJECTS & EXPORT tutorials
        case .closeProject: .init(.closeProject)
        case .newProject: .init(.newProject)
        case .saveProject: .init(.saveProject)
        case .openProject: .init(.openProject)
        case .copyEdits: .init(.copyEdits)
        case .pasteEdits: .init(.pasteEdits)
        case .findSimilar: .init(.findSimilar)
        case .clearSimilar: .init(.clearSimilar)
        case .enhance: .init(.enhance)
        case .enhanceResult: .init(.enhanceResult)
        case .exportSets: .init(.exportSets)
        // STYLES & TOUCHUP tutorials
        case .startRetouch: .init(.startRetouch)
        case .retouchHeal: .init(.retouchHeal)
        case .sectionCompare: .init(.sectionCompare)
        case .addBrushMask: .init(.addBrushMask)
        case .brushStroke: .init(.brushStroke)
        case .localAdjust: .init(.localAdjust)
        case .stackLook(let look): .init(.stackLook, look.rawValue)
        case .lookStrength: .init(.lookStrength)
        // VIDEO, AUDIO & TEXT tutorials
        case .audioDenoise: .init(.audioDenoise)
        case .audioRumble: .init(.audioRumble)
        case .audioNormalize: .init(.audioNormalize)
        case .addText(let preset): .init(.addText, preset.rawValue)
        case .editText: .init(.editText)
        case .moveText: .init(.moveText)
        case .textTiming: .init(.textTiming)
        case .addVideoFX(let kind): .init(.addVideoFX, kind.rawValue)
        case .videoFXIntensity: .init(.videoFXIntensity)
        // VIDEO tutorials (round 2)
        case .addTransition(let kind): .init(.addTransition, kind.rawValue)
        case .transitionDuration: .init(.transitionDuration)
        case .clipMotionPreset(let preset): .init(.clipMotionPreset, preset.rawValue)
        case .clipMotionKeyframe: .init(.clipMotionKeyframe)
        case .addMoment: .init(.addMoment)
        case .keepOnlyMoments: .init(.keepOnlyMoments)
        // PICTURE tutorials (round 2)
        case .autoAdjust: .init(.autoAdjust)
        case .adjustLight: .init(.adjustLight)
        case .adjustColour: .init(.adjustColour)
        case .straighten: .init(.straighten)
        case .perspective: .init(.perspective)
        case .lensCorrection: .init(.lensCorrection)
        case .saveCustomStyle: .init(.saveCustomStyle)
        case .applyCustomStyle: .init(.applyCustomStyle)
        // Whole-job scenario tutorials
        case .trimStart: .init(.trimStart)
        case .trimEnd: .init(.trimEnd)
        case .revealExport: .init(.revealExport)
        case .streamConnectApp: .init(.streamConnectApp)
        case .streamDisplayPreset: .init(.streamDisplayPreset)
        case .streamSafeArea: .init(.streamSafeArea)
        case .streamLayout: .init(.streamLayout)
        case .streamFocus: .init(.streamFocus)
        case .streamRecordToo: .init(.streamRecordToo)
        case .copyForWhatsApp: .init(.copyForWhatsApp)
        case .reelCover: .init(.reelCover)
        case .copyCaption: .init(.copyCaption)
        case .exportCarousel: .init(.exportCarousel)
        case .reorderCarousel: .init(.reorderCarousel)
        case .reelReorder: .init(.reelReorder)
        case .reelSwap: .init(.reelSwap)
        case .reelTransition: .init(.reelTransition)
        case .reelAudio: .init(.reelAudio)
        }
    }

    init?(_ action: TutorialAction) {
        let value = action.value ?? ""
        switch action.kind {
        case .tab:
            guard let page = Page.allCases.first(where: { $0.automationName == value }) else { return nil }
            self = .tab(page)
        case .example:
            guard let kind = TutorialExample(rawValue: value) else { return nil }
            self = .example(kind)
        case .play: self = .play
        case .scrub: self = .scrub
        case .split: self = .split
        case .speed: self = .speed
        case .freeze: self = .freeze
        case .style:
            guard let stock = StockLook(rawValue: value) else { return nil }
            self = .style(stock)
        case .crop:
            guard let crop = FrameCrop(rawValue: value) else { return nil }
            self = .crop(crop)
        case .applyCrop: self = .applyCrop
        case .preset:
            guard let preset = ExportTarget(rawValue: value) else { return nil }
            self = .preset(preset)
        case .exportScope: self = .exportScope
        case .export: self = .export
        case .select:
            guard let count = Int(value), count > 0 else { return nil }
            self = .select(count)
        case .applyKind:
            guard let kind = BatchApplyKind(rawValue: value) else { return nil }
            self = .applyKind(kind)
        case .apply: self = .apply
        case .batchPreset:
            guard let preset = ExportTarget(rawValue: value) else { return nil }
            self = .batchPreset(preset)
        case .batchExport: self = .batchExport
        case .reelAdd:
            guard let count = Int(value), count > 0 else { return nil }
            self = .reelAdd(count)
        case .reelStyle:
            guard let style = UnifyStyle(rawValue: value) else { return nil }
            self = .reelStyle(style)
        case .reelDraft: self = .reelDraft
        case .reelExport: self = .reelExport
        case .record: self = .record
        case .pause: self = .pause
        case .saveWorkflow: self = .saveWorkflow
        case .runWorkflow: self = .runWorkflow
        case .cull:
            switch value {
            case "enter": self = .cullEnter
            case "select-picks": self = .cullSelectPicks
            default: return nil
            }
        case .mark:
            guard let mark = MediaMark(rawValue: value) else { return nil }
            self = .mark(mark)
        case .openMatchPicker: self = .openMatchPicker
        case .selectMatchReference: self = .selectMatchReference
        case .adjustMatchStrength: self = .adjustMatchStrength
        case .stabilise: self = .stabilise
        case .addStyleLayer: self = .addStyleLayer
        case .maskSubject: self = .maskSubject
        case .maskOverlay: self = .maskOverlay
        case .duplicateInvertedMask: self = .duplicateInvertedMask
        case .depthPickFocus: self = .depthPickFocus
        case .depthBlur: self = .depthBlur
        case .depthHaze: self = .depthHaze
        case .maskObjects: self = .maskObjects
        case .maskObjectSelect: self = .maskObjectSelect
        case .maskSticky: self = .maskSticky
        case .motionBlur: self = .motionBlur
        case .previewFrameFX: self = .previewFrameFX
        case .enhanceResolution: self = .enhanceResolution
        // MEDIA, PROJECTS & EXPORT tutorials
        case .closeProject: self = .closeProject
        case .newProject: self = .newProject
        case .saveProject: self = .saveProject
        case .openProject: self = .openProject
        case .copyEdits: self = .copyEdits
        case .pasteEdits: self = .pasteEdits
        case .findSimilar: self = .findSimilar
        case .clearSimilar: self = .clearSimilar
        case .enhance: self = .enhance
        case .enhanceResult: self = .enhanceResult
        case .exportSets: self = .exportSets
        // STYLES & TOUCHUP tutorials
        case .startRetouch: self = .startRetouch
        case .retouchHeal: self = .retouchHeal
        case .sectionCompare: self = .sectionCompare
        case .addBrushMask: self = .addBrushMask
        case .brushStroke: self = .brushStroke
        case .localAdjust: self = .localAdjust
        case .stackLook:
            guard let look = StockLook(rawValue: value) else { return nil }
            self = .stackLook(look)
        case .lookStrength: self = .lookStrength
        // VIDEO, AUDIO & TEXT tutorials
        case .audioDenoise: self = .audioDenoise
        case .audioRumble: self = .audioRumble
        case .audioNormalize: self = .audioNormalize
        case .addText:
            guard let preset = TextPreset(rawValue: value) else { return nil }
            self = .addText(preset)
        case .editText: self = .editText
        case .moveText: self = .moveText
        case .textTiming: self = .textTiming
        case .addVideoFX:
            guard let kind = VideoFXKind(rawValue: value) else { return nil }
            self = .addVideoFX(kind)
        case .videoFXIntensity: self = .videoFXIntensity
        // VIDEO tutorials (round 2)
        case .addTransition:
            guard let kind = TimelineTransitionKind(rawValue: value) else { return nil }
            self = .addTransition(kind)
        case .transitionDuration: self = .transitionDuration
        case .clipMotionPreset:
            guard let preset = ClipMotionPreset(rawValue: value) else { return nil }
            self = .clipMotionPreset(preset)
        case .clipMotionKeyframe: self = .clipMotionKeyframe
        case .addMoment: self = .addMoment
        case .keepOnlyMoments: self = .keepOnlyMoments
        // PICTURE tutorials (round 2)
        case .autoAdjust: self = .autoAdjust
        case .adjustLight: self = .adjustLight
        case .adjustColour: self = .adjustColour
        case .straighten: self = .straighten
        case .perspective: self = .perspective
        case .lensCorrection: self = .lensCorrection
        case .saveCustomStyle: self = .saveCustomStyle
        case .applyCustomStyle: self = .applyCustomStyle
        // Whole-job scenario tutorials
        case .trimStart: self = .trimStart
        case .trimEnd: self = .trimEnd
        case .revealExport: self = .revealExport
        case .streamConnectApp: self = .streamConnectApp
        case .streamDisplayPreset: self = .streamDisplayPreset
        case .streamSafeArea: self = .streamSafeArea
        case .streamLayout: self = .streamLayout
        case .streamFocus: self = .streamFocus
        case .streamRecordToo: self = .streamRecordToo
        case .copyForWhatsApp: self = .copyForWhatsApp
        case .reelCover: self = .reelCover
        case .copyCaption: self = .copyCaption
        case .exportCarousel: self = .exportCarousel
        case .reorderCarousel: self = .reorderCarousel
        case .reelReorder: self = .reelReorder
        case .reelSwap: self = .reelSwap
        case .reelTransition: self = .reelTransition
        case .reelAudio: self = .reelAudio
        }
    }
}

extension TutorialStep {
    var target: TutorialTarget? { TutorialTarget(action) }
    var page: Page? { Page.allCases.first { $0.automationName == requiredPage } }
}

extension TutorialGuide {
    /// The `ProjectKind` required so every step of this tutorial has its tabs and surfaces visible (Plan 102 §5.3).
    var requiredProjectKind: ProjectKind {
        if self == .unify {
            return .reel
        }
        if self == .teachLive {
            return .stream
        }
        if steps.contains(where: { $0.requiredPage == "record" }) {
            return .composite
        }
        if steps.contains(where: { $0.requiredPage == "unify" }) {
            return .reel
        }
        return .mediaEdit
    }
}

/// The running guided tutorial: which step it expects, the samples it uses, and how it completes.
///
/// Wiring summary for panels:
/// - Mark each step's control with `.tutorialTarget(target)` and call `perform(target)` when it is used.
/// - Highlight sample tiles with `isTutorialSample(_:)`. The coach (`TutorialCoach`) emits `select` and `reelAdd`
///   itself by watching `Workspace.batchSelection` and the Unify reel, so the tray only needs the target marker.
/// - Batch's export reports through `exportsQueued(_:)` (called by `Workspace.exportBatch()`); Unify's export
///   through `reelExportStarted(destination:)` and `reelExportFinished(success:message:)`.
@MainActor
final class GuidedTutorials: ObservableObject {
    enum EndOutcome {
        case completed
        case paused
        case cancelled
    }

    struct Run {
        let guide: TutorialGuide
        let steps: [TutorialStep]
        var index = 0
        /// The file the `example` step opened. Steps whose target `followsSource` act on it.
        var source: URL?
        /// Every sample URL the tutorial has used so far, in first-use order.
        var samples: [URL] = []
        /// The samples of the most recent completed step that named any. Steps that name none act on these.
        var recentSamples: [URL] = []
        /// Export jobs the final step waits for. The tutorial completes when every one is done.
        var pendingExports: [UUID] = []
        /// A Batch export reveals this folder on completion instead of the first file.
        var exportFolder: URL?
        /// The finished output remembered when a tutorial has a step after Export (such as Show in Finder).
        var exportedOutput: URL?
        /// The Unify export the final step waits for.
        var pendingReel: URL?
        var exportError: String?
        /// Titles of steps skipped during this run (`UX-128`).
        var skippedSteps: [String] = []
        var skippedIndices: Set<Int> = []
        /// The first step the person had to do: later than 0 after resuming, or when the first page was open already.
        var firstIndex = 0
        /// True when it carried on from an earlier run. What was done or skipped then isn't known.
        var isResumed = false
        /// True when Unify already had files at step 1 and the user is choosing Start Fresh vs Use My Reel (`UX-287`).
        var pendingReelChoice: Bool = false
        /// True when the user's open workflow draft was stashed for this tutorial (`UX-287`).
        var stashedWorkflowDraft: Bool = false
        /// True when the user's existing Unify reel was stashed for this tutorial (`UX-287`).
        var stashedUnifyReel: Bool = false
        /// Baseline Reel clips captured when a `.reelSwap` step starts, and whether any baseline clip was removed.
        var reelSwapBaseline: Set<URL>?
        var reelSwapRemoved = false

        var step: TutorialStep { steps[index] }
        /// The first export job the tutorial waits for. Non-nil while a single or Batch export renders.
        var pendingExport: UUID? { pendingExports.first }
        /// True while the final step's render (a single export, a Batch export or a reel) is running.
        var isWaiting: Bool { !pendingExports.isEmpty || pendingReel != nil }

        /// True when this step is inside the recording window of `.workflows` (past `.record` through `.pause`).
        var requiresActiveWorkflowRecording: Bool {
            guard guide == .workflows else { return false }
            guard let recordIndex = steps.firstIndex(where: { $0.action.kind == .record }),
                  let pauseIndex = steps.firstIndex(where: { $0.action.kind == .pause }) else {
                return false
            }
            return index > recordIndex && index <= pauseIndex
        }
    }

    struct Completion: Identifiable {
        let id = UUID()
        let guide: TutorialGuide
        /// The exported file, the folder of a Batch export, or nil when the tutorial writes nothing.
        let output: URL?
        /// Titles of steps the user skipped during the run (`UX-128`).
        let skippedStepTitles: [String]
        /// Titles of the steps the person did in this run.
        let doneStepTitles: [String]
        let isResumed: Bool

        init(_ run: Run, output: URL?) {
            guide = run.guide
            self.output = output
            skippedStepTitles = run.skippedSteps
            doneStepTitles = run.steps.indices.filter { $0 >= run.firstIndex && !run.skippedIndices.contains($0) }
                .map { run.steps[$0].title }
            isResumed = run.isResumed
        }

        /// Every step was done, so the guide's own recap is true.
        var isWhole: Bool { skippedStepTitles.isEmpty && !isResumed }

        var headline: String {
            isWhole ? "Well done. You finished \(guide.title)." : "You reached the end of \(guide.title)."
        }

        var symbol: String { isWhole ? "checkmark.circle.fill" : "flag.fill" }

        var summary: String {
            if isWhole { return guide.recap }
            if doneStepTitles.isEmpty { return "You skipped every step. Start it again from Help when you want to practise." }
            return "\(isResumed ? "Since you resumed, you did" : "You did"): \(doneStepTitles.joined(separator: ", "))."
        }

        var outputIsFolder: Bool { output?.hasDirectoryPath ?? false }
    }

    @Published private(set) var run: Run?
    @Published private(set) var completion: Completion?
    /// Shown on the coach card in place until dismissed or Next is clicked, while `completion` mirrors to Help › Last Tutorial (`UX-128`).
    @Published private(set) var inPlaceCompletion: Completion?
    @Published private(set) var scrollRequest = 0
    /// Saved `.luttyproj` package URL open before the current tutorial mounted its disposable scratch project
    /// (Plan 102 §5.3), allowing completion or exit UI to offer returning to the user's real project.
    @Published var previousProjectURLBeforeTutorial: URL?
    /// Display name corresponding to `previousProjectURLBeforeTutorial`.
    @Published var previousProjectNameBeforeTutorial: String?
    /// True while the currently mounted active project is a disposable scratch project owned by a tutorial run.
    @Published private(set) var isUsingTutorialScratchProject = false
    /// The project the tutorial made. A project the person starts during a tutorial has another id and is theirs.
    private(set) var practiceProjectID: UUID?
    /// The bundled examples that step samples resolve against. `Workspace.examples` keeps it current.
    var examples: [URL] = []
    /// Supplied by `Workspace` so recording-dependent steps only advance while workflow recording is active (`UX-287`).
    var isWorkflowRecordingActive: (() -> Bool)?
    /// Lifecycle hooks wired by `Workspace` for tutorial safety (stashing/restoring workflow drafts & Unify reels).
    var onRunBegan: ((_ guide: TutorialGuide, _ stepIndex: Int) -> Void)?
    var onRunEnded: ((_ guide: TutorialGuide, _ outcome: EndOutcome, _ source: URL?, _ stashedWorkflowDraft: Bool, _ stashedUnifyReel: Bool) -> Void)?

    var expected: TutorialTarget? { run?.step.target }

    func begin(_ guide: TutorialGuide) {
        if let previous = run {
            run = nil
            onRunEnded?(previous.guide, .cancelled, previous.source, previous.stashedWorkflowDraft, previous.stashedUnifyReel)
        }
        completion = nil
        inPlaceCompletion = nil
        // Help's Last Tutorial section returns to its collapsed state for the new run.
        let settings = LuttySettings.shared
        if settings.isSectionExpanded(TutorialPanel.feedbackID, default: LuttySectionRegistry.defaultExpanded) {
            settings.setSections([TutorialPanel.feedbackID], expanded: false)
        }
        run = Run(guide: guide, steps: guide.steps)
        onRunBegan?(guide, 0)
    }

    /// Resumes `guide` at `stepIndex`, restoring sample context from earlier steps (`UX-128`).
    func resume(_ guide: TutorialGuide, at stepIndex: Int) {
        if let previous = run {
            run = nil
            onRunEnded?(previous.guide, .cancelled, previous.source, previous.stashedWorkflowDraft, previous.stashedUnifyReel)
        }
        completion = nil
        inPlaceCompletion = nil
        let settings = LuttySettings.shared
        if settings.isSectionExpanded(TutorialPanel.feedbackID, default: LuttySectionRegistry.defaultExpanded) {
            settings.setSections([TutorialPanel.feedbackID], expanded: false)
        }
        let steps = guide.steps
        guard !steps.isEmpty else { return }
        let clamped = min(max(0, stepIndex), steps.count - 1)
        var restored = Run(guide: guide, steps: steps, index: clamped)
        restored.firstIndex = clamped
        restored.isResumed = clamped > 0
        for priorIndex in 0..<clamped {
            let prior = steps[priorIndex]
            let resolved = Self.resolve(prior, in: examples)
            if case .example(let kind) = prior.target {
                let sample = resolved.first ?? kind.preferred(in: examples)
                if let sample {
                    restored.source = sample
                    restored.recentSamples = [sample]
                    if !restored.samples.contains(sample) { restored.samples.append(sample) }
                }
            } else if !resolved.isEmpty {
                restored.recentSamples = resolved
                restored.samples += resolved.filter { !restored.samples.contains($0) }
            }
        }
        run = restored
        onRunBegan?(guide, clamped)
    }

    /// Pauses the running tutorial, releases the spotlight immediately, and persists the resume point (`UX-128`).
    func pause() {
        guard let current = run else { return }
        LuttySettings.shared.saveResumeTutorial(guideID: current.guide.rawValue, stepIndex: current.index)
        run = nil
        onRunEnded?(current.guide, .paused, current.source, current.stashedWorkflowDraft, current.stashedUnifyReel)
    }

    /// Skips the current step, recording its title in the run's recap, and finishes if on the last step (`UX-128`).
    func skipStep() {
        guard var current = run, !current.isWaiting else { return }
        current.skippedSteps.append(current.step.title)
        current.skippedIndices.insert(current.index)
        current.pendingReelChoice = false
        current.reelSwapBaseline = nil
        current.reelSwapRemoved = false
        if case .example(let kind) = current.step.target, current.source == nil {
            let sample = Self.resolve(current.step, in: examples).first ?? kind.preferred(in: examples)
            if let sample {
                current.source = sample
                current.recentSamples = [sample]
                if !current.samples.contains(sample) { current.samples.append(sample) }
            }
        }
        if current.step.action.kind == .export,
           current.index + 1 < current.steps.count,
           current.steps[current.index + 1].action.kind == .revealExport {
            current.skippedSteps.append(current.steps[current.index + 1].title)
            current.skippedIndices.insert(current.index + 1)
            current.index += 1
        }
        if current.index >= current.steps.count - 1 {
            run = current
            finish()
        } else {
            current.index += 1
            run = current
        }
    }

    /// Starts at the second step when the page the first one asks for is already open.
    func passOverFirstStep() {
        guard var current = run, current.index == 0, current.steps.count > 1 else { return }
        current.index = 1
        current.firstIndex = 1
        run = current
    }

    func setPendingReelChoice(_ pending: Bool) {
        run?.pendingReelChoice = pending
    }

    func markStashedWorkflowDraft(_ stashed: Bool) {
        run?.stashedWorkflowDraft = stashed
    }

    func markStashedUnifyReel(_ stashed: Bool) {
        run?.stashedUnifyReel = stashed
    }

    func dismissInPlaceCompletion() {
        inPlaceCompletion = nil
    }

    /// Remembers the user's saved project before switching into a disposable tutorial scratch project.
    func recordPreviousProjectBeforeTutorial(url: URL?, displayName: String?) {
        previousProjectURLBeforeTutorial = url?.standardizedFileURL
        previousProjectNameBeforeTutorial = displayName
    }

    /// Clears the remembered pre-tutorial project pointer after returning or starting unrelated work.
    func clearPreviousProjectBeforeTutorial() {
        previousProjectURLBeforeTutorial = nil
        previousProjectNameBeforeTutorial = nil
    }

    /// Marks whether the currently mounted workspace project is a disposable tutorial scratch project.
    func markTutorialScratchProjectActive(_ active: Bool, projectID: UUID? = nil) {
        isUsingTutorialScratchProject = active
        practiceProjectID = active ? projectID : nil
    }

    /// Advances when `target` is the step the tutorial expects. Pass `source` for an `example` step: the file opened.
    /// On the last step, a target that does not wait for a render (such as `runWorkflow`) finishes the tutorial.
    func perform(_ target: TutorialTarget, source: URL? = nil) {
        guard var current = run else { return }
        if current.pendingReelChoice {
            if case .reelAdd = target { return }
        }
        if target != .pause, current.requiresActiveWorkflowRecording, let active = isWorkflowRecordingActive, !active() {
            return
        }
        let next = current.guide.index(after: current.index, event: target.action)
        guard next > current.index else { return }
        guard next < current.steps.count else {
            if !target.completesWithRender { finish() }
            return
        }
        var used = Self.resolve(current.step, in: examples)
        if case .example = target {
            guard let source else { return }
            current.source = source
            used = [source]
        }
        if !used.isEmpty {
            current.recentSamples = used
            current.samples += used.filter { !current.samples.contains($0) }
        }
        current.reelSwapBaseline = nil
        current.reelSwapRemoved = false
        current.index = next
        run = current
    }

    // MARK: Samples

    /// The bundled examples a step names, in the step's order. Names match a file's base name.
    func samples(for step: TutorialStep, in examples: [URL]) -> [URL] {
        Self.resolve(step, in: examples)
    }

    private static func resolve(_ step: TutorialStep, in examples: [URL]) -> [URL] {
        step.samples.compactMap { name in examples.first { $0.deletingPathExtension().lastPathComponent == name } }
    }

    /// The samples the current step works on: its own, or else those of the most recent step that named any.
    var currentSamples: [URL] {
        guard let run else { return [] }
        let own = Self.resolve(run.step, in: examples)
        return own.isEmpty ? run.recentSamples : own
    }

    /// Whether a tile should be highlighted as one of the samples the current step works on. Cheap enough to call
    /// from a tile's body; it changes whenever the run does.
    func isTutorialSample(_ url: URL) -> Bool {
        run != nil && currentSamples.contains(url)
    }

    /// Whether `urls` include every sample the current step works on. Use it before emitting `apply` and
    /// `runWorkflow`, so only an Apply that reaches the tutorial's samples counts.
    func includesTutorialSamples(_ urls: some Sequence<URL>) -> Bool {
        let wanted = currentSamples
        guard !wanted.isEmpty else { return true }
        let given = Set(urls)
        return wanted.allSatisfy(given.contains)
    }

    /// Emits `select(n)` once the selection holds n of the step's samples. `TutorialCoach` calls it whenever the
    /// selection or the step changes.
    func selectionChanged(_ selection: Set<URL>) {
        guard case .select(let required) = expected, count(in: selection) >= required else { return }
        perform(.select(required))
    }

    /// Emits `reelAdd(n)` once the Unify reel holds n of the step's samples, or `reelSwap` once a shot is removed
    /// and a replacement clip is in the reel. `TutorialCoach` calls it whenever the reel or the step changes.
    func reelChanged(_ sources: [URL]) {
        guard run?.pendingReelChoice == false else { return }
        switch expected {
        case .reelAdd(let required):
            guard count(in: Set(sources)) >= required else { return }
            perform(.reelAdd(required))
        case .reelSwap:
            guard var current = run else { return }
            let now = Set(sources)
            let baseline = current.reelSwapBaseline ?? now
            let removed = current.reelSwapRemoved || !baseline.isSubset(of: now)
            let added = !now.subtracting(baseline).isEmpty
            if current.reelSwapBaseline != baseline || current.reelSwapRemoved != removed {
                current.reelSwapBaseline = baseline
                current.reelSwapRemoved = removed
                run = current
            }
            if removed, added, !now.isEmpty {
                perform(.reelSwap)
            }
        default:
            break
        }
    }

    private func count(in urls: Set<URL>) -> Int {
        guard let run else { return 0 }
        // Without the examples list, fall back to base names so the step can still be completed.
        let wanted = Self.resolve(run.step, in: examples.isEmpty ? Array(urls) : examples)
        return Set(wanted).intersection(urls).count
    }

    // MARK: Completion

    /// Export, or Copy for WhatsApp on its own step, queued `job`. The step waits for it.
    func exportQueued(_ job: AppExportJob) {
        let step: TutorialTarget = job.copyToClipboardAtChangeCount == nil ? .export : .copyForWhatsApp
        guard run?.step.target == step, run?.source == job.source else { return }
        run?.pendingExports = [job.id]
        run?.exportFolder = nil
        run?.exportError = nil
    }

    /// The Export step of a tutorial that selected files instead of opening one. It exports the selection.
    var exportsSelectedSamples: Bool { run?.step.target == .export && run?.source == nil }

    /// Batch's Export N queued these jobs. The tutorial completes when every one is done, and reveals the first
    /// job's folder. `Workspace.exportBatch()` calls it.
    func exportsQueued(_ jobs: [AppExportJob]) {
        guard run?.step.target == .batchExport || exportsSelectedSamples, run?.isWaiting == false,
              let first = jobs.first else { return }
        run?.pendingExports = jobs.map(\.id)
        run?.exportFolder = first.destination.deletingLastPathComponent()
        run?.exportError = nil
    }

    // MEDIA, PROJECTS & EXPORT tutorials
    /// Export's Sets deliverable queued these jobs. On an `export` step, the tutorial waits for every output of
    /// its source and reveals their folder. `Workspace.enqueueExportSet` calls it.
    func exportSetQueued(_ jobs: [AppExportJob]) {
        guard run?.step.target == .export, run?.isWaiting == false, let source = run?.source else { return }
        let own = jobs.filter { $0.source == source }
        guard let first = own.first else { return }
        run?.pendingExports = own.map(\.id)
        run?.exportFolder = first.destination.deletingLastPathComponent()
        run?.exportError = nil
    }

    /// The final step's render could not start or failed. The step stays current so the user can try again.
    func exportFailed(_ message: String) {
        guard run?.step.target?.completesWithRender == true else { return }
        run?.pendingExports = []
        run?.exportFolder = nil
        run?.pendingReel = nil
        run?.exportError = message
    }

    /// Checks one export job the tutorial waits for. `TutorialCoach` calls it whenever a pending job's status changes.
    func checkExport(_ job: AppExportJob) {
        guard var current = run, current.pendingExports.contains(job.id) else { return }
        switch job.status {
        case .done:
            let remaining = current.pendingExports.filter { $0 != job.id }
            if remaining.isEmpty {
                let output = current.exportFolder ?? job.destination
                if current.index < current.steps.count - 1 {
                    current.pendingExports = []
                    current.exportFolder = nil
                    current.exportedOutput = output
                    current.index += 1
                    run = current
                } else {
                    complete(output: output)
                }
            } else {
                run?.pendingExports = remaining
            }
        case .failed, .cancelled:
            let action = switch current.step.target {
            case .batchExport: "Click Export again"
            case .copyForWhatsApp: "Press ⇧⌘E to try again"
            default: "Click Export to try again"
            }
            exportFailed(job.error ?? (job.status == .cancelled ? "The export was cancelled. \(action)."
                : "The export failed. Check the destination and try again."))
        case .waiting, .rendering:
            break
        }
    }

    /// Export Reel started a reel export to `destination`. Call it when the Unify export is queued.
    func reelExportStarted(destination: URL) {
        guard run?.step.target == .reelExport, run?.isWaiting == false else { return }
        run?.pendingReel = destination
        run?.exportError = nil
    }

    /// The reel export finished. On success the tutorial completes and reveals the movie; pass `savedTo` when the
    /// movie was saved under another name. On failure or cancellation the step stays current with `message`.
    func reelExportFinished(success: Bool, message: String?, savedTo: URL? = nil) {
        guard let destination = run?.pendingReel else { return }
        if success {
            complete(output: savedTo ?? destination)
        } else {
            exportFailed(message ?? "The reel export did not finish. Click Export Reel to try again.")
        }
    }

    /// Completes a tutorial whose final step does not wait on a render (such as Workflows or Show in Finder).
    func finish() {
        guard let run, run.index == run.steps.count - 1 else { return }
        complete(output: run.exportedOutput)
    }

    private func complete(output: URL?) {
        guard let current = run else { return }
        let result = Completion(current, output: output)
        completion = result
        inPlaceCompletion = result
        self.run = nil
        // Skipping to the end is not practice, so Help shows no tick for it.
        if !result.doneStepTitles.isEmpty { LuttySettings.shared.markTutorialCompleted(current.guide.rawValue) }
        LuttySettings.shared.clearResumeTutorial()
        onRunEnded?(current.guide, .completed, current.source, current.stashedWorkflowDraft, current.stashedUnifyReel)
    }

    func focusTarget() { scrollRequest += 1 }

    func cancel() {
        guard let current = run else { return }
        if current.index > 0 {
            LuttySettings.shared.saveResumeTutorial(guideID: current.guide.rawValue, stepIndex: current.index)
        }
        run = nil
        onRunEnded?(current.guide, .cancelled, current.source, current.stashedWorkflowDraft, current.stashedUnifyReel)
    }

    // MARK: Examples

    /// The example the current `example` step loads: its first sample, else the kind's preferred example.
    func example(in examples: [URL]) -> (url: URL, kind: TutorialExample)? {
        guard case .example(let kind) = expected, let run else { return nil }
        let named = Self.resolve(run.step, in: examples).first
        guard let url = named ?? kind.preferred(in: examples) else { return nil }
        return (url, kind)
    }
}

// MARK: - Tutorial Project Isolation (Plan 102 §5.3)

@MainActor
extension Workspace {
    /// Ensures a disposable scratch project matching `guide.requiredProjectKind` is mounted before a tutorial
    /// runs, without polluting the user's real `.luttyproj` or `edits.sqlite`.
    ///
    /// - If a saved `.luttyproj` is open, its URL and display name are remembered on `tutorials` and it is
    ///   flushed and closed cleanly.
    /// - If an unsaved scratch project has user edits, `createProject` asks
    ///   `Save / Don’t Save / Cancel`; returning `false` when cancelled so the tutorial does not start.
    @discardableResult
    func prepareTutorialProjectIfNeeded(for guide: TutorialGuide) async -> Bool {
        if guide == .teachLive {
            if projectSession.activeProject?.kind == .stream {
                tutorials.markTutorialScratchProjectActive(false)
                tutorials.clearPreviousProjectBeforeTutorial()
                return true
            }
            guard let created = await createProject(kind: .stream, name: nil),
                  projectSession.activeProject?.manifest.id == created else { return false }
            tutorials.markTutorialScratchProjectActive(false)
            tutorials.clearPreviousProjectBeforeTutorial()
            return true
        }
        let targetKind = guide.requiredProjectKind
        if tutorials.isUsingTutorialScratchProject,
           isPracticeProject,
           let current = projectSession.activeProject,
           current.isScratch,
           current.manifest.id == tutorials.practiceProjectID,
           current.kind == targetKind {
            return true
        }
        let before = projectSession.activeProject?.manifest.id
        let remembered = (url: tutorials.previousProjectURLBeforeTutorial, name: tutorials.previousProjectNameBeforeTutorial)
        if let current = projectSession.activeProject, !current.isScratch {
            tutorials.recordPreviousProjectBeforeTutorial(
                url: current.packageURL,
                displayName: current.displayName
            )
        }
        // It closes the open project itself, so nothing else can open in between and be taken for the practice one.
        guard let practice = await createProject(kind: targetKind, name: "Tutorial · \(guide.title)"),
              projectSession.activeProject?.manifest.id == practice else {
            // After Cancel the same project is still open, so there is nothing to offer a way back to.
            if let before, projectSession.activeProject?.manifest.id == before {
                tutorials.recordPreviousProjectBeforeTutorial(url: remembered.url, displayName: remembered.name)
            }
            return false
        }
        tutorials.markTutorialScratchProjectActive(true, projectID: practice)
        return true
    }

    /// The open project is one a tutorial made, and it still holds only Lutty's samples. Closing it doesn't ask, and it
    /// goes to the Trash instead of the Project Hub's unsaved projects. Once the person adds a file of their own, or
    /// records something, it is their project like any other.
    var isPracticeProject: Bool {
        guard let project = projectSession.activeProject, project.isScratch,
              project.manifest.id == tutorials.practiceProjectID,
              project.kind == .mediaEdit || project.kind == .reel,
              project.manifest.linkedFolder == nil, missingFiles.allSatisfy(sampleMissingFiles.contains) else { return false }
        let samples = Set(examples)
        guard media.allSatisfy(samples.contains) else { return false }
        // A reel can hold clips and music that aren't in the project's media.
        guard let reel = UnifyWorkspace.loaded else { return true }
        return reel.selection.allSatisfy(samples.contains) && reel.options.audio.soundtrack.map(samples.contains) ?? true
    }

    /// Tears down the disposable tutorial scratch project and optionally reopens the saved project that was open
    /// before the tutorial started. It asks about saving only when the project holds the person's own files.
    func teardownTutorialScratchProjectIfNeeded(reopenPrevious: Bool = false) async {
        let previousURL = tutorials.previousProjectURLBeforeTutorial
        if tutorials.isUsingTutorialScratchProject {
            // They may have closed it, or opened something else, which stays as it is.
            if ProjectClosePolicy.tutorialCloses(
                openProject: projectSession.activeProject?.manifest.id,
                practiceProject: tutorials.practiceProjectID) {
                guard await closeCurrentProject(confirmUnsaved: true) else { return }
            }
            tutorials.markTutorialScratchProjectActive(false)
        }
        if reopenPrevious, let previousURL, FileManager.default.fileExists(atPath: previousURL.path) {
            tutorials.clearPreviousProjectBeforeTutorial()
            await openProject(at: previousURL)
        }
    }

    /// Exits any active tutorial scratch project and reopens the saved project remembered before the tutorial.
    func returnToProjectBeforeTutorial() async {
        await teardownTutorialScratchProjectIfNeeded(reopenPrevious: true)
    }

    /// Starts `guide` inside a disposable scratch project of `guide.requiredProjectKind`.
    func beginIsolatedTutorial(_ guide: TutorialGuide) async {
        guard await prepareTutorialProjectIfNeeded(for: guide) else { return }
        beginTutorial(guide)
        if guide == .teachLive, page == .record, record.section == .stream { tutorials.passOverFirstStep() }
    }

    /// Cancels the active tutorial and closes its practice project.
    func cancelIsolatedTutorial() async {
        cancelTutorial()
        await teardownTutorialScratchProjectIfNeeded(reopenPrevious: false)
    }
}
