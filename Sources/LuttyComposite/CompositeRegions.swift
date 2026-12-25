import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Role assigned to a detected or hand-drawn region inside a single pre-composited recording (Plan 81).
public enum CompositeRegionRole: String, Codable, CaseIterable, Hashable, Sendable {
    case screen
    case camera
    case content
    case ignore

    /// Maps visual region roles to `CompositeSourceRole`, returning `nil` for `.ignore`.
    public var sourceRole: CompositeSourceRole? {
        switch self {
        case .screen: .screen
        case .camera: .camera
        case .content: .content
        case .ignore: nil
        }
    }
}

/// Integer pixel dimensions of a region or frame.
public struct CompositePixelSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var cgSize: CGSize {
        CGSize(width: width, height: height)
    }
}

/// One detected or user-edited region inside a recording stretch.
public struct CompositeDetectedRegion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var role: CompositeRegionRole
    public var rect: CompositeRect
    public var pixelSize: CompositePixelSize
    public var confidence: Double
    public var label: String?
    public var isPresenter: Bool
    public var highlightScore: Double?
    public var mouthActivity: Double?

    public init(
        id: String,
        role: CompositeRegionRole,
        rect: CompositeRect,
        pixelSize: CompositePixelSize = CompositePixelSize(width: 0, height: 0),
        confidence: Double = 1.0,
        label: String? = nil,
        isPresenter: Bool = false,
        highlightScore: Double? = nil,
        mouthActivity: Double? = nil
    ) {
        self.id = id
        self.role = role
        self.rect = rect
        self.pixelSize = pixelSize
        self.confidence = confidence
        self.label = label
        self.isPresenter = isPresenter
        self.highlightScore = highlightScore
        self.mouthActivity = mouthActivity
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case rect
        case pixelSize
        case confidence
        case label
        case isPresenter
        case highlightScore
        case mouthActivity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.role = try container.decode(CompositeRegionRole.self, forKey: .role)
        self.rect = try container.decode(CompositeRect.self, forKey: .rect)
        self.pixelSize = try container.decodeIfPresent(CompositePixelSize.self, forKey: .pixelSize)
            ?? CompositePixelSize(width: 0, height: 0)
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        self.label = try container.decodeIfPresent(String.self, forKey: .label)
        self.isPresenter = try container.decodeIfPresent(Bool.self, forKey: .isPresenter) ?? false
        self.highlightScore = try container.decodeIfPresent(Double.self, forKey: .highlightScore)
        self.mouthActivity = try container.decodeIfPresent(Double.self, forKey: .mouthActivity)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(rect, forKey: .rect)
        try container.encode(pixelSize, forKey: .pixelSize)
        try container.encode(confidence, forKey: .confidence)
        try container.encodeIfPresent(label, forKey: .label)
        if isPresenter {
            try container.encode(true, forKey: .isPresenter)
        }
        try container.encodeIfPresent(highlightScore, forKey: .highlightScore)
        try container.encodeIfPresent(mouthActivity, forKey: .mouthActivity)
    }
}

/// One contiguous time range within a recording during which the layout remained stable.
public struct CompositeRegionStretch: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var regions: [CompositeDetectedRegion]
    public var activeSpeakerRegionID: String?

    public init(
        id: String,
        startSeconds: Double,
        endSeconds: Double,
        regions: [CompositeDetectedRegion],
        activeSpeakerRegionID: String? = nil
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.regions = regions
        self.activeSpeakerRegionID = activeSpeakerRegionID
    }
}

/// Complete detection output returned by `CompositeRegions.analyze(...)` and `CompositeAnalysis.detectRegions(...)`.
public struct CompositeRegionDetectionResult: Codable, Equatable, Hashable, Sendable {
    public var recordingPath: String
    public var frameWidth: Int
    public var frameHeight: Int
    public var durationSeconds: Double
    public var sampleCount: Int
    public var stretches: [CompositeRegionStretch]
    public var silenceTrimStart: Double?
    public var silenceTrimEnd: Double?
    public var hasAudio: Bool

    public var naturalSize: CGSize {
        CGSize(width: frameWidth, height: frameHeight)
    }

    public init(
        recordingPath: String,
        frameWidth: Int,
        frameHeight: Int,
        durationSeconds: Double,
        sampleCount: Int,
        stretches: [CompositeRegionStretch],
        silenceTrimStart: Double? = nil,
        silenceTrimEnd: Double? = nil,
        hasAudio: Bool = true
    ) {
        self.recordingPath = recordingPath
        self.frameWidth = max(0, frameWidth)
        self.frameHeight = max(0, frameHeight)
        self.durationSeconds = max(0, durationSeconds)
        self.sampleCount = max(0, sampleCount)
        self.stretches = stretches
        self.silenceTrimStart = silenceTrimStart
        self.silenceTrimEnd = silenceTrimEnd
        self.hasAudio = hasAudio
    }

    private enum CodingKeys: String, CodingKey {
        case recordingPath
        case frameWidth
        case frameHeight
        case durationSeconds
        case sampleCount
        case stretches
        case silenceTrimStart
        case silenceTrimEnd
        case hasAudio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.recordingPath = try container.decode(String.self, forKey: .recordingPath)
        self.frameWidth = max(0, try container.decode(Int.self, forKey: .frameWidth))
        self.frameHeight = max(0, try container.decode(Int.self, forKey: .frameHeight))
        self.durationSeconds = max(0, try container.decode(Double.self, forKey: .durationSeconds))
        self.sampleCount = max(0, try container.decode(Int.self, forKey: .sampleCount))
        self.stretches = try container.decode([CompositeRegionStretch].self, forKey: .stretches)
        self.silenceTrimStart = try container.decodeIfPresent(Double.self, forKey: .silenceTrimStart)
        self.silenceTrimEnd = try container.decodeIfPresent(Double.self, forKey: .silenceTrimEnd)
        self.hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(recordingPath, forKey: .recordingPath)
        try container.encode(frameWidth, forKey: .frameWidth)
        try container.encode(frameHeight, forKey: .frameHeight)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(stretches, forKey: .stretches)
        try container.encodeIfPresent(silenceTrimStart, forKey: .silenceTrimStart)
        try container.encodeIfPresent(silenceTrimEnd, forKey: .silenceTrimEnd)
        try container.encode(hasAudio, forKey: .hasAudio)
    }
}

/// One-click clean-up presets for Single-Recording Composite projects (Plan 81).
public enum CompositeCleanupPreset: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case tidy = "tidy"
    case presenter = "presenter"
    case screenOnly = "screen-only"
    case talkingHead = "talking-head"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tidy: "Tidy"
        case .presenter: "Presenter"
        case .screenOnly: "Screen only"
        case .talkingHead: "Talking head"
        }
    }

    public var summary: String {
        switch self {
        case .tidy:
            "Crops to the shared screen and presenter, drops chrome and other participants, trims silence, and cleans the voice."
        case .presenter:
            "Screen in a panel, presenter as a circle, and an opening title card."
        case .screenOnly:
            "The shared screen full-frame, ready for focus zoom."
        case .talkingHead:
            "The presenter's region full-frame for stretches with no screen share."
        }
    }
}

/// One recognized text observation from a sampled frame (top-left normalized `0...1` coordinates).
public struct CompositeRegionOCRText: Codable, Equatable, Hashable, Sendable {
    public var text: String
    public var rect: CompositeRect
    public var confidence: Double

    public init(text: String, rect: CompositeRect, confidence: Double = 1.0) {
        self.text = text
        self.rect = rect
        self.confidence = confidence
    }
}

/// One face observation from a sampled frame (top-left normalized `0...1` coordinates).
public struct CompositeRegionFaceObservation: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// Optional normalized lip-opening height relative to face height (for Stage 4 active-speaker scoring).
    public var mouthOpenRatio: Double?
    public var confidence: Double

    public init(rect: CompositeRect, mouthOpenRatio: Double? = nil, confidence: Double = 1.0) {
        self.rect = rect
        self.mouthOpenRatio = mouthOpenRatio
        self.confidence = confidence
    }
}

