import CoreGraphics
import CoreMedia
import Foundation

/// Pure input snapshot for `EditSummaryGenerator` (`UX-004`, `UXP-3`).
///
/// Contains only committed Core-side edit state plus optional source metadata supplied by the caller
/// (`sourceSize` for crop pixel dimensions, `sourceDuration` for timeline segment breakdown, and
/// `selectedEQPreset` when an equaliser curve was started from a named preset and later modified).
/// Nothing in this model is persisted separately; summaries are always derived on demand.
public struct EditSummaryInput: Sendable {
    public var grade: Grade
    public var moments: ClipMoments
    public var sourceSize: CGSize?
    public var sourceDuration: Double?
    public var selectedEQPreset: AudioEQPreset?
    /// The input settings the file starts with. A log clip's own profile isn't an edit, so callers that know the
    /// file pass this; without it, Display and Folder Default count as untouched.
    public var sourceDefault: EditState.SourceDefault

    public init(
        grade: Grade = Grade(),
        moments: ClipMoments = ClipMoments(),
        sourceSize: CGSize? = nil,
        sourceDuration: Double? = nil,
        selectedEQPreset: AudioEQPreset? = nil,
        sourceDefault: EditState.SourceDefault = EditState.SourceDefault()
    ) {
        self.grade = grade
        self.moments = moments
        self.sourceSize = sourceSize
        self.sourceDuration = sourceDuration
        self.selectedEQPreset = selectedEQPreset
        self.sourceDefault = sourceDefault
    }
}

/// Edit sections whose collapsed-header summaries are blank (`nil`) at factory default (`UX-004`, `UXP-3`).
///
/// Raw values match the stable `LuttySectionRegistry` identifiers used by `openInspectorSection(_:)`,
/// except `.timeline`, which identifies the timeline surface.
public enum EditSummarySection: String, CaseIterable, Identifiable, Hashable, Sendable {
    // Styles tab
    case styleLibrary = "styles.library"
    case styleLayers = "styles.layers"
    case adjustments = "styles.controls"
    case sourceAndRecipes = "styles.source"

    // Picture tab
    case cropAndFraming = "picture.crop"
    case perspectiveAndLens = "picture.geometry"
    case retouch = "picture.retouch"
    case depthEffects = "picture.depth"
    case stabilisation = "picture.stabilisation"

    // Audio tab
    case audioTrack = "audio.track"
    case loudness = "audio.level"
    case equaliser = "audio.equalizer"
    case audioCleanup = "audio.cleanup"

    // Text tab
    case textLayers = "text.layers"

    // Video & Timeline
    case timeline = "timeline"
    case moments = "media.moments"
    case videoTransitions = "video.transitions"
    case videoMotion = "video.motion"
    case videoFX = "video.fx"

    public var id: String { rawValue }

    /// Owning tab/history scope for this section, used for rail edited markers.
    public var scope: EditScope {
        switch self {
        case .styleLibrary, .styleLayers, .adjustments, .sourceAndRecipes:
            .styles
        case .cropAndFraming, .perspectiveAndLens, .retouch, .depthEffects:
            .picture
        case .audioTrack, .loudness, .equaliser, .audioCleanup:
            .audio
        case .textLayers:
            .text
        case .stabilisation, .timeline, .moments, .videoTransitions, .videoMotion, .videoFX:
            .timeline
        }
    }
}

/// Configuration sections that have no neutral state and therefore always show their current value
/// (`UX-004`, `UXP-3`).
public enum ConfigurationSectionSummaryInput: Equatable, Hashable, Sendable {
    /// Media or Batch Selection section, e.g. `"3 of 6"`, `"0 of 6"`, `"Empty"`.
    case selection(selected: Int, total: Int)
    /// Media Library section, e.g. `"6 files"`, `"12 of 240 shown"`, `"Empty"`.
    case library(shown: Int, total: Int, isFiltered: Bool)
    /// Media Search & Filter section, e.g. `"All files"`, `"Filtered · 12 of 240"`.
    case searchAndFilter(activeFilterLabels: [String], shown: Int, total: Int)
    /// Export Presets section, e.g. `"Instagram Feed 4:5"`.
    case exportPreset(title: String)
    /// Export Output Settings section, e.g. `"Current file · Fill Frame (crop)"`.
    case exportSettings(scopeLabel: String, framingLabel: String? = nil, destinationLabel: String? = nil)
    /// Batch scope/apply header, e.g. `"Selected files (3)"`, `"No selection"`.
    case batchScope(scopeLabel: String, detail: String? = nil)
    /// Record Sources section, e.g. `"FaceTime Camera · Mic"`, `"No sources"`.
    case recordSources(activeSourceNames: [String])
    /// Unify Template section, e.g. `"Travel Reel"`.
    case unifyTemplate(title: String)
    /// Unify Format section, e.g. `"9:16 · 1080 × 1920"`.
    case unifyFormat(aspectLabel: String, dimensionsLabel: String? = nil)
    /// Settings › Appearance section, e.g. `"Near Black"`, `"Graphite"`.
    case appearance(title: String)
    /// Help › Tutorials section, e.g. `"9 guides"`, `"3 of 9 done"`.
    case tutorials(completed: Int = 0, total: Int)
    /// Generic configuration section: joins `values` with `" · "` and falls back to `fallback` when empty.
    case custom(values: [String], fallback: String)
}

/// A formatted `"value · value"` summary together with its full untruncated tooltip text (`UX-004`).
///
/// `text` is guaranteed to fit within `maxLength` characters (using `" · +N"` overflow across multiple
/// items and Unicode middle truncation `"…"` when a single item alone exceeds `maxLength`). Callers
/// rendering inside narrow pixel columns should still apply middle truncation and expose `fullText`
/// in tooltips and accessibility descriptions.
public struct FormattedSummary: Equatable, Hashable, Sendable {
    public let text: String
    public let fullText: String
    public let overflowCount: Int

