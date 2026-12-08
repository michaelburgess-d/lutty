import AVFoundation
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

// MARK: - Slider scale

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleControlScaleTests {
    @Test func endsAndNeutralStayPutAndValuesRoundTrip() {
        for scale in [StyleControlScale.exposure, .bipolar, .amount] {
            #expect(scale.value(forPosition: scale.range.lowerBound) == scale.range.lowerBound)
            #expect(scale.value(forPosition: scale.range.upperBound) == scale.range.upperBound)
            #expect(scale.value(forPosition: scale.neutral) == scale.neutral)
            var previous = -Double.infinity
            for index in 0...400 {
                let position = scale.range.lowerBound
                    + (scale.range.upperBound - scale.range.lowerBound) * Double(index) / 400
                let value = scale.value(forPosition: position)
                #expect(value > previous || index == 0)
                previous = value
                #expect(abs(scale.position(forValue: value) - position) < 1e-9)
            }
        }
    }

    @Test func travelNearNeutralIsFinerAndTravelNearTheEndsIsCoarser() {
        let scale = StyleControlScale.bipolar
        // One hundredth of the travel from neutral moves the value about a third as far as a linear slider.
        #expect(abs(scale.value(forPosition: 0.01) - 0.0035) < 0.0002)
        #expect(scale.value(forPosition: -0.01) < 0 && scale.value(forPosition: -0.01) > -0.004)
        // The last hundredth of the travel covers more than a hundredth of the range.
        #expect(1 - scale.value(forPosition: 0.99) > 0.02)
        let exposure = StyleControlScale.exposure
        #expect(exposure.value(forPosition: 0.1) < 0.05)
    }

    @Test func savedValuesShowWhereTheyWereAndSnapToTheirIncrement() {
        let scale = StyleControlScale.bipolar
        // A value saved before the reshaped slider, or by Auto or the CLI, is shown and kept exactly.
        for value in [0.37, -0.12, 0.005, 1, -1] {
            #expect(abs(scale.value(forPosition: scale.position(forValue: value)) - value) < 1e-12)
        }
        #expect(scale.position(forValue: 3) == 1 && scale.position(forValue: -.infinity) == 0)
        #expect(StyleControlScale.exposure.snapped(0.1000000003, step: 0.05) == 0.1)
        #expect(StyleControlScale.exposure.snapped(4.2, step: 0.05) == 4)
        #expect(StyleControlScale.amount.snapped(-0.2, step: 0.01) == 0)
    }

    @Test func keyboardIncrementsMoveOneGridStepInValueUnits() {
        let scale = StyleControlScale.bipolar
        #expect(scale.nudged(0, by: 1, step: 0.01) == 0.01)
        #expect(scale.nudged(0.237, by: 1, step: 0.01) == 0.24)
        #expect(scale.nudged(0.237, by: -1, step: 0.01) == 0.23)
        #expect(scale.nudged(0.24, by: -1, step: 0.01) == 0.23)
        #expect(scale.nudged(0.99, by: 10, step: 0.01) == 1)
        #expect(scale.nudged(-1, by: -1, step: 0.01) == -1)
        var value = 0.0
        for _ in 0..<30 { value = scale.nudged(value, by: 1, step: 0.01) }
        #expect(value == 0.3)
        let exposure = StyleControlScale.exposure
        #expect(exposure.nudged(0, by: 1, step: 0.1) == 0.1)
        #expect(exposure.nudged(0.05, by: 1, step: 0.1) == 0.1)
        #expect(exposure.nudged(0.1, by: 10, step: 0.1) == 1.1)
        #expect(StyleControlScale.amount.nudged(0, by: -1, step: 0.01) == 0)
    }

    /// What a short native drag should save, so a zero after a delivered drag is a fault, not rounding. Track
    /// lengths cover the 321 pt slider at 1280x820 less up to a knob width.
    @Test func shortExposureDragsNearNeutralSaveVisibleIncrements() {
        let exposure = StyleControlScale.exposure
        let span = exposure.range.upperBound - exposure.range.lowerBound
        for track in [280.0, 301.0, 321.0] {
            func drag(_ points: Double) -> Double {
                exposure.snapped(exposure.value(forPosition: points / track * span), step: 0.05)
            }
            #expect(drag(6) == 0.05)
            #expect([0.1, 0.15].contains(drag(13)))
            #expect(drag(-6) == -0.05)
        }
    }
}

