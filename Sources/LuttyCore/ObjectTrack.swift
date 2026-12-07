import CoreGraphics
import Foundation

/// Normalized bounding box in oriented source space (`[0, 1]^2`, top-left origin),
/// matching `SmartMaskPrompt.Kind.box` and the Plan 15 JSON shape `{x, y, width, height}`.
public struct ObjectBox: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    /// Quantized representation used for cache identity and deduplication.
    public struct Canonical: Hashable, Sendable, Codable {
        public let x: Int64
        public let y: Int64
        public let width: Int64
        public let height: Int64

        public init(from box: ObjectBox) {
            func q(_ value: Double) -> Int64 {
                guard value.isFinite else { return 0 }
                return Int64((min(1.0, max(0.0, value)) * 1_000_000.0).rounded())
            }
            self.x = q(box.x)
            self.y = q(box.y)
            self.width = q(box.width)
            self.height = q(box.height)
        }
    }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public var area: Double {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 0 }
        return width * height
    }

    public var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite &&
            (0.0...1.0).contains(x) && (0.0...1.0).contains(y) &&
            width > 0 && height > 0 &&
            x + width <= 1.0 + 1e-6 && y + height <= 1.0 + 1e-6
    }

    public var canonical: Canonical { Canonical(from: self) }
}

/// Candidate object instance detected on a single source frame.
public struct DetectedObject: Codable, Hashable, Sendable, Identifiable {
    public static let maximumLabelUTF8Bytes = 128

    public let id: UUID
    public var label: String
    /// Detection confidence in `0...1`.
    public var confidence: Double
    /// Normalized bounding box in oriented source space (top-left origin), encoded as `"box"`.
    public var bounds: ObjectBox
    /// Optional source-timeline seconds for video detections; `nil` for stills.
    public var sourceTime: Double?
    /// Optional Vision foreground/person instance index when available.
    public var instanceIndex: Int?

    public init(
        id: UUID = UUID(),
        label: String,
        confidence: Double,
        bounds: ObjectBox,
        sourceTime: Double? = nil,
        instanceIndex: Int? = nil
    ) {
        self.id = id
        self.label = label
        self.confidence = confidence
        self.bounds = bounds
        self.sourceTime = sourceTime
        self.instanceIndex = instanceIndex
    }

    public init(
        id: UUID = UUID(),
        label: String,
        confidence: Double,
        box: CGRect,
        sourceTime: Double? = nil,
        instanceIndex: Int? = nil
    ) {
        self.init(
            id: id,
            label: label,
            confidence: confidence,
            bounds: ObjectBox(box),
            sourceTime: sourceTime,
            instanceIndex: instanceIndex
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, confidence
        case bounds = "box"
        case sourceTime, instanceIndex
    }

    /// Bounding box in normalized oriented source space (`[0, 1]^2`, top-left origin).
    public var box: CGRect {
        get { bounds.cgRect }
        set { bounds = ObjectBox(newValue) }
    }

    public var isValid: Bool {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty, label.utf8.count <= Self.maximumLabelUTF8Bytes else {
            return false
        }
        guard confidence.isFinite, (0.0...1.0).contains(confidence) else {
            return false
        }
        guard bounds.isValid else {
            return false
        }
        if let sourceTime {
            guard sourceTime.isFinite, sourceTime >= 0 else { return false }
        }
        if let instanceIndex {
            guard instanceIndex >= 0 else { return false }
        }
        return true
    }
}

/// How an object-track keyframe anchor was created; drives history labels and Automation replay.
public enum ObjectSeedKind: String, Codable, Hashable, Sendable {
    case detectedBox
    case stickyStroke
    case correction
}

/// Persisted keyframe anchor defining an object binding at one source time.
public struct ObjectKeyframe: Codable, Hashable, Sendable {
    public static let maximumStickyStrokes = 64
    public static let maximumStickyStrokePoints = 4_096

