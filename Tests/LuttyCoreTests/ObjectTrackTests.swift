import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ObjectTrackTests {
    private static func makeMinimalTrack(
        trackID: UUID = UUID(),
        name: String = "Red Car",
        label: String = "Car",
        sourceTime: Double = 1.2,
        seed: ObjectSeedKind = .detectedBox,
        prompts: [SmartMaskPrompt] = [],
        stickyStrokes: [StyleBrushStroke] = [],
        box: ObjectBox = ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3),
        scope: MaskTrackScope = .segment
    ) -> ObjectTrackRef {
        ObjectTrackRef(
            trackID: trackID,
            name: name,
            label: label,
            keyframes: [
                ObjectKeyframe(
                    sourceTime: sourceTime,
                    seed: seed,
                    prompts: prompts,
                    stickyStrokes: stickyStrokes,
                    bounds: box
                )
            ],
            scope: scope
        )
    }

    // MARK: (a) Codable round-trip with objectTrack

    @Test func codableRoundTripWithObjectTrackAndDetectedObjectJSONShape() throws {
        let trackID = UUID()
        let stroke = StyleBrushStroke(
            points: [StyleMaskPoint(x: 0.25, y: 0.35), StyleMaskPoint(x: 0.45, y: 0.55)],
            radius: 0.04,
            hardness: 0.75,
            erases: false,
            feather: 0.2
        )
        let track = ObjectTrackRef(
            trackID: trackID,
            name: "Red Car",
            label: "Car",
            keyframes: [
                ObjectKeyframe(
                    sourceTime: 1.2,
                    seed: .detectedBox,
                    prompts: [
                        SmartMaskPrompt(kind: .box(x: 0.08, y: 0.42, width: 0.52, height: 0.38))
                    ],
                    bounds: ObjectBox(x: 0.08, y: 0.42, width: 0.52, height: 0.38)
                ),
                ObjectKeyframe(
                    sourceTime: 4.5,
                    seed: .stickyStroke,
                    prompts: [
                        SmartMaskPrompt(kind: .point(x: 0.35, y: 0.45, positive: true))
                    ],
                    stickyStrokes: [stroke],
                    box: CGRect(x: 0.15, y: 0.30, width: 0.45, height: 0.35)
                ),
                ObjectKeyframe(
                    sourceTime: 6.0,
                    seed: .correction,
                    bounds: ObjectBox(x: 0.20, y: 0.28, width: 0.40, height: 0.34)
                ),
            ],
            scope: .clip
        )

        let config = SmartMaskConfig(
            kind: .object,
            sourceTime: 1.2,
            refinement: SmartMaskRefinement(invert: true, feather: 0.15, expand: 0.04, fineEdges: true),
            trackedSegments: [UUID()],
            modelVersion: "2.1-apple",
            objectTrack: track
        )

        #expect(SmartMaskKind.object.rawValue == "object")
        #expect(SmartMaskKind.object.title == "Object")
        #expect(SmartMaskKind.object.featureID == "objects.matte")
        #expect(SmartMaskKind.object.isSupported == true)
        #expect(SmartMaskKind.object.isCameraAuxiliary == false)

        // SmartMaskConfig round-trip
        let configData = try JSONEncoder().encode(config)
        let decodedConfig = try JSONDecoder().decode(SmartMaskConfig.self, from: configData)
        #expect(decodedConfig == config)
        #expect(decodedConfig.objectTrack == track)

        // StyleLayerDecision round-trip
        var layer = StyleLayerDecision(name: "Teal & Amber · Car", styleKey: "warm", strength: 0.85)
        SmartMaskEditing.apply(config, to: &layer)
        try SmartMaskEditing.validate(layer)

        let layerData = try JSONEncoder().encode(layer)
        let decodedLayer = try JSONDecoder().decode(StyleLayerDecision.self, from: layerData)
        #expect(decodedLayer == layer)
        #expect(decodedLayer.maskChoice == .object)
        #expect(decodedLayer.maskInverted == true)

        // Portable form keeps objectTrack keyframes intact while stripping trackedSegments & top-level sourceTime.
        let portable = SmartMaskEditing.portable(layer)
        #expect(portable.smartMask?.trackedSegments.isEmpty == true)
        #expect(portable.smartMask?.sourceTime == nil)
        #expect(portable.smartMask?.objectTrack == track)
        #expect(portable.smartMask?.objectTrack?.keyframes.map(\.sourceTime) == [1.2, 4.5, 6.0])

        // DetectedObject Codable round-trip & CLI JSON box shape `{x, y, width, height}`
        let detected = DetectedObject(
            label: "Car",
            confidence: 0.91,
            box: CGRect(x: 0.08, y: 0.42, width: 0.52, height: 0.38),
            sourceTime: 1.2,
            instanceIndex: 1
        )
        #expect(detected.isValid)
        #expect(detected.box == CGRect(x: 0.08, y: 0.42, width: 0.52, height: 0.38))

        let detectedData = try JSONEncoder().encode(detected)
        let decodedDetected = try JSONDecoder().decode(DetectedObject.self, from: detectedData)
        #expect(decodedDetected == detected)

        let detectedJSON = try #require(JSONSerialization.jsonObject(with: detectedData) as? [String: Any])
        let boxJSON = try #require(detectedJSON["box"] as? [String: Any])
        #expect(Set(boxJSON.keys) == ["x", "y", "width", "height"])
        #expect(boxJSON["x"] as? Double == 0.08)
        #expect(boxJSON["y"] as? Double == 0.42)
        #expect(boxJSON["width"] as? Double == 0.52)
        #expect(boxJSON["height"] as? Double == 0.38)
    }

    // MARK: (b) Pre-plan JSON without objectTrack decodes nil + nil omits key

    @Test func prePlanJSONDecodesNilAndNilObjectTrackOmitsKey() throws {
        let prePlanJSON = Data("""
        {
          "kind": "person",
          "instances": [1, 2],
          "sourceTime": 0.5,
          "refinement": {
            "invert": false,
            "feather": 0.1,
            "expand": 0.0
          }
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(SmartMaskConfig.self, from: prePlanJSON)
        #expect(decoded.kind == .person)
        #expect(decoded.instances == [1, 2])
        #expect(decoded.objectTrack == nil)

        // Encoding a config with objectTrack == nil omits the "objectTrack" key entirely.
        let subject = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: false, feather: 0, expand: 0))
        let encoded = try JSONEncoder().encode(subject)
        let raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(raw["objectTrack"] == nil)
        #expect(!raw.keys.contains("objectTrack"))
    }

    // MARK: (c) Validation rules

    @Test func validateAcceptsMinimalValidObjectLayerAndRejectsInvalidConfigurations() throws {
        // Minimal valid object layer passes.
        let validTrack = Self.makeMinimalTrack()
        #expect(validTrack.isValid)
        var validLayer = StyleLayerDecision(name: "Car Look", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: validTrack), to: &validLayer)
        try SmartMaskEditing.validate(validLayer)

        // Object kind without objectTrack is rejected.
        var missingTrack = StyleLayerDecision(name: "Missing Track", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: nil), to: &missingTrack)
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(missingTrack)
        }

        // Non-object kind carrying objectTrack is rejected.
        for otherKind in [SmartMaskKind.subject, .person, .click, .depth] {
            var strayTrack = StyleLayerDecision(name: "Stray Track", styleKey: "warm")
            SmartMaskEditing.apply(SmartMaskConfig(kind: otherKind, objectTrack: validTrack), to: &strayTrack)
            #expect(throws: LuttyError.self) {
                try SmartMaskEditing.validate(strayTrack)
            }
        }

        // Bad box (out of bounds, zero width, negative origin, NaN) is rejected.
        let badBoxes: [ObjectBox] = [
            ObjectBox(x: -0.1, y: 0.2, width: 0.3, height: 0.3),
            ObjectBox(x: 0.8, y: 0.2, width: 0.3, height: 0.3),
            ObjectBox(x: 0.2, y: 0.2, width: 0.0, height: 0.3),
            ObjectBox(x: 0.2, y: 0.2, width: 0.3, height: -0.1),
            ObjectBox(x: .nan, y: 0.2, width: 0.3, height: 0.3),
        ]
        for badBox in badBoxes {
            var layer = StyleLayerDecision(name: "Bad Box", styleKey: "warm")
            let track = Self.makeMinimalTrack(box: badBox)
            #expect(!track.isValid)
            SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: track), to: &layer)
            #expect(throws: LuttyError.self) {
                try SmartMaskEditing.validate(layer)
            }
        }

        // > 14 prompt tokens in a keyframe is rejected (15 point prompts, or 8 box prompts = 16 tokens).
        let fifteenPoints = (0..<15).map { i in
            SmartMaskPrompt(kind: .point(x: Double(i + 1) / 20.0, y: 0.5, positive: true))
        }
        var tooManyPointTokens = StyleLayerDecision(name: "Too Many Points", styleKey: "warm")
        SmartMaskEditing.apply(
            SmartMaskConfig(kind: .object, objectTrack: Self.makeMinimalTrack(prompts: fifteenPoints)),
            to: &tooManyPointTokens
        )
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(tooManyPointTokens)
        }

        let eightBoxes = (0..<8).map { _ in
            SmartMaskPrompt(kind: .box(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        }
        var tooManyBoxTokens = StyleLayerDecision(name: "Too Many Boxes", styleKey: "warm")
        SmartMaskEditing.apply(
            SmartMaskConfig(kind: .object, objectTrack: Self.makeMinimalTrack(prompts: eightBoxes)),
            to: &tooManyBoxTokens
        )
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(tooManyBoxTokens)
        }

        // Unsorted keyframes are NOT silently reordered by init and are rejected by validation.
        let kfLate = ObjectKeyframe(sourceTime: 3.0, seed: .detectedBox, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.3))
        let kfEarly = ObjectKeyframe(sourceTime: 1.0, seed: .correction, bounds: ObjectBox(x: 0.2, y: 0.2, width: 0.3, height: 0.3))
        let unsortedTrack = ObjectTrackRef(name: "Car", label: "Car", keyframes: [kfLate, kfEarly])
        #expect(unsortedTrack.keyframes.map(\.sourceTime) == [3.0, 1.0])
        #expect(!unsortedTrack.isValid)
        var unsortedLayer = StyleLayerDecision(name: "Unsorted", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: unsortedTrack), to: &unsortedLayer)
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(unsortedLayer)
        }

        // Duplicate keyframes (exact and within 1e-6) are rejected.
        let kfDupA = ObjectKeyframe(sourceTime: 2.0, seed: .detectedBox, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.3))
        let kfDupB = ObjectKeyframe(sourceTime: 2.0 + 5e-7, seed: .correction, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.3))
        let duplicateTrack = ObjectTrackRef(name: "Car", label: "Car", keyframes: [kfDupA, kfDupB])
        #expect(!duplicateTrack.isValid)
        var duplicateLayer = StyleLayerDecision(name: "Duplicate", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: duplicateTrack), to: &duplicateLayer)
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(duplicateLayer)
        }

        // 0 keyframes and > 256 keyframes are rejected; 256 keyframes is accepted.
        let emptyKeyframes = ObjectTrackRef(name: "Car", label: "Car", keyframes: [])
        #expect(!emptyKeyframes.isValid)

        let maxKeyframes = (0..<ObjectTrackRef.maximumKeyframes).map { idx in
            ObjectKeyframe(
                sourceTime: Double(idx) * 0.1,
                seed: idx == 0 ? .detectedBox : .correction,
                bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
            )
        }
        let atLimitTrack = ObjectTrackRef(name: "Car", label: "Car", keyframes: maxKeyframes)
        #expect(atLimitTrack.isValid)

        let overLimitKeyframes = maxKeyframes + [
            ObjectKeyframe(
                sourceTime: Double(ObjectTrackRef.maximumKeyframes) * 0.1,
                seed: .correction,
                bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
            )
        ]
        let overLimitTrack = ObjectTrackRef(name: "Car", label: "Car", keyframes: overLimitKeyframes)
        #expect(!overLimitTrack.isValid)
        var overLimitLayer = StyleLayerDecision(name: "Over Limit", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: overLimitTrack), to: &overLimitLayer)
        #expect(throws: LuttyError.self) {
            try SmartMaskEditing.validate(overLimitLayer)
        }

        // Empty / whitespace-only / overly long name or label is rejected.
        for badText in ["", "   \n\t ", String(repeating: "a", count: 129)] {
            var badNameLayer = StyleLayerDecision(name: "Bad Name", styleKey: "warm")
            SmartMaskEditing.apply(
                SmartMaskConfig(kind: .object, objectTrack: Self.makeMinimalTrack(name: badText)),
                to: &badNameLayer
            )
            #expect(throws: LuttyError.self) {
                try SmartMaskEditing.validate(badNameLayer)
            }

            var badLabelLayer = StyleLayerDecision(name: "Bad Label", styleKey: "warm")
            SmartMaskEditing.apply(
                SmartMaskConfig(kind: .object, objectTrack: Self.makeMinimalTrack(label: badText)),
                to: &badLabelLayer
            )
            #expect(throws: LuttyError.self) {
                try SmartMaskEditing.validate(badLabelLayer)
            }
        }

        // Sticky stroke caps and bounds validation.
        let goodStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.05, hardness: 0.8)
        let tooManyStrokes = Array(repeating: goodStroke, count: ObjectKeyframe.maximumStickyStrokes + 1)
        #expect(!Self.makeMinimalTrack(seed: .stickyStroke, stickyStrokes: tooManyStrokes).isValid)

        let tooManyPoints = StyleBrushStroke(
            points: Array(repeating: StyleMaskPoint(x: 0.5, y: 0.5), count: ObjectKeyframe.maximumStickyStrokePoints + 1),
            radius: 0.05
        )
        #expect(!Self.makeMinimalTrack(seed: .stickyStroke, stickyStrokes: [tooManyPoints]).isValid)

        let outOfRangePointStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 1.2, y: 0.5)], radius: 0.05)
        #expect(!Self.makeMinimalTrack(seed: .stickyStroke, stickyStrokes: [outOfRangePointStroke]).isValid)

        let badRadiusStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: .nan)
        #expect(!Self.makeMinimalTrack(seed: .stickyStroke, stickyStrokes: [badRadiusStroke]).isValid)

        let badHardnessStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.05, hardness: .infinity)
        #expect(!Self.makeMinimalTrack(seed: .stickyStroke, stickyStrokes: [badHardnessStroke]).isValid)

        // DetectedObject validation checks.
        #expect(!DetectedObject(label: "", confidence: 0.8, box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)).isValid)
        #expect(!DetectedObject(label: "Car", confidence: 1.1, box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)).isValid)
        #expect(!DetectedObject(label: "Car", confidence: -0.1, box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)).isValid)
        #expect(!DetectedObject(label: "Car", confidence: 0.9, box: CGRect(x: 0.1, y: 0.1, width: 0.0, height: 0.2)).isValid)
    }

    // MARK: (d) ObjectDetectionMerge

    @Test func detectionMergeCollapsesOverlapsBySpecificityConfidenceAndArea() {
        // IoU sanity checks.
        let boxA = ObjectBox(x: 0.0, y: 0.0, width: 0.4, height: 0.4)
        let boxB = ObjectBox(x: 0.2, y: 0.0, width: 0.4, height: 0.4)
        let boxDisjoint = ObjectBox(x: 0.6, y: 0.6, width: 0.2, height: 0.2)
        #expect(abs(ObjectDetectionMerge.iou(boxA, boxA) - 1.0) < 1e-12)
        #expect(ObjectDetectionMerge.iou(boxA, boxDisjoint) == 0.0)
        // Intersection = 0.2 * 0.4 = 0.08; Union = 0.16 + 0.16 - 0.08 = 0.24 => IoU = 1/3.
        #expect(abs(ObjectDetectionMerge.iou(boxA, boxB) - (1.0 / 3.0)) < 1e-12)

        // Overlapping Person vs Object (even when Object has higher confidence) keeps Person.
        let person = DetectedObject(
            label: "Person 1",
            confidence: 0.82,
            bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.6)
        )
        let overlappingGeneric = DetectedObject(
            label: "Object 1",
            confidence: 0.98,
            bounds: ObjectBox(x: 0.11, y: 0.1, width: 0.3, height: 0.6)
        )
        let mergedForward = ObjectDetectionMerge.merge([overlappingGeneric, person])
        let mergedReverse = ObjectDetectionMerge.merge([person, overlappingGeneric])
        #expect(mergedForward == [person])
        #expect(mergedReverse == [person])

        // Specificity hierarchy: Face > Animal (Dog) > Object.
        let face = DetectedObject(label: "Face 1", confidence: 0.75, bounds: ObjectBox(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        let dog = DetectedObject(label: "Dog", confidence: 0.95, bounds: ObjectBox(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        let generic = DetectedObject(label: "Object 2", confidence: 0.99, bounds: ObjectBox(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        #expect(ObjectDetectionMerge.merge([generic, dog, face]) == [face])
        #expect(ObjectDetectionMerge.merge([generic, dog]) == [dog])

        // Disjoint boxes remain and are sorted by area descending; invalid entries are dropped.
        let small = DetectedObject(label: "Cup", confidence: 0.9, bounds: ObjectBox(x: 0.05, y: 0.05, width: 0.1, height: 0.1))
        let large = DetectedObject(label: "Car", confidence: 0.85, bounds: ObjectBox(x: 0.4, y: 0.4, width: 0.5, height: 0.4))
        let medium = DetectedObject(label: "Cat", confidence: 0.88, bounds: ObjectBox(x: 0.05, y: 0.5, width: 0.2, height: 0.3))
        let invalid = DetectedObject(label: "", confidence: 0.99, bounds: ObjectBox(x: 0.0, y: 0.0, width: 1.0, height: 1.0))
        let disjointMerged = ObjectDetectionMerge.merge([small, invalid, medium, large])
        #expect(disjointMerged == [large, medium, small])

        // Equal specificity: higher confidence wins.
        let lowConf = DetectedObject(label: "Object 1", confidence: 0.70, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.4, height: 0.4))
        let highConf = DetectedObject(label: "Object 2", confidence: 0.92, bounds: ObjectBox(x: 0.11, y: 0.11, width: 0.38, height: 0.38))
        #expect(ObjectDetectionMerge.merge([lowConf, highConf]) == [highConf])
        #expect(ObjectDetectionMerge.merge([highConf, lowConf]) == [highConf])

        // Equal specificity and equal confidence: larger area wins.
        let smallerArea = DetectedObject(label: "Car A", confidence: 0.90, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.35, height: 0.35))
        let largerArea = DetectedObject(label: "Car B", confidence: 0.90, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.40, height: 0.40))
        #expect(ObjectDetectionMerge.merge([smallerArea, largerArea]) == [largerArea])
        #expect(ObjectDetectionMerge.merge([largerArea, smallerArea]) == [largerArea])
    }

    // MARK: (e) SmartMaskConfig.Identity

    @Test func identityDistinguishesObjectTracksAndLeavesSubjectIdentityUnaffected() {
        let trackID = UUID()
        let baseTrack = Self.makeMinimalTrack(
            trackID: trackID,
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        )
        let identicalTrackRenamed = Self.makeMinimalTrack(
            trackID: trackID,
            name: "Red Car Renamed",
            label: "Vehicle",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3),
            scope: .clip
        )
        let movedBoxTrack = Self.makeMinimalTrack(
            trackID: trackID,
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.2, y: 0.2, width: 0.4, height: 0.3)
        )
        let differentIDTrack = Self.makeMinimalTrack(
            trackID: UUID(),
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        )

        let configBase = SmartMaskConfig(kind: .object, objectTrack: baseTrack)
        let configSameRefined = SmartMaskConfig(
            kind: .object,
            refinement: SmartMaskRefinement(invert: true, feather: 0.3, expand: -0.1, fineEdges: true),
            objectTrack: identicalTrackRenamed
        )
        let configMoved = SmartMaskConfig(kind: .object, objectTrack: movedBoxTrack)
        let configOtherID = SmartMaskConfig(kind: .object, objectTrack: differentIDTrack)

        #expect(configBase.identity == configSameRefined.identity)
        #expect(configBase.identity != configMoved.identity)
        #expect(configBase.identity != configOtherID.identity)

        // Sticky stroke bounds changes also produce distinct identities.
        let stickyA = Self.makeMinimalTrack(
            trackID: trackID,
            seed: .stickyStroke,
            stickyStrokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.2, y: 0.2)], radius: 0.05)]
        )
        let stickyB = Self.makeMinimalTrack(
            trackID: trackID,
            seed: .stickyStroke,
            stickyStrokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.6, y: 0.6)], radius: 0.05)]
        )
        #expect(SmartMaskConfig(kind: .object, objectTrack: stickyA).identity !=
                SmartMaskConfig(kind: .object, objectTrack: stickyB).identity)

        // Existing non-object subject identity is unaffected.
        let subject = SmartMaskConfig(kind: .subject)
        #expect(subject.identity.objectTrack == nil)
        #expect(subject.identity == SmartMaskConfig.Identity(kind: .subject))
    }

    // MARK: (f) maskChoice, setChoice, and runtime ObjectTrackState

    @Test func maskChoiceSetChoiceAndRuntimeTrackStates() {
        #expect(StyleMaskChoice.allCases == [.whole, .subject, .person, .click, .object, .depth, .brush])
        #expect(StyleMaskChoice.object.title == "Object")

        let track = Self.makeMinimalTrack()
        var layer = StyleLayerDecision(name: "Car Layer", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: track), to: &layer)
        #expect(layer.maskChoice == .object)

        // setChoice(.object) is a no-op like other smart choices; switching to .brush preserves invert and clears smartMask.
        let beforeChoice = layer
        SmartMaskEditing.setChoice(.object, on: &layer)
        #expect(layer == beforeChoice)

        SmartMaskEditing.setInverted(true, on: &layer)
        #expect(layer.maskInverted == true)
        SmartMaskEditing.setChoice(.brush, on: &layer)
        #expect(layer.mask == .inverseBrush)
        #expect(layer.smartMask == nil)
        #expect(layer.maskChoice == .brush)

        SmartMaskEditing.apply(SmartMaskConfig(kind: .object, objectTrack: track), to: &layer)
        SmartMaskEditing.setChoice(.whole, on: &layer)
        #expect(layer.mask == .whole)
        #expect(layer.smartMask == nil)
        #expect(layer.maskChoice == .whole)

        // Runtime ObjectTrackState cases and equality.
        let states: [ObjectTrackState] = [.unbound, .seeded, .tracking(progress: 0.5), .tracked, .lost, .stale]
        #expect(states[2] == .tracking(progress: 0.5))
        #expect(states[2] != .tracking(progress: 0.75))
        #expect(states[0] != states[1])
        #expect(states[3] != states[4])
        #expect(states[4] != states[5])
    }
}