// MARK: - Style stack

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleStackEditingTests {
    private let warm = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.6)
    private let cool = StyleLayerDecision(name: "Cool", styleKey: "cool", strength: 0.4, enabled: false)
    private let painted = StyleLayerDecision(name: "Mono Brush", styleKey: "mono", mask: .brush,
                                             strokes: [StyleBrushStroke(points: [.init(x: 0.5, y: 0.5)], radius: 0.1)])

    @Test func hoveringAddsTheStyleOverTheCommittedStack() {
        let stack = [warm, cool, painted]
        let preview = UUID()
        let shown = StyleStackEditing.audition(key: "vivid", name: "Vivid", previewID: preview, in: stack)
        #expect(Array(shown.prefix(3)) == stack)
        #expect(shown.count == 4 && shown[3].id == preview && shown[3].styleKey == "vivid" && shown[3].mask == .whole)
    }

    @Test func hoveringAStackedStyleDoesNotDoubleIt() {
        let stack = [warm, cool, painted]
        let shownWarm = StyleStackEditing.audition(key: "warm", name: "Warm", previewID: UUID(), in: stack)
        #expect(shownWarm == stack)
        // A hidden whole-frame layer is shown through itself, at its own strength.
        let shownCool = StyleStackEditing.audition(key: "cool", name: "Cool", previewID: UUID(), in: stack)
        #expect(shownCool.count == 3 && shownCool[1].enabled && shownCool[1].strength == 0.4 && shownCool[1].id == cool.id)
        // A style held only as a brush layer is auditioned whole-frame on top.
        let shownMono = StyleStackEditing.audition(key: "mono", name: "Mono", previewID: UUID(), in: stack)
        #expect(shownMono.count == 4 && shownMono[2] == painted)
        // Original previews the picture without styles.
        #expect(StyleStackEditing.audition(key: nil, name: "Original", previewID: UUID(), in: stack).isEmpty)
    }

    @Test func hoveringWhilePaintingAuditionsInsideTheMask() {
        let stack = [warm, cool, painted]
        let shown = StyleStackEditing.audition(key: "vivid", name: "Vivid", previewID: UUID(), brushTarget: painted.id,
                                               in: stack)
        #expect(Array(shown.prefix(2)) == [warm, cool])
        #expect(shown[2].styleKey == "vivid" && shown[2].strokes == painted.strokes && shown[2].mask == .brush)
        let original = StyleStackEditing.audition(key: nil, name: "Original", previewID: UUID(), brushTarget: painted.id,
                                                  in: stack)
        #expect(Array(original.prefix(2)) == [warm, cool] && original[2].enabled == false)
    }

    @Test func brushingInAStyleKeepsTheLayersBelow() {
        var stack = [warm, cool]
        let id = StyleStackEditing.brushIn(key: "mono", name: "Mono", to: &stack)
        #expect(Array(stack.prefix(2)) == [warm, cool])
        #expect(stack.last?.id == id && stack.last?.mask == .brush && stack.last?.strokes.isEmpty == true)
        #expect(stack.last?.name == "Mono Brush")
        let inverse = StyleStackEditing.brushIn(key: "warm", name: "Warm", inverse: true, to: &stack)
        #expect(stack.count == 4 && stack.last?.id == inverse && stack.last?.mask == .inverseBrush)
        #expect(stack.first == warm)
    }

    @Test func changingABrushLayersStyleKeepsItsMaskAndTheRestOfTheStack() {
        var stack = [warm, cool, painted]
        #expect(StyleStackEditing.assign(key: "vivid", name: "Vivid", toLayer: painted.id, in: &stack))
        #expect(Array(stack.prefix(2)) == [warm, cool])
        #expect(stack[2].styleKey == "vivid" && stack[2].strokes == painted.strokes && stack[2].name == "Vivid Brush")
        var named = [StyleLayerDecision(name: "Sky", styleKey: "cool", mask: .brush)]
        StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: named[0].id, in: &named)
        #expect(named[0].name == "Sky")
        #expect(!StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: UUID(), in: &named))
    }

    /// Brushing then saving and reopening keeps every layer: the stack round-trips through its saved form.
    @Test func aBrushedStackSurvivesEncoding() throws {
        var stack = [warm, cool]
        let id = StyleStackEditing.brushIn(key: "mono", name: "Mono", to: &stack)
        stack[2].strokes = painted.strokes
        let decoded = try JSONDecoder().decode([StyleLayerDecision].self, from: JSONEncoder().encode(stack))
        #expect(decoded == stack && decoded[2].id == id)
    }

    /// A tile tells shown, hidden and brushed uses of its style apart, including a style used only as a brush.
    @Test func tileMembershipSeparatesShownHiddenAndBrushedLayers() {
        let stack = [warm, cool, painted]
        #expect(StyleTileMembership(key: "warm", layers: stack).whole == .shown(strength: 0.6))
        #expect(StyleTileMembership(key: "warm", layers: stack).spokenValue == "On, 60%")
        let hidden = StyleTileMembership(key: "cool", layers: stack)
        #expect(hidden.whole == .hidden && hidden.brush == .absent && hidden.spokenValue == "Hidden")
        let brushed = StyleTileMembership(key: "mono", layers: stack)
        #expect(brushed.whole == .absent && brushed.brush == .painted && brushed.brushLayers == 1)
        #expect(brushed.spokenValue == "Off, brushed in and painted" && !brushed.isEmpty)
        #expect(StyleTileMembership(key: "vivid", layers: stack).isEmpty)
        #expect(StyleTileMembership(key: "vivid", layers: stack).spokenValue.isEmpty)

        // A fresh brush layer shows nothing until painted; Inverse Brush covers the frame from the start.
        var fresh = stack
        StyleStackEditing.brushIn(key: "warm", name: "Warm", to: &fresh)
        let both = StyleTileMembership(key: "warm", layers: fresh)
        #expect(both.whole == .shown(strength: 0.6) && both.brush == .unpainted)
        #expect(both.spokenValue == "On, 60%, brush layer not painted yet")
        StyleStackEditing.brushIn(key: "cool", name: "Cool", inverse: true, to: &fresh)
        #expect(StyleTileMembership(key: "cool", layers: fresh).brush == .painted)
        fresh[2].enabled = false
        #expect(StyleTileMembership(key: "mono", layers: fresh).brush == .hidden)

        // A legacy single style stands in for the whole-frame layer.
        let legacy = StyleLayerDecision(name: "Vivid", styleKey: "vivid", strength: 0.5)
        #expect(StyleTileMembership(key: "vivid", layers: stack, whole: legacy).whole == .shown(strength: 0.5))
    }

    /// Layer rows and menu headings name the target and its state, so two layers with one style differ.
    @Test func layerSummariesNameStateMaskAndPainting() {
        #expect(StyleStackEditing.summary(warm) == "60%")
        #expect(StyleStackEditing.summary(cool) == "Hidden")
        #expect(StyleStackEditing.summary(painted) == "100%, Brush, 1 stroke")
        var fresh = [warm]
        StyleStackEditing.brushIn(key: "warm", name: "Warm", inverse: true, to: &fresh)
        #expect(StyleStackEditing.summary(fresh[1]) == "100%, Inverse Brush, not painted")
        #expect(StyleStackEditing.heading(warm) != StyleStackEditing.heading(fresh[1]))
        #expect(StyleStackEditing.heading(fresh[1]) == "Warm Brush Out · 100%, Inverse Brush, not painted")
        #expect(StyleStackEditing.summary(StyleLayerDecision(name: "Layer 2")) == "100%, No style")
        #expect(StyleStackEditing.percent(0.756) == "76%" && StyleStackEditing.percent(1.4) == "100%")

        let stack = [warm, cool, painted]
        #expect(StyleStackEditing.position(of: painted.id, in: stack) == "Layer 1 of 3 from the top")
        #expect(StyleStackEditing.position(of: warm.id, in: stack) == "Layer 3 of 3 from the top")
        #expect(StyleStackEditing.position(of: UUID(), in: stack) == nil)
        #expect(StyleMaskMode.allCases.map(\.title) == ["Whole Frame", "Brush", "Inverse Brush", "Smart Mask"])
    }
}