    /// Quantized, UUID-free representation used for matte cache identity.
    public struct Canonical: Hashable, Sendable {
        public let sourceTimeMilliseconds: Int64
        public let seed: ObjectSeedKind
        public let prompts: [SmartMaskPrompt.Canonical]
        public let box: ObjectBox.Canonical
        public let stickyStrokeCount: Int
        public let stickyStrokeBounds: ObjectBox.Canonical?
        /// Deterministic FNV-1a 64-bit fingerprint of sticky stroke point counts, erase flags,
        /// and quantized coordinates so distinct scribbles with identical bounds never collide.
        public let stickyStrokeSignature: UInt64

        public init(
            sourceTimeMilliseconds: Int64,
            seed: ObjectSeedKind,
            prompts: [SmartMaskPrompt.Canonical],
            box: ObjectBox.Canonical,
            stickyStrokeCount: Int,
            stickyStrokeBounds: ObjectBox.Canonical?,
            stickyStrokeSignature: UInt64 = 0
        ) {
            self.sourceTimeMilliseconds = sourceTimeMilliseconds
            self.seed = seed
            self.prompts = prompts
            self.box = box
            self.stickyStrokeCount = stickyStrokeCount
            self.stickyStrokeBounds = stickyStrokeBounds
            self.stickyStrokeSignature = stickyStrokeSignature
        }
    }

    public var sourceTime: Double
    public var seed: ObjectSeedKind
    public var prompts: [SmartMaskPrompt]
    public var stickyStrokes: [StyleBrushStroke]
    /// Normalized object bounding box at this keyframe, encoded as `"box"`.
    public var bounds: ObjectBox

    public init(
        sourceTime: Double,
        seed: ObjectSeedKind,
        prompts: [SmartMaskPrompt] = [],
        stickyStrokes: [StyleBrushStroke] = [],
        bounds: ObjectBox
    ) {
        self.sourceTime = sourceTime
        self.seed = seed
        self.prompts = prompts
        self.stickyStrokes = stickyStrokes
        self.bounds = bounds
    }

    public init(
        sourceTime: Double,
        seed: ObjectSeedKind,
        prompts: [SmartMaskPrompt] = [],
        stickyStrokes: [StyleBrushStroke] = [],
        box: CGRect
    ) {
        self.init(
            sourceTime: sourceTime,
            seed: seed,
            prompts: prompts,
            stickyStrokes: stickyStrokes,
            bounds: ObjectBox(box)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case sourceTime, seed, prompts, stickyStrokes
        case bounds = "box"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceTime = try values.decode(Double.self, forKey: .sourceTime)
        seed = try values.decode(ObjectSeedKind.self, forKey: .seed)
        prompts = try values.decodeIfPresent([SmartMaskPrompt].self, forKey: .prompts) ?? []
        stickyStrokes = try values.decodeIfPresent([StyleBrushStroke].self, forKey: .stickyStrokes) ?? []
        bounds = try values.decode(ObjectBox.self, forKey: .bounds)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceTime, forKey: .sourceTime)
        try container.encode(seed, forKey: .seed)
        if !prompts.isEmpty {
            try container.encode(prompts, forKey: .prompts)
        }
        if !stickyStrokes.isEmpty {
            try container.encode(stickyStrokes, forKey: .stickyStrokes)
        }
        try container.encode(bounds, forKey: .bounds)
    }

    /// Bounding box in normalized oriented source space (`[0, 1]^2`, top-left origin).
    public var box: CGRect {
        get { bounds.cgRect }
        set { bounds = ObjectBox(newValue) }
    }

    public var promptTokenCount: Int {
        prompts.reduce(0) { $0 + $1.tokenCount }
    }

    public var isValid: Bool {
        (try? validate()) != nil
    }