    public init(text: String, fullText: String, overflowCount: Int = 0) {
        self.text = text
        self.fullText = fullText
        self.overflowCount = max(0, overflowCount)
    }

    public var isTruncated: Bool { text != fullText }
}

/// One clickable segment of the compact Edits summary line (`UX-004`, `UXP-3`).
///
/// The same segment list feeds the editing-tab Edits line, the inspector info area's Applied slot,
/// Export (`"Edits: …"`), Multi captions, and Batch rows. Clicking a segment jumps
/// to `sectionID` via `openInspectorSection(_:)`.
public struct EditSummarySegment: Identifiable, Equatable, Hashable, Sendable {
    public let title: String
    public let sectionID: String
    public let scope: EditScope

    public var id: String { "\(sectionID):\(title)" }

    public init(title: String, sectionID: String, scope: EditScope) {
        self.title = title
        self.sectionID = sectionID
        self.scope = scope
    }

    public init(title: String, section: EditSummarySection) {
        self.title = title
        self.sectionID = section.rawValue
        self.scope = section.scope
    }
}

/// Complete derived Edits-line projection for one file (`UX-004`, `UXP-3`).
public struct EditsLineSummary: Equatable, Hashable, Sendable {
    /// Every non-default edit segment in canonical display order.
    public let segments: [EditSummarySegment]
    /// Prefix of `segments` that fits within the character budget (leaving room for `"+N"` when overflowing).
    public let visibleSegments: [EditSummarySegment]
    /// Number of trailing segments folded into `"+N"`, or `0` when all segments fit.
    public let overflowCount: Int
    /// Compact `" · "`-joined string within the character budget (empty when unedited).
    public let text: String
    /// Full untruncated `" · "`-joined string for tooltips, Export, Multi, and Batch (empty when unedited).
    public let fullText: String

    public var isEmpty: Bool { segments.isEmpty }

    /// Owning `EditScope` values for every active edit segment (drives rail edited dots).
    public var editedScopes: Set<EditScope> { Set(segments.map(\.scope)) }

    public init(
        segments: [EditSummarySegment],
        visibleSegments: [EditSummarySegment],
        overflowCount: Int,
        text: String,
        fullText: String
    ) {
        self.segments = segments
        self.visibleSegments = visibleSegments
        self.overflowCount = max(0, overflowCount)
        self.text = text
        self.fullText = fullText
    }
}

/// Pure derived summary generator over committed Lutty edits and section configurations (`UX-004`, `UXP-3`).
///
/// Rules enforced across all outputs:
/// 1. Edit sections return `nil` at their factory default so non-nil always means `"changed here"`.
/// 2. Configuration sections always return a non-empty current value.
/// 3. Values join with `" · "` (`U+00B7`), cap to `maxLength` characters (default `40`) with `"+N"`
///    overflow, and apply Unicode middle truncation (`"…"`) when a single item exceeds `maxLength`.
/// 4. All display strings use British English (`en-GB`) and `UX-001`/`UX-002` approved glossary terms.
public enum EditSummaryGenerator {
    /// Standard character cap for collapsed-header summaries and compact Edits lines (`UX-004`).
    public static let defaultMaxLength = 40

    /// Canonical separator between summary values.
    public static let valueSeparator = " · "

    private static let minusSign = "−" // U+2212
    private static let multiplicationSign = "×" // U+00D7
    private static let ellipsis = "…" // U+2026

    // MARK: - Collapsed-header summaries: Edit sections (blank/nil at default)

