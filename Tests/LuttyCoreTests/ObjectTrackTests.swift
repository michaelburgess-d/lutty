import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ObjectTrackTests {
    fileprivate static func makeMinimalTrack(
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

    // MARK: (n) Stage 3 — ObjectTrackSidecar Codable round-trip, lostRanges/coverageRanges & geometry helpers

    @Test func sidecarCodableRoundTripLostRangesCoverageRangesAndHelpers() throws {
        let frames: [ObjectTrackFrameConfidence] = [
            ObjectTrackFrameConfidence(time: 0.00, state: .tracked, matteIoU: 1.0, boxConfidence: 1.0, flowValidFraction: nil),
            ObjectTrackFrameConfidence(time: 0.05, state: .tracked, matteIoU: 0.94, boxConfidence: 0.91, flowValidFraction: 0.88),
            ObjectTrackFrameConfidence(time: 0.10, state: .occluded, matteIoU: 0.80, boxConfidence: 0.25, flowValidFraction: 0.50),
            ObjectTrackFrameConfidence(time: 0.15, state: .tracked, matteIoU: 0.92, boxConfidence: 0.89, flowValidFraction: 0.85),
            ObjectTrackFrameConfidence(time: 0.20, state: .lost, matteIoU: nil, boxConfidence: 0.12, flowValidFraction: 0.08),
            ObjectTrackFrameConfidence(time: 0.25, state: .lost, matteIoU: nil, boxConfidence: 0.10, flowValidFraction: 0.05),
            ObjectTrackFrameConfidence(time: 0.30, state: .lost, matteIoU: nil, boxConfidence: 0.14, flowValidFraction: 0.09),
            ObjectTrackFrameConfidence(time: 0.35, state: .tracked, matteIoU: 0.78, boxConfidence: 0.86, flowValidFraction: nil),
            ObjectTrackFrameConfidence(time: 0.40, state: .tracked, matteIoU: 0.93, boxConfidence: 0.90, flowValidFraction: 0.84),
            ObjectTrackFrameConfidence(time: 0.45, state: .cut, matteIoU: nil, boxConfidence: nil, flowValidFraction: nil),
            ObjectTrackFrameConfidence(time: 0.50, state: .lost, matteIoU: nil, boxConfidence: 0.08, flowValidFraction: nil),
            ObjectTrackFrameConfidence(time: 0.55, state: .lost, matteIoU: nil, boxConfidence: 0.09, flowValidFraction: nil),
        ]
        let sidecar = ObjectTrackSidecar(version: ObjectTrackSidecar.currentVersion, frames: frames)

        let encoded = try JSONEncoder().encode(sidecar)
        let raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(raw["version"] as? Int == 1)
        let decoded = try JSONDecoder().decode(ObjectTrackSidecar.self, from: encoded)
        #expect(decoded == sidecar)
        #expect(decoded.frames.count == frames.count)

        // Derived lostRanges returns the two distinct Lost spans (0.20...0.30 and 0.50...0.55).
        let lost = decoded.lostRanges
        #expect(lost.count == 2)
        #expect(abs(lost[0].start - 0.20) < 1e-9 && abs(lost[0].end - 0.30) < 1e-9)
        #expect(abs(lost[1].start - 0.50) < 1e-9 && abs(lost[1].end - 0.55) < 1e-9)

        // Derived coverageRanges splits cleanly across Lost and Cut boundaries (0.00...0.15 and 0.35...0.40).
        let covered = decoded.coverageRanges
        #expect(covered.count == 2)
        #expect(abs(covered[0].start - 0.00) < 1e-9 && abs(covered[0].end - 0.15) < 1e-9)
        #expect(abs(covered[1].start - 0.35) < 1e-9 && abs(covered[1].end - 0.40) < 1e-9)

        // Cut timestamps extracted cleanly.
        #expect(decoded.cutTimes.count == 1)
        #expect(abs(decoded.cutTimes[0] - 0.45) < 1e-9)

        // shiftGray8 translates a synthetic rectangle accurately and zero-fills outside bounds.
        let w = 16
        let h = 12
        var rect = [UInt8](repeating: 0, count: w * h)
        for y in 2..<6 {
            for x in 2..<6 {
                rect[y * w + x] = 255
            }
        }
        let shifted = ObjectTracker.shiftGray8(rect, width: w, height: h, dx: 4, dy: 2)
        #expect(shifted[4 * w + 6] == 255)
        #expect(shifted[7 * w + 9] == 255)
        #expect(shifted[2 * w + 2] == 0)

        // Vision bottom-left conversion round-trips cleanly with ObjectDetectionEngine.topLeftBox.
        let originalBox = ObjectBox(x: 0.15, y: 0.25, width: 0.30, height: 0.40)
        let visionRect = ObjectTracker.visionBoundingBox(from: originalBox)
        let roundTripped = try #require(ObjectDetectionEngine.topLeftBox(fromVisionBoundingBox: visionRect))
        #expect(abs(roundTripped.x - originalBox.x) < 1e-9)
        #expect(abs(roundTripped.y - originalBox.y) < 1e-9)
        #expect(abs(roundTripped.width - originalBox.width) < 1e-9)
        #expect(abs(roundTripped.height - originalBox.height) < 1e-9)

        // correctionInterval bounds work strictly to neighbouring keyframes.
        let kfs = [
            ObjectKeyframe(sourceTime: 0.2, seed: .detectedBox, bounds: originalBox),
            ObjectKeyframe(sourceTime: 0.5, seed: .correction, bounds: originalBox),
            ObjectKeyframe(sourceTime: 0.8, seed: .correction, bounds: originalBox),
        ]
        let firstInterval = try #require(ObjectTracker.correctionInterval(forKeyframeAt: 0.2, in: kfs, rangeStart: 0.0, rangeEnd: 1.0))
        #expect(abs(firstInterval.interval.start - 0.0) < 1e-9)
        #expect(abs(firstInterval.interval.end - 0.5) < 1e-9)
        #expect(firstInterval.exclusiveEnd == true)

        let middleInterval = try #require(ObjectTracker.correctionInterval(forKeyframeAt: 0.5, in: kfs, rangeStart: 0.0, rangeEnd: 1.0))
        #expect(abs(middleInterval.interval.start - 0.5) < 1e-9)
        #expect(abs(middleInterval.interval.end - 0.8) < 1e-9)
        #expect(middleInterval.exclusiveEnd == true)

        let lastInterval = try #require(ObjectTracker.correctionInterval(forKeyframeAt: 0.8, in: kfs, rangeStart: 0.0, rangeEnd: 1.0))
        #expect(abs(lastInterval.interval.start - 0.8) < 1e-9)
        #expect(abs(lastInterval.interval.end - 1.0) < 1e-9)
        #expect(lastInterval.exclusiveEnd == false)
    }

    // MARK: (o) Stage 3 — ObjectTrackStateMachine deterministic Lost / occluded / resume / distractor / cut tests

    @Test func stateMachineEnforcesFiveFrameLostRuleRedetectContinuityDistractorRejectionAndCuts() {
        let w = 64
        let h = 36
        func rectMask(x0: Int, y0: Int, rw: Int, rh: Int) -> ([UInt8], ObjectBox) {
            var pixels = [UInt8](repeating: 0, count: w * h)
            for y in max(0, y0)..<min(h, y0 + rh) {
                for x in max(0, x0)..<min(w, x0 + rw) {
                    pixels[y * w + x] = 255
                }
            }
            let box = ObjectBox(
                x: Double(x0) / Double(w),
                y: Double(y0) / Double(h),
                width: Double(rw) / Double(w),
                height: Double(rh) / Double(h)
            )
            return (pixels, box)
        }

        let (seedMask, seedBox) = rectMask(x0: 8, y0: 10, rw: 12, rh: 12)
        var sm = ObjectTrackStateMachine(seedBox: seedBox, seedMatte: seedMask, width: w, height: h)

        // 1. Four consecutive bad frames (< 5) followed by a good frame recover as `.occluded`, never `.lost`.
        for i in 1...4 {
            let step = sm.stepActive(
                time: Double(i) * 0.05,
                pts: CMTime(value: CMTimeValue(i), timescale: 20),
                boxConfidence: 0.15,
                flowValidFraction: 0.8,
                matteIoU: 0.8,
                box: seedBox,
                pixels: seedMask,
                usedSAMKeyframe: false
            )
            #expect(!sm.isLost)
            #expect(step.committedFrames.isEmpty)
            #expect(step.sidecarRecords.isEmpty)
        }
        let recovered = sm.stepActive(
            time: 0.25,
            pts: CMTime(value: 5, timescale: 20),
            boxConfidence: 0.92,
            flowValidFraction: 0.85,
            matteIoU: 0.95,
            box: seedBox,
            pixels: seedMask,
            usedSAMKeyframe: false
        )
        #expect(!sm.isLost)
        #expect(recovered.committedFrames.count == 5)
        #expect(recovered.sidecarRecords.count == 5)
        #expect(recovered.sidecarRecords.prefix(4).allSatisfy { $0.state == .occluded })
        #expect(recovered.sidecarRecords.last?.state == .tracked)

        // 2. Five consecutive bad frames via low flow validity (< 20%) enter Lost starting at the FIRST bad frame
        //    and commit ZERO frames (no smearing).
        for i in 6...9 {
            let step = sm.stepActive(
                time: Double(i) * 0.05,
                pts: CMTime(value: CMTimeValue(i), timescale: 20),
                boxConfidence: 0.90,
                flowValidFraction: 0.10,
                matteIoU: 0.50,
                box: seedBox,
                pixels: seedMask,
                usedSAMKeyframe: false
            )
            #expect(!sm.isLost)
            #expect(step.committedFrames.isEmpty)
        }
        let enterLost = sm.stepActive(
            time: 0.50,
            pts: CMTime(value: 10, timescale: 20),
            boxConfidence: 0.90,
            flowValidFraction: 0.10,
            matteIoU: 0.40,
            box: seedBox,
            pixels: seedMask,
            usedSAMKeyframe: false
        )
        #expect(sm.isLost)
        #expect(sm.lostFrameCount == 5)
        #expect(enterLost.committedFrames.isEmpty)
        #expect(enterLost.sidecarRecords.count == 5)
        #expect(enterLost.sidecarRecords.allSatisfy { $0.state == .lost && $0.matteIoU == nil })
        #expect(abs((enterLost.sidecarRecords.first?.time ?? -1) - 0.30) < 1e-9)

        // 3. Lost frames 6..14 write no frames and do NOT trigger redetect before the 15-frame interval.
        for i in 11...19 {
            let lostStep = sm.stepWhileLost(time: Double(i) * 0.05)
            #expect(lostStep.committedFrames.isEmpty)
            #expect(!lostStep.shouldAttemptRedetect)
            #expect(lostStep.sidecarRecords.count == 1 && lostStep.sidecarRecords[0].state == .lost)
        }
        // Frame 20 -> lostFrameCount == 15 -> triggers re-detect!
        let checkpoint1 = sm.stepWhileLost(time: 1.00)
        #expect(checkpoint1.shouldAttemptRedetect)

        // 3a. Distractor square far away (box IoU = 0 < 0.3) is REJECTED -> stays Lost.
        let (distractorMask, distractorBox) = rectMask(x0: 46, y0: 20, rw: 12, rh: 12)
        let distractorCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: distractorBox,
            confidence: 0.95,
            pixels: distractorMask
        )
        let rejectedDistractor = sm.resolveRedetect(
            time: 1.00,
            pts: CMTime(value: 20, timescale: 20),
            candidates: [distractorCandidate]
        )
        #expect(sm.isLost)
        #expect(rejectedDistractor.committedFrames.isEmpty)
        #expect(rejectedDistractor.sidecarRecords.allSatisfy { $0.state == .lost })

        // 3b. Advance to lostFrameCount == 30: candidate matches box IoU >= 0.3,
        //     but matte has totally wrong shape (tiny 2x2 dot -> continuity IoU < 0.3) -> stays Lost.
        for i in 21...34 {
            _ = sm.stepWhileLost(time: Double(i) * 0.05)
        }
        let checkpoint2 = sm.stepWhileLost(time: 1.75)
        #expect(checkpoint2.shouldAttemptRedetect)
        let (tinyDotMask, _) = rectMask(x0: 12, y0: 14, rw: 2, rh: 2)
        let badShapeCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: seedBox,
            confidence: 0.90,
            pixels: tinyDotMask
        )
        let rejectedShape = sm.resolveRedetect(
            time: 1.75,
            pts: CMTime(value: 35, timescale: 20),
            candidates: [badShapeCandidate]
        )
        #expect(sm.isLost)
        #expect(rejectedShape.committedFrames.isEmpty)
        #expect(rejectedShape.sidecarRecords.allSatisfy { $0.state == .lost })

        // 3c. Advance to lostFrameCount == 45: both distractor AND real reappearing square present ->
        //     ignores distractor, accepts real square (box IoU >= 0.3 & continuity IoU >= 0.3) -> RESUMES!
        for i in 36...49 {
            _ = sm.stepWhileLost(time: Double(i) * 0.05)
        }
        let checkpoint3 = sm.stepWhileLost(time: 2.50)
        #expect(checkpoint3.shouldAttemptRedetect)
        let (realMask, realBox) = rectMask(x0: 10, y0: 10, rw: 12, rh: 12)
        let realCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: realBox,
            confidence: 0.88,
            pixels: realMask
        )
        let resumed = sm.resolveRedetect(
            time: 2.50,
            pts: CMTime(value: 50, timescale: 20),
            candidates: [distractorCandidate, realCandidate]
        )
        #expect(!sm.isLost)
        #expect(resumed.committedFrames.count == 1)
        #expect(resumed.committedFrames[0].pixels == realMask)
        #expect(resumed.sidecarRecords.count == 1 && resumed.sidecarRecords[0].state == .tracked)

        // 4. Cut emits `.cut` and signals stop immediately.
        let cutResult = sm.recordCut(at: 2.55)
        #expect(cutResult.shouldStop)
        #expect(cutResult.sidecarRecords.last?.state == .cut)
    }

    // MARK: - Synthetic Test Fixtures

    fileprivate static func makeSyntheticImage(width: Int = 64, height: Int = 36) throws -> CGImage {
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

/// Deterministic SAM 2.1 stub that draws a crisp binary matte matching the prompted `.box`
/// (or a small square around the first positive point) with zero Core ML / model dependency.
private actor BoxGuidedObjectSAM2Backend: SAM2InferenceBackend {
    nonisolated let modelID: String
    private var encodeCount = 0
    private var decodeCount = 0

    init(modelID: String = "stub.object-sam2.1") {
        self.modelID = modelID
    }

    func currentModelVersion() async -> String {
        "stub-box-v1"
    }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        encodeCount += 1
        return SAM2EncodedImage(
            imageWidth: image.width,
            imageHeight: image.height,
            modelVersion: "stub-box-v1"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        decodeCount += 1
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let side = Double(CoreMLSAM2Backend.encoderSide)

        if let tl = tokens.first(where: { $0.label == 2.0 }),
           let br = tokens.first(where: { $0.label == 3.0 }) {
            let x0 = max(0, min(targetWidth - 1, Int((Double(tl.x) / side * Double(targetWidth)).rounded(.down))))
            let y0 = max(0, min(targetHeight - 1, Int((Double(tl.y) / side * Double(targetHeight)).rounded(.down))))
            let x1 = max(x0 + 1, min(targetWidth, Int((Double(br.x) / side * Double(targetWidth)).rounded(.up))))
            let y1 = max(y0 + 1, min(targetHeight, Int((Double(br.y) / side * Double(targetHeight)).rounded(.up))))
            for y in y0..<y1 {
                for x in x0..<x1 {
                    pixels[y * targetWidth + x] = 255
                }
            }
        } else if let pt = tokens.first(where: { $0.label == 1.0 }) ?? tokens.first {
            let cx = Int((Double(pt.x) / side * Double(targetWidth)).rounded())
            let cy = Int((Double(pt.y) / side * Double(targetHeight)).rounded())
            let r = max(2, min(targetWidth, targetHeight) / 8)
            for y in max(0, cy - r)..<min(targetHeight, cy + r) {
                for x in max(0, cx - r)..<min(targetWidth, cx + r) {
                    pixels[y * targetWidth + x] = 255
                }
            }
        }

        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let image = SmartMatteResult.makeGray8Image(pixels: pixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build box-guided stub SAM matte.")
        }
        return SmartMatteResult(
            image: image,
            instanceCount: stats.isEmpty ? 0 : 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty
        )
    }

    func counts() -> (encodes: Int, decodes: Int) {
        (encodeCount, decodeCount)
    }
}

private final class LockedFrameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []

    func record(_ time: Double) {
        lock.withLock { times.append(time) }
    }

    func snapshot() -> [Double] {
        lock.withLock { times }
    }
}

