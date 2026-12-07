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

    // MARK: (g) ObjectDetectionEngine boundingBox & Vision coordinate conversion

    @Test func boundingBoxOfGray8ComputesExactBoxHandlesZeroAndRespectsThreshold() throws {
        let width = 100
        let height = 50

        // All-zero buffer returns nil.
        let zeros = [UInt8](repeating: 0, count: width * height)
        #expect(ObjectDetectionEngine.boundingBox(ofGray8: zeros, width: width, height: height) == nil)
        #expect(ObjectDetectionEngine.boundingBox(ofGray8: zeros, width: width, height: height, threshold: 0) == nil)
        #expect(ObjectDetectionEngine.boundingBox(ofGray8: zeros, width: 0, height: height) == nil)
        #expect(ObjectDetectionEngine.boundingBox(ofGray8: [255], width: width, height: height) == nil)

        // Exact tight box for a synthetic rectangle x: 10..<40, y: 5..<25.
        var rectPixels = [UInt8](repeating: 0, count: width * height)
        for y in 5..<25 {
            for x in 10..<40 {
                rectPixels[y * width + x] = 200
            }
        }
        let exact = try #require(ObjectDetectionEngine.boundingBox(ofGray8: rectPixels, width: width, height: height, threshold: 1))
        #expect(abs(exact.x - 0.1) < 1e-12)
        #expect(abs(exact.y - 0.1) < 1e-12)
        #expect(abs(exact.width - 0.3) < 1e-12)
        #expect(abs(exact.height - 0.4) < 1e-12)
        #expect(exact.isValid)

        // Threshold respected: dim outer background (50) vs bright inner rectangle (200) at x: 20..<60, y: 10..<30.
        var layered = [UInt8](repeating: 50, count: width * height)
        for y in 10..<30 {
            for x in 20..<60 {
                layered[y * width + x] = 200
            }
        }
        let lowThreshold = try #require(ObjectDetectionEngine.boundingBox(ofGray8: layered, width: width, height: height, threshold: 50))
        #expect(abs(lowThreshold.x - 0.0) < 1e-12)
        #expect(abs(lowThreshold.y - 0.0) < 1e-12)
        #expect(abs(lowThreshold.width - 1.0) < 1e-12)
        #expect(abs(lowThreshold.height - 1.0) < 1e-12)

        let highThreshold = try #require(ObjectDetectionEngine.boundingBox(ofGray8: layered, width: width, height: height, threshold: 128))
        #expect(abs(highThreshold.x - 0.2) < 1e-12)
        #expect(abs(highThreshold.y - 0.2) < 1e-12)
        #expect(abs(highThreshold.width - 0.4) < 1e-12)
        #expect(abs(highThreshold.height - 0.4) < 1e-12)

        #expect(ObjectDetectionEngine.boundingBox(ofGray8: layered, width: width, height: height, threshold: 201) == nil)

        // Vision bottom-left -> top-left coordinate conversion (y' = 1 - y - height).
        let converted = try #require(ObjectDetectionEngine.topLeftBox(
            fromVisionBoundingBox: CGRect(x: 0.1, y: 0.75, width: 0.2, height: 0.2)
        ))
        #expect(abs(converted.x - 0.1) < 1e-12)
        #expect(abs(converted.y - 0.05) < 1e-12)
        #expect(abs(converted.width - 0.2) < 1e-12)
        #expect(abs(converted.height - 0.2) < 1e-12)
    }

    // MARK: (h) ObjectDetectionEngine detect() and segment() on synthetic 64x36 CGImage

    @Test func detectAndSegmentOnSyntheticImageReturnValidBoundedResults() async throws {
        let image = try Self.makeSyntheticImage(width: 64, height: 36)
        let engine = ObjectDetectionEngine()

        // Vision behaviour on synthetic images is environment-dependent: assert only no throw, validity, and cap.
        let detections = try await engine.detect(in: image, at: 0.5)
        #expect(detections.count <= ObjectDetectionEngine.maximumDetections)
        #expect(detections.allSatisfy { $0.isValid })

        let probeObject = DetectedObject(
            label: "Object 1",
            confidence: ObjectDetectionEngine.foregroundInstanceConfidenceHint,
            bounds: ObjectBox(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
            sourceTime: 0.5,
            instanceIndex: nil
        )
        let segmented = try await engine.segment(object: probeObject, in: image)
        #expect(segmented.image.width == 64)
        #expect(segmented.image.height == 36)
    }

    // MARK: (i) SmartMaskResolver .object guards, cache digests, and single-frame resolution

    @Test func resolverObjectMaskGuardsCacheDigestAndSingleFrameResolution() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-object-resolver-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try Self.makeSyntheticImage(width: 64, height: 36)
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(image).write(to: fileURL)

        let stubBackend = StubObjectSAM2Backend(modelID: "stub.sam2.1", shouldThrow: false)
        let resolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: stubBackend),
            cache: nil
        )

        // 1. Missing objectTrack throws LuttyError in matteStatus, returns nil from cachedMatte, and is skipped by resolve.
        let missingTrackConfig = SmartMaskConfig(kind: .object, objectTrack: nil)
        do {
            _ = try await resolver.matteStatus(for: missingTrackConfig, source: fileURL, grade: Grade())
            Issue.record("Expected matteStatus to throw LuttyError when kind == .object and objectTrack == nil.")
        } catch is LuttyError {
            // Expected.
        }
        let cachedMissing = await resolver.cachedMatte(for: missingTrackConfig, source: fileURL, grade: Grade())
        #expect(cachedMissing == nil)

        var missingGrade = Grade()
        var missingLayer = StyleLayerDecision(name: "Unbound Object", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(missingTrackConfig, to: &missingLayer)
        missingGrade.styleLayers = [missingLayer]
        let resolvedMissing = try await resolver.resolve(missingGrade, source: fileURL)
        #expect(resolvedMissing.smartMattes.isEmpty)

        // 2. Cache key digests distinguish object configs differing only by keyframe box,
        // while keeping identical digests across name/refinement changes.
        let sharedTrackID = UUID()
        let trackA = Self.makeMinimalTrack(
            trackID: sharedTrackID,
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        )
        let trackMovedBox = Self.makeMinimalTrack(
            trackID: sharedTrackID,
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.25, y: 0.2, width: 0.4, height: 0.3)
        )
        let trackRenamed = Self.makeMinimalTrack(
            trackID: sharedTrackID,
            name: "Red Car",
            label: "Vehicle",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        )

        let configA = SmartMaskConfig(kind: .object, objectTrack: trackA)
        let configMoved = SmartMaskConfig(kind: .object, objectTrack: trackMovedBox)
        let configRenamed = SmartMaskConfig(
            kind: .object,
            refinement: SmartMaskRefinement(invert: true, feather: 0.2, expand: 0.05),
            objectTrack: trackRenamed
        )

        let (digestA, digestMoved, digestRenamed, digestSubject) = try await SmartMaskResolver.$override.withValue(resolver) {
            let a = try await SmartMaskResolver.cacheKeyDigest(for: configA, source: fileURL, grade: Grade())
            let moved = try await SmartMaskResolver.cacheKeyDigest(for: configMoved, source: fileURL, grade: Grade())
            let renamed = try await SmartMaskResolver.cacheKeyDigest(for: configRenamed, source: fileURL, grade: Grade())
            let subject = try await SmartMaskResolver.cacheKeyDigest(for: SmartMaskConfig(kind: .subject), source: fileURL, grade: Grade())
            return (a, moved, renamed, subject)
        }
        #expect(digestA != digestMoved)
        #expect(digestA == digestRenamed)
        #expect(digestA != digestSubject)

        // 3. Keyframe selection and prompt derivation helpers.
        let multiKeyframeTrack = ObjectTrackRef(
            name: "Car",
            label: "Car",
            keyframes: [
                ObjectKeyframe(sourceTime: 1.0, seed: .detectedBox, bounds: ObjectBox(x: 0.1, y: 0.1, width: 0.3, height: 0.3)),
                ObjectKeyframe(sourceTime: 4.0, seed: .correction, bounds: ObjectBox(x: 0.4, y: 0.2, width: 0.3, height: 0.3)),
            ]
        )
        #expect(SmartMaskResolver.selectKeyframe(from: multiKeyframeTrack, forSourceTime: 3.8, isVideo: true)?.sourceTime == 4.0)
        #expect(SmartMaskResolver.selectKeyframe(from: multiKeyframeTrack, forSourceTime: 3.8, isVideo: false)?.sourceTime == 1.0)

        let derivedPrompts = SmartMaskResolver.objectPrompts(for: trackA.keyframes[0])
        #expect(derivedPrompts.count == 2)
        #expect(derivedPrompts.reduce(0) { $0 + $1.tokenCount } == 3)
        #expect(derivedPrompts.reduce(0) { $0 + $1.tokenCount } <= SmartMaskPrompt.maximumTokens)

        // 4. Single-frame resolution through SAM stub, memory cache hit, and Grade.resolve attachment.
        let first = try await resolver.matteStatus(for: configA, source: fileURL, grade: Grade())
        #expect(first.cacheHit == false)
        #expect(!first.matte.isEmpty)
        #expect(first.matte.modelID == "stub.sam2.1")
        #expect(first.matte.key == digestA)
        let afterFirst = await stubBackend.stats()
        #expect(afterFirst.encodes == 1)
        #expect(afterFirst.decodes == 1)
        #expect(afterFirst.lastTokens.count == 3) // box (2 tokens) + centre point (1 token)

        let second = try await resolver.matteStatus(for: configA, source: fileURL, grade: Grade())
        #expect(second.cacheHit == true)
        #expect(second.matte.key == first.matte.key)
        let afterSecond = await stubBackend.stats()
        #expect(afterSecond.decodes == 1)

        var objectGrade = Grade()
        var objectLayer = StyleLayerDecision(name: "Car Look", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(configA, to: &objectLayer)
        objectGrade.styleLayers = [objectLayer]
        let resolvedObjectGrade = try await resolver.resolve(objectGrade, source: fileURL)
        #expect(resolvedObjectGrade.smartMattes.matte(for: configA)?.key == digestA)

        // 5. SAM failure falls back cleanly to ObjectDetectionEngine without crashing.
        let failingResolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: StubObjectSAM2Backend(modelID: "stub.sam2.1", shouldThrow: true)),
            cache: nil
        )
        let fallback = try await failingResolver.matteStatus(for: configA, source: fileURL, grade: Grade())
        #expect(fallback.cacheHit == false)
        #expect(fallback.matte.modelID == ObjectDetectionEngine.fallbackModelID)
        #expect(fallback.matte.image.width == 64)
        #expect(fallback.matte.image.height == 36)
    }

    // MARK: (j) SmartMaskResolver.detectObjects on a tiny generated still file

    @Test func resolverDetectObjectsReturnsValidResultsWithMonotoneConfidenceFilter() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-object-detect-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try Self.makeSyntheticImage(width: 64, height: 36)
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(image).write(to: fileURL)

        let resolver = SmartMaskResolver(cache: nil, objectDetectionEngine: ObjectDetectionEngine())
        let all = try await resolver.detectObjects(source: fileURL, grade: Grade(), sourceTime: nil, minConfidence: 0)
        let mid = try await resolver.detectObjects(source: fileURL, grade: Grade(), sourceTime: nil, minConfidence: 0.5)
        let high = try await resolver.detectObjects(source: fileURL, grade: Grade(), sourceTime: nil, minConfidence: 0.99)
        let aboveOne = try await resolver.detectObjects(source: fileURL, grade: Grade(), sourceTime: nil, minConfidence: 1.01)

        #expect(all.count <= ObjectDetectionEngine.maximumDetections)
        #expect(all.allSatisfy { $0.isValid })
        #expect(all.allSatisfy { $0.sourceTime == nil })
        #expect(mid.allSatisfy { $0.isValid && $0.confidence >= 0.5 })
        #expect(high.allSatisfy { $0.isValid && $0.confidence >= 0.99 })
        #expect(aboveOne.isEmpty)
        #expect(all.count >= mid.count)
        #expect(mid.count >= high.count)
        #expect(high.count >= aboveOne.count)
    }

    // MARK: (k) ObjectDetectionEngine.stickyPrompts pure derivation

    @Test func stickyPromptsDerivationBoxGrowthSamplingCapsAndEdgeCases() throws {
        // 1. Horizontal 3-point stroke: x in [0.3, 0.7] (w = 0.4), y = 0.5 (zero height).
        //    Grown 25% each side on X -> [0.2, 0.8] (w = 0.6); minimum 0.02 height on Y -> [0.49, 0.51].
        let horizontalStroke = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.3, y: 0.5),
                StyleMaskPoint(x: 0.5, y: 0.5),
                StyleMaskPoint(x: 0.7, y: 0.5),
            ],
            radius: 0.04
        )
        let horizontal = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: [horizontalStroke], eraseStrokes: [])
        )
        #expect(horizontal.box.isValid)
        #expect(abs(horizontal.box.x - 0.2) < 1e-12)
        #expect(abs(horizontal.box.width - 0.6) < 1e-12)
        #expect(abs(horizontal.box.y - 0.49) < 1e-12)
        #expect(abs(horizontal.box.height - 0.02) < 1e-12)

        #expect(horizontal.prompts.allSatisfy { $0.isValid })
        #expect(horizontal.prompts.reduce(0) { $0 + $1.tokenCount } <= SmartMaskPrompt.maximumTokens)
        if case let .box(bx, by, bw, bh) = horizontal.prompts.first?.kind {
            #expect(abs(bx - horizontal.box.x) < 1e-12)
            #expect(abs(by - horizontal.box.y) < 1e-12)
            #expect(abs(bw - horizontal.box.width) < 1e-12)
            #expect(abs(bh - horizontal.box.height) < 1e-12)
        } else {
            Issue.record("Expected first sticky prompt to be a .box prompt.")
        }

        let horizontalPositives: [(x: Double, y: Double)] = horizontal.prompts.compactMap { prompt in
            if case let .point(x, y, positive) = prompt.kind, positive { return (x, y) }
            return nil
        }
        let horizontalNegatives: [(x: Double, y: Double)] = horizontal.prompts.compactMap { prompt in
            if case let .point(x, y, positive) = prompt.kind, !positive { return (x, y) }
            return nil
        }
        #expect(!horizontalPositives.isEmpty && horizontalPositives.count <= 8)
        #expect(horizontalPositives.allSatisfy { $0.x >= 0.3 - 1e-12 && $0.x <= 0.7 + 1e-12 && abs($0.y - 0.5) < 1e-12 })
        // First and last endpoints are included.
        #expect(horizontalPositives.contains { abs($0.x - 0.3) < 1e-12 && abs($0.y - 0.5) < 1e-12 })
        #expect(horizontalPositives.contains { abs($0.x - 0.7) < 1e-12 && abs($0.y - 0.5) < 1e-12 })
        // Dedupe invariant: no two positive points closer than 0.01.
        for i in 0..<horizontalPositives.count {
            for j in (i + 1)..<horizontalPositives.count {
                let d = hypot(
                    horizontalPositives[i].x - horizontalPositives[j].x,
                    horizontalPositives[i].y - horizontalPositives[j].y
                )
                #expect(d >= 0.01 - 1e-12)
            }
        }
        // Without erase strokes, all 4 ring negatives lie strictly outside the grown box.
        #expect(horizontalNegatives.count == 4)
        #expect(horizontalNegatives.allSatisfy { pt in
            pt.x < horizontal.box.minX || pt.x > horizontal.box.maxX ||
                pt.y < horizontal.box.minY || pt.y > horizontal.box.maxY
        })

        // 2. 2D 3-point stroke: both width and height grow by exact 25% on each side.
        //    x in [0.2, 0.6] (w = 0.4) -> [0.1, 0.7] (w = 0.6); y in [0.3, 0.5] (h = 0.2) -> [0.25, 0.55] (h = 0.3).
        let twoDStroke = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.2, y: 0.3),
                StyleMaskPoint(x: 0.4, y: 0.5),
                StyleMaskPoint(x: 0.6, y: 0.3),
            ],
            radius: 0.04
        )
        let twoD = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: [twoDStroke], eraseStrokes: [])
        )
        #expect(abs(twoD.box.x - 0.1) < 1e-12)
        #expect(abs(twoD.box.y - 0.25) < 1e-12)
        #expect(abs(twoD.box.width - 0.6) < 1e-12)
        #expect(abs(twoD.box.height - 0.3) < 1e-12)

        // 3. Erase stroke contributes negative points first, ahead of ring points.
        let eraseStroke = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.12, y: 0.15),
                StyleMaskPoint(x: 0.22, y: 0.15),
                StyleMaskPoint(x: 0.32, y: 0.15),
            ],
            radius: 0.03,
            erases: true
        )
        let withErase = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: [horizontalStroke], eraseStrokes: [eraseStroke])
        )
        let eraseNegatives: [(x: Double, y: Double)] = withErase.prompts.compactMap { prompt in
            if case let .point(x, y, positive) = prompt.kind, !positive { return (x, y) }
            return nil
        }
        #expect(eraseNegatives.count == 4)
        #expect(eraseNegatives.allSatisfy { $0.x >= 0.12 - 1e-12 && $0.x <= 0.32 + 1e-12 && abs($0.y - 0.15) < 1e-12 })

        // 4. Many-stroke input stays hard-capped at <= 14 tokens with every prompt valid.
        let manyPositives = (0..<10).map { s in
            StyleBrushStroke(
                points: (0..<12).map { p in
                    StyleMaskPoint(
                        x: 0.15 + Double(p) * 0.05,
                        y: 0.15 + Double(s) * 0.06
                    )
                },
                radius: 0.03
            )
        }
        let manyErases = (0..<6).map { s in
            StyleBrushStroke(
                points: (0..<10).map { p in
                    StyleMaskPoint(
                        x: 0.8 + Double(p) * 0.015,
                        y: 0.1 + Double(s) * 0.12
                    )
                },
                radius: 0.03,
                erases: true
            )
        }
        let manyResult = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: manyPositives, eraseStrokes: manyErases)
        )
        let manyPosCount = manyResult.prompts.filter {
            if case .point(_, _, true) = $0.kind { return true }
            return false
        }.count
        let manyNegCount = manyResult.prompts.filter {
            if case .point(_, _, false) = $0.kind { return true }
            return false
        }.count
        #expect(manyPosCount <= 8)
        #expect(manyNegCount <= 4)
        #expect(manyResult.prompts.reduce(0) { $0 + $1.tokenCount } <= SmartMaskPrompt.maximumTokens)
        #expect(manyResult.prompts.allSatisfy { $0.isValid })

        // 5. Single-point strokes (interior and frame corner) produce a valid minimum 0.02 box containing the point.
        for pt in [StyleMaskPoint(x: 0.5, y: 0.5), StyleMaskPoint(x: 0.0, y: 0.0), StyleMaskPoint(x: 1.0, y: 1.0)] {
            let single = try #require(
                ObjectDetectionEngine.stickyPrompts(
                    strokes: [StyleBrushStroke(points: [pt], radius: 0.04)],
                    eraseStrokes: []
                )
            )
            #expect(single.box.isValid)
            #expect(single.box.width >= 0.02 - 1e-12)
            #expect(single.box.height >= 0.02 - 1e-12)
            #expect(pt.x >= single.box.minX - 1e-12 && pt.x <= single.box.maxX + 1e-12)
            #expect(pt.y >= single.box.minY - 1e-12 && pt.y <= single.box.maxY + 1e-12)
            #expect(single.prompts.allSatisfy { $0.isValid })
            #expect(single.prompts.reduce(0) { $0 + $1.tokenCount } <= SmartMaskPrompt.maximumTokens)
        }

        // 6. Empty strokes and strokes with no finite points return nil.
        #expect(ObjectDetectionEngine.stickyPrompts(strokes: [], eraseStrokes: [])?.prompts == nil)
        #expect(ObjectDetectionEngine.stickyPrompts(
            strokes: [StyleBrushStroke(points: [], radius: 0.04)],
            eraseStrokes: []
        )?.prompts == nil)
        #expect(ObjectDetectionEngine.stickyPrompts(
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: .nan, y: 0.5), StyleMaskPoint(x: 0.5, y: .infinity)], radius: 0.04)],
            eraseStrokes: []
        )?.prompts == nil)

        // 7. Mixed NaN + finite points: NaN points are ignored, finite points derive valid prompts/box.
        let mixedNaNStroke = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: .nan, y: 0.5),
                StyleMaskPoint(x: 0.3, y: 0.4),
                StyleMaskPoint(x: 0.5, y: .infinity),
                StyleMaskPoint(x: 0.7, y: 0.6),
            ],
            radius: 0.04
        )
        let mixedResult = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: [mixedNaNStroke], eraseStrokes: [])
        )
        #expect(mixedResult.box.isValid)
        #expect(abs(mixedResult.box.x - 0.2) < 1e-12)
        #expect(abs(mixedResult.box.width - 0.6) < 1e-12)
        #expect(abs(mixedResult.box.y - 0.35) < 1e-12)
        #expect(abs(mixedResult.box.height - 0.3) < 1e-12)
        #expect(mixedResult.prompts.allSatisfy { $0.isValid })
    }

    // MARK: (l) segmentSticky on synthetic 64x36 image & resolver sticky-stroke branch

    @Test func segmentStickyOnSyntheticImageAndResolverStickyPath() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-sticky-resolver-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try Self.makeSyntheticImage(width: 64, height: 36)
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(image).write(to: fileURL)

        let posStroke = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.3, y: 0.4),
                StyleMaskPoint(x: 0.5, y: 0.5),
                StyleMaskPoint(x: 0.7, y: 0.6),
            ],
            radius: 0.04
        )
        let eraseStroke = StyleBrushStroke(
            points: [StyleMaskPoint(x: 0.1, y: 0.1)],
            radius: 0.03,
            erases: true
        )

        // Direct Vision-only segmentSticky on synthetic 64x36 image returns valid/empty without throwing.
        let engine = ObjectDetectionEngine()
        let stickyMatte = try await engine.segmentSticky(
            strokes: [posStroke],
            eraseStrokes: [eraseStroke],
            in: image
        )
        #expect(stickyMatte.image.width == 64)
        #expect(stickyMatte.image.height == 36)

        let emptyStickyMatte = try await engine.segmentSticky(strokes: [], eraseStrokes: [], in: image)
        #expect(emptyStickyMatte.isEmpty)
        #expect(emptyStickyMatte.image.width == 64)
        #expect(emptyStickyMatte.image.height == 36)

        // Resolver uses derived stickyPrompts (ignoring decoy keyframe.prompts) for .stickyStroke keyframes.
        let decoyPrompt = SmartMaskPrompt(kind: .point(x: 0.05, y: 0.05, positive: true))
        let stickyTrack = Self.makeMinimalTrack(
            name: "Sticky Object",
            label: "Object 1",
            seed: .stickyStroke,
            prompts: [decoyPrompt],
            stickyStrokes: [posStroke, eraseStroke],
            box: ObjectBox(x: 0.2, y: 0.35, width: 0.6, height: 0.3)
        )
        let stickyConfig = SmartMaskConfig(kind: .object, objectTrack: stickyTrack)
        let derivedForResolver = SmartMaskResolver.objectPrompts(for: stickyTrack.keyframes[0])
        let expectedSticky = try #require(
            ObjectDetectionEngine.stickyPrompts(strokes: [posStroke], eraseStrokes: [eraseStroke])
        )
        #expect(derivedForResolver.map { $0.canonical } == expectedSticky.prompts.map { $0.canonical })

        let stubBackend = StubObjectSAM2Backend(modelID: "stub.sam2.1", shouldThrow: false)
        let resolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: stubBackend),
            cache: nil
        )
        let resolved = try await resolver.matteStatus(for: stickyConfig, source: fileURL, grade: Grade())
        #expect(resolved.matte.modelID == "stub.sam2.1")
        let stats = await stubBackend.stats()
        #expect(stats.decodes == 1)
        #expect(stats.lastTokens.count == expectedSticky.prompts.reduce(0) { $0 + $1.tokenCount })
        #expect(stats.lastTokens.first?.label == Float(2.0)) // derived box top-left, not decoy point

        // SAM failure on a sticky keyframe falls back cleanly to segmentSticky.
        let failingResolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: StubObjectSAM2Backend(modelID: "stub.sam2.1", shouldThrow: true)),
            cache: nil
        )
        let fallback = try await failingResolver.matteStatus(for: stickyConfig, source: fileURL, grade: Grade())
        #expect(fallback.matte.modelID == ObjectDetectionEngine.fallbackModelID)
        #expect(fallback.matte.image.width == 64)
        #expect(fallback.matte.image.height == 36)
    }

    // MARK: (m) Canonical & cache digest distinguish sticky keyframes with same bounds but different interior points

    @Test func canonicalAndCacheDigestDistinguishStickyKeyframesWithSameBoundsAndDifferentInteriorPoints() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-sticky-canonical-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try Self.makeSyntheticImage(width: 64, height: 36)
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(image).write(to: fileURL)

        let sharedTrackID = UUID()
        let sharedBounds = ObjectBox(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        let strokeA = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.2, y: 0.2),
                StyleMaskPoint(x: 0.3, y: 0.45),
                StyleMaskPoint(x: 0.6, y: 0.6),
            ],
            radius: 0.04
        )
        let strokeB = StyleBrushStroke(
            points: [
                StyleMaskPoint(x: 0.2, y: 0.2),
                StyleMaskPoint(x: 0.5, y: 0.25),
                StyleMaskPoint(x: 0.6, y: 0.6),
            ],
            radius: 0.04
        )
        let trackA = Self.makeMinimalTrack(
            trackID: sharedTrackID,
            seed: .stickyStroke,
            stickyStrokes: [strokeA],
            box: sharedBounds
        )
        let trackB = Self.makeMinimalTrack(
            trackID: sharedTrackID,
            seed: .stickyStroke,
            stickyStrokes: [strokeB],
            box: sharedBounds
        )

        let canonA = trackA.keyframes[0].canonical
        let canonB = trackB.keyframes[0].canonical
        #expect(canonA.stickyStrokeCount == canonB.stickyStrokeCount)
        #expect(canonA.stickyStrokeBounds == canonB.stickyStrokeBounds)
        #expect(canonA != canonB)

        let configA = SmartMaskConfig(kind: .object, objectTrack: trackA)
        let configB = SmartMaskConfig(kind: .object, objectTrack: trackB)
        #expect(configA.identity != configB.identity)

        let resolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: StubObjectSAM2Backend(modelID: "stub.sam2.1")),
            cache: nil
        )
        let (digestA, digestB) = try await SmartMaskResolver.$override.withValue(resolver) {
            let a = try await SmartMaskResolver.cacheKeyDigest(for: configA, source: fileURL, grade: Grade())
            let b = try await SmartMaskResolver.cacheKeyDigest(for: configB, source: fileURL, grade: Grade())
            return (a, b)
        }
        #expect(digestA != digestB)

        // Codable JSON of ObjectKeyframe remains unchanged (Canonical is not persisted).
        let encoded = try JSONEncoder().encode(trackA.keyframes[0])
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(!json.keys.contains("stickyStrokeSignature"))
        let decoded = try JSONDecoder().decode(ObjectKeyframe.self, from: encoded)
        #expect(decoded == trackA.keyframes[0])
    }

    // MARK: - Synthetic Test Fixtures

    private static func makeSyntheticImage(width: Int = 64, height: Int = 36) throws -> CGImage {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                let inRect = x >= 16 && x < 48 && y >= 8 && y < 28
                rgba[offset] = inRect ? 220 : UInt8((x * 255) / max(1, width - 1))
                rgba[offset + 1] = inRect ? 90 : UInt8((y * 255) / max(1, height - 1))
                rgba[offset + 2] = inRect ? 60 : 128
                rgba[offset + 3] = 255
            }
        }
        let cgImage = rgba.withUnsafeMutableBytes { ptr -> CGImage? in
            guard let context = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
        return try #require(cgImage)
    }
}

