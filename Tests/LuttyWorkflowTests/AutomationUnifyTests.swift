import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

// Unify steps in Automation workflows, and the shared Unify undo history.
// All fast: no media is decoded. Files that `sources` steps name are empty placeholders in a temporary folder.

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutomationUnify-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func placeholders(_ names: [String], in folder: URL) throws -> [URL] {
    try names.map { name in
        let url = folder.appending(path: name)
        try Data().write(to: url)
        return URL(fileURLWithPath: url.standardizedFileURL.path)
    }
}

private func newReel(_ files: [URL], _ canvas: UnifyCanvas, _ change: (inout UnifyOptions) -> Void = { _ in }) -> UnifyCommit {
    var options = UnifyOptions()
    options.canvas = canvas
    change(&options)
    return UnifyCommit(files: files, options: options)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationCapturesUnifyChangesAsStepsThatReplayOnAnotherReel() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let urls = try placeholders(["a.jpg", "b.mov", "c.jpg"], in: folder)
    let (a, b, c) = (urls[0], urls[1], urls[2])
    var options = UnifyOptions()
    options.beatSync = true
    options.photoSeconds = 4
    let start = UnifyCommit(files: [a, b], options: options)

    // Choosing a style keeps an explicit Beat Sync choice and clears pacing, as the Unify tab does.
    let noir = UnifyCommit(files: [a, b], options: options.choosing(.noir))
    let chose = AutomationUnifyStep.capture(before: start, after: noir, title: "Choose Noir")
    #expect(chose.count == 1 && chose[0].change == .style(.noir) && chose[0].title == "Choose Noir")
    #expect(noir.options.beatSync == true && noir.options.photoSeconds == nil)

    // A slider change records only its field.
    var slower = noir.options
    slower.vibeStrength = 0.4
    slower.audio.duck = false
    let adjusted = AutomationUnifyStep.capture(before: noir, after: UnifyCommit(files: [a, b], options: slower),
                                               title: "Adjust Unify Options")
    #expect(adjusted.count == 1)
    guard case let .options(_, fields) = adjusted[0].change else { Issue.record("Expected an options step"); return }
    #expect(fields == ["vibeStrength", "audio.duck"])

    // Use Style Defaults is its own step.
    var overridden = slower
    overridden.transition = .cut
    let defaults = AutomationUnifyStep.capture(
        before: UnifyCommit(files: [a, b], options: overridden),
        after: UnifyCommit(files: [a, b], options: overridden.withStyleDefaults()), title: "Use Noir Defaults")
    #expect(defaults.map(\.change) == [.styleDefaults])

    // A reorder names its files; a change of media and style together becomes two steps.
    let reordered = AutomationUnifyStep.capture(before: start, after: UnifyCommit(files: [b, a], options: options),
                                                title: "Reorder Unify Media")
    #expect(reordered.map(\.change) == [.sources([b, a])] && reordered[0].namesFiles)
    let both = AutomationUnifyStep.capture(before: start, after: UnifyCommit(files: [a, b, c], options: options.choosing(.cinematic)),
                                           title: "Apply Unify Recipe")
    #expect(both.map(\.change) == [.sources([a, b, c]), .style(.cinematic)])
    #expect(both.map(\.title) == ["Apply Unify Recipe", "Choose Cinematic"])
    #expect(AutomationUnifyStep.capture(before: start, after: start, title: "Nothing").isEmpty)

    // A new reel's shape, set by its first media, is recorded with it.
    let empty = newReel([], .newProject), settled = newReel([b], .landscape1080)
    let shape = AutomationUnifyStep.capture(before: empty, after: newReel([b], .newProject), title: "Add Unify Media")
        + AutomationUnifyStep.capture(before: newReel([b], .newProject), after: settled, title: "Set Reel Shape")
    #expect(shape.map(\.title) == ["Add Unify Media", "Set Reel Shape"])
    #expect(try AutomationWorkflow(name: "New reel", unify: shape).applyingUnify(to: empty) == settled)

    // On another reel, its own media, order and unrelated options survive; only the recorded fields change.
    let recorded = slower
    let workflow = AutomationWorkflow(name: "Noir reel", unify: chose + adjusted + [
        AutomationUnifyStep(title: "Edit Unify Cards", change: .options({
            var titled = recorded
            titled.title = UnifyCard(title: "Summer")
            return titled
        }(), fields: ["title"])),
    ])
    try workflow.validate()
    var current = UnifyOptions(style: .slideshow)
    current.fps = 24
    current.canvas = .square1080
    current.beforeAfter = true
    let reel = UnifyCommit(files: [c, a], options: current)
    let result = try workflow.applyingUnify(to: reel)
    #expect(result.files == [c, a])
    #expect(result.options.style == .noir && result.options.vibeStrength == 0.4 && result.options.title?.title == "Summer")
    #expect(!result.options.audio.duck)
    #expect(result.options.fps == 24 && result.options.canvas == .square1080 && result.options.beforeAfter == true)
    #expect(!result.options.draft)
    let opened = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONEncoder().encode(workflow))
    try opened.validate()
    #expect(opened.unify == workflow.unify)
    #expect(try opened.applyingUnify(to: reel) == result)

    // A recorded media step sets the reel; missing files are reported, not dropped.
    let media = AutomationWorkflow(name: "Media", unify: reordered)
    #expect(try media.applyingUnify(to: UnifyCommit(files: [c], options: current)).files == [b, a])
    try FileManager.default.removeItem(at: b)
    #expect(throws: LuttyError.self) { try media.applyingUnify(to: UnifyCommit(files: [], options: current)) }

    // An option that would make the reel invalid is refused rather than applied.
    var tooShort = UnifyOptions()
    tooShort.targetSeconds = 1
    let invalid = AutomationWorkflow(name: "Bad", unify: [
        AutomationUnifyStep(title: "Bad", change: .options(tooShort, fields: ["targetSeconds"])),
    ])
    #expect(throws: LuttyError.self) { try invalid.applyingUnify(to: UnifyCommit(files: [], options: current)) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyHistoryUndoesRedoesAndCoalesces() throws {
    let a = URL(fileURLWithPath: "/media/a.jpg")
    let b = URL(fileURLWithPath: "/media/b.jpg")
    var history = UnifyHistory()
    let empty = UnifyCommit(files: [], options: UnifyOptions())
    let added = UnifyCommit(files: [a, b], options: UnifyOptions())
    let addLabel = history.record(from: empty, to: added, at: 0)
    #expect(addLabel == "Add Unify Media")
    let noir = UnifyCommit(files: [a, b], options: added.options.choosing(.noir))
    let chooseLabel = history.record(from: added, to: noir, at: 10)
    #expect(chooseLabel == "Choose Noir")
    // A drag within the window is one step; after the window it is another.
    var drag = noir.options
    drag.vibeStrength = 0.9
    let first = UnifyCommit(files: [a, b], options: drag)
    drag.vibeStrength = 0.8
    let second = UnifyCommit(files: [a, b], options: drag)
    drag.vibeStrength = 0.7
    let third = UnifyCommit(files: [a, b], options: drag)
    history.record(from: noir, to: first, at: 20)
    history.record(from: first, to: second, at: 20.5)
    history.record(from: second, to: third, at: 25)
    #expect(history.undoLabels == ["Adjust Unify Options", "Adjust Unify Options", "Choose Noir", "Add Unify Media"])
    let unchanged = history.record(from: third, to: third, at: 30)
    #expect(unchanged == nil)

    let undone = history.undo(from: third)
    #expect(undone?.state == second)
    let popped = history.undo(from: second)
    let step = try #require(popped)
    #expect(step.state == noir && step.label == "Adjust Unify Options")
    #expect(history.undoTitle == "Undo Choose Noir" && history.redoTitle == "Redo Adjust Unify Options")
    let redone = history.redo(from: noir)
    #expect(redone?.state == second)
    // A new change clears redo; a replay is one labelled step that never coalesces.
    let reordered = UnifyCommit(files: [b, a], options: second.options)
    let replayed = history.record(from: second, to: reordered, label: "Apply Night reel")
    #expect(replayed)
    #expect(!history.canRedo && history.undoLabels.first == "Apply Night reel")
    let repeated = history.record(from: reordered, to: reordered, label: "Apply Night reel")
    #expect(!repeated)
    for index in 0..<(UnifyHistory.limit + 5) {
        var options = UnifyOptions()
        options.seed = UInt64(index + 1)
        history.record(from: reordered, to: UnifyCommit(files: [a], options: options), at: Double(100 + index * 10))
    }
    #expect(history.undoLabels.count == UnifyHistory.limit)
}