@Suite(.serialized, .mediaTest, .tags(.media), .timeLimit(.minutes(2)))
struct ObjectTrackMediaTests {
    @Test func detectAndSegmentOnSyntheticImageReturnValidBoundedResults() async throws {
        let image = try ObjectTrackTests.makeSyntheticImage(width: 64, height: 36)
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

    @Test func resolverSAMFailureFallsBackToVisionObjectDetectionEngine() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-object-fallback-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try ObjectTrackTests.makeSyntheticImage(width: 64, height: 36)
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(image).write(to: fileURL)

        let track = ObjectTrackTests.makeMinimalTrack(
            name: "Car",
            label: "Car",
            box: ObjectBox(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        )
        let config = SmartMaskConfig(kind: .object, objectTrack: track)
        let failingResolver = SmartMaskResolver(
            samProvider: SAM2MatteProvider(backend: StubObjectSAM2Backend(modelID: "stub.sam2.1", shouldThrow: true)),
            cache: nil
        )
        let fallback = try await failingResolver.matteStatus(for: config, source: fileURL, grade: Grade())
        #expect(fallback.cacheHit == false)
        #expect(fallback.matte.modelID == ObjectDetectionEngine.fallbackModelID)
        #expect(fallback.matte.image.width == 64)
        #expect(fallback.matte.image.height == 36)
    }

    @Test func resolverDetectObjectsReturnsValidResultsWithMonotoneConfidenceFilter() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-object-detect-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try ObjectTrackTests.makeSyntheticImage(width: 64, height: 36)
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

    @Test func segmentStickyOnSyntheticImageAndResolverStickyPath() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-sticky-resolver-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = try ObjectTrackTests.makeSyntheticImage(width: 64, height: 36)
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
        let stickyTrack = ObjectTrackTests.makeMinimalTrack(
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
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func rectPixels(
        width: Int,
        height: Int,
        box: ObjectBox
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let x0 = max(0, min(width - 1, Int((box.x * Double(width)).rounded(.down))))
        let y0 = max(0, min(height - 1, Int((box.y * Double(height)).rounded(.down))))
        let x1 = max(x0 + 1, min(width, Int(((box.x + box.width) * Double(width)).rounded(.up))))
        let y1 = max(y0 + 1, min(height, Int(((box.y + box.height) * Double(height)).rounded(.up))))
        for y in y0..<y1 {
            for x in x0..<x1 {
                pixels[y * width + x] = 255
            }
        }
        return pixels
    }

    // MARK: (a) Translating square + 10 occluded frames + reappear + distractor rejection

    @Test func translatingSquareOcclusionMarksLostGapRejectsDistractorAndResumes() async throws {
        let dir = try Self.makeTempDir("lutty-obj-track-occlusion")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 25 frames @ 20fps (1.25 s), 64x36:
        // - Target square: 12x10 px moving smoothly +1 px/frame in X along y = 6..16.
        // - Distractor square: stationary 12x10 px in bottom-right corner (x = 46..58, y = 22..32).
        // - Frames 5..14 (10 frames): opaque dark bar occludes the target square.
        // - Frames 15..24: target square reappears continuing its trajectory; default 15-frame redetect fires at frame 19.
        let w = 64
        let h = 36
        let fps = 20
        let frameCount = 25
        let clipURL = dir.appending(path: "occlusion.mp4")

        @Sendable func targetBox(atFrame idx: Int) -> ObjectBox {
            let x0 = min(w - 14, 6 + idx)
            return ObjectBox(
                x: Double(x0) / Double(w),
                y: 6.0 / Double(h),
                width: 12.0 / Double(w),
                height: 10.0 / Double(h)
            )
        }
        let distractorBox = ObjectBox(
            x: 46.0 / Double(w),
            y: 22.0 / Double(h),
            width: 12.0 / Double(w),
            height: 10.0 / Double(h)
        )

        try await writeTestVideo(
            to: clipURL,
            width: w,
            height: h,
            frameRate: FrameRate(numerator: fps, denominator: 1),
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                // Distractor in bottom-right on all frames.
                if x >= 46 && x < 58 && y >= 22 && y < 32 {
                    return (220, 120, 240)
                }
                // Occluding vertical bar on frames 5..14.
                if frameIndex >= 5 && frameIndex <= 14 && x >= 8 && x < 28 {
                    return (10, 10, 14)
                }
                let sqX = min(w - 14, 6 + frameIndex)
                if x >= sqX && x < sqX + 12 && y >= 6 && y < 16 {
                    let checker = ((x - sqX) / 2 + (y - 6) / 2) % 2 == 0
                    return checker ? (245, 230, 80) : (235, 160, 60)
                }
                return (24, 28, 34)
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let samProvider = SAM2MatteProvider(backend: BoxGuidedObjectSAM2Backend())

        let seedBox = targetBox(atFrame: 0)
        let trackRef = ObjectTrackRef(
            name: "Yellow Square",
            label: "Object 1",
            keyframes: [ObjectKeyframe(sourceTime: 0.0, seed: .detectedBox, bounds: seedBox)],
            scope: .clip
        )
        let config = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: trackRef)
        var grade = Grade()
        grade.autoMode = .off

        let distractorPixels = Self.rectPixels(width: w, height: h, box: distractorBox)

        // 1. Seam drives low confidence on occluded frames 5..14 and provides [distractor, realTarget] on redetect.
        let resumeHooks = ObjectTrackHooks(
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                if idx >= 5 && idx <= 14 {
                    return (targetBox(atFrame: idx), 0.10) // occluded -> triggers Lost after 5 consecutive frames
                }
                return (targetBox(atFrame: idx), 0.92)
            },
            computeFlow: { _, _, _ in nil }, // exercise deterministic pixel-shift fallback cleanly
            redetect: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                let distractor = ObjectTrackStateMachine.RedetectCandidate(
                    box: distractorBox,
                    confidence: 0.96,
                    pixels: distractorPixels
                )
                if idx >= 15 {
                    let realBox = targetBox(atFrame: idx)
                    let realPixels = Self.rectPixels(width: w, height: h, box: realBox)
                    let real = ObjectTrackStateMachine.RedetectCandidate(
                        box: realBox,
                        confidence: 0.90,
                        pixels: realPixels
                    )
                    return [distractor, real]
                }
                return [distractor]
            }
        )

        let result = try await ObjectTracker.track(
            config: config,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: resumeHooks
        )

        // Sidecar marks occluded span (frames 5..14) as Lost.
        #expect(!result.lostRanges.isEmpty)
        let occludedSidecar = result.sidecar.frames.filter { $0.time >= 5.0 / 20.0 - 0.01 && $0.time <= 14.0 / 20.0 + 0.01 }
        #expect(occludedSidecar.count == 10)
        #expect(occludedSidecar.allSatisfy { $0.state == .lost })

        // .lmask pack has ZERO frame records in the occluded span (true gap in coverage).
        let recordsInOccluded = result.handle.records.filter {
            $0.seconds >= 5.0 / 20.0 - 0.01 && $0.seconds <= 14.0 / 20.0 + 0.01
        }
        #expect(recordsInOccluded.isEmpty)
        #expect(!result.handle.covers(rangeStart: 0.0, rangeEnd: 1.20))

        // SmartMatte.resolvedImage returns nil inside the Lost span (layer inactive).
        let resolver = SmartMaskResolver(samProvider: samProvider, cache: cache, scheduler: scheduler)
        let resolvedMatte = try await resolver.matte(for: config, source: clipURL, grade: grade)
        #expect(resolvedMatte.track != nil)
        #expect(resolvedMatte.resolvedImage(atEditedTime: 0.50, timeline: TimelineEdits()) == nil)

        // Track resumed at frame 19 (15th Lost frame) onto the real square, NEVER the distractor!
        let resumedTime = 20.0 / 20.0
        let resumedResolved = try #require(resolvedMatte.resolvedImage(atEditedTime: resumedTime, timeline: TimelineEdits()))
        let resumedBytes = try #require(SmartMatteRefinement.extractGray8(from: resumedResolved.image))
        let realAt20 = targetBox(atFrame: 20)
        let realCX = Int(((realAt20.x + realAt20.width * 0.5) * Double(w)).rounded())
        let realCY = Int(((realAt20.y + realAt20.height * 0.5) * Double(h)).rounded())
        #expect(resumedBytes[realCY * w + realCX] > 200)
        // Distractor center at (52, 27) MUST remain 0.
        #expect(resumedBytes[27 * w + 52] == 0)

        // Sidecar lookup from AnalysisCache round-trips identically.
        let reloadedSidecar = try #require(await ObjectTracker.sidecar(
            for: config, source: clipURL, grade: grade, cache: cache, samProvider: samProvider
        ))
        #expect(reloadedSidecar == result.sidecar)

        // 2. When ONLY the distractor is present on re-detect, the track stays Lost and NEVER binds the distractor.
        let distractorOnlyHooks = ObjectTrackHooks(
            trackBox: resumeHooks.trackBox,
            computeFlow: resumeHooks.computeFlow,
            redetect: { _, _, _ in
                [ObjectTrackStateMachine.RedetectCandidate(
                    box: distractorBox,
                    confidence: 0.98,
                    pixels: distractorPixels
                )]
            }
        )
        let stayedLost = try await ObjectTracker.track(
            config: config,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: distractorOnlyHooks
        )
        #expect(stayedLost.framesTracked == 5) // only frames 0..4 before Lost
        let recordsAfterLost = stayedLost.handle.records.filter { $0.seconds >= 5.0 / 20.0 - 0.01 }
        #expect(recordsAfterLost.isEmpty)
        let tailSidecar = stayedLost.sidecar.frames.filter { $0.time >= 5.0 / 20.0 - 0.01 }
        #expect(!tailSidecar.isEmpty)
        #expect(tailSidecar.allSatisfy { $0.state == .lost })
    }

    // MARK: (b) Correction at t inside interval re-propagates ONLY neighbour interval

    @Test func correctionKeyframeRepropagatesOnlyNeighborIntervalBoundedByFrameCounter() async throws {
        let dir = try Self.makeTempDir("lutty-obj-track-correction")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 20 frames @ 20fps (1.0 s), 64x36: moving bright square.
        let w = 64
        let h = 36
        let fps = 20
        let frameCount = 20
        let clipURL = dir.appending(path: "correction.mp4")

        @Sendable func boxAt(frame idx: Int, yOffset: Int = 0) -> ObjectBox {
            let x0 = min(w - 14, 4 + idx * 2)
            let y0 = max(0, min(h - 12, 10 + yOffset))
            return ObjectBox(
                x: Double(x0) / Double(w),
                y: Double(y0) / Double(h),
                width: 12.0 / Double(w),
                height: 10.0 / Double(h)
            )
        }

        try await writeTestVideo(
            to: clipURL,
            width: w,
            height: h,
            frameRate: FrameRate(numerator: fps, denominator: 1),
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                let sqX = min(w - 14, 4 + frameIndex * 2)
                if x >= sqX && x < sqX + 12 && y >= 10 && y < 20 {
                    return (240, 210, 70)
                }
                return (20, 25, 35)
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let samProvider = SAM2MatteProvider(backend: BoxGuidedObjectSAM2Backend())

        let trackID = UUID()
        let initialTrackRef = ObjectTrackRef(
            trackID: trackID,
            name: "Square",
            label: "Object 1",
            keyframes: [
                ObjectKeyframe(sourceTime: 0.00, seed: .detectedBox, bounds: boxAt(frame: 0)),
                ObjectKeyframe(sourceTime: 0.35, seed: .correction, bounds: boxAt(frame: 7)),
                ObjectKeyframe(sourceTime: 0.70, seed: .correction, bounds: boxAt(frame: 14)),
            ],
            scope: .clip
        )
        let initialConfig = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: initialTrackRef)
        var grade = Grade()
        grade.autoMode = .off

        let initialRecorder = LockedFrameRecorder()
        let initialHooks = ObjectTrackHooks(
            onFrameProcessed: { initialRecorder.record($0) },
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                return (boxAt(frame: idx), 0.95)
            },
            computeFlow: { _, _, _ in nil }
        )

        let fullResult = try await ObjectTracker.track(
            config: initialConfig,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: initialHooks
        )
        #expect(fullResult.framesTracked == frameCount)
        #expect(initialRecorder.snapshot().count == frameCount)

        // Now modify the middle keyframe at t = 0.35s (shifted down by +6px) and re-track ONLY its interval [0.35, 0.70).
        let correctedTrackRef = ObjectTrackRef(
            trackID: trackID,
            name: "Square",
            label: "Object 1",
            keyframes: [
                ObjectKeyframe(sourceTime: 0.00, seed: .detectedBox, bounds: boxAt(frame: 0)),
                ObjectKeyframe(sourceTime: 0.35, seed: .correction, bounds: boxAt(frame: 7, yOffset: 6)),
                ObjectKeyframe(sourceTime: 0.70, seed: .correction, bounds: boxAt(frame: 14)),
            ],
            scope: .clip
        )
        let correctedConfig = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: correctedTrackRef)

        let correctionRecorder = LockedFrameRecorder()
        let correctionHooks = ObjectTrackHooks(
            onFrameProcessed: { correctionRecorder.record($0) },
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                return (boxAt(frame: idx, yOffset: 6), 0.95)
            },
            computeFlow: { _, _, _ in nil }
        )

        let correctedResult = try await ObjectTracker.trackCorrection(
            config: correctedConfig,
            source: clipURL,
            grade: grade,
            correctionSourceTime: 0.35,
            scope: .clip,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            existingTrack: fullResult.handle,
            existingSidecar: fullResult.sidecar,
            hooks: correctionHooks
        )

        // Assert strictly bounded work: ONLY frames in [0.35, 0.70) were processed (7 frames out of 20).
        let processedTimes = correctionRecorder.snapshot()
        #expect(processedTimes.count == 7)
        #expect(processedTimes.allSatisfy { $0 >= 0.35 - 0.015 && $0 < 0.70 - 0.015 })

        // Merged pack and sidecar still cover all 20 frames (untouched [0.00, 0.35) and [0.70, 0.95] preserved!).
        #expect(correctedResult.framesTracked == frameCount)
        #expect(correctedResult.sidecar.frames.count == frameCount)
        #expect(correctedResult.handle.covers(rangeStart: 0.0, rangeEnd: 0.95))
    }

    // MARK: (c) Two-scene cut clip stops at cut + SmartMaskResolver forwarding & track attachment

    @Test func twoSceneCutClipStopsAtCutAndResolverAttachesObjectTrack() async throws {
        let dir = try Self.makeTempDir("lutty-obj-track-cut")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 16 frames @ 20fps (0.8 s):
        // Frames 0..7: dark blue scene with bright moving square.
        // Frames 8..15: hard cut to bright warm yellow scene at t = 0.40s.
        let w = 64
        let h = 36
        let fps = 20
        let frameCount = 16
        let clipURL = dir.appending(path: "two-scene-object.mp4")

        try await writeTestVideo(
            to: clipURL,
            width: w,
            height: h,
            frameRate: FrameRate(numerator: fps, denominator: 1),
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                if frameIndex < 8 {
                    let sqX = 10 + frameIndex * 2
                    if x >= sqX && x < sqX + 12 && y >= 10 && y < 22 {
                        return (240, 210, 60)
                    }
                    return (15, 25, 70)
                } else {
                    return (245, 225, 145)
                }
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let samProvider = SAM2MatteProvider(backend: BoxGuidedObjectSAM2Backend())
        let resolver = SmartMaskResolver(samProvider: samProvider, cache: cache, scheduler: scheduler)

        let seedBox = ObjectBox(x: 10.0 / Double(w), y: 10.0 / Double(h), width: 12.0 / Double(w), height: 12.0 / Double(h))
        let objectTrack = ObjectTrackRef(
            name: "Shot 1 Object",
            label: "Object 1",
            keyframes: [ObjectKeyframe(sourceTime: 0.0, seed: .detectedBox, bounds: seedBox)],
            scope: .clip
        )
        let config = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: objectTrack)
        var grade = Grade()
        grade.autoMode = .off

        // Forwarded through SmartMaskResolver.track(config:...) -> ObjectTracker!
        let tracked = try await resolver.track(
            config: config,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0
        )

        #expect(!tracked.cutsDetected.isEmpty)
        #expect(tracked.cutsDetected.contains { abs($0 - 0.40) <= 0.08 })
        #expect(tracked.framesTracked >= 1 && tracked.framesTracked <= 8)
        #expect(tracked.coverage.allSatisfy { $0.end < 0.40 + 1e-4 })

        // Sidecar recorded `.cut` at ~0.40s and NO `.tracked` frames after the cut.
        let sidecar = try #require(await resolver.objectTrackSidecar(for: config, source: clipURL, grade: grade))
        #expect(sidecar.frames.contains { $0.state == .cut && abs($0.time - 0.40) <= 0.08 })
        #expect(sidecar.frames.filter { $0.time > 0.42 }.allSatisfy { $0.state != .tracked })

        // Resolver attaches cached object track on both matteStatus and cachedMatte; layer is inactive after cut!
        let resolvedMatte = try await resolver.matte(for: config, source: clipURL, grade: grade)
        #expect(resolvedMatte.track != nil)
        #expect(resolvedMatte.resolvedImage(atEditedTime: 0.0, timeline: TimelineEdits()) != nil)
        #expect(resolvedMatte.resolvedImage(atEditedTime: 0.65, timeline: TimelineEdits()) == nil)

        let cached = try #require(await resolver.cachedMatte(for: config, source: clipURL, grade: grade))
        #expect(cached.track != nil)
        #expect(cached.resolvedImage(atEditedTime: 0.65, timeline: TimelineEdits()) == nil)

        // Track cache key distinguishes distinct object boxes while leaving non-object keys unaffected.
        let otherTrack = ObjectTrackRef(
            trackID: objectTrack.trackID,
            name: "Shot 1 Object",
            label: "Object 1",
            keyframes: [ObjectKeyframe(
                sourceTime: 0.0,
                seed: .detectedBox,
                bounds: ObjectBox(x: 0.4, y: 0.3, width: 0.2, height: 0.2)
            )],
            scope: .clip
        )
        let otherConfig = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: otherTrack)
        let keyA = try await SmartMaskTracker.buildTrackCacheKey(
            config: config, source: clipURL, grade: grade, scope: .clip,
            anchorSourceTime: 0.0, visionProvider: VisionMatteProvider(), samProvider: samProvider
        )
        let keyB = try await SmartMaskTracker.buildTrackCacheKey(
            config: otherConfig, source: clipURL, grade: grade, scope: .clip,
            anchorSourceTime: 0.0, visionProvider: VisionMatteProvider(), samProvider: samProvider
        )
        #expect(keyA.cacheKey.digest != keyB.cacheKey.digest)
        #expect(keyA.modelID == samProvider.modelID)
    }
}