    public func validate() throws {
        guard sourceTime.isFinite, sourceTime >= 0 else {
            throw LuttyError.message("Object keyframe sourceTime must be finite and non-negative.")
        }
        guard bounds.isValid else {
            throw LuttyError.message("Object keyframe box coordinates must be finite values within 0...1 with positive size.")
        }
        guard prompts.count <= SmartMaskPrompt.maximumTokens,
              promptTokenCount <= SmartMaskPrompt.maximumTokens else {
            throw LuttyError.message("Object keyframe prompts exceed the \(SmartMaskPrompt.maximumTokens)-token limit.")
        }
        for prompt in prompts {
            guard prompt.isValid else {
                throw LuttyError.message("Object keyframe prompt coordinates must be finite values within 0...1 with positive box size.")
            }
        }
        guard stickyStrokes.count <= Self.maximumStickyStrokes else {
            throw LuttyError.message("Object keyframe sticky strokes exceed the \(Self.maximumStickyStrokes)-stroke limit.")
        }
        for stroke in stickyStrokes {
            guard Self.isValidStickyStroke(stroke) else {
                throw LuttyError.message("Object keyframe sticky strokes must contain 1 to \(Self.maximumStickyStrokePoints) finite points in 0...1 with valid radius and hardness.")
            }
        }
    }

    public var canonical: Canonical {
        let milliseconds: Int64 = sourceTime.isFinite ? Int64((sourceTime * 1000.0).rounded()) : 0
        return Canonical(
            sourceTimeMilliseconds: milliseconds,
            seed: seed,
            prompts: prompts.map(\.canonical),
            box: bounds.canonical,
            stickyStrokeCount: stickyStrokes.count,
            stickyStrokeBounds: Self.stickyStrokeBounds(for: stickyStrokes),
            stickyStrokeSignature: Self.stickyStrokeSignature(for: stickyStrokes)
        )
    }

    private static func isValidStickyStroke(_ stroke: StyleBrushStroke) -> Bool {
        guard !stroke.points.isEmpty, stroke.points.count <= maximumStickyStrokePoints else {
            return false
        }
        guard stroke.radius.isFinite, stroke.radius > 0 else {
            return false
        }
        guard stroke.hardness.isFinite, (0.0...1.0).contains(stroke.hardness) else {
            return false
        }
        if let feather = stroke.feather {
            guard feather.isFinite, (0.0...1.0).contains(feather) else {
                return false
            }
        }
        for point in stroke.points {
            guard point.x.isFinite, point.y.isFinite,
                  (0.0...1.0).contains(point.x), (0.0...1.0).contains(point.y) else {
                return false
            }
        }
        return true
    }

    private static func stickyStrokeBounds(for strokes: [StyleBrushStroke]) -> ObjectBox.Canonical? {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        var found = false
        for stroke in strokes {
            for point in stroke.points where point.x.isFinite && point.y.isFinite {
                if point.x < minX { minX = point.x }
                if point.y < minY { minY = point.y }
                if point.x > maxX { maxX = point.x }
                if point.y > maxY { maxY = point.y }
                found = true
            }
        }
        guard found else { return nil }
        return ObjectBox.Canonical(from: ObjectBox(
            x: minX,
            y: minY,
            width: max(0.0, maxX - minX),
            height: max(0.0, maxY - minY)
        ))
    }

    private static func stickyStrokeSignature(for strokes: [StyleBrushStroke]) -> UInt64 {
        guard !strokes.isEmpty else { return 0 }
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x00000100000001b3
        @inline(__always)
        func mix(_ value: UInt64) {
            var v = value
            for _ in 0..<8 {
                hash ^= (v & 0xff)
                hash &*= prime
                v >>= 8
            }
        }
        mix(UInt64(strokes.count))
        for stroke in strokes {
            mix(stroke.erases ? 1 : 0)
            mix(UInt64(stroke.points.count))
            for point in stroke.points {
                if point.x.isFinite && point.y.isFinite {
                    let qx = Int64((min(1.0, max(0.0, point.x)) * 1_000_000.0).rounded())
                    let qy = Int64((min(1.0, max(0.0, point.y)) * 1_000_000.0).rounded())
                    mix(UInt64(bitPattern: qx))
                    mix(UInt64(bitPattern: qy))
                } else {
                    mix(0xffff_ffff_ffff_ffff)
                }
            }
        }
        return hash
    }
}

/// Persisted object-track binding stored on `SmartMaskConfig.objectTrack` when `kind == .object`.
public struct ObjectTrackRef: Codable, Hashable, Sendable {
    public static let maximumKeyframes = 256
    public static let maximumTextUTF8Bytes = 128
    public static let minimumKeyframeTimeSpacing: Double = 1e-6

