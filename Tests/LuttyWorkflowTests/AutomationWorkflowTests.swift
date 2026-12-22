import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Test(.fastTest, .timeLimit(.minutes(1))) func automationReplaysSparsePictureControlsInOrder() throws {
    var edited = Grade()
    edited.picture.exposure = 1
    let firstEdit = try AutomationStep.capture(before: Grade(), after: edited, title: "Lighten")
    let first = try #require(firstEdit)
    var lighter = edited
    lighter.picture.exposure = 2
    let secondEdit = try AutomationStep.capture(before: edited, after: lighter, title: "Lighten further")
    let second = try #require(secondEdit)
    var workflow = AutomationWorkflow(name: "Soft light", steps: [first, second])
    var target = Grade()
    target.picture.saturation = -0.4
    target.crop = .portrait
    let prepared = try workflow.prepared(availableStyles: [:])
    let result = try prepared.apply(to: target, isVideo: false)
    #expect(result.picture.exposure == 2)
    #expect(result.picture.saturation == -0.4)
    #expect(result.crop == .portrait)
    workflow.steps.swapAt(0, 1)
    #expect(try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false).picture.exposure == 1)
    workflow.steps.removeLast()
    #expect(try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false).picture.exposure == 2)
    #expect(try AutomationStep.capture(before: target, after: target, title: "No change") == nil)

    // The log rendering is one more control that is recorded, saved and replayed alone.
    var log = Grade()
    log.input = .slog3Cine
    var punchy = log
    punchy.rendering = .punchy
    let rendering = try #require(try AutomationStep.capture(before: log, after: punchy, title: "Punchy"))
    let saved = try JSONEncoder().encode(AutomationWorkflow(name: "Rendering", steps: [rendering]))
    let loaded = try JSONDecoder().decode(AutomationWorkflow.self, from: saved)
    let rendered = try loaded.prepared(availableStyles: [:]).apply(to: log, isVideo: true)
    #expect(rendered.rendering == .punchy)
    #expect(rendered.input == .slog3Cine)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationKeepsIndependentStyleAndOverlayFields() throws {
    let first = StyleLayerDecision(name: "Warm", styleKey: "warm")
    let second = StyleLayerDecision(name: "Cool", styleKey: "cool")
    let unrelated = StyleLayerDecision(name: "Mono", styleKey: "mono")
    let caption = TextOverlay(kind: .text)
    var source = Grade()
    source.styleLayers = [first, second]
    source.textOverlays = [caption]
    var next = source
    next.styleLayers[0].strength = 0.55
    next.styleLayers.swapAt(0, 1)
    next.textOverlays[0].content = "First take"
    let change = try AutomationStep.capture(before: source, after: next, title: "Update stack")
    let edit = try #require(change)
    // The target has a layer and a title of its own in front of the recorded ones.
    var target = source
    target.styleLayers[0].mask = .brush
    target.styleLayers.insert(unrelated, at: 0)
    target.textOverlays[0].opacity = 0.3
    let watermark = TextOverlay(kind: .watermark)
    target.textOverlays.insert(watermark, at: 0)
    let workflow = AutomationWorkflow(name: "Stack", steps: [edit])
    let output = try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
    var changedLayer = target.styleLayers[1], changedCaption = target.textOverlays[1]
    changedLayer.strength = 0.55
    changedCaption.content = "First take"
    #expect(output.styleLayers == [unrelated, second, changedLayer])
    #expect(output.textOverlays == [watermark, changedCaption])

    /// Records one change to `source` and replays it on a file that differs from it.
    func replay(_ change: (inout Grade) -> Void, on differ: (inout Grade) -> Void) throws -> Grade {
        var source = Grade()
        source.styleLayers = [.init(name: "Warm", styleKey: "warm", texture: .init(glow: 0.1, grain: 0.1))]
        var caption = TextOverlay(kind: .text)
        caption.start = 2
        caption.end = 10
        source.textOverlays = [caption]
        var edited = source, target = source
        change(&edited)
        differ(&target)
        let step = try #require(try AutomationStep.capture(before: source, after: edited, title: "Change"))
        return try AutomationWorkflow(name: "One change", steps: [step]).prepared(availableStyles: [:])
            .apply(to: target, isVideo: true)
    }
    // Glow and grain are separate, and so are a caption's width, height and words.
    let glow = try replay({ $0.styleLayers[0].texture?.glow = 0.8 }, on: { $0.styleLayers[0].texture?.grain = 0.9 })
    #expect(glow.styleLayers[0].texture == .init(glow: 0.8, grain: 0.9))
    let widened = try replay({ $0.textOverlays[0].scaleX = 2 }, on: {
        $0.textOverlays[0].scaleY = 1.5
        $0.textOverlays[0].content = "Keep these words"
    })
    #expect(widened.textOverlays[0].canvasScale == CGSize(width: 2, height: 1.5))
    #expect(widened.textOverlays[0].content == "Keep these words")
    #expect(widened.textOverlays[0].end == 10)
    // A caption that would start after the target's own end is refused.
    #expect(throws: LuttyError.self) {
        try replay({ $0.textOverlays[0].start = 8 }, on: { $0.textOverlays[0].end = 5 })
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationResolvesTechnicalAndCreativeStylesByFingerprint() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "Test Look.cube")
    let moved = directory.appending(path: "Moved Look.cube")
    let definition = "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n"
    try definition.write(to: file, atomically: true, encoding: .utf8)
    let cube = try Cube(file: file)
    var after = Grade()
    after.input = .slog3Cine
    after.technicalLook = cube
    after.styleLayers = [StyleLayerDecision(name: "Test Look", styleKey: file.path)]
    let edit = try AutomationStep.capture(before: Grade(), after: after, title: "Normalize",
                                          availableStyles: [file.path: cube])
    let step = try #require(edit)
    let workflow = AutomationWorkflow(name: "Looks", steps: [step])
    let manifest = directory.appending(path: "Workflow.json")
    let encoded = try JSONEncoder().encode(workflow)
    #expect(!String(decoding: encoded, as: UTF8.self).contains(file.path))
    try encoded.write(to: manifest)
    try FileManager.default.moveItem(at: file, to: moved)
    let decoded = try AutomationWorkflow.load(from: manifest)
    #expect(decoded.requiresVideo)
    #expect(throws: LuttyError.self) { try decoded.prepared(availableStyles: [:]) }
    let prepared = try decoded.prepared(availableStyles: [moved.path: Cube(file: moved)])
    #expect(throws: LuttyError.self) { try prepared.apply(to: Grade(), isVideo: false) }
    let result = try prepared.apply(to: Grade(), isVideo: true)
    #expect(result.input == .slog3Cine)
    #expect(result.technicalLook?.canBeTechnical == true)
    #expect(result.styleLayers.first?.styleKey == moved.path)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func automationReplaysTimelineOperationsInSourceTime() throws {
    let start = Grade()
    var cut = start
    let boundary = cut.timeline.split(at: 2, sourceDuration: 8)
    let remaining = try #require(boundary)
    let splitting = try AutomationStep.capture(before: start, after: cut, title: "Split at two")
    let split = try #require(splitting)
    var shortened = cut
    let first = try #require(shortened.timeline.segments(sourceDuration: 8).first)
    #expect(first.id != remaining)
    let deleted = shortened.timeline.delete(segmentID: first.id, sourceDuration: 8)
    #expect(deleted)
    let trimming = try AutomationStep.capture(before: cut, after: shortened, title: "Trim start")
    let trim = try #require(trimming)
    var following = shortened
    let laterBoundary = following.timeline.split(at: 1, sourceDuration: 8)
    #expect(laterBoundary != nil)
    let laterEdit = try AutomationStep.capture(before: shortened, after: following, title: "Split after trim")
    let later = try #require(laterEdit)
    let workflow = AutomationWorkflow(name: "Clip trim", steps: [split, trim, later])
    #expect(workflow.requiresSourceDuration)
    let prepared = try workflow.prepared(availableStyles: [:])
    #expect(throws: LuttyError.self) { try prepared.apply(to: start, isVideo: true, sourceDuration: 1) }
    var precut = start
    let preexistingBoundary = precut.timeline.split(at: 1, sourceDuration: 10)
    #expect(preexistingBoundary != nil)
    #expect(throws: LuttyError.self) { try prepared.apply(to: precut, isVideo: true, sourceDuration: 10) }
    let updated = try prepared.apply(to: start, isVideo: true, sourceDuration: 10)
    let sections = updated.timeline.segments(sourceDuration: 10)
    #expect(sections.map(\.sourceStart) == [2, 3])
    #expect(sections.map(\.sourceEnd) == [3, 10])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func recordedUndoRemovesOnlyItsCutAndExplicitResetClearsAllCuts() throws {
    let source = Grade()
    var split = source
    let id = split.timeline.split(at: 2, sourceDuration: 10)
    #expect(id != nil)
    let candidates = [
        try AutomationStep.capture(before: source, after: split, title: "Split"),
        try AutomationStep.capture(before: split, after: source, title: "Undo"),
    ]
    let steps = try candidates.map { try #require($0) }
    let prepared = try AutomationWorkflow(name: "Split and Undo", steps: steps).prepared(availableStyles: [:])
    var target = source
    let existing = target.timeline.split(at: 6, sourceDuration: 10)
    #expect(existing != nil)
    let outcome = try prepared.apply(to: target, isVideo: true, sourceDuration: 10)
    #expect(outcome.timeline.segments(sourceDuration: 10).map(\.sourceStart) == [0, 6])

    let reset = try AutomationStep.capture(before: split, after: source, title: "Reset", resetCuts: true)
    let resetWorkflow = AutomationWorkflow(name: "Reset cuts", steps: [try #require(reset)])
    let cleared = try resetWorkflow.prepared(availableStyles: [:]).apply(to: target, isVideo: true, sourceDuration: 10)
    #expect(!cleared.timeline.hasEdits)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func recordedAutoFrameAnalysesEachTargetAgain() async throws {
    // Applying an unchanged Auto Frame suggestion records what was asked for, not the numbers that came out.
    let square = try AutomationStep.autoFrameStep(title: "Auto Frame", aspect: .square, mode: AutoFrameMode.level.rawValue)
    let request = try #require(square.autoFrameRequest)
    #expect(request.mode == "level" && request.aspect == .square && request.customRatio == nil)
    let json = String(decoding: try JSONEncoder().encode(square), as: UTF8.self)
    #expect(!json.contains("rectangle") && !json.contains("geometry"))
    let custom = try AutomationStep.autoFrameStep(aspect: .custom, customRatio: 1.25, mode: "compose")
    #expect(custom.autoFrameRequest?.customRatio == 1.25)
    // So replaying it needs the target's pixels.
    let withoutPixels = try AutomationWorkflow(name: "Frame", steps: [square]).prepared(availableStyles: [:])
    #expect(throws: LuttyError.self) { try withoutPixels.apply(to: Grade(), isVideo: false) }

    // One recorded Auto Frame step replayed on pictures tilted opposite ways straightens each its own way,
    // where copying the first picture's numbers would tilt the second one further.
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoFrameReplay-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = GradeEngine()
    let canvas = CGRect(x: 0, y: 0, width: 120, height: 100)
    func write(tilt: Double) throws -> URL {
        let panel = CIImage(color: .white).cropped(to: CGRect(x: 20, y: 14, width: 80, height: 65))
            .transformed(by: CGAffineTransform(rotationAngle: tilt * .pi / 180))
            .composited(over: CIImage(color: .black).cropped(to: canvas)).cropped(to: canvas)
        let url = directory.appending(path: "tilt\(Int(tilt)).png")
        try engine.context.writePNGRepresentation(of: panel, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB,
                                                options: [:])
        return url
    }
    let left = try write(tilt: 5), right = try write(tilt: -5)
    let step = try AutomationStep.autoFrameStep(title: "Auto Frame", mode: AutoFrameMode.auto.rawValue)
    let prepared = try AutomationWorkflow(name: "Frame", steps: [step]).prepared(availableStyles: [:])
    let first = try await prepared.apply(to: Grade(), source: left)
    let second = try await prepared.apply(to: Grade(), source: right)
    #expect(abs(first.geometry.straighten + 5) <= 1)
    #expect(abs(second.geometry.straighten - 5) <= 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func objectMaskAutomationAndPortableRecipeRoundTripValidationAndFramingWarning() throws {
    let baseLayer = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.85)
    var before = Grade()
    before.styleLayers = [baseLayer]

    let box = ObjectBox(x: 0.15, y: 0.2, width: 0.4, height: 0.5)
    let boxPrompt = SmartMaskPrompt(kind: .box(x: box.x, y: box.y, width: box.width, height: box.height))
    let keyframe = ObjectKeyframe(sourceTime: 1.5, seed: .detectedBox, prompts: [boxPrompt], bounds: box)
    let track = ObjectTrackRef(name: "Car", label: "Car", keyframes: [keyframe], scope: .segment)
    let config = SmartMaskConfig(
        kind: .object,
        sourceTime: 1.5,
        refinement: SmartMaskRefinement(invert: false, feather: 0.12, expand: 0.04, fineEdges: true),
        trackedSegments: [UUID()],
        objectTrack: track
    )

    var after = before
    SmartMaskEditing.apply(config, to: &after.styleLayers[0])

    // 1. The mask is recorded with a warning that it fits this framing, and replayed after saving and loading.
    let capturedStep = try AutomationStep.capture(before: before, after: after, title: "Mask Car")
    let step = try #require(capturedStep)
    #expect(step.usesObjectSmartMasks)
    #expect(step.appliesObjectSmartMasks)
    #expect(!step.usesClickSmartMasks)

    let workflow = AutomationWorkflow(name: "Object Mask Flow", steps: [step])
    #expect(workflow.version == 11)
    #expect(workflow.hasObjectSmartMasks)
    #expect(!workflow.hasClickSmartMasks)
    let warnings = workflow.smartMaskWarnings()
    #expect(warnings.count == 1)
    #expect(warnings.allSatisfy { $0.contains("Object mask is specific to source framing") })

    if case .warning(let preflightMessage) = WorkflowNode(kind: .step(step)).preflightStatus {
        #expect(preflightMessage.contains("Object mask is specific to source framing"))
    } else {
        Issue.record("Expected warning preflight status for object smart mask step.")
    }

    let encoded = try JSONEncoder().encode(workflow)
    let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
    #expect(decoded.version == 11)
    try decoded.validate()

    var target = Grade()
    target.styleLayers = [baseLayer]
    let replayed = try decoded.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
    let replayedConfig = try #require(replayed.styleLayers.first?.smartMask)
    #expect(replayedConfig.kind == .object)
    #expect(replayedConfig.sourceTime == nil)
    #expect(replayedConfig.trackedSegments.isEmpty)
    #expect(replayedConfig.objectTrack == track)
    #expect(replayedConfig.refinement == config.refinement)

    // 2. A mask without an object track, or with a box outside the picture, can't be recorded.
    var badAfter = before
    SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: nil), to: &badAfter.styleLayers[0])
    #expect(throws: Error.self) {
        _ = try AutomationStep.capture(before: before, after: badAfter, title: "Missing Object Track")
    }
    var badBoxAfter = before
    let invalidKeyframe = ObjectKeyframe(sourceTime: 0, seed: .detectedBox, bounds: ObjectBox(x: 0.9, y: 0.9, width: 0.5, height: 0.5))
    let invalidTrack = ObjectTrackRef(name: "Bad", label: "Bad", keyframes: [invalidKeyframe])
    SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: invalidTrack), to: &badBoxAfter.styleLayers[0])
    #expect(throws: Error.self) {
        _ = try AutomationStep.capture(before: before, after: badBoxAfter, title: "Out of Bounds Object Box")
    }

    // A saved workflow whose mask lost its object track is refused when it loads.
    let brokenWorkflow = try JSONDecoder().decode(AutomationWorkflow.self, from: removingObjectTrack(from: encoded))
    #expect(throws: LuttyError.self) { try brokenWorkflow.validate() }

    // 3. A saved recipe keeps the object, and refuses a mask without one when it is made and when it is used.
    let recipe = try PortableEditRecipe(name: "Car Look", grade: after, groups: [.styles])
    #expect(recipe.version == 5)
    #expect(recipe.hasObjectSmartMasks)
    #expect(!recipe.hasClickSmartMasks)
    let recipeData = try JSONEncoder().encode(recipe)
    let decodedRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: recipeData)
    #expect(decodedRecipe.version == 5)
    #expect(decodedRecipe.hasObjectSmartMasks)
    let appliedRecipe = try decodedRecipe.applying(to: Grade(), groups: [.styles], availableStyles: [:])
    let appliedConfig = try #require(appliedRecipe.styleLayers.first?.smartMask)
    #expect(appliedConfig.kind == .object)
    #expect(appliedConfig.sourceTime == nil)
    #expect(appliedConfig.trackedSegments.isEmpty)
    #expect(appliedConfig.objectTrack == track)

    #expect(throws: Error.self) {
        _ = try PortableEditRecipe(name: "Broken", grade: badAfter, groups: [.styles])
    }

    let brokenRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: removingObjectTrack(from: recipeData))
    #expect(throws: Error.self) {
        _ = try brokenRecipe.prepared(groups: [.styles], availableStyles: [:])
    }
}

/// Saved JSON with the one object track in it taken out, wherever it is.
private func removingObjectTrack(from data: Data) throws -> Data {
    var removed = 0
    func strip(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(strip) }
        guard var object = value as? [String: Any] else { return value }
        if object.removeValue(forKey: "objectTrack") != nil { removed += 1 }
        return object.mapValues(strip)
    }
    let stripped = strip(try JSONSerialization.jsonObject(with: data))
    try #require(removed == 1)
    return try JSONSerialization.data(withJSONObject: stripped)
}