    /// Returns the compact collapsed-header summary string for `section`, or `nil` when at default.
    public static func sectionSummary(
        for section: EditSummarySection,
        in input: EditSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> String? {
        formattedSectionSummary(for: section, in: input, maxLength: maxLength)?.text
    }

    /// Returns both compact and full tooltip text for `section`, or `nil` when at default.
    public static func formattedSectionSummary(
        for section: EditSummarySection,
        in input: EditSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> FormattedSummary? {
        let parts = rawParts(for: section, in: input)
        return formatValues(parts, maxLength: maxLength)
    }

    /// Returns a map of every modified edit section to its compact summary string.
    public static func activeSectionSummaries(
        in input: EditSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> [EditSummarySection: String] {
        var result: [EditSummarySection: String] = [:]
        for section in EditSummarySection.allCases {
            if let summary = sectionSummary(for: section, in: input, maxLength: maxLength) {
                result[section] = summary
            }
        }
        return result
    }

    // MARK: - Collapsed-header summaries: Configuration sections (always non-empty)

    /// Always returns a non-empty compact summary string for a configuration section (`UXP-3`).
    public static func configurationSummary(
        for input: ConfigurationSectionSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> String {
        formattedConfigurationSummary(for: input, maxLength: maxLength).text
    }

    /// Always returns a non-empty `FormattedSummary` (compact + full tooltip text) for a configuration section.
    public static func formattedConfigurationSummary(
        for input: ConfigurationSectionSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> FormattedSummary {
        let (parts, fallback) = configurationParts(for: input)
        if let formatted = formatValues(parts, maxLength: maxLength) {
            return formatted
        }
        let safeFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFallback = safeFallback.isEmpty ? "Default" : safeFallback
        return formatValues([resolvedFallback], maxLength: maxLength)
            ?? FormattedSummary(text: resolvedFallback, fullText: resolvedFallback)
    }

    // MARK: - Compact Edits summary line & edited scopes

    /// Produces the ordered, clickable Edits-line segments and formatted string for one file (`UX-004`).
    ///
    /// Empty (`isEmpty == true`, `text == ""`) when the file has no committed edits.
    public static func editsLine(
        for input: EditSummaryInput,
        maxLength: Int = defaultMaxLength
    ) -> EditsLineSummary {
        let segments = editSegments(for: input)
        return formatSegments(segments, maxLength: maxLength)
    }

    /// Returns the set of owning `EditScope` tabs that have non-default committed edits (for rail dots).
    public static func editedScopes(for input: EditSummaryInput) -> Set<EditScope> {
        var scopes = Set<EditScope>()
        for section in EditSummarySection.allCases where !rawParts(for: section, in: input).isEmpty {
            scopes.insert(section.scope)
        }
        if input.grade.reelCover != nil {
            scopes.insert(.timeline)
        }
        return scopes
    }

    /// True when the file carries any non-default committed edit.
    public static func isEdited(_ input: EditSummaryInput) -> Bool {
        !editedScopes(for: input).isEmpty
    }

    // MARK: - Approved en-GB glossary helpers (`UX-002`)

    /// Approved en-GB display title for `AutoMode` under **Normalise Source** (`UX-002`).
    public static func normaliseSourceTitle(for mode: AutoMode) -> String {
        switch mode {
        case .folderDefault: "Folder Default"
        case .auto: "Exposure & White Balance"
        case .color: "Colour Only"
        case .tone: "Tone Only"
        case .off: "Off"
        }
    }

    // MARK: - Pure value & segment formatting (`<= 40` chars, `" · "`, `"+N"`, middle truncation)

    /// Joins non-empty `values` with `" · "`, capping to `maxLength` characters with `"+N"` overflow
    /// and Unicode middle truncation (`"…"`) when a single item exceeds `maxLength`.
    /// Returns `nil` when `values` contains no non-empty strings.
    public static func formatValues(
        _ values: [String],
        maxLength: Int = defaultMaxLength
    ) -> FormattedSummary? {
        let cleaned = values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }

        let limit = max(1, maxLength)
        let full = cleaned.joined(separator: valueSeparator)

        if full.count <= limit {
            return FormattedSummary(text: full, fullText: full, overflowCount: 0)
        }

        if cleaned.count == 1 {
            return FormattedSummary(
                text: middleTruncate(cleaned[0], to: limit),
                fullText: full,
                overflowCount: 0
            )
        }

        // Fit as many complete leading values as possible alongside " · +N".
        for visibleCount in stride(from: cleaned.count - 1, through: 1, by: -1) {
            let overflow = cleaned.count - visibleCount
            let suffix = "\(valueSeparator)+\(overflow)"
            let candidate = cleaned.prefix(visibleCount).joined(separator: valueSeparator) + suffix
            if candidate.count <= limit {
                return FormattedSummary(text: candidate, fullText: full, overflowCount: overflow)
            }
        }

        // Even the first value + " · +N" exceeds limit: middle-truncate the first value to keep "+N".
        let overflow = cleaned.count - 1
        let suffix = "\(valueSeparator)+\(overflow)"
        let budgetForFirst = limit - suffix.count
        if budgetForFirst >= 3 {
            let truncated = middleTruncate(cleaned[0], to: budgetForFirst)
            return FormattedSummary(text: truncated + suffix, fullText: full, overflowCount: overflow)
        }

        return FormattedSummary(
            text: middleTruncate(cleaned[0], to: limit),
            fullText: full,
            overflowCount: overflow
        )
    }

    /// Formats clickable `EditSummarySegment` items using the same `" · "` and `"+N"` budget rules.
    public static func formatSegments(
        _ segments: [EditSummarySegment],
        maxLength: Int = defaultMaxLength
    ) -> EditsLineSummary {
        let cleaned = segments.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleaned.isEmpty else {
            return EditsLineSummary(segments: [], visibleSegments: [], overflowCount: 0, text: "", fullText: "")
        }

        let titles = cleaned.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let formatted = formatValues(titles, maxLength: maxLength) else {
            return EditsLineSummary(segments: [], visibleSegments: [], overflowCount: 0, text: "", fullText: "")
        }

        let visibleCount = max(1, cleaned.count - formatted.overflowCount)
        return EditsLineSummary(
            segments: cleaned,
            visibleSegments: Array(cleaned.prefix(visibleCount)),
            overflowCount: formatted.overflowCount,
            text: formatted.text,
            fullText: formatted.fullText
        )
    }

    /// Middle-truncates `text` to at most `maxLength` characters using a Unicode ellipsis (`"…"`).
    ///
    /// Callers rendering inside narrow SwiftUI layouts may also apply `.truncationMode(.middle)`
    /// for proportional pixel width clamping and display `fullText` in the control's tooltip.
    public static func middleTruncate(_ text: String, to maxLength: Int) -> String {
        let limit = max(0, maxLength)
        guard limit > 0 else { return "" }
        guard text.count > limit else { return text }
        if limit == 1 { return ellipsis }
        if limit == 2 { return String(text.prefix(1)) + ellipsis }

        let headCount = limit / 2
        let tailCount = limit - 1 - headCount
        let rawHead = String(text.prefix(headCount))
        let rawTail = String(text.suffix(tailCount))
        let trimmedHead = rawHead.trimmingCharacters(in: .whitespaces)
        let trimmedTail = rawTail.trimmingCharacters(in: .whitespaces)
        if !trimmedHead.isEmpty && !trimmedTail.isEmpty {
            return trimmedHead + ellipsis + trimmedTail
        }
        return rawHead + ellipsis + rawTail
    }

    // MARK: - Edit section extraction

    private static func rawParts(for section: EditSummarySection, in input: EditSummaryInput) -> [String] {
        let grade = input.grade
        switch section {
        case .styleLibrary:
            return styleLibraryParts(grade)
        case .styleLayers:
            return styleLayersParts(grade)
        case .adjustments:
            return adjustmentsParts(grade)
        case .sourceAndRecipes:
            return sourceAndRecipesParts(grade, default: input.sourceDefault)
        case .cropAndFraming:
            return cropAndFramingParts(grade, sourceSize: input.sourceSize)
        case .perspectiveAndLens:
            return perspectiveAndLensParts(grade.geometry)
        case .retouch:
            return retouchParts(grade)
        case .depthEffects:
            return depthEffectsParts(grade.picture)
        case .stabilisation:
            return stabilisationParts(grade.stabilisation)
        case .audioTrack:
            return audioTrackParts(grade.audio)
        case .loudness:
            return loudnessParts(grade.audio)
        case .equaliser:
            return equaliserParts(grade.audio, selectedPreset: input.selectedEQPreset)
        case .audioCleanup:
            return audioCleanupParts(grade.audio)
        case .textLayers:
            return textLayersParts(grade.textOverlays)
        case .timeline:
            return timelineParts(grade.timeline, sourceDuration: input.sourceDuration)
        case .moments:
            return momentsParts(input.moments)
        case .videoTransitions:
            return videoTransitionsParts(grade.timeline)
        case .videoMotion:
            return videoMotionParts(grade.clipMotion)
        case .videoFX:
            return videoFXParts(grade.videoFX)
        }
    }

    private static func videoTransitionsParts(_ timeline: TimelineEdits) -> [String] {
        let active = timeline.transitions.filter(\.isActive)
        guard !active.isEmpty else { return [] }
        if active.count == 1, let only = active.first {
            if only.duration > 0 {
                return [only.kind.displayName]
            }
            if abs(only.audioSplitOffset) > 0.001 {
                return [only.audioSplitOffset < 0 ? "J-Cut" : "L-Cut"]
            }
        }
        return ["\(active.count) transitions"]
    }

    private static func videoMotionParts(_ motion: ClipMotion) -> [String] {
        guard !motion.isNeutral else { return [] }
        if motion.preset != .none {
            return [motion.preset.displayName]
        }
        let count = motion.allKeyframeTimes.count
        return [count > 0 ? "\(count) keyframes" : "Custom Motion"]
    }

    private static func videoFXParts(_ spans: [VideoFXSpan]) -> [String] {
        let active = spans.filter(\.enabled)
        guard !active.isEmpty else { return [] }
        if active.count == 1, let only = active.first {
            return [only.kind.displayName]
        }
        return ["\(active.count) FX"]
    }

    private static func activeStyleLayers(in grade: Grade) -> [StyleLayerDecision] {
        grade.styleLayers.filter { $0.enabled && $0.hasActiveContent }
    }

    private static func isBrushOrAdjustmentLayer(_ layer: StyleLayerDecision) -> Bool {
        layer.isAdjustmentLayer || layer.mask.usesBrush
    }

    private static func styleLibraryParts(_ grade: Grade) -> [String] {
        let wholeCreativeLayers = activeStyleLayers(in: grade).filter { !$0.isAdjustmentLayer && $0.mask == .whole }
        if !wholeCreativeLayers.isEmpty {
            if wholeCreativeLayers.count == 1, let only = wholeCreativeLayers.first {
                var parts = [only.name]
                if only.strength < 0.995 {
                    parts.append(unsignedPercent(only.strength))
                }
                return parts
            }
            return wholeCreativeLayers.map(\.name)
        }

        if let look = grade.look, look.stockLook != .natural {
            var parts = [look.title]
            if grade.strength < 0.995 {
                parts.append(unsignedPercent(grade.strength))
            }
            return parts
        }

        if let unresolved = grade.unresolvedCreativeStyle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !unresolved.isEmpty {
            return [unresolved]
        }

        return []
    }

    private static func styleLayersParts(_ grade: Grade) -> [String] {
        let active = activeStyleLayers(in: grade)
        guard !active.isEmpty else { return [] }

        if active.count == 1, let only = active.first {
            var parts = [only.name]
            if only.strength < 0.995 {
                parts.append(unsignedPercent(only.strength))
            }
            if only.mask == .smart {
                parts.append(only.smartMask?.kind.title ?? "Smart Mask")
            } else if only.mask.usesBrush && !only.isAdjustmentLayer {
                parts.append("Brush")
            }
            return parts
        }

        let wholeCreative = active.filter { !$0.isAdjustmentLayer && $0.mask == .whole }
        let brushes = active.filter(isBrushOrAdjustmentLayer)
        if wholeCreative.count == 1, brushes.count == active.count - 1 {
            return [
                wholeCreative[0].name,
                plural(brushes.count, singular: "brush", plural: "brushes"),
            ]
        }
        if brushes.count == active.count {
            return [plural(brushes.count, singular: "brush", plural: "brushes")]
        }
        return [plural(active.count, singular: "layer", plural: "layers")]
    }

    private static func adjustmentsParts(_ grade: Grade) -> [String] {
        let p = grade.picture.withoutDepth
        var parts: [String] = []

        if p.exposure != 0 { parts.append("\(signedDecimal(p.exposure)) EV") }
        if p.contrast != 0 { parts.append("Contrast \(signedPercent(p.contrast))") }
        if p.brilliance != 0 { parts.append("Brilliance \(signedPercent(p.brilliance))") }
        if p.highlights != 0 { parts.append("Highlights \(signedPercent(p.highlights))") }
        if p.shadows != 0 { parts.append("Shadows \(signedPercent(p.shadows))") }
        if p.blackPoint != 0 { parts.append("Black Point \(signedPercent(p.blackPoint))") }
        if p.warmth != 0 { parts.append("Warmth \(signedPercent(p.warmth))") }
        if p.tint != 0 { parts.append("Tint \(signedPercent(p.tint))") }
        if p.saturation != 0 { parts.append("Saturation \(signedPercent(p.saturation))") }
        if p.vibrance != 0 { parts.append("Vibrance \(signedPercent(p.vibrance))") }
        if !p.rgb.isIdentity { parts.append("Colour Balance") }
        if !p.colours.isEmpty {
            parts.append(p.colours.count == 1 ? "Selective Colour" : "\(p.colours.count) Selective Colours")
        }
        if p.hasBrightnessCurve { parts.append("Brightness Curve") }
        if p.definition != 0 { parts.append("Definition \(unsignedPercent(p.definition))") }
        if p.noiseReduction != 0 { parts.append("Noise Reduction \(unsignedPercent(p.noiseReduction))") }
        if p.temporalNoiseReduction && p.noiseReduction != 0 { parts.append("Temporal Denoise") }
        if p.sharpness != 0 { parts.append("Sharpness \(unsignedPercent(p.sharpness))") }
        if p.vignette != 0 { parts.append("Vignette \(unsignedPercent(p.vignette))") }
        if p.motionBlur != 0 { parts.append("Motion Blur \(unsignedPercent(p.motionBlur))") }

        if !grade.shotGrades.isEmpty {
            parts.append(plural(grade.shotGrades.count, singular: "shot grade", plural: "shot grades"))
        }

        if let match = grade.shotMatch, match.options.enabled {
            if let summary = match.reference.sourceSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
               !summary.isEmpty {
                parts.append("Matched: \(summary)")
            } else {
                parts.append("Shot Match")
            }
        }

        return parts
    }

    private static func sourceAndRecipesParts(
        _ grade: Grade,
        default untouched: EditState.SourceDefault
    ) -> [String] {
        var parts: [String] = []
        if grade.input != untouched.input {
            parts.append(grade.input.title)
        }
        if let technical = grade.technicalLook {
            parts.append(technical.title)
        } else if let unresolved = grade.unresolvedTechnicalStyle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !unresolved.isEmpty {
            parts.append(unresolved)
        } else if grade.input.isSceneReferred && grade.rendering != .standard {
            parts.append(grade.rendering.title)
        }

        if !untouched.matches(grade.autoMode, input: grade.input) {
            if grade.autoMode == .off {
                parts.append("Normalise Off")
            } else {
                parts.append(normaliseSourceTitle(for: grade.autoMode))
            }
        }

        return parts
    }

    private static func hasActiveCrop(_ grade: Grade) -> Bool {
        if grade.crop != .original || grade.customCropRatio != nil { return true }
        if let rect = grade.cropRectangle, CropGeometry.isValid(rect), rect != CropGeometry.full {
            return true
        }
        return false
    }

    private static func cropRatioLabel(_ grade: Grade, sourceSize: CGSize?) -> String? {
        if grade.crop == .custom {
            return grade.effectiveCropRatio.map(FrameCrop.formatRatio) ?? "Custom"
        }
        if grade.crop != .original {
            return grade.crop.rawValue
        }
        if let rect = grade.cropRectangle, CropGeometry.isValid(rect), rect != CropGeometry.full {
            if let sourceSize, sourceSize.width > 0, sourceSize.height > 0 {
                let bounds = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize))
                if bounds.height > 0 {
                    return FrameCrop.formatRatio(Double(bounds.width / bounds.height))
                }
            }
            return "Custom"
        }
        return nil
    }

    private static func cropAndFramingParts(_ grade: Grade, sourceSize: CGSize?) -> [String] {
        if hasActiveCrop(grade) {
            var parts: [String] = []
            if let ratio = cropRatioLabel(grade, sourceSize: sourceSize) {
                parts.append(ratio)
            }
            if let sourceSize, sourceSize.width > 0, sourceSize.height > 0 {
                let bounds = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize))
                let w = Int(bounds.width.rounded())
                let h = Int(bounds.height.rounded())
                if w > 0, h > 0 {
                    parts.append("\(w) \(multiplicationSign) \(h)")
                }
            }
            return parts + framingParts(grade.geometry)
        }

        let framing = framingParts(grade.geometry)
        if !framing.isEmpty { return framing }

        if !grade.cropVariants.isEmpty {
            return [plural(grade.cropVariants.count, singular: "saved crop", plural: "saved crops")]
        }
        return []
    }