    /// Canonical cache identity so distinct object bindings never share a matte cache entry.
    public struct Identity: Hashable, Sendable {
        public let trackID: UUID
        public let keyframes: [ObjectKeyframe.Canonical]

        public init(trackID: UUID, keyframes: [ObjectKeyframe.Canonical]) {
            self.trackID = trackID
            self.keyframes = keyframes
        }
    }

    public var trackID: UUID
    public var name: String
    public var label: String
    public var keyframes: [ObjectKeyframe]
    public var scope: MaskTrackScope

    public init(
        trackID: UUID = UUID(),
        name: String,
        label: String,
        keyframes: [ObjectKeyframe],
        scope: MaskTrackScope = .segment
    ) {
        self.trackID = trackID
        self.name = name
        self.label = label
        self.keyframes = keyframes
        self.scope = scope
    }

    private enum CodingKeys: String, CodingKey {
        case trackID, name, label, keyframes, scope
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try values.decode(UUID.self, forKey: .trackID)
        name = try values.decode(String.self, forKey: .name)
        label = try values.decode(String.self, forKey: .label)
        keyframes = try values.decode([ObjectKeyframe].self, forKey: .keyframes)
        scope = try values.decodeIfPresent(MaskTrackScope.self, forKey: .scope) ?? .segment
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trackID, forKey: .trackID)
        try container.encode(name, forKey: .name)
        try container.encode(label, forKey: .label)
        try container.encode(keyframes, forKey: .keyframes)
        try container.encode(scope, forKey: .scope)
    }

    public var isValid: Bool {
        (try? validate()) != nil
    }

    public func validate() throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.utf8.count <= Self.maximumTextUTF8Bytes,
              name.utf8.count <= Self.maximumTextUTF8Bytes else {
            throw LuttyError.message("Object track name must be non-empty and at most \(Self.maximumTextUTF8Bytes) UTF-8 bytes.")
        }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty, trimmedLabel.utf8.count <= Self.maximumTextUTF8Bytes,
              label.utf8.count <= Self.maximumTextUTF8Bytes else {
            throw LuttyError.message("Object track label must be non-empty and at most \(Self.maximumTextUTF8Bytes) UTF-8 bytes.")
        }
        guard !keyframes.isEmpty, keyframes.count <= Self.maximumKeyframes else {
            throw LuttyError.message("Object track must contain between 1 and \(Self.maximumKeyframes) keyframes.")
        }
        for keyframe in keyframes {
            try keyframe.validate()
        }
        for index in 1..<keyframes.count {
            let previous = keyframes[index - 1].sourceTime
            let current = keyframes[index].sourceTime
            guard current > previous + Self.minimumKeyframeTimeSpacing else {
                throw LuttyError.message("Object track keyframes must be sorted by sourceTime with no duplicates.")
            }
        }
    }

    public var identity: Identity {
        Identity(trackID: trackID, keyframes: keyframes.map(\.canonical))
    }
}

/// Runtime tracking state for an object-bound layer; never persisted in recipes or undo snapshots.
public enum ObjectTrackState: Equatable, Sendable {
    case unbound
    case seeded
    case tracking(progress: Double)
    case tracked
    case lost
    case stale
}

/// Pure IoU and label-specificity merging helper for combining multi-request frame detections.
public enum ObjectDetectionMerge {
    private static let animalWords: Set<String> = ["dog", "cat", "bird", "horse", "animal"]

