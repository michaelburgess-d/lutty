import CoreImage
import Foundation
import Testing
@testable import LuttyCore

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
    var target = source
    target.styleLayers[0].mask = .brush
    target.styleLayers.insert(unrelated, at: 1)
    target.textOverlays[0].opacity = 0.3
    target.textOverlays.append(TextOverlay(kind: .watermark))
    let workflow = AutomationWorkflow(name: "Stack", steps: [edit])
    let output = try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
    #expect(output.styleLayers.map(\.id) == [second.id, unrelated.id, first.id])
    #expect(output.styleLayers[2].mask == .brush)
    #expect(output.styleLayers[2].strength == 0.55)
    #expect(output.textOverlays[0].content == "First take")
    #expect(output.textOverlays[0].opacity == 0.3)
    #expect(output.textOverlays.count == 2)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func automationRecordsAndReplaysTheLogRendering() throws {
    var before = Grade()
    before.input = .slog3Cine
    var after = before
    after.rendering = .punchy
    let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Punchy"))
    let encoded = try JSONEncoder().encode(AutomationWorkflow(name: "Rendering", steps: [step]))
    let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
    let result = try decoded.prepared(availableStyles: [:]).apply(to: before, isVideo: true)
    #expect(result.rendering == .punchy)
    #expect(result.input == .slog3Cine)
    #expect(try AutomationStep.capture(before: after, after: after, title: "Nothing") == nil)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func automationGlowPreservesGrainAndRejectsAnInvalidMergedCaption() throws {
    var source = Grade()
    source.styleLayers = [.init(name: "Warm", styleKey: "warm", texture: .init(glow: 0.1, grain: 0.1))]
    var edited = source
    edited.styleLayers[0].texture?.glow = 0.8
    let glow = try AutomationStep.capture(before: source, after: edited, title: "Glow")
    var target = source
    target.styleLayers[0].texture?.grain = 0.9
    let preparedGlow = try AutomationWorkflow(name: "Glow", steps: [try #require(glow)]).prepared(availableStyles: [:])
    let afterGlow = try preparedGlow.apply(to: target, isVideo: false)
    #expect(afterGlow.styleLayers[0].texture == .init(glow: 0.8, grain: 0.9))

    var caption = TextPreset.centeredCaption.overlay()
    caption.start = 2
    caption.end = 10
    source.textOverlays = [caption]
    edited = source
    edited.textOverlays[0].start = 8
    let timing = try AutomationStep.capture(before: source, after: edited, title: "Start later")
    target = source
    target.textOverlays[0].end = 5
    let preparedTiming = try AutomationWorkflow(name: "Later", steps: [try #require(timing)]).prepared(availableStyles: [:])
    #expect(throws: LuttyError.self) { _ = try preparedTiming.apply(to: target, isVideo: true) }
}


@Test(.fastTest, .timeLimit(.minutes(1))) func recordedAutoFrameStoresItsModeAndShapeNotTheNumbers() throws {
    // What the app records when Apply commits an unchanged Auto Frame suggestion.
    let step = try AutomationStep.autoFrameStep(title: "Auto Frame", aspect: .square, mode: AutoFrameMode.level.rawValue)
    let request = try #require(step.autoFrameRequest)
    #expect(request.mode == "level" && request.aspect == .square && request.customRatio == nil)
    let json = String(decoding: try JSONEncoder().encode(step), as: UTF8.self)
    #expect(!json.contains("rectangle") && !json.contains("geometry"))
    let custom = try AutomationStep.autoFrameStep(aspect: .custom, customRatio: 1.25, mode: "compose")
    #expect(custom.autoFrameRequest?.customRatio == 1.25)
    // Replaying it needs the target's pixels.
    let prepared = try AutomationWorkflow(name: "Frame", steps: [step]).prepared(availableStyles: [:])
    #expect(throws: (any Error).self) { try prepared.apply(to: Grade(), isVideo: false) }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func recordedAutoFrameAnalysesEachTargetAgain() async throws {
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