private actor StubObjectSAM2Backend: SAM2InferenceBackend {
    nonisolated let modelID: String
    private let shouldThrow: Bool
    private var encodeCount = 0
    private var decodeCount = 0
    private var lastTokens: [SAM2PromptToken] = []

    init(modelID: String = "stub.sam2.1", shouldThrow: Bool = false) {
        self.modelID = modelID
        self.shouldThrow = shouldThrow
    }

    func currentModelVersion() async -> String {
        "stub-v1"
    }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        if shouldThrow {
            throw LuttyError.message("Stub SAM 2.1 model unavailable.")
        }
        encodeCount += 1
        return SAM2EncodedImage(
            imageWidth: image.width,
            imageHeight: image.height,
            modelVersion: "stub-v1"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        if shouldThrow {
            throw LuttyError.message("Stub SAM 2.1 model unavailable.")
        }
        decodeCount += 1
        lastTokens = tokens
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        for y in (targetHeight / 4)..<(targetHeight * 3 / 4) {
            for x in (targetWidth / 4)..<(targetWidth * 3 / 4) {
                pixels[y * targetWidth + x] = 255
            }
        }
        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let image = SmartMatteResult.makeGray8Image(pixels: pixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build stub SAM matte.")
        }
        return SmartMatteResult(
            image: image,
            instanceCount: 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty
        )
    }

    func stats() -> (encodes: Int, decodes: Int, lastTokens: [SAM2PromptToken]) {
        (encodeCount, decodeCount, lastTokens)
    }
}