    /// Intersection-over-Union in `0...1` for two finite positive boxes; returns `0` for invalid or disjoint boxes.
    public static func iou(_ a: ObjectBox, _ b: ObjectBox) -> Double {
        guard a.x.isFinite, a.y.isFinite, a.width.isFinite, a.height.isFinite,
              b.x.isFinite, b.y.isFinite, b.width.isFinite, b.height.isFinite,
              a.width > 0, a.height > 0, b.width > 0, b.height > 0 else {
            return 0
        }
        let interMinX = max(a.minX, b.minX)
        let interMinY = max(a.minY, b.minY)
        let interMaxX = min(a.maxX, b.maxX)
        let interMaxY = min(a.maxY, b.maxY)
        let interW = max(0.0, interMaxX - interMinX)
        let interH = max(0.0, interMaxY - interMinY)
        let intersection = interW * interH
        guard intersection > 0 else { return 0 }
        let union = a.area + b.area - intersection
        guard union > 0 else { return 0 }
        return intersection / union
    }

    /// Intersection-over-Union in `0...1` for two `CGRect` boxes.
    public static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        iou(ObjectBox(a), ObjectBox(b))
    }

    /// Collapses overlapping detections (`IoU >= iouThreshold`), keeping the most specific label
    /// (`Person > Face > Animal > Object/other`), breaking ties by higher confidence then larger area.
    /// Drops invalid detections and returns the merged list sorted by area descending.
    public static func merge(_ detections: [DetectedObject], iouThreshold: Double = 0.5) -> [DetectedObject] {
        let threshold = iouThreshold.isFinite ? iouThreshold : 0.5
        let valid = detections.filter(\.isValid)
        guard !valid.isEmpty else { return [] }

        let prioritized = valid.sorted(by: isPreferred(_:_:))
        var kept: [DetectedObject] = []
        kept.reserveCapacity(prioritized.count)

        for candidate in prioritized {
            let overlaps = kept.contains { existing in
                iou(existing.bounds, candidate.bounds) >= threshold
            }
            if !overlaps {
                kept.append(candidate)
            }
        }

        return kept.sorted(by: isOrderedBeforeByArea(_:_:))
    }

    private static func specificityRank(for label: String) -> Int {
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("person") {
            return 3
        }
        if normalized.hasPrefix("face") {
            return 2
        }
        let words = normalized.split { !$0.isLetter }.map(String.init)
        if words.contains(where: { animalWords.contains($0) }) {
            return 1
        }
        return 0
    }

    private static func isPreferred(_ lhs: DetectedObject, _ rhs: DetectedObject) -> Bool {
        let lhsRank = specificityRank(for: lhs.label)
        let rhsRank = specificityRank(for: rhs.label)
        if lhsRank != rhsRank { return lhsRank > rhsRank }
        if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
        let lhsArea = lhs.bounds.area
        let rhsArea = rhs.bounds.area
        if lhsArea != rhsArea { return lhsArea > rhsArea }
        return deterministicTieBreak(lhs, rhs)
    }

    private static func isOrderedBeforeByArea(_ lhs: DetectedObject, _ rhs: DetectedObject) -> Bool {
        let lhsArea = lhs.bounds.area
        let rhsArea = rhs.bounds.area
        if lhsArea != rhsArea { return lhsArea > rhsArea }
        if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
        let lhsRank = specificityRank(for: lhs.label)
        let rhsRank = specificityRank(for: rhs.label)
        if lhsRank != rhsRank { return lhsRank > rhsRank }
        return deterministicTieBreak(lhs, rhs)
    }

    private static func deterministicTieBreak(_ lhs: DetectedObject, _ rhs: DetectedObject) -> Bool {
        if lhs.label != rhs.label { return lhs.label < rhs.label }
        if lhs.bounds.x != rhs.bounds.x { return lhs.bounds.x < rhs.bounds.x }
        if lhs.bounds.y != rhs.bounds.y { return lhs.bounds.y < rhs.bounds.y }
        if lhs.bounds.width != rhs.bounds.width { return lhs.bounds.width < rhs.bounds.width }
        if lhs.bounds.height != rhs.bounds.height { return lhs.bounds.height < rhs.bounds.height }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