    /// Turns, mirroring and straightening. Their controls and reset are in Crop & Framing.
    private static func framingParts(_ geometry: PictureGeometry) -> [String] {
        let g = geometry.normalized
        var parts: [String] = []
        if g.quarterTurns != 0 {
            parts.append("\(g.quarterTurns * 90)°")
        }
        if g.flipHorizontal && g.flipVertical {
            parts.append("Flipped H+V")
        } else if g.flipHorizontal {
            parts.append("Flipped H")
        } else if g.flipVertical {
            parts.append("Flipped V")
        }
        if g.straighten != 0 {
            parts.append("\(signedDecimal(g.straighten))°")
        }
        return parts
    }

    private static func perspectiveAndLensParts(_ geometry: PictureGeometry) -> [String] {
        let g = geometry.normalized
        var parts: [String] = []
        if g.hasPerspective {
            parts.append("Perspective")
        }
        if g.distortion != 0 {
            parts.append("Distortion")
        }
        if g.stretch != 1 {
            parts.append("Stretch")
        }
        if g.removeVignetting || g.removeFringing || !g.rawLensCorrection {
            parts.append("Lens")
        }
        return parts
    }

    private static func retouchParts(_ grade: Grade) -> [String] {
        var spots = grade.retouch.count
        var strokes = 0
        var patches = 0
        for op in grade.retouchOperations {
            switch op {
            case .spot: spots += 1
            case .stroke: strokes += 1
            case .patch: patches += 1
            }
        }
        var parts: [String] = []
        if spots > 0 { parts.append(plural(spots, singular: "spot", plural: "spots")) }
        if strokes > 0 { parts.append(plural(strokes, singular: "stroke", plural: "strokes")) }
        if patches > 0 { parts.append(plural(patches, singular: "patch", plural: "patches")) }
        return parts
    }

