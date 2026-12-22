import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

// Unify steps in Automation workflows, version 1 compatibility, and the shared Unify undo history.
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

private func object(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// A version 1 workflow as earlier builds saved it, with sparse Picture and crop changes.
private let versionOneDocument = """
{"id":"8C1A5B9E-3F64-4D7B-9C61-0F0E8A0B6D11","version":1,"name":"Exposure",
 "steps":[{"id":"0B6C6C1E-4B8C-4E31-9E8E-2E6B0C3D9A01","title":"Lighten","dependencyNames":{},"picture":{"exposure":1}},
          {"id":"0B6C6C1E-4B8C-4E31-9E8E-2E6B0C3D9A02","title":"Refine","dependencyNames":{},"picture":{"exposure":0.5},
           "crop":{"aspect":"1:1"}}]}
"""

@Test(.fastTest, .timeLimit(.minutes(1))) func automationVersionOneWorkflowsReadReplayAndWriteUnchanged() throws {
    let data = Data(versionOneDocument.utf8)
    let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
    try workflow.validate()
    #expect(workflow.version == 1 && workflow.unify.isEmpty && workflow.steps.count == 2 && workflow.stepCount == 2)
    var target = Grade()
    target.picture.contrast = 0.37
    let result = try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
    #expect(result.picture.exposure == 0.5 && result.picture.contrast == 0.37 && result.crop == .square)
    // Written back with the same four keys and version 1, so older builds still read it.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let written = try encoder.encode(workflow)
    let root = try object(written)
    #expect(Set(root.keys) == ["id", "version", "name", "steps"])
    #expect(root["version"] as? Int == 1)
    let original = try object(data)
    #expect(NSDictionary(dictionary: root).isEqual(to: original))
    // A round trip is stable byte for byte.
    #expect(try encoder.encode(JSONDecoder().decode(AutomationWorkflow.self, from: written)) == written)
    // A file from disk loads through the same validation as before.
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "Exposure.lutty-workflow.json")
    try data.write(to: file)
    #expect(try AutomationWorkflow.load(from: file).steps.map(\.title) == ["Lighten", "Refine"])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationWorkflowVersionsAreChecked() throws {
    func decode(_ text: String) throws -> AutomationWorkflow {
        try JSONDecoder().decode(AutomationWorkflow.self, from: Data(text.utf8))
    }
    let id = UUID().uuidString
    let style = #"{"id":"\#(UUID().uuidString)","title":"Choose Noir","style":"noir"}"#
    // A newer format is reported as such, even when its steps would not decode here.
    let future = try decode(#"{"id":"\#(id)","version":\#(AutomationWorkflow.currentVersion + 1),"name":"Later","steps":[{"unknown":true}]}"#)
    #expect(throws: LuttyError.self) { try future.validate() }
    do { try future.validate() } catch { #expect(error.localizedDescription.contains("newer version")) }
    // Unify steps need version 2.
    let mislabelled = try decode(#"{"id":"\#(id)","version":1,"name":"Reel","steps":[],"unify":[\#(style)]}"#)
    #expect(throws: LuttyError.self) { try mislabelled.validate() }
    // A Unify-only version 2 workflow is valid with no grade steps.
    let reel = try decode(#"{"id":"\#(id)","version":2,"name":"Reel","steps":[],"unify":[\#(style)]}"#)
    try reel.validate()
    #expect(reel.version == 2 && reel.stepCount == 1 && reel.hasUnifySteps)
    // Version 2 without Unify steps is written as version 1.
    let plain = try decode(#"{"id":"\#(id)","version":2,"name":"Plain","steps":[{"id":"\#(UUID().uuidString)","title":"Lift","dependencyNames":{},"picture":{"exposure":1}}]}"#)
    try plain.validate()
    #expect(try object(JSONEncoder().encode(plain))["version"] as? Int == 1)
    // Empty workflows, unknown option fields, relative media and a step with two changes are refused.
    #expect(throws: LuttyError.self) { try decode(#"{"id":"\#(id)","version":2,"name":"Empty","steps":[]}"#).validate() }
    let unknownField = #"{"id":"\#(UUID().uuidString)","title":"Odd","options":{"fps":24},"fields":["style"]}"#
    #expect(throws: LuttyError.self) {
        try decode(#"{"id":"\#(id)","version":2,"name":"Odd","steps":[],"unify":[\#(unknownField)]}"#).validate()
    }
    let relative = #"{"id":"\#(UUID().uuidString)","title":"Media","sources":["clip.mov"]}"#
    #expect(throws: (any Error).self) {
        try decode(#"{"id":"\#(id)","version":2,"name":"Rel","steps":[],"unify":[\#(relative)]}"#)
    }
    let double = #"{"id":"\#(UUID().uuidString)","title":"Both","style":"noir","styleDefaults":true}"#
    #expect(throws: (any Error).self) {
        try decode(#"{"id":"\#(id)","version":2,"name":"Both","steps":[],"unify":[\#(double)]}"#)
    }
    let draft = #"{"id":"\#(UUID().uuidString)","title":"Draft","options":{"draft":true},"fields":["fps"]}"#
    #expect(throws: LuttyError.self) {
        try decode(#"{"id":"\#(id)","version":2,"name":"Draft","steps":[],"unify":[\#(draft)]}"#).validate()
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationCapturesUnifyChangesAsPortableSteps() throws {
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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationReplaysUnifyStepsOnAnotherReelAndRoundTrips() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try placeholders(["a.jpg", "b.mov", "c.jpg"], in: folder)
    var recorded = UnifyOptions().choosing(.nightVibe)
    recorded.vibeStrength = 0.5
    recorded.title = UnifyCard(title: "Summer")
    let steps = [
        AutomationUnifyStep(title: "Choose Night Vibe", change: .style(.nightVibe)),
        AutomationUnifyStep(title: "Adjust Unify Options", change: .options(recorded, fields: ["vibeStrength"])),
        AutomationUnifyStep(title: "Edit Unify Cards", change: .options(recorded, fields: ["title"])),
    ]
    var lift = Grade()
    lift.picture.exposure = 1
    let grade = try #require(try AutomationStep.capture(before: Grade(), after: lift, title: "Lift"))
    let workflow = AutomationWorkflow(name: "Night reel", steps: [grade], unify: steps)
    try workflow.validate()
    #expect(workflow.version == 2)

    // The reel's own media, order and unrelated options survive; only recorded fields change.
    var current = UnifyOptions(style: .slideshow)
    current.fps = 24
    current.canvas = .square1080
    current.beforeAfter = true
    let result = try workflow.applyingUnify(to: UnifyCommit(files: [files[2], files[0]], options: current))
    #expect(result.files == [files[2], files[0]])
    #expect(result.options.style == .nightVibe && result.options.vibeStrength == 0.5 && result.options.title?.title == "Summer")
    #expect(result.options.fps == 24 && result.options.canvas == .square1080 && result.options.beforeAfter == true)
    #expect(!result.options.draft)

    // JSON round trip: version 2, a stable encoding and the same replay.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(workflow)
    #expect(try object(data)["version"] as? Int == 2)
    let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
    try decoded.validate()
    #expect(decoded.unify == workflow.unify && decoded.steps.map(\.id) == workflow.steps.map(\.id))
    #expect(try encoder.encode(decoded) == data)
    #expect(try decoded.applyingUnify(to: UnifyCommit(files: [files[2], files[0]], options: current)) == result)
    // Grade steps replay per file as before.
    #expect(try decoded.prepared(availableStyles: [:]).apply(to: Grade(), isVideo: false).picture.exposure == 1)
    // A saved library mixing versions loads.
    let plain = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(versionOneDocument.utf8))
    let library = try JSONDecoder().decode([AutomationWorkflow].self, from: JSONEncoder().encode([plain, decoded]))
    try library.forEach { try $0.validate() }
    #expect(library.map(\.version) == [1, 2])

    // A recorded media step sets the reel; missing files are reported, not dropped.
    let media = AutomationWorkflow(name: "Media", unify: [AutomationUnifyStep(title: "Reorder", change: .sources([files[1], files[0]]))])
    #expect(try media.applyingUnify(to: UnifyCommit(files: [files[2]], options: current)).files == [files[1], files[0]])
    try FileManager.default.removeItem(at: files[1])
    #expect(throws: LuttyError.self) { try media.applyingUnify(to: UnifyCommit(files: [], options: current)) }

    // An option that would make the reel invalid is refused rather than applied.
    var tooLong = UnifyOptions()
    tooLong.targetSeconds = 1
    let invalid = AutomationWorkflow(name: "Bad", unify: [AutomationUnifyStep(title: "Bad", change: .options(tooLong, fields: ["targetSeconds"]))])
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

private func newReel(_ files: [URL], _ canvas: UnifyCanvas, _ change: (inout UnifyOptions) -> Void = { _ in }) -> UnifyCommit {
    var options = UnifyOptions()
    options.canvas = canvas
    change(&options)
    return UnifyCommit(files: files, options: options)
}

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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func aChosenReelShapeStopsFollowingItsMedia() {
    let clip = URL(fileURLWithPath: "/media/a.mov")
    let empty = newReel([], .newProject), square = newReel([], .square1080)
    var history = UnifyHistory()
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

@Test(.fastTest, .timeLimit(.minutes(1))) func aSettledReelShapeIsRecorded() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clip = folder.appending(path: "a.mov")
    try Data().write(to: clip)
    let empty = newReel([], .newProject), added = newReel([clip], .newProject), settled = newReel([clip], .landscape1080)
    let steps = AutomationUnifyStep.capture(before: empty, after: added, title: "Add Unify Media")
        + AutomationUnifyStep.capture(before: added, after: settled, title: "Set Reel Shape")
    let titles = steps.map(\.title)
    #expect(titles == ["Add Unify Media", "Set Reel Shape"])
    let replayed = try AutomationWorkflow(name: "New reel", unify: steps).applyingUnify(to: empty)
    #expect(replayed == settled)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStyleChoiceRulesMatchTheTab() {
    var options = UnifyOptions(style: .slideshow)
    options.photoSeconds = 5
    options.transition = .cut
    options.motion = UnifyMotion.punch
    options.targetSeconds = 30
    options.audio.clipAudio = .mute
    options.audio.noiseReduction = 0.4
    options.beforeAfter = false
    options.beatSync = true
    options.fps = 25
    let chosen = options.choosing(.cinematic)
    #expect(chosen.style == .cinematic && chosen.photoSeconds == nil && chosen.transition == nil && chosen.motion == nil)
    #expect(chosen.targetSeconds == nil && chosen.audio.clipAudio == .style && chosen.audio.noiseReduction == nil)
    #expect(chosen.beforeAfter == false && chosen.beatSync == true && chosen.fps == 25)
    // Choosing the feature's own style asks for it, so its override is cleared.
    #expect(options.choosing(.beatSync).beatSync == nil && options.choosing(.beforeAfter).beforeAfter == nil)
    #expect(options.choosing(.beatSync).beforeAfter == false)
    let defaults = options.withStyleDefaults()
    #expect(defaults.beforeAfter == nil && defaults.beatSync == nil && defaults.usesStyleDefaults && !options.usesStyleDefaults)
    #expect(defaults.fps == 25 && defaults.style == .slideshow)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyCommitRecipesRefuseToOverwriteWhenAsked() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let commit = UnifyCommit(files: [URL(fileURLWithPath: "/media/a.jpg")], options: UnifyOptions(style: .noir))
    try commit.write(to: folder, replacing: false)
    #expect(try UnifyCommit.read(from: folder) == commit)
    #expect(throws: (any Error).self) { try commit.write(to: folder, replacing: false) }
    let other = UnifyCommit(files: [URL(fileURLWithPath: "/media/b.jpg")], options: UnifyOptions(style: .memories))
    try other.write(to: folder)
    #expect(try UnifyCommit.read(from: folder) == other)
}