/// Image statistics measured inside and along the border of one candidate panel.
public struct CompositeRegionPanelMetrics: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// Fraction (`0...1`) of low-gradient flat interior pixels (high for slides/UI/screens).
    public var flatness: Double
    /// Fraction (`0...1`) of sharp high-contrast edges (high for text/UI).
    public var edgeSharpness: Double
    /// Mid-frequency organic texture score (`0...1`, high for live webcam footage).
    public var textureEnergy: Double
    /// Bright saturated perimeter ring score (`0...1`, active-speaker highlight border).
    public var borderHighlightScore: Double

    public init(
        rect: CompositeRect,
        flatness: Double = 0,
        edgeSharpness: Double = 0,
        textureEnergy: Double = 0,
        borderHighlightScore: Double = 0
    ) {
        self.rect = rect
        self.flatness = flatness
        self.edgeSharpness = edgeSharpness
        self.textureEnergy = textureEnergy
        self.borderHighlightScore = borderHighlightScore
    }
}

/// Pure media-free measurements extracted from one sampled frame of a recording.
public struct CompositeRegionSampleObservation: Codable, Equatable, Hashable, Sendable {
    public var timeSeconds: Double
    public var rowEdgeProfile: [Double]
    public var colEdgeProfile: [Double]
    public var rowFlatnessProfile: [Double]
    public var colFlatnessProfile: [Double]
    public var faces: [CompositeRegionFaceObservation]
    public var ocrTexts: [CompositeRegionOCRText]
    public var panelMetrics: [CompositeRegionPanelMetrics]
    /// Optional pre-segmented 2D panels (e.g. from local per-strip gap scans in `CompositeAnalysis`).
    public var predetectedPanels: [CompositeRect]?

    public init(
        timeSeconds: Double,
        rowEdgeProfile: [Double] = [],
        colEdgeProfile: [Double] = [],
        rowFlatnessProfile: [Double] = [],
        colFlatnessProfile: [Double] = [],
        faces: [CompositeRegionFaceObservation] = [],
        ocrTexts: [CompositeRegionOCRText] = [],
        panelMetrics: [CompositeRegionPanelMetrics] = [],
        predetectedPanels: [CompositeRect]? = nil
    ) {
        self.timeSeconds = timeSeconds
        self.rowEdgeProfile = rowEdgeProfile
        self.colEdgeProfile = colEdgeProfile
        self.rowFlatnessProfile = rowFlatnessProfile
        self.colFlatnessProfile = colFlatnessProfile
        self.faces = faces
        self.ocrTexts = ocrTexts
        self.panelMetrics = panelMetrics
        self.predetectedPanels = predetectedPanels
    }
}

/// Warning emitted when a layout enlarges a carved region or zoomed focus crop past the quality threshold (default `1.5×`).
public struct CompositeRegionResolutionWarning: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sceneID: String
    public var sourceID: String
    public var slotRole: CompositeSlotRole
    public var sourcePixelSize: CompositePixelSize
    public var targetPixelSize: CompositePixelSize
    public var scaleFactor: Double
    public var message: String

    public init(
        id: String,
        sceneID: String,
        sourceID: String,
        slotRole: CompositeSlotRole,
        sourcePixelSize: CompositePixelSize,
        targetPixelSize: CompositePixelSize,
        scaleFactor: Double,
        message: String
    ) {
        self.id = id
        self.sceneID = sceneID
        self.sourceID = sourceID
        self.slotRole = slotRole
        self.sourcePixelSize = sourcePixelSize
        self.targetPixelSize = targetPixelSize
        self.scaleFactor = scaleFactor
        self.message = message
    }
}

/// Pure, media-free Single-Recording Composite region detection, stretch splitting, active-speaker scoring,
/// resolution warning, privacy suggestion, and clean-up preset engine (Plan 81).
public enum CompositeRegions {
    private static let uiChromeKeywords: Set<String> = [
        "mute", "unmute", "start video", "stop video", "share", "share screen",
        "stop share", "participants", "chat", "record", "reactions", "more",
        "leave", "end", "apps", "whiteboards", "security", "view", "gallery",
        "speaker", "fullscreen", "exit", "raise hand", "captions", "audio",
        "video", "settings", "mic", "camera", "present", "presenting", "you are screen sharing",
    ]

    // MARK: - Panel Finding

    /// Finds candidate rectangular panels separated by flat/black bars in `rowEdgeProfile` and `colEdgeProfile`,
    /// with face-guided strip subdivision and dark-theme/full-bleed fallback when no gaps separate regions.
    public static func findCandidatePanels(
        rowEdgeProfile: [Double],
        colEdgeProfile: [Double],
        frameSize: CGSize,
        faceRects: [CompositeRect] = [],
        rowFlatnessProfile: [Double] = [],
        colFlatnessProfile: [Double] = []
    ) -> [CompositeRect] {
        let validFaces = faceRects.compactMap(clampedRect)
        let colSpans = activeSpans(profile: colEdgeProfile, flatness: colFlatnessProfile)
        let rowSpans = activeSpans(profile: rowEdgeProfile, flatness: rowFlatnessProfile)

        var panels: [CompositeRect] = []
        if !colSpans.isEmpty && !rowSpans.isEmpty {
            for rSpan in rowSpans {
                for cSpan in colSpans {
                    let rect = CompositeRect(
                        x: cSpan.start,
                        y: rSpan.start,
                        width: cSpan.end - cSpan.start,
                        height: rSpan.end - rSpan.start
                    )
                    guard rect.width >= 0.015, rect.height >= 0.015 else { continue }
                    // Keep thin toolbar-like strips or real content panels.
                    let isToolbar = (rect.height <= 0.09 && rect.width >= 0.18)
                        || (rect.width <= 0.07 && rect.height >= 0.25)
                    let isSubstantial = rect.width >= 0.05 && rect.height >= 0.05
                    if isToolbar || isSubstantial {
                        panels.append(rect)
                    }
                }
            }
        }

        // If edge profiles yielded nothing or a single full-frame box, apply dark-theme / full-bleed face fallback.
        if panels.isEmpty {
            panels = [.full]
        }

        let isSingleFullFrame = panels.count == 1
            && panels[0].width >= 0.92
            && panels[0].height >= 0.92

        if isSingleFullFrame {
            if !validFaces.isEmpty {
                return faceFallbackPanels(for: validFaces, frameSize: frameSize)
            }
            return panels
        }

        // Face-guided strip subdivision: when a single vertical/horizontal strip panel (for example a right-hand
        // gallery column beside a shared screen) holds multiple separated faces, split it into per-face tiles.
        if !validFaces.isEmpty {
            var refined: [CompositeRect] = []
            for panel in panels {
                let containedFaces = validFaces.filter { faceCenterInside($0, in: panel) }
                if containedFaces.count >= 2 {
                    let splitTiles = subdividePanel(panel, around: containedFaces)
                    refined.append(contentsOf: splitTiles)
                } else {
                    refined.append(panel)
                }
            }
            panels = refined
        }

        return canonicalSort(panels)
    }

    /// Finds 1D active (non-gap) spans in `[0, 1]` from an edge-energy profile and optional flatness profile.
    internal static func activeSpans(profile: [Double], flatness: [Double] = []) -> [(start: Double, end: Double)] {
        let count = profile.count
        guard count > 0 else { return [] }

        let sanitized = profile.map { $0.isFinite ? max(0.0, $0) : 0.0 }
        let maxVal = sanitized.max() ?? 0.0
        let hasNonFlatSignal = flatness.contains { $0.isFinite && $0 < 0.88 }
        guard maxVal > 1e-6 || hasNonFlatSignal else {
            return []
        }

        // Compute an adaptive gap threshold from the profile's upper energy distribution.
        let sorted = sanitized.sorted()
        let p85 = sorted[min(count - 1, Int(Double(count - 1) * 0.85))]
        let refPeak = max(p85, maxVal * 0.5)
        let edgeGapThreshold = max(0.015, refPeak * 0.12)

        var isActive = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let flatVal: Double? = (i < flatness.count && flatness[i].isFinite) ? flatness[i] : nil
            let flatBar = flatVal.map { $0 >= 0.94 } ?? false
            // Non-flat rows/columns (e.g. solid-color panels or slides separated by uniform bars)
            // remain active even when interior gradient energy dips below `edgeGapThreshold`.
            let nonFlatContent = flatVal.map { $0 < 0.88 } ?? false
            isActive[i] = !flatBar && (sanitized[i] > edgeGapThreshold || nonFlatContent)
        }