    private static func depthEffectsParts(_ picture: PictureAdjustments) -> [String] {
        guard picture.hasDepthEffects else { return [] }
        let depth = picture.effectiveDepth
        var parts: [String] = []
        if !depth.blur.isIdentity {
            parts.append("Blur \(unsignedPercent(depth.blur.amount))")
        }
        if !depth.haze.isIdentity {
            parts.append("Haze \(unsignedPercent(depth.haze.amount))")
        }
        return parts
    }

    private static func stabilisationParts(_ settings: StabilisationSettings) -> [String] {
        guard settings.enabled else { return [] }
        var parts = [
            settings.mode.title,
            unsignedPercent(settings.strength),
        ]
        if settings.rollingShutter != .off {
            parts.append("Rolling Shutter")
        }
        return parts
    }

    private static func audioTrackParts(_ audio: AudioEdits) -> [String] {
        guard audio.hasTrackAdjustments else { return [] }
        if audio.removed { return ["Removed"] }
        if audio.muted || (audio.leftMuted && audio.rightMuted) { return ["Muted"] }
        if audio.leftMuted { return ["Left muted"] }
        if audio.rightMuted { return ["Right muted"] }
        return []
    }

    private static func loudnessParts(_ audio: AudioEdits) -> [String] {
        var parts: [String] = []
        if audio.normalizeLoudness {
            parts.append("Normalised")
            if let target = audio.loudnessTarget {
                parts.append("\(target.title) \(minusSign)\(Int(abs(target.lufs).rounded())) LUFS")
            }
            if audio.gainDB != 0 {
                parts.append("Trim \(signedDecimal(audio.gainDB)) dB")
            }
        } else if audio.gainDB != 0 {
            parts.append("Gain \(signedDecimal(audio.gainDB)) dB")
        }
        return parts
    }