// MARK: - Auto estimator

private func ramp(_ count: Int, from low: Float, to high: Float, tint: SIMD3<Float> = .one) -> [SIMD3<Float>] {
    (0..<count).map { index in tint * (low * pow(high / low, Float(index) / Float(count - 1))) }
}

private let neutralScene = ramp(400, from: 0.03, to: 0.85)
private let underexposedScene = neutralScene.map { $0 * 0.2 }
private let warmScene = ramp(400, from: 0.01, to: 0.7, tint: SIMD3(1.25, 1, 0.75))
/// A dark subject against a bright, partly clipped sky.
private let backlitScene = ramp(240, from: 0.004, to: 0.03) + Array(repeating: SIMD3<Float>(1, 1, 1), count: 100)
    + ramp(60, from: 0.7, to: 0.95)
/// A dark street with a few lamps: low key, not underexposed.
private let nightScene = ramp(380, from: 0.001, to: 0.02) + Array(repeating: SIMD3<Float>(1, 0.9, 0.7), count: 20)

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleAutoEstimatorTests {
    @Test func aWellExposedNeutralSceneNeedsLittle() {
        let estimate = StyleAutoEstimator.estimate(samples: neutralScene)
        #expect(estimate.method == .balanced)
        #expect(abs(estimate.adjustments.exposure) <= 0.25)
        #expect(estimate.adjustments.warmth == 0 && estimate.adjustments.tint == 0)
        #expect(estimate.notes.count == StyleAutoControl.allCases.count)
    }

    @Test func anUnderexposedSceneIsBrightened() {
        let balanced = StyleAutoEstimator.estimate(samples: underexposedScene)
        #expect(balanced.adjustments.exposure >= 1)
        #expect(balanced.adjustments.warmth == 0)
        let subtle = StyleAutoEstimator.estimate(samples: underexposedScene, method: .subtle)
        #expect(abs(subtle.adjustments.exposure - balanced.adjustments.exposure / 2) <= 0.05)
        let levels = StyleAutoEstimator.estimate(samples: underexposedScene, method: .levels)
        #expect(levels.adjustments.exposure >= 1)
        // Night: as dark on average, but with lamps, so it is kept dark instead of pulled to gray.
        let night = StyleAutoEstimator.estimate(samples: nightScene)
        #expect(night.adjustments.exposure <= 0.5)
    }

    @Test func aBacklitSceneLiftsShadowsInsteadOfClippingTheSky() {
        let estimate = StyleAutoEstimator.estimate(samples: backlitScene)
        #expect(estimate.adjustments.exposure <= 0.3)
        #expect(estimate.adjustments.shadows >= 0.2)
        #expect(estimate.adjustments.highlights <= -0.2)
        #expect(estimate.note(for: .exposure)?.reason.contains("limited") == true)
    }

    @Test func aWarmCastIsCooledByBothMethods() {
        let balanced = StyleAutoEstimator.estimate(samples: warmScene)
        #expect(balanced.adjustments.warmth <= -0.3)
        #expect(abs(balanced.adjustments.tint) <= 0.1)
        #expect(balanced.note(for: .warmth)?.reason.contains("warm") == true)
        let levels = StyleAutoEstimator.estimate(samples: warmScene, method: .levels)
        #expect(levels.adjustments.warmth <= -0.3)
        // The kernel's own gains then pull the cast back toward neutral.
        var picture = PictureAdjustments()
        picture.warmth = balanced.adjustments.warmth
        let gains = picture.whiteBalanceGains
        #expect(abs(1.25 * gains.x / (0.75 * gains.z) - 1) < abs(1.25 / 0.75 - 1))
    }

    @Test func resultsAreOnTheSliderGridAndRepeatable() {
        for scene in [neutralScene, underexposedScene, warmScene, backlitScene, nightScene] {
            for method in StyleAutoMethod.allCases {
                let first = StyleAutoEstimator.estimate(samples: scene, method: method)
                #expect(first == StyleAutoEstimator.estimate(samples: scene, method: method))
                for control in StyleAutoControl.allCases {
                    let value = first.adjustments[keyPath: control.keyPath]
                    #expect(abs(value / control.step - (value / control.step).rounded()) < 1e-6)
                    #expect(control == .exposure ? (-2...2).contains(value) : (-1...1).contains(value))
                }
            }
        }
    }

    @Test func applyingKeepsControlsAutoDoesNotSet() {
        var current = PictureAdjustments()
        current.sharpness = 0.4
        current.saturation = 0.2
        current.definition = 0.3
        current.brilliance = 0.2
        current.warmth = 0.3
        let levels = StyleAutoEstimator.estimate(samples: warmScene, method: .levels)
        let all = levels.applying(to: current)
        #expect(all.sharpness == 0.4 && all.saturation == 0.2 && all.definition == 0.3)
        // Levels does not estimate Brilliance, so the user's value stays.
        #expect(all.brilliance == 0.2)
        #expect(all.warmth == levels.adjustments.warmth)
        let exposureOnly = levels.applying(to: current, controls: [.exposure])
        #expect(exposureOnly.warmth == 0.3 && exposureOnly.exposure == levels.adjustments.exposure)
    }

    @Test func aBlackFrameChangesNothing() {
        let estimate = StyleAutoEstimator.estimate(samples: Array(repeating: .zero, count: 64))
        #expect(estimate.adjustments == PictureAdjustments() && estimate.notes.isEmpty)
        #expect(StyleAutoEstimator.estimate(samples: []).adjustments == PictureAdjustments())
    }

    @Test func controlListsParse() throws {
        #expect(try StyleAutoControl.parse("all") == StyleAutoControl.all)
        #expect(try StyleAutoControl.parse("temperature,exposure") == [.warmth, .tint, .exposure])
        #expect(try StyleAutoControl.parse("brilliance, black-point") == [.brilliance, .blackPoint])
        #expect(throws: LuttyError.self) { _ = try StyleAutoControl.parse("sharpness") }
        #expect(throws: LuttyError.self) { _ = try StyleAutoControl.parse(" , ") }
    }
}