/// The shape of a new reel comes from its first media, and undo treats it as part of adding them.
@Test(.fastTest, .timeLimit(.minutes(1))) func aNewReelsShapeBelongsToTheStepThatAddedItsMedia() throws {
    let clip = URL(fileURLWithPath: "/media/a.mov")
    let empty = newReel([], .newProject)
    let added = newReel([clip], .newProject)
    let quieter = newReel([clip], .newProject) { $0.vibeStrength = 0.4 }
    var history = UnifyHistory()
    #expect(!history.canvasFollowsMedia)
    history.beginNewReel()
    history.record(from: empty, to: added, at: 0)
    // Changed before the media had been read.
    history.record(from: added, to: quieter, at: 10)
    #expect(history.canvasFollowsMedia)
    history.settleCanvas(.landscape1080)
    #expect(!history.canvasFollowsMedia && history.undoLabels.count == 2)

    let settled = newReel([clip], .landscape1080) { $0.vibeStrength = 0.4 }
    let firstUndo = history.undo(from: settled)
    // Undoing the later change keeps the shape the media set.
    #expect(firstUndo?.state == newReel([clip], .landscape1080))
    #expect(!history.canvasFollowsMedia)
    let secondUndo = history.undo(from: newReel([clip], .landscape1080))
    #expect(secondUndo?.state == empty)
    // Empty again, so the next media sets the shape.
    #expect(history.canvasFollowsMedia)
    let redone = history.redo(from: empty)
    #expect(redone?.state == newReel([clip], .landscape1080))
    #expect(!history.canvasFollowsMedia)

    // Relinking a missing file is no step, and undoing or redoing never brings the missing one back.
    let found = URL(fileURLWithPath: "/found/a.mov")
    history.relink { UnifyCommit(files: $0.files.map { $0 == clip ? found : $0 }, options: $0.options) }
    #expect(history.undoLabels.count == 1 && history.redoLabels.count == 1)
    #expect(history.redo(from: newReel([found], .landscape1080))?.state
            == newReel([found], .landscape1080) { $0.vibeStrength = 0.4 })
    #expect(history.undo(from: newReel([found], .landscape1080) { $0.vibeStrength = 0.4 })?.state
            == newReel([found], .landscape1080))

    // A shape the user picks stops following the media.
    let square = newReel([], .square1080)
    history = UnifyHistory()
    history.beginNewReel()
    history.record(from: empty, to: square, at: 0)
    #expect(!history.canvasFollowsMedia)
    history.settleCanvas(.landscape1080)
    let undone = history.undo(from: square)
    #expect(undone?.state == empty && history.canvasFollowsMedia)
    // Picking the shape it already has counts too.
    history.keepCanvas()
    #expect(!history.canvasFollowsMedia)

    // Reel settings opened from a folder bring their own shape.
    var opened = UnifyHistory()
    opened.beginNewReel()
    opened.record(from: empty, to: newReel([clip], .newProject), label: "Open Reel Settings")
    #expect(!opened.canvasFollowsMedia)
}