    private static func equaliserParts(_ audio: AudioEdits, selectedPreset: AudioEQPreset?) -> [String] {
        guard audio.hasEQAdjustments else { return [] }

        let hasSplitChannels = audio.leftEQ != nil || audio.rightEQ != nil
        switch AudioEQPreset.provenance(for: audio) {
        case .flat:
            return []
        case .exact(let preset):
            return [preset.taskTitle]
        case .modified(let origin):
            return [origin.taskTitle, "Modified"]
        case .custom:
            if let selectedPreset, selectedPreset != .flat {
                return [selectedPreset.taskTitle, "Modified"]
            }
            if hasSplitChannels {
                return ["Custom", "Split L/R"]
            }
            var parts: [String] = []
            for band in AudioEdits.EQBand.allCases {
                let gain = audio.eqGain(for: band, channel: .both)
                if gain != 0 {
                    parts.append("\(band.title) \(signedDB(gain))")
                }
            }
            return parts.isEmpty ? ["Custom"] : parts
        }
    }

    private static func audioCleanupParts(_ audio: AudioEdits) -> [String] {
        guard audio.hasCleanupAdjustments else { return [] }
        var parts: [String] = []
        if audio.voiceMode != .off {
            parts.append(audio.voiceMode.title)
        }
        if audio.noiseReduction > 0 {
            parts.append("Denoise \(unsignedPercent(audio.noiseReduction))")
        }
        if let hz = audio.highPassHz {
            parts.append("Rumble \(Int(hz.rounded())) Hz")
        }
        return parts
    }

    private static func textLayersParts(_ overlays: [TextOverlay]) -> [String] {
        guard !overlays.isEmpty else { return [] }
        return [plural(overlays.count, singular: "layer", plural: "layers")]
    }

    private static func timelineParts(_ timeline: TimelineEdits, sourceDuration: Double?) -> [String] {
        guard timeline.hasEdits else { return [] }

        if let duration = sourceDuration, duration.isFinite, duration > 0 {
            let segments = timeline.segments(sourceDuration: duration)
            let freezeCount = segments.filter(\.isFreeze).count
            let gapCount = segments.filter(\.isGap).count
            let retimedCount = segments.filter {
                !$0.isGap && !$0.isFreeze && ($0.rationalRate != nil || $0.ramp != nil)
            }.count
            let clipSegments = segments.filter { !$0.isGap && !$0.isFreeze }
            let trimmedSingleClip = clipSegments.count == 1
                && (clipSegments[0].sourceStart > 0.001 || clipSegments[0].sourceEnd < duration - 0.001)
            let hasCuts = timeline.keptSectionSpans.count > 1
                || gapCount > 0
                || trimmedSingleClip
                || (!timeline.hasRetimeEdits && !timeline.hasShotVolumes && timeline.hasEdits)

            if hasCuts && freezeCount > 0 && retimedCount == 0 && timeline.conformedFrameRate == nil {
                var parts = [freezeCount == 1 ? "Cuts + freeze" : "Cuts + \(freezeCount) freezes"]
                if timeline.hasShotVolumes { parts.append("Shot volume") }
                return parts
            }

            var parts: [String] = []
            if hasCuts { parts.append("Cuts") }
            if freezeCount > 0 { parts.append(plural(freezeCount, singular: "freeze", plural: "freezes")) }
            if retimedCount > 0 { parts.append("Speed") }
            if timeline.conformedFrameRate != nil { parts.append("Conformed") }
            if timeline.hasShotVolumes { parts.append("Shot volume") }
            return parts.isEmpty ? ["Timeline"] : parts
        }

        // `TimelineEdits.sections` is private, so count sections through the kept spans: more
        // than one span, or one span that starts after zero or ends before a following section
        // (a trimmed head or tail), means the timeline holds cuts beyond any retime.
        let hasCuts = timeline.keptSectionSpans.count > 1
            || timeline.keptSectionSpans.contains { $0.start.seconds > 0 || $0.end != nil }
            || (!timeline.hasRetimeEdits && !timeline.hasShotVolumes && timeline.hasEdits)
        var parts: [String]
        if hasCuts && timeline.hasRetimeEdits {
            parts = ["Cuts + retime"]
        } else if hasCuts {
            parts = ["Cuts"]
        } else if timeline.hasRetimeEdits {
            parts = ["Retimed"]
        } else {
            parts = []
        }
        if timeline.hasShotVolumes {
            parts.append("Shot volume")
        }
        return parts.isEmpty ? ["Timeline"] : parts
    }