// MARK: - Pixels, history and Automation

/// A 64 x 36 frame of linear values, encoded into the Rec.709 working space.
private func frame(_ scene: [SIMD3<Float>], width: Int = 64, height: Int = 36) -> CIImage {
    var values: [Float] = []
    values.reserveCapacity(width * height * 4)
    for index in 0..<(width * height) {
        let linear = scene[index * scene.count / (width * height)]
        for channel in 0..<3 { values.append(Float(StyleAutoEstimator.encode(Double(linear[channel])))) }
        values.append(1)
    }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleControlsPipelineTests {
    @Test func autoOnPixelsBrightensAnUnderexposedFrameThroughThePictureKernel() {
        let engine = GradeEngine()
        let image = frame(underexposedScene)
        let estimate = engine.estimateStyleControls(in: image)
        #expect(estimate.adjustments.exposure >= 1)
        func median(_ image: CIImage) -> Float {
            let luma = engine.styleControlSamples(image).map { dot($0, SIMD3(0.2126, 0.7152, 0.0722)) }.sorted()
            return luma[luma.count / 2]
        }
        let corrected = engine.adjustPicture(image, with: estimate.adjustments)
        #expect(median(corrected) > median(image) * 1.8)
    }

    @Test func measurementIgnoresTheControlsLooksAndLayers() {
        var grade = Grade()
        grade.picture.exposure = 2
        grade.picture.sharpness = 0.5
        grade.styleLayers = [StyleLayerDecision(styleKey: "warm")]
        grade.textOverlays = [TextOverlay(kind: .title)]
        let measured = GradeEngine.styleControlMeasurementGrade(grade)
        #expect(measured.picture == PictureAdjustments() && measured.styleLayers.isEmpty && measured.textOverlays.isEmpty)
        #expect(measured.geometry == grade.geometry && measured.crop == grade.crop)
    }

    @Test func styleControlEditsBelongToTheStylesHistory() {
        let asset = URL(fileURLWithPath: "/tmp/style-controls.jpg")
        var adjusted = Grade()
        adjusted.picture.exposure = 0.35
        let change = EditHistoryChange(media: asset, before: Grade(), after: adjusted)
        #expect(change.inferredScope == .styles && change.inferredLabel == "Adjust Style Controls")
        var cropped = Grade()
        cropped.crop = .square
        #expect(EditHistoryChange(media: asset, before: Grade(), after: cropped).inferredScope == .picture)
        var history = EditHistory()
        history.record([change], label: change.inferredLabel, scope: .styles)
        let undo = history.perform(.undo, scope: .styles, current: { _ in adjusted }, currentMark: { _ in .unmarked })
        #expect(undo?.grades[asset]?.picture == PictureAdjustments())
    }

    @Test func autoStepsRoundTripAndOlderWorkflowsStillDecode() throws {
        let step = try AutomationStep.autoStyleControlsStep(method: .levels, controls: StyleAutoControl.temperature)
        #expect(step.styleAutoRequest?.method == .levels && step.styleAutoRequest?.controls == StyleAutoControl.temperature)
        let workflow = AutomationWorkflow(name: "Auto", steps: [step])
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONEncoder().encode(workflow))
        try decoded.validate()
        #expect(decoded.steps.first?.styleAutoRequest?.method == .levels)
        // Replaying it needs the target's pixels.
        let prepared = try decoded.prepared(availableStyles: [:])
        #expect(throws: (any Error).self) { try prepared.apply(to: Grade(), isVideo: false) }

        // A recorded slider step carries no Auto request, so files written before this change decode unchanged.
        var after = Grade()
        after.picture.exposure = 0.5
        let recorded = try #require(try AutomationStep.capture(before: Grade(), after: after, title: "Exposure"))
        let json = String(decoding: try JSONEncoder().encode(recorded), as: UTF8.self)
        #expect(!json.contains("styleAuto"))
        #expect(recorded.styleAutoRequest == nil)
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoStyleStepMeasuresEachTarget() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyStyleAuto-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = GradeEngine()
    func write(_ scene: [SIMD3<Float>], name: String) throws -> URL {
        let url = directory.appending(path: name)
        try engine.context.writePNGRepresentation(of: frame(scene), to: url, format: .RGBA8,
                                                  colorSpace: GradeEngine.sRGB, options: [:])
        return url
    }
    let dark = try write(underexposedScene, name: "dark.png")
    let normal = try write(neutralScene, name: "normal.png")
    var start = Grade()
    start.picture.sharpness = 0.4
    let step = try AutomationStep.autoStyleControlsStep(controls: [.exposure])
    let prepared = try AutomationWorkflow(name: "Auto", steps: [step]).prepared(availableStyles: [:])
    let brightened = try await prepared.apply(to: start, source: dark)
    let kept = try await prepared.apply(to: start, source: normal)
    #expect(brightened.picture.exposure >= 1)
    // The file is 8-bit sRGB, so allow for quantization and the colour conversion on the way in and out.
    #expect(abs(kept.picture.exposure) <= 0.5)
    #expect(brightened.picture.sharpness == 0.4 && kept.picture.sharpness == 0.4)
    // The engine's file entry point measures the same pixels the step does.
    let direct = try await engine.estimateStyleControls(source: dark, grade: start)
    #expect(direct.adjustments.exposure == brightened.picture.exposure)
}

/// Auto Style Controls develops a RAW for the measured input. Scene RAW (`cameraRaw`) develops linear without the
/// camera tone curve; the oracle renders an explicit scene development with the neutral measurement grade.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)),
      .enabled(if: FileManager.default.fileExists(atPath: styleAutoRAW.path)))