        // Minimum gap width (in bins) required to split two panels (bridges tiny 1-bin gaps on large profiles).
        let minGapBins = max(1, Int(floor(Double(count) * 0.012)))
        var i = 0
        while i < count {
            if !isActive[i] {
                let gapStart = i
                while i < count && !isActive[i] { i += 1 }
                let gapEnd = i
                // Bridge narrow interior gaps only (preserve outer margins/letterbox bars).
                if gapStart > 0 && gapEnd < count && (gapEnd - gapStart) < minGapBins {
                    for j in gapStart..<gapEnd {
                        isActive[j] = true
                    }
                }
            } else {
                i += 1
            }
        }

        var spans: [(start: Double, end: Double)] = []
        var idx = 0
        while idx < count {
            if isActive[idx] {
                let runStart = idx
                while idx < count && isActive[idx] { idx += 1 }
                let runEnd = idx
                let startFrac = Double(runStart) / Double(count)
                let endFrac = Double(runEnd) / Double(count)
                if endFrac - startFrac >= 0.015 {
                    spans.append((start: startFrac, end: endFrac))
                }
            } else {
                idx += 1
            }
        }
        return spans
    }

    private static func faceFallbackPanels(for faces: [CompositeRect], frameSize: CGSize) -> [CompositeRect] {
        // Single large centered face -> full-frame talking-head speaker.
        if faces.count == 1 {
            let f = faces[0]
            let area = f.width * f.height
            if f.width >= 0.22 || f.height >= 0.30 || area >= 0.075 {
                return [.full]
            }
        }

        // Expand each small face into a comfortable camera tile.
        let aspect = (frameSize.width > 0 && frameSize.height > 0)
            ? Double(frameSize.width / frameSize.height)
            : (16.0 / 9.0)

        var cameraTiles: [CompositeRect] = faces.map { face in
            let targetH = min(0.42, max(0.16, face.height * 2.4))
            let targetW = min(0.36, max(0.14, max(face.width * 2.4, targetH * (1.25 / max(0.5, aspect)))))
            let cx = face.x + face.width * 0.5
            let cy = face.y + face.height * 0.45
            let x = min(1.0 - targetW, max(0.0, cx - targetW * 0.5))
            let y = min(1.0 - targetH, max(0.0, cy - targetH * 0.5))
            return CompositeRect(x: x, y: y, width: targetW, height: targetH)
        }
        cameraTiles = resolveTileOverlaps(cameraTiles)

        // Derive the complementary screen panel from whichever side is free of camera tiles.
        let minTileX = cameraTiles.map(\.x).min() ?? 1.0
        let maxTileX = cameraTiles.map { $0.x + $0.width }.max() ?? 0.0
        let minTileY = cameraTiles.map(\.y).min() ?? 1.0
        let maxTileY = cameraTiles.map { $0.y + $0.height }.max() ?? 0.0

        let candidates: [CompositeRect] = [
            CompositeRect(x: 0, y: 0, width: max(0, minTileX), height: 1.0), // left of right-edge tiles
            CompositeRect(x: maxTileX, y: 0, width: max(0, 1.0 - maxTileX), height: 1.0), // right of left-edge tiles
            CompositeRect(x: 0, y: maxTileY, width: 1.0, height: max(0, 1.0 - maxTileY)), // below top-edge tiles
            CompositeRect(x: 0, y: 0, width: 1.0, height: max(0, minTileY)), // above bottom-edge tiles
        ].filter { $0.width >= 0.25 && $0.height >= 0.25 }

        let screenPanel: CompositeRect
        if let best = candidates.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            screenPanel = best
        } else {
            // Single corner webcam bubble over a full-bleed screen: keep full canvas as screen.
            screenPanel = .full
        }

        return canonicalSort([screenPanel] + cameraTiles)
    }

    private static func subdividePanel(_ panel: CompositeRect, around faces: [CompositeRect]) -> [CompositeRect] {
        guard faces.count >= 2 else { return [panel] }

        // Determine whether faces are arranged vertically (column strip), horizontally (row strip), or in a 2D grid.
        let centersX = faces.map { $0.x + $0.width * 0.5 }
        let centersY = faces.map { $0.y + $0.height * 0.5 }
        let spanX = (centersX.max() ?? 0) - (centersX.min() ?? 0)
        let spanY = (centersY.max() ?? 0) - (centersY.min() ?? 0)

        let aspect = panel.height > 0 ? (panel.width / panel.height) : 1.0

        if spanY >= spanX * 1.15 || aspect < 0.75 {
            // Vertical strip: split along Y midpoints between consecutive sorted faces.
            let sorted = faces.sorted { ($0.y + $0.height * 0.5) < ($1.y + $1.height * 0.5) }
            var tiles: [CompositeRect] = []
            var currentTop = panel.y
            let panelBottom = panel.y + panel.height
            for i in sorted.indices {
                let nextBottom: Double
                if i + 1 < sorted.count {
                    let c1 = sorted[i].y + sorted[i].height * 0.5
                    let c2 = sorted[i + 1].y + sorted[i + 1].height * 0.5
                    nextBottom = min(panelBottom, max(currentTop + 0.02, (c1 + c2) * 0.5))
                } else {
                    nextBottom = panelBottom
                }
                let h = nextBottom - currentTop
                if h >= 0.02 {
                    tiles.append(CompositeRect(x: panel.x, y: currentTop, width: panel.width, height: h))
                }
                currentTop = nextBottom
            }
            return tiles.isEmpty ? [panel] : tiles
        } else if spanX >= spanY * 1.15 || aspect > 1.8 {
            // Horizontal strip: split along X midpoints between consecutive sorted faces.
            let sorted = faces.sorted { ($0.x + $0.width * 0.5) < ($1.x + $1.width * 0.5) }
            var tiles: [CompositeRect] = []
            var currentLeft = panel.x
            let panelRight = panel.x + panel.width
            for i in sorted.indices {
                let nextRight: Double
                if i + 1 < sorted.count {
                    let c1 = sorted[i].x + sorted[i].width * 0.5
                    let c2 = sorted[i + 1].x + sorted[i + 1].width * 0.5
                    nextRight = min(panelRight, max(currentLeft + 0.02, (c1 + c2) * 0.5))
                } else {
                    nextRight = panelRight
                }
                let w = nextRight - currentLeft
                if w >= 0.02 {
                    tiles.append(CompositeRect(x: currentLeft, y: panel.y, width: w, height: panel.height))
                }
                currentLeft = nextRight
            }
            return tiles.isEmpty ? [panel] : tiles
        } else {
            // 2D grid inside a single panel (e.g. 2x2 without gap profiles): partition into rows then columns.
            let midY = panel.y + panel.height * 0.5
            let topFaces = faces.filter { ($0.y + $0.height * 0.5) < midY }
            let bottomFaces = faces.filter { ($0.y + $0.height * 0.5) >= midY }
            if !topFaces.isEmpty && !bottomFaces.isEmpty {
                let topHalf = CompositeRect(x: panel.x, y: panel.y, width: panel.width, height: panel.height * 0.5)
                let bottomHalf = CompositeRect(x: panel.x, y: midY, width: panel.width, height: panel.height * 0.5)
                return subdividePanel(topHalf, around: topFaces) + subdividePanel(bottomHalf, around: bottomFaces)
            }
            return [panel]
        }
    }

    private static func resolveTileOverlaps(_ tiles: [CompositeRect]) -> [CompositeRect] {
        guard tiles.count >= 2 else { return tiles }
        var result = tiles
        for i in 0..<result.count {
            for j in (i + 1)..<result.count {
                let a = result[i]
                let b = result[j]
                let inter = intersection(a, b)
                guard inter.width > 0.005 && inter.height > 0.005 else { continue }
                let acx = a.x + a.width * 0.5
                let acy = a.y + a.height * 0.5
                let bcx = b.x + b.width * 0.5
                let bcy = b.y + b.height * 0.5
                if abs(acy - bcy) >= abs(acx - bcx) {
                    // Separate vertically at midpoint.
                    let splitY = (acy + bcy) * 0.5
                    if acy < bcy {
                        result[i].height = max(0.05, splitY - result[i].y)
                        let newTop = max(result[j].y, splitY)
                        result[j].height = max(0.05, (result[j].y + result[j].height) - newTop)
                        result[j].y = newTop
                    } else {
                        result[j].height = max(0.05, splitY - result[j].y)
                        let newTop = max(result[i].y, splitY)
                        result[i].height = max(0.05, (result[i].y + result[i].height) - newTop)
                        result[i].y = newTop
                    }
                } else {
                    // Separate horizontally at midpoint.
                    let splitX = (acx + bcx) * 0.5
                    if acx < bcx {
                        result[i].width = max(0.05, splitX - result[i].x)
                        let newLeft = max(result[j].x, splitX)
                        result[j].width = max(0.05, (result[j].x + result[j].width) - newLeft)
                        result[j].x = newLeft
                    } else {
                        result[j].width = max(0.05, splitX - result[j].x)
                        let newLeft = max(result[i].x, splitX)
                        result[i].width = max(0.05, (result[i].x + result[i].width) - newLeft)
                        result[i].x = newLeft
                    }
                }
            }
        }
        return result
    }

    // MARK: - Panel Classification

    /// Classifies one candidate panel into `.camera`, `.screen`, `.content`, or `.ignore` using
    /// faces, OCR text strips, visual panel metrics, and surrounding layout context.
    public static func classifyPanel(
        rect: CompositeRect,
        faces: [CompositeRegionFaceObservation],
        ocrTexts: [CompositeRegionOCRText],
        metrics: CompositeRegionPanelMetrics? = nil,
        allPanels: [CompositeRect] = []
    ) -> (role: CompositeRegionRole, confidence: Double, label: String?) {
        let area = rect.width * rect.height
        let aspect = rect.height > 0 ? rect.width / rect.height : 1.0
        let invAspect = rect.width > 0 ? rect.height / rect.width : 1.0

        let insideFaces = faces.filter { face in
            faceCenterInside(face.rect, in: rect) || overlapFraction(of: face.rect, inside: rect) >= 0.5
        }
        let insideTexts = ocrTexts.filter { text in
            faceCenterInside(text.rect, in: rect) || overlapFraction(of: text.rect, inside: rect) >= 0.45
        }
        let totalTextChars = insideTexts.reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count }

        // 1. Thin UI chrome / toolbar / name-label strip -> `.ignore`.
        let isHorizontalBar = rect.height <= 0.09 && rect.width >= 0.16 && aspect >= 3.8
        let isVerticalBar = rect.width <= 0.07 && rect.height >= 0.25 && invAspect >= 4.2
        let isSmallLabelStrip = rect.height <= 0.06 && area <= 0.03 && !insideTexts.isEmpty
        if insideFaces.isEmpty && (isHorizontalBar || isVerticalBar || isSmallLabelStrip) {
            let label = isSmallLabelStrip ? "Label" : "Toolbar"
            let conf = insideTexts.isEmpty ? 0.78 : 0.88
            return (.ignore, conf, label)
        }

        // 2. Camera panel: contains a face (excluding a huge screen share with dense text & tiny avatar icon).
        let largestFaceArea = insideFaces.map { $0.rect.width * $0.rect.height }.max() ?? 0
        let looksLikeScreenWithTinyAvatar = area >= 0.52 && totalTextChars >= 24 && largestFaceArea < 0.004
        if !insideFaces.isEmpty && !looksLikeScreenWithTinyAvatar {
            let bestFaceConf = insideFaces.map(\.confidence).max() ?? 0.8
            var conf = 0.72 + 0.18 * min(1.0, max(0.0, bestFaceConf))
            if let metrics {
                if metrics.textureEnergy >= 0.20 && metrics.flatness <= 0.70 {
                    conf = min(0.98, conf + 0.08)
                }
            }
            let speakerName = extractParticipantName(forCameraRect: rect, ocrTexts: ocrTexts)
            let label = speakerName.map { "Camera · \($0)" }
            return (.camera, min(0.99, max(0.5, conf)), label)
        }

        // 3. Screen vs Content: large panel, dense text, or sharp/flat UI content.
        let nonFacePeers = allPanels.filter { peer in
            let peerFaces = faces.filter { faceCenterInside($0.rect, in: peer) }
            let peerThin = (peer.height <= 0.09 && peer.width >= 0.16 && (peer.width / max(1e-6, peer.height)) >= 3.8)
            return peerFaces.isEmpty && !peerThin
        }
        let maxPeerArea = nonFacePeers.map { $0.width * $0.height }.max() ?? area
        let isLargestNonFace = area >= maxPeerArea * 0.85

        let hasDenseText = insideTexts.count >= 2 || totalTextChars >= 16
        let hasScreenMetrics = metrics.map { $0.flatness >= 0.45 || $0.edgeSharpness >= 0.30 } ?? false

        if isLargestNonFace && (area >= 0.18 || hasDenseText || hasScreenMetrics || allPanels.count <= 1) {
            var conf = 0.65
            if hasDenseText { conf += 0.18 }
            if hasScreenMetrics { conf += 0.12 }
            if area >= 0.35 { conf += 0.05 }
            return (.screen, min(0.98, conf), "Screen")
        }

        if area >= 0.06 {
            let conf = (hasDenseText || hasScreenMetrics) ? 0.80 : 0.65
            return (.content, conf, "Content")
        }

        return (.ignore, 0.70, "Ignore")
    }

    private static func extractParticipantName(
        forCameraRect rect: CompositeRect,
        ocrTexts: [CompositeRegionOCRText]
    ) -> String? {
        var bestCandidate: (name: String, score: Double)?

        for item in ocrTexts {
            let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPlausibleParticipantName(raw) else { continue }

            let t = item.rect
            let tMidX = t.x + t.width * 0.5
            let tMidY = t.y + t.height * 0.5

            // Horizontal overlap with camera tile.
            let overlapX = max(0, min(rect.x + rect.width, t.x + t.width) - max(rect.x, t.x))
            let horizMatch = overlapX >= min(t.width, rect.width) * 0.35
                || (tMidX >= rect.x - 0.02 && tMidX <= rect.x + rect.width + 0.02)
            guard horizMatch else { continue }

            // Either in the bottom 32% of the tile, or in a label strip directly below/above within 0.07.
            let insideBottom = tMidY >= rect.y + rect.height * 0.65 && tMidY <= rect.y + rect.height + 0.005
            let justBelow = t.y >= rect.y + rect.height - 0.01 && t.y <= rect.y + rect.height + 0.07
            let justAbove = (t.y + t.height) <= rect.y + 0.01 && (t.y + t.height) >= rect.y - 0.05

            guard insideBottom || justBelow || justAbove else { continue }

            let proximityScore: Double = insideBottom ? 1.0 : (justBelow ? 0.92 : 0.75)
            let score = proximityScore * max(0.3, min(1.0, item.confidence))
            if bestCandidate == nil || score > bestCandidate!.score {
                bestCandidate = (raw, score)
            }
        }
        return bestCandidate?.name
    }

    private static func isPlausibleParticipantName(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 32 else { return false }
        let lower = text.lowercased()
        if uiChromeKeywords.contains(lower) { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(words.count) else { return false }
        // Require at least 2 letters so stray icons / numbers / clocks don't become names.
        let letterCount = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return false }
        return true
    }

    // MARK: - Multi-Sample Stability, Stretch Splitting, & Active Speaker

    private struct SampleClassifiedPanel {
        let role: CompositeRegionRole
        let rect: CompositeRect
        let confidence: Double
        let label: String?
        let highlightScore: Double?
        let mouthOpenRatio: Double?
    }

    private struct EvaluatedSample {
        let timeSeconds: Double
        let panels: [SampleClassifiedPanel]
    }

    /// Runs multi-sample stability filtering, layout-change stretch splitting, and Stage 4 active-speaker
    /// scoring across sampled frame observations.
    public static func analyze(
        samples: [CompositeRegionSampleObservation],
        frameSize: CGSize,
        durationSeconds: Double,
        recordingPath: String = "",
        silenceTrimStart: Double? = nil,
        silenceTrimEnd: Double? = nil,
        minStableSamples: Int = 2,
        hasAudio: Bool = true
    ) -> CompositeRegionDetectionResult {
        let frameW = max(0, Int(frameSize.width.rounded()))
        let frameH = max(0, Int(frameSize.height.rounded()))
        let validDuration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0

        let orderedSamples = samples
            .filter { $0.timeSeconds.isFinite && $0.timeSeconds >= 0 }
            .sorted { $0.timeSeconds < $1.timeSeconds }

        guard !orderedSamples.isEmpty else {
            return CompositeRegionDetectionResult(
                recordingPath: recordingPath,
                frameWidth: frameW,
                frameHeight: frameH,
                durationSeconds: validDuration,
                sampleCount: 0,
                stretches: [],
                silenceTrimStart: silenceTrimStart,
                silenceTrimEnd: silenceTrimEnd,
                hasAudio: hasAudio
            )
        }

        // 1. Evaluate every sample independently.
        let evaluated: [EvaluatedSample] = orderedSamples.map { sample in
            let candidateRects: [CompositeRect]
            if let pre = sample.predetectedPanels, !pre.isEmpty {
                candidateRects = canonicalSort(pre.compactMap(clampedRect))
            } else {
                candidateRects = findCandidatePanels(
                    rowEdgeProfile: sample.rowEdgeProfile,
                    colEdgeProfile: sample.colEdgeProfile,
                    frameSize: frameSize,
                    faceRects: sample.faces.map(\.rect),
                    rowFlatnessProfile: sample.rowFlatnessProfile,
                    colFlatnessProfile: sample.colFlatnessProfile
                )
            }

            let classified: [SampleClassifiedPanel] = candidateRects.map { rect in
                let matchedMetrics = bestMatchingMetrics(for: rect, in: sample.panelMetrics)
                let result = classifyPanel(
                    rect: rect,
                    faces: sample.faces,
                    ocrTexts: sample.ocrTexts,
                    metrics: matchedMetrics,
                    allPanels: candidateRects
                )
                let matchedMouth = sample.faces
                    .filter { faceCenterInside($0.rect, in: rect) || overlapFraction(of: $0.rect, inside: rect) >= 0.5 }
                    .compactMap(\.mouthOpenRatio)
                    .first
                return SampleClassifiedPanel(
                    role: result.role,
                    rect: rect,
                    confidence: result.confidence,
                    label: result.label,
                    highlightScore: matchedMetrics?.borderHighlightScore,
                    mouthOpenRatio: matchedMouth
                )
            }
            return EvaluatedSample(timeSeconds: sample.timeSeconds, panels: classified)
        }

        // 2. Split into contiguous layout stretches (ignoring transient single-sample layout glitches).
        let requiredPersistence = max(1, min(minStableSamples, evaluated.count))
        var groups: [[EvaluatedSample]] = []
        var currentGroup: [EvaluatedSample] = [evaluated[0]]
        var pendingGroup: [EvaluatedSample] = []

        for sample in evaluated.dropFirst() {
            let reference = currentGroup[currentGroup.count - 1]
            if layoutsMatch(reference.panels, sample.panels) {
                // Any brief pending glitch was transient: absorb it into current group as noise (do not split).
                pendingGroup.removeAll()
                currentGroup.append(sample)
            } else {
                if let pendingRef = pendingGroup.last, layoutsMatch(pendingRef.panels, sample.panels) {
                    pendingGroup.append(sample)
                } else {
                    pendingGroup = [sample]
                }
                if pendingGroup.count >= requiredPersistence {
                    if groups.isEmpty && currentGroup.count < requiredPersistence {
                        // Absorb transient opening glitch sample(s) into the first persistent stretch.
                        currentGroup = pendingGroup
                    } else {
                        groups.append(currentGroup)
                        currentGroup = pendingGroup
                    }
                    pendingGroup = []
                }
            }
        }
        // If a tail layout change had fewer remaining samples than requiredPersistence:
        // only start a tail stretch if minStableSamples == 1; otherwise keep it merged with currentGroup.
        if !pendingGroup.isEmpty && requiredPersistence == 1 {
            groups.append(currentGroup)
            currentGroup = pendingGroup
        }
        groups.append(currentGroup)

        // 3. Build each stretch with stability filtering and Stage 4 active-speaker scoring.
        let totalEnd = max(validDuration, evaluated.last?.timeSeconds ?? 0)
        var stretches: [CompositeRegionStretch] = []
        stretches.reserveCapacity(groups.count)

        for (groupIdx, group) in groups.enumerated() {
            let stretchStart: Double = groupIdx == 0 ? 0.0 : group[0].timeSeconds
            let stretchEnd: Double = groupIdx + 1 < groups.count
                ? groups[groupIdx + 1][0].timeSeconds
                : max(stretchStart + 0.001, totalEnd)

            let stableRequired = max(1, min(minStableSamples, group.count))
            let stretch = buildStretch(
                index: groupIdx,
                multiStretch: groups.count > 1,
                startSeconds: stretchStart,
                endSeconds: stretchEnd,
                samples: group,
                minAppearances: stableRequired,
                frameSize: frameSize
            )
            stretches.append(stretch)
        }

        return CompositeRegionDetectionResult(
            recordingPath: recordingPath,
            frameWidth: frameW,
            frameHeight: frameH,
            durationSeconds: validDuration,
            sampleCount: orderedSamples.count,
            stretches: stretches,
            silenceTrimStart: silenceTrimStart,
            silenceTrimEnd: silenceTrimEnd,
            hasAudio: hasAudio
        )
    }

    private struct PanelCluster {
        var role: CompositeRegionRole
        var rects: [CompositeRect]
        var confidences: [Double]
        var labels: [String]
        var highlightScores: [Double]
        var mouthRatios: [Double]

        var meanRect: CompositeRect {
            let n = Double(rects.count)
            guard n > 0 else { return .full }
            return CompositeRect(
                x: rects.reduce(0) { $0 + $1.x } / n,
                y: rects.reduce(0) { $0 + $1.y } / n,
                width: rects.reduce(0) { $0 + $1.width } / n,
                height: rects.reduce(0) { $0 + $1.height } / n
            )
        }
    }

    private static func buildStretch(
        index: Int,
        multiStretch: Bool,
        startSeconds: Double,
        endSeconds: Double,
        samples: [EvaluatedSample],
        minAppearances: Int,
        frameSize: CGSize
    ) -> CompositeRegionStretch {
        var clusters: [PanelCluster] = []

        for sample in samples {
            var matchedClusterIndices: Set<Int> = []
            for panel in sample.panels {
                var bestIdx: Int?
                var bestIoU: Double = 0.58
                for (cIdx, cluster) in clusters.enumerated() where !matchedClusterIndices.contains(cIdx) {
                    guard cluster.role == panel.role else { continue }
                    let score = iou(cluster.meanRect, panel.rect)
                    if score > bestIoU {
                        bestIoU = score
                        bestIdx = cIdx
                    }
                }
                if let idx = bestIdx {
                    matchedClusterIndices.insert(idx)
                    clusters[idx].rects.append(panel.rect)
                    clusters[idx].confidences.append(panel.confidence)
                    if let lbl = panel.label, !lbl.isEmpty {
                        clusters[idx].labels.append(lbl)
                    }
                    if let h = panel.highlightScore, h.isFinite {
                        clusters[idx].highlightScores.append(h)
                    }
                    if let m = panel.mouthOpenRatio, m.isFinite {
                        clusters[idx].mouthRatios.append(m)
                    }
                } else {
                    clusters.append(PanelCluster(
                        role: panel.role,
                        rects: [panel.rect],
                        confidences: [panel.confidence],
                        labels: panel.label.map { [$0] } ?? [],
                        highlightScores: panel.highlightScore.flatMap { $0.isFinite ? [$0] : nil } ?? [],
                        mouthRatios: panel.mouthOpenRatio.flatMap { $0.isFinite ? [$0] : nil } ?? []
                    ))
                }
            }
        }

        // Keep only stable clusters appearing in at least `minAppearances` samples.
        var stableClusters = clusters.filter { $0.rects.count >= minAppearances }
        if stableClusters.isEmpty && !clusters.isEmpty {
            // Fall back to the most frequent cluster(s) so detection never yields empty on erratic input.
            let maxCount = clusters.map(\.rects.count).max() ?? 1
            stableClusters = clusters.filter { $0.rects.count == maxCount }
        }

        // Sort deterministically: screen -> content -> camera -> ignore, then top-left spatial order.
        let roleOrder: [CompositeRegionRole: Int] = [.screen: 0, .content: 1, .camera: 2, .ignore: 3]
        stableClusters.sort { lhs, rhs in
            let lo = roleOrder[lhs.role] ?? 9
            let ro = roleOrder[rhs.role] ?? 9
            if lo != ro { return lo < ro }
            let lr = lhs.meanRect
            let rr = rhs.meanRect
            if abs(lr.y - rr.y) > 0.03 { return lr.y < rr.y }
            return lr.x < rr.x
        }

        var roleCounts: [CompositeRegionRole: Int] = [:]
        var regions: [CompositeDetectedRegion] = []
        let prefix = multiStretch ? "s\(index + 1)-" : ""

        for cluster in stableClusters {
            let count = (roleCounts[cluster.role] ?? 0) + 1
            roleCounts[cluster.role] = count

            let rect = clampedRect(cluster.meanRect) ?? .full
            let pxW = max(1, Int((rect.width * Double(frameSize.width)).rounded()))
            let pxH = max(1, Int((rect.height * Double(frameSize.height)).rounded()))
            let avgConf = cluster.confidences.reduce(0, +) / Double(max(1, cluster.confidences.count))
            let stabilityBoost = Double(cluster.rects.count) / Double(max(1, samples.count))
            let finalConf = min(0.99, max(0.05, avgConf * (0.75 + 0.25 * stabilityBoost)))

            let resolvedLabel: String
            if let ocrNameLabel = mostFrequentLabel(in: cluster.labels, preferNamedCamera: cluster.role == .camera) {
                resolvedLabel = ocrNameLabel
            } else {
                switch cluster.role {
                case .screen: resolvedLabel = count == 1 ? "Screen" : "Screen \(count)"
                case .camera: resolvedLabel = "Camera \(count)"
                case .content: resolvedLabel = count == 1 ? "Content" : "Content \(count)"
                case .ignore: resolvedLabel = "Ignore \(count)"
                }
            }

            let meanHighlight: Double? = cluster.highlightScores.isEmpty
                ? nil
                : (cluster.highlightScores.reduce(0, +) / Double(cluster.highlightScores.count))
            let mouthActivity: Double? = computeMouthActivity(cluster.mouthRatios)

            regions.append(CompositeDetectedRegion(
                id: "\(prefix)\(cluster.role.rawValue)-\(count)",
                role: cluster.role,
                rect: rect,
                pixelSize: CompositePixelSize(width: pxW, height: pxH),
                confidence: finalConf,
                label: resolvedLabel,
                isPresenter: false,
                highlightScore: meanHighlight,
                mouthActivity: mouthActivity
            ))
        }

        // Stage 4 Active-Speaker / Presenter Scoring:
        // 1. Highlight border (primary, most reliable when meeting app draws an active-speaker ring)
        // 2. Mouth movement variance / activity (secondary)
        // 3. Single camera fallback
        let cameraIndices = regions.indices.filter { regions[$0].role == .camera }
        var activeSpeakerID: String?

        if cameraIndices.count == 1 {
            let idx = cameraIndices[0]
            regions[idx].isPresenter = true
            activeSpeakerID = regions[idx].id
        } else if cameraIndices.count > 1 {
            let byHighlight = cameraIndices
                .compactMap { idx -> (idx: Int, score: Double)? in
                    guard let score = regions[idx].highlightScore, score.isFinite else { return nil }
                    return (idx, score)
                }
                .sorted { $0.score > $1.score }

            if let top = byHighlight.first, top.score >= 0.25 {
                let runnerUp = byHighlight.count > 1 ? byHighlight[1].score : 0.0
                if top.score - runnerUp >= 0.10 {
                    regions[top.idx].isPresenter = true
                    activeSpeakerID = regions[top.idx].id
                }
            }

            if activeSpeakerID == nil {
                let byMouth = cameraIndices
                    .compactMap { idx -> (idx: Int, score: Double)? in
                        guard let score = regions[idx].mouthActivity, score.isFinite else { return nil }
                        return (idx, score)
                    }
                    .sorted { $0.score > $1.score }

                if let top = byMouth.first, top.score >= 0.015 {
                    let runnerUp = byMouth.count > 1 ? byMouth[1].score : 0.0
                    if top.score - runnerUp >= 0.005 {
                        regions[top.idx].isPresenter = true
                        activeSpeakerID = regions[top.idx].id
                    }
                }
            }
        }

        return CompositeRegionStretch(
            id: "stretch-\(index + 1)",
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            regions: regions,
            activeSpeakerRegionID: activeSpeakerID
        )
    }

    private static func computeMouthActivity(_ ratios: [Double]) -> Double? {
        guard ratios.count >= 2 else { return nil }
        let mean = ratios.reduce(0, +) / Double(ratios.count)
        let variance = ratios.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(ratios.count)
        let stdDev = sqrt(max(0, variance))
        var deltaSum = 0.0
        for i in 1..<ratios.count {
            deltaSum += abs(ratios[i] - ratios[i - 1])
        }
        let meanDelta = deltaSum / Double(ratios.count - 1)
        return max(stdDev, meanDelta * 0.75)
    }

    private static func mostFrequentLabel(in labels: [String], preferNamedCamera: Bool) -> String? {
        guard !labels.isEmpty else { return nil }
        let filtered: [String]
        if preferNamedCamera {
            let named = labels.filter { $0.contains("·") }
            filtered = named.isEmpty ? labels : named
        } else {
            filtered = labels
        }
        var counts: [String: Int] = [:]
        for label in filtered {
            counts[label, default: 0] += 1
        }
        return counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }?.key
    }

    private static func layoutsMatch(
        _ lhs: [SampleClassifiedPanel],
        _ rhs: [SampleClassifiedPanel]
    ) -> Bool {
        let a = lhs.filter { $0.role != .ignore }
        let b = rhs.filter { $0.role != .ignore }
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }

        var usedB: Set<Int> = []
        for panelA in a {
            var matched = false
            for (idxB, panelB) in b.enumerated() where !usedB.contains(idxB) {
                if panelA.role == panelB.role && iou(panelA.rect, panelB.rect) >= 0.65 {
                    usedB.insert(idxB)
                    matched = true
                    break
                }
            }
            if !matched { return false }
        }
        return true
    }

    // MARK: - Resolution Warnings

    /// Inspects every planned slot in `plan` and flags any region or zoomed focus crop enlarged past `threshold`
    /// (default `1.5×`), accounting for both `source.region.rect` and `plannedSlot.focusRegion`.
    public static func resolutionWarnings(
        for plan: CompositePlan,
        sourceNaturalSizes: [String: CGSize],
        threshold: Double = 1.5
    ) -> [CompositeRegionResolutionWarning] {
        guard threshold.isFinite, threshold > 0 else { return [] }
        var warnings: [CompositeRegionResolutionWarning] = []

        for scene in plan.scenes {
            for plannedSlot in scene.slots {
                if plannedSlot.slot.isHidden || plannedSlot.slot.effectiveOpacity <= 0 {
                    continue
                }
                guard let sourceID = plannedSlot.sourceID,
                      let source = plan.project.source(forID: sourceID) else {
                    continue
                }
                guard let naturalSize = sourceNaturalSizes[sourceID]
                    ?? sourceNaturalSizes[source.path]
                    ?? sourceNaturalSizes[source.resolvedURL().standardizedFileURL.path],
                      naturalSize.width > 0, naturalSize.height > 0 else {
                    continue
                }

                var effectiveW = Double(naturalSize.width)
                var effectiveH = Double(naturalSize.height)
                if let region = source.region {
                    effectiveW *= region.rect.width
                    effectiveH *= region.rect.height
                }
                if let focus = plannedSlot.focusRegion {
                    effectiveW *= focus.width
                    effectiveH *= focus.height
                }
                guard effectiveW > 0, effectiveH > 0 else { continue }

                let targetW = Double(plannedSlot.frameTopLeft.width)
                let targetH = Double(plannedSlot.frameTopLeft.height)
                guard targetW > 0, targetH > 0 else { continue }

                let scaleX = targetW / effectiveW
                let scaleY = targetH / effectiveH
                let scaleFactor: Double
                switch plannedSlot.slot.fit {
                case .fill:
                    scaleFactor = max(scaleX, scaleY)
                case .fit:
                    scaleFactor = min(scaleX, scaleY)
                }

                guard scaleFactor > threshold + 1e-6 else { continue }

                let srcPx = CompositePixelSize(width: max(1, Int(effectiveW.rounded())), height: max(1, Int(effectiveH.rounded())))
                let dstPx = CompositePixelSize(width: max(1, Int(targetW.rounded())), height: max(1, Int(targetH.rounded())))
                let roundedScale = (scaleFactor * 10.0).rounded() / 10.0
                let label = source.label ?? source.role.rawValue.capitalized
                let isFullFrameCamera = source.role == .camera
                    && plannedSlot.frameTopLeft.width >= plan.canvasSize.width * 0.85
                    && plannedSlot.frameTopLeft.height >= plan.canvasSize.height * 0.85

                let message: String
                if isFullFrameCamera {
                    message = "\(label) (\(srcPx.width)×\(srcPx.height)) is enlarged \(String(format: "%.1f", roundedScale))× to fill \(dstPx.width)×\(dstPx.height) and will look soft at full frame."
                } else {
                    message = "\(label) (\(srcPx.width)×\(srcPx.height)) is enlarged \(String(format: "%.1f", roundedScale))× in slot '\(plannedSlot.slot.id)' (\(dstPx.width)×\(dstPx.height)) and may look soft."
                }

                warnings.append(CompositeRegionResolutionWarning(
                    id: "\(scene.sceneID):\(plannedSlot.slot.id):\(sourceID)",
                    sceneID: scene.sceneID,
                    sourceID: sourceID,
                    slotRole: plannedSlot.slot.role,
                    sourcePixelSize: srcPx,
                    targetPixelSize: dstPx,
                    scaleFactor: scaleFactor,
                    message: message
                ))
            }
        }
        return warnings
    }

    // MARK: - Privacy Suggestion (Hide Others)

    /// Returns `true` when `project` has ignored regions that could remain visible in at least one scene
    /// while `hideIgnoredRegions` is currently `false`.
    public static func privacySuggestionActive(in project: CompositeProject) -> Bool {
        guard !project.ignoreRegions.isEmpty, !project.hideIgnoredRegions else {
            return false
        }

        let effectiveScenes: [CompositeScene]
        if project.scenes.isEmpty {
            let focus = project.defaultFocusSourceID()
            let secondary = project.defaultSecondarySourceID(excluding: focus)
            let cam = project.defaultCameraSourceID()
            effectiveScenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: focus,
                    secondarySourceID: secondary,
                    cameraSourceID: cam
                ),
            ]
        } else {
            effectiveScenes = project.scenes
        }

        for scene in effectiveScenes {
            let layout = scene.customLayout ?? project.layout(forID: scene.layoutID)
            let visibleRoles: Set<CompositeSlotRole> = Set((layout?.slots ?? []).filter { !$0.isHidden }.map(\.role))

            var activeSourceIDs: [String] = []
            if visibleRoles.contains(.focus), let id = scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds) {
                activeSourceIDs.append(id)
            }
            if visibleRoles.contains(.secondary), let id = scene.secondarySourceID ?? project.defaultSecondarySourceID(excluding: scene.focusSourceID, at: scene.startSeconds) {
                activeSourceIDs.append(id)
            }
            if visibleRoles.contains(.camera), let id = scene.cameraSourceID ?? project.defaultCameraSourceID(at: scene.startSeconds) {
                activeSourceIDs.append(id)
            }
            if visibleRoles.contains(.background), let id = project.sources.first(where: { $0.role == .background })?.id {
                activeSourceIDs.append(id)
            }

            for sourceID in activeSourceIDs {
                guard let source = project.source(forID: sourceID) else { continue }
                let sourceRect = source.region?.rect ?? .full
                let srcCanon = canonicalPath(source.path)
                for ignore in project.ignoreRegions {
                    guard ignore.sourcePath == source.path || canonicalPath(ignore.sourcePath) == srcCanon else {
                        continue
                    }
                    let inter = intersection(sourceRect, ignore.rect)
                    guard inter.width * inter.height > 1e-6 else { continue }
                    if timeRangesOverlap(
                        aStart: source.region?.startSeconds,
                        aEnd: source.region?.endSeconds,
                        bStart: ignore.startSeconds,
                        bEnd: ignore.endSeconds
                    ) {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Clean-Up Presets

    /// Applies one of the four Plan 81 single-recording clean-up presets using ordinary `CompositeProject` settings.
    public static func applyCleanupPreset(
        _ preset: CompositeCleanupPreset,
        to project: CompositeProject,
        naturalSizes: [String: CGSize] = [:],
        silenceTrim: (start: Double?, end: Double?)? = nil
    ) -> CompositeProject {
        _ = naturalSizes // Preserved in signature for caller parity; warnings are queried via `resolutionWarnings`.
        var updated = project

        if updated.scenes.isEmpty {
            let focusID = updated.defaultFocusSourceID(at: 0)
            let secondaryID = updated.defaultSecondarySourceID(excluding: focusID, at: 0)
            let cameraID = updated.defaultCameraSourceID(at: 0)
            updated.scenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: focusID,
                    secondarySourceID: secondaryID,
                    cameraSourceID: cameraID,
                    transitionIn: .cut
                ),
            ]
        }

        switch preset {
        case .tidy:
            // 1. Enable Hide Others when ignore regions exist.
            if !updated.ignoreRegions.isEmpty {
                updated.hideIgnoredRegions = true
            }

            // 2. Apply silence trim bounds and shift non-title-card stretches BEFORE resolving per-scene layouts
            //    so re-applying Tidy is strictly idempotent and Presenter -> Tidy preserves the opening title card.
            if let silenceTrim {
                let validStart = silenceTrim.start.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                let validEnd = silenceTrim.end.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let usableBounds: Bool
                if let s = validStart, let e = validEnd {
                    usableBounds = s < e
                } else {
                    usableBounds = validStart != nil || validEnd != nil
                }
                if usableBounds {
                    let trimmableSources = updated.sources.filter { !$0.isStillImage }
                    let regionalSources = trimmableSources.filter { $0.region != nil }
                    let referenceSources = regionalSources.isEmpty ? trimmableSources : regionalSources
                    let previousTrimStart = referenceSources
                        .compactMap(\.trimStartSeconds)
                        .filter { $0.isFinite && $0 >= 0 }
                        .min() ?? 0
                    let baseOffset = referenceSources
                        .map(\.offsetSeconds)
                        .filter(\.isFinite)
                        .min() ?? 0

                    for idx in updated.sources.indices where !updated.sources[idx].isStillImage {
                        let dur = updated.sources[idx].durationSeconds
                        if let s = validStart, (dur == nil || s < dur!) {
                            updated.sources[idx].trimStartSeconds = s
                        }
                        if let e = validEnd {
                            let clampedEnd = dur.map { min($0, e) } ?? e
                            let effectiveStart = updated.sources[idx].trimStartSeconds ?? 0
                            if clampedEnd > effectiveStart {
                                updated.sources[idx].trimEndSeconds = clampedEnd
                            }
                        }
                    }

                    if let validStart {
                        // Footage already removed doesn't move anything when the trim passes over it.
                        let removed = referenceSources.first?.removedSeconds(
                            from: min(previousTrimStart, validStart), to: max(previousTrimStart, validStart)) ?? 0
                        let delta = validStart - previousTrimStart - (validStart >= previousTrimStart ? removed : -removed)
                        if abs(delta) > 1e-9 {
                            let eps = 1e-6
                            for idx in updated.scenes.indices {
                                let isCard = updated.scenes[idx].layoutID == "title-card" || updated.scenes[idx].titleCard != nil
                                guard !isCard else { continue }
                                if updated.scenes[idx].startSeconds > baseOffset + eps {
                                    updated.scenes[idx].startSeconds = max(baseOffset, updated.scenes[idx].startSeconds - delta)
                                } else if abs(updated.scenes[idx].startSeconds - baseOffset) <= eps,
                                          let oldDur = updated.scenes[idx].durationSeconds {
                                    updated.scenes[idx].durationSeconds = oldDur - delta
                                }
                            }

                            // Notes fixed to the output move with the scenes. Ones in the trimmed part go.
                            updated.annotations = updated.annotations.compactMap { annotation in
                                guard annotation.anchor.isCanvas, annotation.startSeconds >= baseOffset - eps else { return annotation }
                                var moved = annotation
                                moved.startSeconds = max(baseOffset, 0, annotation.startSeconds - delta)
                                moved.endSeconds = annotation.endSeconds - delta
                                return moved.endSeconds > moved.startSeconds + eps ? moved : nil
                            }

                            // Drop any non-title-card leading stretch collapsed to <= 0 duration by the trim.
                            let nonCardIndices = updated.scenes.indices.filter { idx in
                                updated.scenes[idx].layoutID != "title-card" && updated.scenes[idx].titleCard == nil
                            }
                            if nonCardIndices.count > 1 {
                                var dropIndices: Set<Int> = []
                                for pos in 0..<(nonCardIndices.count - 1) {
                                    let idx = nonCardIndices[pos]
                                    let nextIdx = nonCardIndices[pos + 1]
                                    let scene = updated.scenes[idx]
                                    let nextStart = updated.scenes[nextIdx].startSeconds
                                    let collapsedByNext = nextStart <= scene.startSeconds + eps
                                    let collapsedByDuration = scene.durationSeconds.map { $0 <= eps } ?? false
                                    if collapsedByNext || collapsedByDuration {
                                        dropIndices.insert(idx)
                                    }
                                }
                                if !dropIndices.isEmpty {
                                    updated.scenes = updated.scenes.enumerated()
                                        .filter { !dropIndices.contains($0.offset) }
                                        .map(\.element)
                                }
                            }
                            // Also guard against a single remaining scene with non-positive explicit duration.
                            for idx in updated.scenes.indices {
                                if let dur = updated.scenes[idx].durationSeconds, dur <= eps {
                                    updated.scenes[idx].durationSeconds = nil
                                }
                            }
                        }
                    }
                }
            }

            // 3. Select clean Presenter / Screen / Camera layout per scene using master->native time resolution.
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingFocus = updated.scenes[idx].focusSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    return id
                }
                let focusID = existingFocus ?? updated.defaultFocusSourceID(at: t)
                let cameraID = existingCamera ?? updated.defaultCameraSourceID(at: t)
                let hasDistinctFocus = focusID != nil && focusID != cameraID
                updated.scenes[idx].focusSourceID = hasDistinctFocus ? focusID : nil
                updated.scenes[idx].cameraSourceID = cameraID
                updated.scenes[idx].secondarySourceID = hasDistinctFocus
                    ? updated.defaultSecondarySourceID(excluding: focusID, at: t)
                    : nil
                updated.scenes[idx].customLayout = nil
                if hasDistinctFocus && cameraID != nil {
                    updated.scenes[idx].layoutID = "presenter"
                } else if hasDistinctFocus {
                    updated.scenes[idx].layoutID = "screen"
                } else if cameraID != nil {
                    updated.scenes[idx].layoutID = "camera"
                }
            }

            // 4. Clean the voice on the primary audio carrier.
            var cleanVoice = AudioEdits()
            cleanVoice.voiceMode = .isolate
            cleanVoice.noiseReduction = 0.5
            cleanVoice.normalizeLoudness = true

            if let primaryID = updated.audio.primaryVoiceSourceID,
               let idx = updated.sources.firstIndex(where: { $0.id == primaryID }) {
                updated.sources[idx].audioEdits = cleanVoice
            } else if let idx = updated.sources.firstIndex(where: {
                ($0.hasAudio || $0.role == .voice) && $0.audioDuplicateOfSourceID == nil && !$0.isStillImage
            }) {
                updated.sources[idx].audioEdits = cleanVoice
                updated.audio.primaryVoiceSourceID = updated.sources[idx].id
            }

        case .presenter:
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingFocus = updated.scenes[idx].focusSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    return id
                }
                let focusID = existingFocus ?? updated.defaultFocusSourceID(at: t)
                let cameraID = existingCamera ?? updated.defaultCameraSourceID(at: t)
                let hasDistinctFocus = focusID != nil && focusID != cameraID
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].focusSourceID = hasDistinctFocus ? focusID : nil
                updated.scenes[idx].cameraSourceID = cameraID
                if hasDistinctFocus {
                    updated.scenes[idx].layoutID = "presenter"
                } else if cameraID != nil {
                    updated.scenes[idx].layoutID = "camera"
                } else {
                    updated.scenes[idx].layoutID = "presenter"
                }
            }

            // Insert an opening title card when the project does not already open with one.
            let startsWithCard = updated.scenes.first.map {
                $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
            } ?? false
            if !startsWithCard {
                let speakerLabel = updated.sources
                    .first(where: { $0.role == .camera && $0.region?.isPresenter == true })?.label
                    ?? updated.sources.first(where: { $0.role == .camera })?.label
                let speakerName: String? = speakerLabel.flatMap { raw in
                    if let dotRange = raw.range(of: "·") {
                        let trimmed = raw[dotRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? nil : trimmed
                    }
                    return nil
                }
                let card = CompositeTitleCard(
                    title: updated.name,
                    speaker: speakerName,
                    background: .gradient(topHex: "#101828", bottomHex: "#1D2939"),
                    presetID: TextPreset.openingTitle.rawValue
                )
                updated = updated.insertingTitleCard(
                    card,
                    at: 0,
                    durationSeconds: 3.0,
                    transitionIn: .cut,
                    shiftTimeline: true
                )
            }

        case .screenOnly:
            let screenOnlyLayout = CompositeLayout(
                id: "screen-only",
                name: "Screen Only",
                number: 0,
                slots: [
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fit,
                        hasShadow: false,
                        zOrder: 0
                    ),
                ]
            )
            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == screenOnlyLayout.id }) {
                updated.customLayouts[existingIdx] = screenOnlyLayout
            } else {
                updated.customLayouts.append(screenOnlyLayout)
            }

            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let screenOrContent = updated.sources.first(where: {
                    ($0.role == .screen || $0.role == .content) && updated.isSourceActive($0, at: t)
                })?.id ?? updated.defaultFocusSourceID(at: t)
                updated.scenes[idx].layoutID = screenOnlyLayout.id
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].focusSourceID = screenOrContent
                updated.scenes[idx].cameraSourceID = nil
            }

        case .talkingHead:
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let cameraID = updated.scenes[idx].cameraSourceID
                    ?? updated.defaultCameraSourceID(at: t)
                    ?? updated.defaultCameraSourceID(at: nil)
                updated.scenes[idx].layoutID = "camera"
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].cameraSourceID = cameraID
                updated.scenes[idx].focusSourceID = nil
            }
        }

        return updated
    }

    // MARK: - Pure Geometry Utilities

    internal static func clampedRect(_ rect: CompositeRect) -> CompositeRect? {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return nil
        }
        let x1 = min(1.0, max(0.0, rect.x))
        let y1 = min(1.0, max(0.0, rect.y))
        let x2 = min(1.0, max(x1, rect.x + rect.width))
        let y2 = min(1.0, max(y1, rect.y + rect.height))
        let w = x2 - x1
        let h = y2 - y1
        guard w > 1e-4, h > 1e-4 else { return nil }
        return CompositeRect(x: x1, y: y1, width: w, height: h)
    }

    internal static func intersection(_ a: CompositeRect, _ b: CompositeRect) -> CompositeRect {
        let minX = max(a.x, b.x)
        let minY = max(a.y, b.y)
        let maxX = min(a.x + a.width, b.x + b.width)
        let maxY = min(a.y + a.height, b.y + b.height)
        return CompositeRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    public static func iou(_ a: CompositeRect, _ b: CompositeRect) -> Double {
        let inter = intersection(a, b)
        let interArea = inter.width * inter.height
        guard interArea > 0 else { return 0 }
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }

    private static func overlapFraction(of inner: CompositeRect, inside outer: CompositeRect) -> Double {
        let innerArea = inner.width * inner.height
        guard innerArea > 0 else { return 0 }
        let inter = intersection(inner, outer)
        return (inter.width * inter.height) / innerArea
    }

    private static func faceCenterInside(_ face: CompositeRect, in panel: CompositeRect) -> Bool {
        let cx = face.x + face.width * 0.5
        let cy = face.y + face.height * 0.5
        return cx >= panel.x && cx <= panel.x + panel.width
            && cy >= panel.y && cy <= panel.y + panel.height
    }

    private static func bestMatchingMetrics(
        for rect: CompositeRect,
        in metrics: [CompositeRegionPanelMetrics]
    ) -> CompositeRegionPanelMetrics? {
        var best: (CompositeRegionPanelMetrics, Double)?
        for item in metrics {
            let score = iou(rect, item.rect)
            if score >= 0.45, (best == nil || score > best!.1) {
                best = (item, score)
            }
        }
        return best?.0
    }

    private static func canonicalSort(_ rects: [CompositeRect]) -> [CompositeRect] {
        rects.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 0.03 { return lhs.y < rhs.y }
            return lhs.x < rhs.x
        }
    }

    private static func canonicalPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).standardizedFileURL.path
    }

    private static func timeRangesOverlap(
        aStart: Double?,
        aEnd: Double?,
        bStart: Double?,
        bEnd: Double?
    ) -> Bool {
        let s1 = aStart ?? 0.0
        let e1 = aEnd ?? Double.infinity
        let s2 = bStart ?? 0.0
        let e2 = bEnd ?? Double.infinity
        return max(s1, s2) < min(e1, e2) - 1e-6
    }
}