    private static func momentsParts(_ moments: ClipMoments) -> [String] {
        let keptCount = moments.moments.filter { $0.state == .kept }.count
        guard keptCount > 0 else { return [] }
        return [plural(keptCount, singular: "moment", plural: "moments")]
    }

    // MARK: - Compact Edits-line segment extraction

    private static func editSegments(for input: EditSummaryInput) -> [EditSummarySegment] {
        let grade = input.grade
        var segments: [EditSummarySegment] = []

        // 1. Styles: Style layers / creative style
        let activeLayers = activeStyleLayers(in: grade)
        if !activeLayers.isEmpty {
            let wholeCreative = activeLayers.filter { !$0.isAdjustmentLayer && $0.mask == .whole }
            let brushes = activeLayers.filter(isBrushOrAdjustmentLayer)
            if activeLayers.count == 1, let only = activeLayers.first {
                if isBrushOrAdjustmentLayer(only) {
                    segments.append(EditSummarySegment(title: "1 brush", section: .styleLayers))
                } else {
                    segments.append(EditSummarySegment(title: only.name, section: .styleLibrary))
                }
            } else if wholeCreative.count == 1, brushes.count == activeLayers.count - 1 {
                segments.append(EditSummarySegment(title: wholeCreative[0].name, section: .styleLibrary))
                segments.append(EditSummarySegment(
                    title: plural(brushes.count, singular: "brush", plural: "brushes"),
                    section: .styleLayers
                ))
            } else {
                segments.append(EditSummarySegment(
                    title: plural(activeLayers.count, singular: "style layer", plural: "style layers"),
                    section: .styleLayers
                ))
            }
        } else if let look = grade.look, look.stockLook != .natural {
            segments.append(EditSummarySegment(title: look.title, section: .styleLibrary))
        } else if let unresolved = grade.unresolvedCreativeStyle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !unresolved.isEmpty {
            segments.append(EditSummarySegment(title: unresolved, section: .styleLibrary))
        }

        // 2. Styles: Adjustments & Source/Recipes
        if !adjustmentsParts(grade).isEmpty {
            segments.append(EditSummarySegment(title: "Adjustments", section: .adjustments))
        }
        let sourceParts = sourceAndRecipesParts(grade, default: input.sourceDefault)
        if !sourceParts.isEmpty {
            segments.append(EditSummarySegment(title: sourceParts[0], section: .sourceAndRecipes))
        }

        // 3. Picture: Crop, Geometry, Retouch, Depth, Stabilisation
        if hasActiveCrop(grade), let ratio = cropRatioLabel(grade, sourceSize: input.sourceSize) {
            segments.append(EditSummarySegment(title: "Crop \(ratio)", section: .cropAndFraming))
        } else if !grade.cropVariants.isEmpty {
            segments.append(EditSummarySegment(
                title: plural(grade.cropVariants.count, singular: "saved crop", plural: "saved crops"),
                section: .cropAndFraming
            ))
        }
        let framingSummaryParts = framingParts(grade.geometry)
        if !framingSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: framingSummaryParts[0], section: .cropAndFraming))
        }

        let geometryParts = perspectiveAndLensParts(grade.geometry)
        if !geometryParts.isEmpty {
            segments.append(EditSummarySegment(title: geometryParts[0], section: .perspectiveAndLens))
        }

        let retouchSummaryParts = retouchParts(grade)
        if !retouchSummaryParts.isEmpty {
            segments.append(EditSummarySegment(
                title: retouchSummaryParts.joined(separator: ", "),
                section: .retouch
            ))
        }

        if !depthEffectsParts(grade.picture).isEmpty {
            segments.append(EditSummarySegment(title: "Depth", section: .depthEffects))
        }

        if grade.stabilisation.enabled {
            segments.append(EditSummarySegment(title: "Stabilised", section: .stabilisation))
        }

        let transitionSummaryParts = videoTransitionsParts(grade.timeline)
        if !transitionSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: transitionSummaryParts[0], section: .videoTransitions))
        }
        let motionSummaryParts = videoMotionParts(grade.clipMotion)
        if !motionSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: motionSummaryParts[0], section: .videoMotion))
        }
        let fxSummaryParts = videoFXParts(grade.videoFX)
        if !fxSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: fxSummaryParts[0], section: .videoFX))
        }

        // 4. Text
        if !grade.textOverlays.isEmpty {
            segments.append(EditSummarySegment(title: "\(grade.textOverlays.count) text", section: .textLayers))
        }

        // 5. Audio
        if grade.audio.removed {
            segments.append(EditSummarySegment(title: "Audio removed", section: .audioTrack))
        } else if grade.audio.muted || (grade.audio.leftMuted && grade.audio.rightMuted) {
            segments.append(EditSummarySegment(title: "Audio muted", section: .audioTrack))
        } else {
            if grade.audio.leftMuted {
                segments.append(EditSummarySegment(title: "Left muted", section: .audioTrack))
            } else if grade.audio.rightMuted {
                segments.append(EditSummarySegment(title: "Right muted", section: .audioTrack))
            }
            let loud = loudnessParts(grade.audio)
            if !loud.isEmpty {
                segments.append(EditSummarySegment(title: loud[0], section: .loudness))
            }
            let eq = equaliserParts(grade.audio, selectedPreset: input.selectedEQPreset)
            if !eq.isEmpty {
                segments.append(EditSummarySegment(title: "Equaliser", section: .equaliser))
            }
            let clean = audioCleanupParts(grade.audio)
            if !clean.isEmpty {
                segments.append(EditSummarySegment(title: clean[0], section: .audioCleanup))
            }
        }

        // 6. Timeline, Reel Cover & Moments
        let timelineSummaryParts = timelineParts(grade.timeline, sourceDuration: input.sourceDuration)
        if !timelineSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: timelineSummaryParts[0], section: .timeline))
        }
        if grade.reelCover != nil {
            segments.append(EditSummarySegment(title: "Reel Cover", section: .timeline))
        }
        let momentSummaryParts = momentsParts(input.moments)
        if !momentSummaryParts.isEmpty {
            segments.append(EditSummarySegment(title: momentSummaryParts[0], section: .moments))
        }

        return segments
    }

    // MARK: - Configuration section extraction

    private static func configurationParts(
        for input: ConfigurationSectionSummaryInput
    ) -> (parts: [String], fallback: String) {
        switch input {
        case let .selection(selected, total):
            let clampedSelected = max(0, selected)
            let clampedTotal = max(0, total)
            if clampedTotal == 0 {
                return (["0"], "0")
            }
            return (["\(clampedSelected) of \(clampedTotal)"], "0 of \(clampedTotal)")

        case let .library(shown, total, isFiltered):
            let clampedShown = max(0, shown)
            let clampedTotal = max(0, total)
            if clampedTotal == 0 {
                return (["Empty"], "Empty")
            }
            if isFiltered {
                return (["\(clampedShown) of \(clampedTotal) shown"], "\(clampedTotal) files")
            }
            return ([plural(clampedTotal, singular: "file", plural: "files")], "Empty")

        case let .searchAndFilter(activeFilterLabels, shown, total):
            let cleaned = activeFilterLabels
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if cleaned.isEmpty {
                return (["All files"], "All files")
            }
            var parts = cleaned
            parts.append("\(max(0, shown)) of \(max(0, total))")
            return (parts, "Filtered")

        case let .exportPreset(title):
            return ([title], "Preset")

        case let .exportSettings(scopeLabel, framingLabel, destinationLabel):
            let parts = [scopeLabel, framingLabel, destinationLabel].compactMap { $0 }
            return (parts, FileScopeLabel.currentFile)

        case let .batchScope(scopeLabel, detail):
            let parts = [scopeLabel, detail].compactMap { $0 }
            return (parts, "No selection")

        case let .recordSources(activeSourceNames):
            return (activeSourceNames, "No sources")

        case let .unifyTemplate(title):
            return ([title], "Template")

        case let .unifyFormat(aspectLabel, dimensionsLabel):
            let parts = [aspectLabel, dimensionsLabel].compactMap { $0 }
            return (parts, "Original")

        case let .appearance(title):
            return ([title], "Near Black")

        case let .tutorials(completed, total):
            let clampedTotal = max(0, total)
            let clampedCompleted = min(clampedTotal, max(0, completed))
            if clampedCompleted > 0 && clampedTotal > 0 {
                return (["\(clampedCompleted) of \(clampedTotal) done"], plural(clampedTotal, singular: "guide", plural: "guides"))
            }
            return ([plural(clampedTotal, singular: "guide", plural: "guides")], "0 guides")

        case let .custom(values, fallback):
            return (values, fallback)
        }
    }

    // MARK: - Number & pluralisation helpers

    private static func plural(_ count: Int, singular: String, plural: String) -> String {
        "\(count) \(count == 1 ? singular : plural)"
    }

    private static func unsignedPercent(_ fraction: Double) -> String {
        let clamped = fraction.isFinite ? max(0, fraction) : 0
        return "\(Int((clamped * 100).rounded()))%"
    }

    private static func signedPercent(_ fraction: Double) -> String {
        let value = fraction.isFinite ? Int((fraction * 100).rounded()) : 0
        if value > 0 { return "+\(value)" }
        if value < 0 { return "\(minusSign)\(abs(value))" }
        return "0"
    }

    private static func signedDecimal(_ value: Double) -> String {
        guard value.isFinite else { return "0.0" }
        let rounded = (value * 10).rounded() / 10
        let formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), abs(rounded))
        if rounded > 0 { return "+\(formatted)" }
        if rounded < 0 { return "\(minusSign)\(formatted)" }
        return "0.0"
    }

    private static func signedDB(_ value: Double) -> String {
        guard value.isFinite else { return "0 dB" }
        let rounded = (value * 10).rounded() / 10
        let isWhole = abs(rounded - rounded.rounded()) < 0.05
        let magnitude = isWhole
            ? "\(Int(abs(rounded).rounded()))"
            : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), abs(rounded))
        if rounded > 0 { return "+\(magnitude) dB" }
        if rounded < 0 { return "\(minusSign)\(magnitude) dB" }
        return "0 dB"
    }
}