func autoStyleControlsMeasureTheRAWDevelopmentOfTheInput() async throws {
    let engine = GradeEngine()
    func oracle(_ grade: Grade) async throws -> StyleAutoEstimate {
        let prepared = try await engine.preparedGrade(for: styleAutoRAW,
                                                      with: GradeEngine.styleControlMeasurementGrade(grade))
        let still = try engine.openStill(styleAutoRAW, preview: true,
                                         lensCorrection: prepared.geometry.rawLensCorrection, input: grade.input)
        return engine.estimateStyleControls(in: engine.render(still, with: prepared, includeText: false))
    }
    var scene = Grade()
    scene.input = .cameraRaw
    scene.picture.exposure = 1.5
    let measured = try await engine.estimateStyleControls(source: styleAutoRAW, grade: scene)
    let expected = try await oracle(scene)
    #expect(measured == expected)
    // The camera's tone-mapped development measured under the scene grade is a different picture.
    var displayDeveloped = GradeEngine.styleControlMeasurementGrade(scene)
    let prepared = try await engine.preparedGrade(for: styleAutoRAW, with: displayDeveloped)
    let toneMapped = try engine.openStill(styleAutoRAW, preview: true, lensCorrection: prepared.geometry.rawLensCorrection)
    let wrong = engine.estimateStyleControls(in: engine.render(toneMapped, with: prepared, includeText: false))
    #expect(measured.measurement != wrong.measurement)
    // The ordinary Display input is unchanged.
    displayDeveloped = Grade()
    let display = try await engine.estimateStyleControls(source: styleAutoRAW, grade: displayDeveloped)
    let displayExpected = try await oracle(displayDeveloped)
    #expect(display == displayExpected)
}

private let styleAutoRAW = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")

/// Without an edited time, a video is measured at the middle of the edited timeline. A four-second clip cut to its
/// first second is measured at 0.5 s, not at its last visible frame.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func autoStyleControlsMeasureTheEditedMidpoint() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyStyleMidpoint-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = GradeEngine()
    // 40 frames at 10 fps: a well exposed scene until 0.7 s, then the same scene five times darker.
    let clip = directory.appending(path: "cut.mov")
    let writer = try AVAssetWriter(outputURL: clip, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let bright = frame(neutralScene)
    let dark = frame(underexposedScene)
    for index in 0..<40 {
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            guard ContinuousClock.now < deadline else { throw LuttyError.message("Writer stalled.") }
            try await Task.sleep(for: .milliseconds(2))
        }
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, nil, &created)
        let buffer = try #require(created)
        engine.context.render(index < 7 ? bright : dark, to: buffer, bounds: CGRect(x: 0, y: 0, width: 64, height: 36),
                              colorSpace: GradeEngine.rec709)
        #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)

    var grade = Grade()
    grade.timeline.rippleDelete = true
    #expect(grade.timeline.split(at: 1, sourceDuration: 4) != nil)
    let removed = try #require(grade.timeline.segments(sourceDuration: 4).last)
    let deleted = grade.timeline.delete(segmentID: removed.id, sourceDuration: 4)
    #expect(deleted)
    #expect(abs(grade.timeline.duration(sourceDuration: 4) - 1) < 0.001)

    let byDefault = try await engine.estimateStyleControls(source: clip, grade: grade)
    let middle = try await engine.estimateStyleControls(source: clip, grade: grade, editedTime: 0.5)
    let end = try await engine.estimateStyleControls(source: clip, grade: grade, editedTime: 0.95)
    #expect(byDefault == middle)
    #expect(end.adjustments.exposure > middle.adjustments.exposure + 0.5,
            "middle \(middle.adjustments.exposure), end \(end.adjustments.exposure)")
}
