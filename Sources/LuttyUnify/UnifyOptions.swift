import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// A title or end card.
public struct UnifyCard: Codable, Equatable, Sendable {
    public enum Background: String, CaseIterable, Codable, Sendable {
        case black
        /// A blurred, dimmed frame of the first (title) or last (end card) item.
        case picture
    }

    public static let secondsRange = 1.0...15.0

    public var title: String
    public var subtitle: String?
    public var seconds: Double
    public var background: Background

    public init(title: String, subtitle: String? = nil, seconds: Double = 3, background: Background = .black) {
        self.title = title
        self.subtitle = subtitle
        self.seconds = seconds
        self.background = background
    }

    public init(from decoder: Decoder) throws {
        let json = try UnifyJSON(decoder, scope: "card", allowed: ["title", "subtitle", "seconds", "background"])
        title = try json.value("title", "")
        subtitle = try json.optional("subtitle")
        seconds = try json.value("seconds", 3)
        background = try json.choice("background", .black)
    }
}

/// Saved per-shot settings in a Unify reel: whether the shot is kept (pinned) across Edit for Me runs,
/// an optional explicit clip start and shot duration, and a short plain-English reason shown in shot details.
public struct UnifyShotSettings: Codable, Equatable, Sendable {
    public var kept: Bool
    /// Explicit start time in seconds on a clip's edited timeline (clips only).
    public var sourceStart: Double?
    /// Explicit shot duration in seconds (photos and clips).
    public var duration: Double?
    /// Short plain-English reason shown in shot details (for example, "Best part · sharp, 5 stars").
    public var reason: String?

    public init(kept: Bool = false, sourceStart: Double? = nil, duration: Double? = nil, reason: String? = nil) {
        self.kept = kept
        self.sourceStart = sourceStart
        self.duration = duration
        self.reason = reason
    }

    public var isEmpty: Bool {
        !kept && sourceStart == nil && duration == nil && (reason?.isEmpty ?? true)
    }

    public init(from decoder: Decoder) throws {
        let json = try UnifyJSON(decoder, scope: "shot", allowed: ["kept", "sourceStart", "duration", "reason"])
        kept = try json.value("kept", false)
        sourceStart = try json.optional("sourceStart")
        duration = try json.optional("duration")
        reason = try json.optional("reason")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: UnifyJSON.Key.self)
        if kept { try container.encode(kept, forKey: "kept") }
        try container.encodeIfPresent(sourceStart, forKey: "sourceStart")
        try container.encodeIfPresent(duration, forKey: "duration")
        try container.encodeIfPresent(reason, forKey: "reason")
    }
}

/// Alias for `UnifyOptions.Canvas` so callers can refer to `UnifyCanvas` directly.
public typealias UnifyCanvas = UnifyOptions.Canvas

/// Everything that shapes a Unify reel. Every field has a default, so partial JSON decodes.
public struct UnifyOptions: Codable, Equatable, Sendable {
    public enum Canvas: String, CaseIterable, Codable, Identifiable, Sendable {
        case landscape1080 = "landscape-1080"
        case landscape4K = "landscape-4k"
        case portrait1080 = "portrait-1080"
        case square1080 = "square-1080"
        case portrait4x5 = "portrait-4x5"

        public var id: Self { self }
        public var title: String {
            switch self {
            case .landscape1080: "Landscape 1080p"
            case .landscape4K: "Landscape 4K"
            case .portrait1080: "Portrait 1080p (9:16)"
            case .square1080: "Square 1080"
            case .portrait4x5: "Portrait 4:5"
            }
        }
        public var size: CGSize {
            switch self {
            case .landscape1080: CGSize(width: 1920, height: 1080)
            case .landscape4K: CGSize(width: 3840, height: 2160)
            case .portrait1080: CGSize(width: 1080, height: 1920)
            case .square1080: CGSize(width: 1080, height: 1080)
            case .portrait4x5: CGSize(width: 1080, height: 1350)
            }
        }
        public var isLandscape: Bool { size.width > size.height }
        public var isPortrait: Bool { size.height > size.width }
    }

    public enum Framing: String, CaseIterable, Codable, Identifiable, Sendable {
        /// Picture fitted over a blurred, darkened copy of itself.
        case blurFill = "blur-fill"
        case fill
        case fit

        public var id: Self { self }
    }

    public enum Order: String, CaseIterable, Codable, Identifiable, Sendable {
        case given
        case date
        case shuffle

        public var id: Self { self }
    }

    public enum Styling: String, CaseIterable, Codable, Identifiable, Sendable {
        /// Replace each item's look with the vibe's look and add its picture deltas.
        case vibe
        /// Use each item's grade exactly; the vibe only drives pacing, transitions and audio.
        case keepEdits = "keep-edits"

        public var id: Self { self }
    }

    public enum Captions: String, CaseIterable, Codable, Identifiable, Sendable {
        case none
        case date
        case name

        public var id: Self { self }
    }

    public enum Codec: String, CaseIterable, Codable, Identifiable, Sendable {
        case h264
        case hevc

        public var id: Self { self }
    }

    public struct Trim: Codable, Equatable, Sendable {
        public enum Mode: String, CaseIterable, Codable, Sendable {
            case none
            /// Remove `startSeconds` and `endSeconds` from every clip.
            case fixed
            /// Remove leading and trailing silence.
            case audio
        }

        public var mode: Mode
        public var startSeconds: Double
        public var endSeconds: Double

        public init(mode: Mode = .none, startSeconds: Double = 0, endSeconds: Double = 0) {
            self.mode = mode
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
        }

        public init(from decoder: Decoder) throws {
            let json = try UnifyJSON(decoder, scope: "trim", allowed: ["mode", "startSeconds", "endSeconds"])
            mode = try json.choice("mode", .none)
            startSeconds = try json.value("startSeconds", 0)
            endSeconds = try json.value("endSeconds", 0)
        }
    }

    public struct Audio: Codable, Equatable, Sendable {
        public enum ClipAudio: String, CaseIterable, Codable, Sendable {
            case style
            case keep
            case mute
        }

        public var clipAudio: ClipAudio
        public var normalize: Bool
        /// nil uses the style's amount.
        public var noiseReduction: Double?
        /// Any audio or video file AVFoundation can read. Encoded as a path.
        public var soundtrack: URL?
        public var soundtrackVolume: Double
        /// Lower the soundtrack while clip audio plays.
        public var duck: Bool
        public var fadeOutSeconds: Double

        public init(clipAudio: ClipAudio = .style, normalize: Bool = true, noiseReduction: Double? = nil,
                    soundtrack: URL? = nil, soundtrackVolume: Double = 0.8, duck: Bool = true,
                    fadeOutSeconds: Double = 2) {
            self.clipAudio = clipAudio
            self.normalize = normalize
            self.noiseReduction = noiseReduction
            self.soundtrack = soundtrack
            self.soundtrackVolume = soundtrackVolume
            self.duck = duck
            self.fadeOutSeconds = fadeOutSeconds
        }

        public init(from decoder: Decoder) throws {
            let json = try UnifyJSON(decoder, scope: "audio", allowed: [
                "clipAudio", "normalize", "noiseReduction", "soundtrack", "soundtrackVolume", "duck", "fadeOutSeconds",
            ])
            clipAudio = try json.choice("clipAudio", .style)
            normalize = try json.value("normalize", true)
            noiseReduction = try json.optional("noiseReduction")
            soundtrack = try json.optional("soundtrack", as: String.self).map { URL(fileURLWithPath: $0) }
            soundtrackVolume = try json.value("soundtrackVolume", 0.8)
            duck = try json.value("duck", true)
            fadeOutSeconds = try json.value("fadeOutSeconds", 2)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: UnifyJSON.Key.self)
            try container.encode(clipAudio, forKey: "clipAudio")
            try container.encode(normalize, forKey: "normalize")
            try container.encodeIfPresent(noiseReduction, forKey: "noiseReduction")
            try container.encodeIfPresent(soundtrack?.path, forKey: "soundtrack")
            try container.encode(soundtrackVolume, forKey: "soundtrackVolume")
            try container.encode(duck, forKey: "duck")
            try container.encode(fadeOutSeconds, forKey: "fadeOutSeconds")
        }
    }

    public static let frameRates = [24, 25, 30, 60]
    public static let photoSecondsRange = 0.5...60.0
    public static let maxClipSecondsRange = 1.0...600.0
    public static let transitionSecondsRange = 0.0...5.0
    public static let targetSecondsRange = 2.0...7_200.0

    public var style: UnifyStyle = .slideshow
    public var canvas: Canvas = .landscape1080
    public var fps = 30
    public var framing: Framing = .blurFill
    /// nil uses the style's photo duration.
    public var photoSeconds: Double?
    /// nil uses the style's clip cap.
    public var maxClipSeconds: Double?
    /// Never cap clip length.
    public var fullClips = false
    public var trim = Trim()
    public var transition: UnifyTransition?
    public var transitionSeconds: Double?
    public var motion: UnifyMotion?
    public var order: Order = .given
    /// Seed for `order == .shuffle`.
    public var seed: UInt64 = 0
    public var styling: Styling = .vibe
    /// Scales the vibe's look strength and picture deltas, 0...1.
    public var vibeStrength = 1.0
    /// Reveal each item's finished grade with a wipe from its original. nil uses the style default.
    public var beforeAfter: Bool?
    /// Land cuts on soundtrack beats. nil uses the style default.
    public var beatSync: Bool?
    public var title: UnifyCard?
    public var endCard: UnifyCard?
    public var captions: Captions = .none
    public var audio = Audio()
    /// Fit the total length. nil uses the style default (30 s for Highlights, otherwise none).
    public var targetSeconds: Double?
    public var codec: Codec = .h264
    /// Half-size, lower-bitrate render for quick previews.
    public var draft = false
    /// Prefix for deterministic synthetic shot IDs used when the same file appears more than once in a reel.
    public static let syntheticShotIDPrefix = "shot:"

    /// Saved per-shot pin state, chosen clip window, duration, and short reason, keyed by shot ID
    /// (the standardized file path for single-use files, or an entry in `shotIDs` when a file repeats).
    public var shots: [String: UnifyShotSettings] = [:]
    /// Optional per-shot IDs parallel to `UnifyCommit.files`, present only when a file appears more than once.
    public var shotIDs: [String]? = nil

    public init(style: UnifyStyle = .slideshow) {
        self.style = style
    }

    public static func isSyntheticShotID(_ id: String) -> Bool {
        id.hasPrefix(syntheticShotIDPrefix)
    }

    /// Lowest unused deterministic synthetic ID (`shot:2`, `shot:3`, ...).
    public static func nextShotID(existing: Set<String>) -> String {
        var number = 2
        while existing.contains("\(syntheticShotIDPrefix)\(number)") { number += 1 }
        return "\(syntheticShotIDPrefix)\(number)"
    }

    package static func standardizedShotID(_ id: String) -> String {
        id.hasPrefix("/") ? URL(fileURLWithPath: id).standardizedFileURL.path : id
    }

    /// Deterministic fallback shot IDs parallel to `files`: first occurrence uses its standardized path,
    /// repeats get `shot:2`, `shot:3`, ...
    package static func defaultShotIDs(for files: [URL]) -> [String] {
        var used: Set<String> = []
        return files.map { url in
            let path = url.standardizedFileURL.path
            if used.insert(path).inserted { return path }
            let id = Self.nextShotID(existing: used)
            used.insert(id)
            return id
        }
    }

    /// Stable per-shot IDs parallel to `files`: uses `shotIDs` when valid for `files`, otherwise the first
    /// occurrence of each file uses its standardized path and repeats get deterministic synthetic IDs.
    public func resolvedShotIDs(for files: [URL]) -> [String] {
        if let shotIDs, shotIDs.count == files.count, shotIDs.allSatisfy({ !$0.isEmpty }) {
            let standardized = shotIDs.map(Self.standardizedShotID)
            if Set(standardized).count == standardized.count {
                return standardized
            }
        }
        return Self.defaultShotIDs(for: files)
    }

    public func shotID(at index: Int, for url: URL) -> String {
        if let shotIDs, shotIDs.indices.contains(index), !shotIDs[index].isEmpty {
            return shotIDs[index]
        }
        return url.standardizedFileURL.path
    }

    public func shotSettings(forID id: String) -> UnifyShotSettings? {
        shots[id]
    }

    public func shotSettings(at index: Int, for url: URL) -> UnifyShotSettings? {
        shots[shotID(at: index, for: url)]
    }

    public mutating func setShotSettings(_ settings: UnifyShotSettings?, forID id: String) {
        if let settings, !settings.isEmpty {
            shots[id] = settings
        } else {
            shots.removeValue(forKey: id)
        }
    }

    public func shotSettings(for url: URL) -> UnifyShotSettings? {
        shots[url.standardizedFileURL.path]
    }

    public mutating func setShotSettings(_ settings: UnifyShotSettings?, for url: URL) {
        setShotSettings(settings, forID: url.standardizedFileURL.path)
    }

    /// True if any shot referencing `url` in `files` is kept.
    public func hasKeptShot(for url: URL, in files: [URL]) -> Bool {
        let target = url.standardizedFileURL.path
        let ids = resolvedShotIDs(for: files)
        for (file, id) in zip(files, ids) where file.standardizedFileURL.path == target {
            if shots[id]?.kept == true { return true }
        }
        return shots[target]?.kept == true
    }

    /// Let the pacing controls set every shot that isn't kept.
    public mutating func releaseUnkeptShots() {
        shots = shots.filter { $0.value.kept }
    }

    /// The range and length Edit for Me chose are a starting point. Once a pacing control changes, it sets every shot
    /// that isn't kept again.
    public mutating func releaseShots(ifPacingChangedFrom old: UnifyOptions) {
        guard !shots.isEmpty else { return }
        let lengthsChanged = photoSeconds != old.photoSeconds || maxClipSeconds != old.maxClipSeconds
            || targetSeconds != old.targetSeconds || fullClips != old.fullClips
        if lengthsChanged || style != old.style || trim != old.trim { releaseUnkeptShots() }
    }

    private static let keys = [
        "style", "canvas", "fps", "framing", "photoSeconds", "maxClipSeconds", "fullClips", "trim", "transition",
        "transitionSeconds", "motion", "order", "seed", "styling", "vibeStrength", "beforeAfter", "beatSync", "title",
        "endCard", "captions", "audio", "targetSeconds", "codec", "draft", "shots", "shotIDs",
    ]

    public init(from decoder: Decoder) throws {
        let json = try UnifyJSON(decoder, scope: "option", allowed: Self.keys)
        style = try json.choice("style", .slideshow)
        canvas = try json.choice("canvas", .landscape1080)
        fps = try json.value("fps", 30)
        framing = try json.choice("framing", .blurFill)
        photoSeconds = try json.optional("photoSeconds")
        maxClipSeconds = try json.optional("maxClipSeconds")
        fullClips = try json.value("fullClips", false)
        trim = try json.value("trim", Trim())
        transition = try json.optionalChoice("transition")
        transitionSeconds = try json.optional("transitionSeconds")
        motion = try json.optionalChoice("motion")
        order = try json.choice("order", .given)
        seed = try json.value("seed", 0)
        styling = try json.choice("styling", .vibe)
        vibeStrength = try json.value("vibeStrength", 1)
        beforeAfter = try json.optional("beforeAfter")
        beatSync = try json.optional("beatSync")
        title = try json.optional("title")
        endCard = try json.optional("endCard")
        captions = try json.choice("captions", .none)
        audio = try json.value("audio", Audio())
        targetSeconds = try json.optional("targetSeconds")
        codec = try json.choice("codec", .h264)
        draft = try json.value("draft", false)
        let rawShots: [String: UnifyShotSettings] = try json.value("shots", [:])
        var normalizedShots: [String: UnifyShotSettings] = [:]
        for (path, settings) in rawShots where !path.isEmpty && !settings.isEmpty {
            let key = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : path
            normalizedShots[key] = settings
        }
        shots = normalizedShots
        let rawShotIDs: [String]? = try json.optional("shotIDs")
        shotIDs = rawShotIDs.map { ids in
            ids.map { id in
                id.hasPrefix("/") ? URL(fileURLWithPath: id).standardizedFileURL.path : id
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: UnifyJSON.Key.self)
        try container.encode(style, forKey: "style")
        try container.encode(canvas, forKey: "canvas")
        try container.encode(fps, forKey: "fps")
        try container.encode(framing, forKey: "framing")
        try container.encodeIfPresent(photoSeconds, forKey: "photoSeconds")
        try container.encodeIfPresent(maxClipSeconds, forKey: "maxClipSeconds")
        try container.encode(fullClips, forKey: "fullClips")
        try container.encode(trim, forKey: "trim")
        try container.encodeIfPresent(transition, forKey: "transition")
        try container.encodeIfPresent(transitionSeconds, forKey: "transitionSeconds")
        try container.encodeIfPresent(motion, forKey: "motion")
        try container.encode(order, forKey: "order")
        try container.encode(seed, forKey: "seed")
        try container.encode(styling, forKey: "styling")
        try container.encode(vibeStrength, forKey: "vibeStrength")
        try container.encodeIfPresent(beforeAfter, forKey: "beforeAfter")
        try container.encodeIfPresent(beatSync, forKey: "beatSync")
        try container.encodeIfPresent(title, forKey: "title")
        try container.encodeIfPresent(endCard, forKey: "endCard")
        try container.encode(captions, forKey: "captions")
        try container.encode(audio, forKey: "audio")
        try container.encodeIfPresent(targetSeconds, forKey: "targetSeconds")
        try container.encode(codec, forKey: "codec")
        try container.encode(draft, forKey: "draft")
        if !shots.isEmpty {
            try container.encode(shots, forKey: "shots")
        }
        if let shotIDs, !shotIDs.isEmpty {
            try container.encode(shotIDs, forKey: "shotIDs")
        }
    }

    /// Whether any template-owned setting explicitly differs from `style.recipe` defaults (UX-042, O-21).
    public var hasTemplateOverrides: Bool { !templateOverrideSummaries.isEmpty }

    /// Crisp plain-English descriptions of every template-owned override that differs from `style.recipe` defaults.
    public var templateOverrideSummaries: [String] {
        let base = style.recipe
        var items: [String] = []
        if let photoSeconds, abs(photoSeconds - base.photoSeconds) > 1e-6 {
            items.append("Photo duration \(Self.formatSeconds(photoSeconds)) (template: \(Self.formatSeconds(base.photoSeconds)))")
        }
        if let maxClipSeconds, abs(maxClipSeconds - base.maxClipSeconds) > 1e-6 {
            items.append("Longest file \(Self.formatSeconds(maxClipSeconds)) (template: \(Self.formatSeconds(base.maxClipSeconds)))")
        }
        if let targetSeconds {
            if let baseTarget = base.targetSeconds {
                if abs(targetSeconds - baseTarget) > 1e-6 {
                    items.append("Target length \(Self.formatSeconds(targetSeconds)) (template: \(Self.formatSeconds(baseTarget)))")
                }
            } else {
                items.append("Target length \(Self.formatSeconds(targetSeconds)) (template: None)")
            }
        }
        if let transition, transition != base.transition {
            items.append("Transition: \(transition.title) (template: \(base.transition.title))")
        }
        if let transitionSeconds, recipe.transition != .cut, abs(transitionSeconds - base.transitionSeconds) > 1e-6 {
            items.append("Transition length \(Self.formatSeconds(transitionSeconds)) (template: \(Self.formatSeconds(base.transitionSeconds)))")
        }
        if let motion, motion != base.motion {
            items.append("Motion: \(motion.title) (template: \(base.motion.title))")
        }
        if styling != .vibe {
            items.append("Grading: Keep each file's edits (template: Template grading)")
        }
        if abs(vibeStrength - 1.0) > 1e-6 {
            let current = Int((vibeStrength * 100).rounded())
            items.append("Grading strength \(current)% (template: 100%)")
        }
        if let beforeAfter, beforeAfter != base.beforeAfter {
            items.append("Before / After: \(beforeAfter ? "On" : "Off") (template: \(base.beforeAfter ? "On" : "Off"))")
        }
        if let beatSync, beatSync != base.beatSync {
            items.append("Beat Sync: \(beatSync ? "On" : "Off") (template: \(base.beatSync ? "On" : "Off"))")
        }
        if audio.clipAudio != .style {
            let keepsClipAudio = audio.clipAudio == .keep
            if keepsClipAudio != base.keepsClipAudio {
                items.append("File audio: \(keepsClipAudio ? "Keep" : "Mute") (template: \(base.keepsClipAudio ? "Keep" : "Mute"))")
            }
        }
        if let noiseReduction = audio.noiseReduction, abs(noiseReduction - base.noiseReduction) > 1e-6 {
            let current = Int((noiseReduction * 100).rounded())
            let basePercent = Int((base.noiseReduction * 100).rounded())
            items.append("Noise reduction \(current)% (template: \(basePercent)%)")
        }
        return items
    }

    /// Clears all 12 template-owned override fields back to template defaults while preserving
    /// `title`, `endCard`, `audio.soundtrack`, `audio.soundtrackVolume`, `audio.normalize`,
    /// `audio.duck`, `audio.fadeOutSeconds`, `canvas`, `order`, `seed`, `fps`, `framing`,
    /// `captions`, `codec`, `draft`, `fullClips`, and `trim` (UX-042, O-21). Kept shots stay kept.
    public mutating func resetTemplateOverrides() {
        photoSeconds = nil
        maxClipSeconds = nil
        targetSeconds = nil
        transition = nil
        transitionSeconds = nil
        motion = nil
        styling = .vibe
        vibeStrength = 1.0
        beforeAfter = nil
        beatSync = nil
        audio.clipAudio = .style
        audio.noiseReduction = nil
        releaseUnkeptShots()
    }

    private static func formatSeconds(_ value: Double) -> String {
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-6 {
            return "\(Int(rounded)) s"
        }
        let tenths = (value * 10).rounded()
        if abs(value * 10 - tenths) < 1e-6 {
            return String(format: "%.1f s", value)
        }
        return String(format: "%.2f s", value)
    }

    /// The style's recipe with every option override applied.
    public var recipe: UnifyRecipe {
        var recipe = style.recipe
        if let photoSeconds { recipe.photoSeconds = photoSeconds }
        if let maxClipSeconds { recipe.maxClipSeconds = maxClipSeconds }
        if let transition {
            recipe.transition = transition
            if transitionSeconds == nil, transition != style.recipe.transition {
                let styleSeconds = style.recipe.transitionSeconds
                recipe.transitionSeconds = switch transition {
                case .cut: 0
                case .flash: 0.12
                case .dissolve, .fadeBlack, .slide: styleSeconds >= 0.2 ? styleSeconds : 0.6
                }
            }
        }
        if let transitionSeconds { recipe.transitionSeconds = transitionSeconds }
        if recipe.transition == .cut { recipe.transitionSeconds = 0 }
        if let motion { recipe.motion = motion }
        switch audio.clipAudio {
        case .style: break
        case .keep: recipe.keepsClipAudio = true
        case .mute: recipe.keepsClipAudio = false
        }
        if let noiseReduction = audio.noiseReduction { recipe.noiseReduction = noiseReduction }
        if let targetSeconds { recipe.targetSeconds = targetSeconds }
        if let beforeAfter { recipe.beforeAfter = beforeAfter }
        if let beatSync { recipe.beatSync = beatSync }
        recipe.letterbox = recipe.letterbox && canvas.isLandscape
        return recipe
    }

    /// Encoded frame size: the canvas, or half of it (even dimensions) for drafts.
    public var outputSize: CGSize {
        let size = canvas.size
        guard draft else { return size }
        return CGSize(width: Int(size.width) / 4 * 2, height: Int(size.height) / 4 * 2)
    }

    var videoBitrate: Int {
        let pixels = outputSize.width * outputSize.height
        let base = 10_000_000 * pixels / (1920 * 1080) * (codec == .hevc ? 0.7 : 1)
        return Int(max(1_500_000, base))
    }

    /// Check every range in one place.
    public func validate() throws {
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw LuttyError.message(message) }
        }
        func inRange(_ value: Double?, _ range: ClosedRange<Double>) -> Bool {
            value.map { $0.isFinite && range.contains($0) } ?? true
        }
        try check(Self.frameRates.contains(fps), "Frame rate must be 24, 25, 30 or 60.")
        try check(inRange(photoSeconds, Self.photoSecondsRange), "Photo duration must be between 0.5 and 60 seconds.")
        try check(inRange(maxClipSeconds, Self.maxClipSecondsRange), "Maximum clip length must be between 1 and 600 seconds.")
        try check(inRange(transitionSeconds, Self.transitionSecondsRange), "Transition length must be between 0 and 5 seconds.")
        try check(inRange(vibeStrength, 0...1), "Vibe strength must be between 0 and 1.")
        try check(inRange(trim.startSeconds, 0...600) && inRange(trim.endSeconds, 0...600),
                  "Clip trims must be between 0 and 600 seconds.")
        try check(inRange(targetSeconds, Self.targetSecondsRange), "Target length must be between 2 seconds and 2 hours.")
        try check(inRange(audio.noiseReduction, 0...1), "Noise reduction must be between 0 and 1.")
        try check(inRange(audio.soundtrackVolume, 0...1), "Soundtrack volume must be between 0 and 1.")
        try check(inRange(audio.fadeOutSeconds, 0...30), "Soundtrack fade-out must be between 0 and 30 seconds.")
        try check(audio.soundtrack.map { !$0.path.isEmpty } ?? true, "Soundtrack path cannot be empty.")
        for (card, name) in [(title, "Title card"), (endCard, "End card")] {
            guard let card else { continue }
            try check(!card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(name) text cannot be empty.")
            try check(inRange(card.seconds, UnifyCard.secondsRange), "\(name) duration must be between 1 and 15 seconds.")
        }
        for (path, shot) in shots {
            try check(!path.isEmpty, "Shot path cannot be empty.")
            if let sourceStart = shot.sourceStart {
                try check(sourceStart.isFinite && sourceStart >= 0, "Shot start time must be zero or greater.")
            }
            if let duration = shot.duration {
                try check(duration.isFinite && duration > 0 && duration <= 7_200,
                          "Shot duration must be more than zero and at most 2 hours.")
            }
        }
        if let shotIDs {
            let standardized = shotIDs.map(Self.standardizedShotID)
            try check(!shotIDs.isEmpty && shotIDs.allSatisfy { !$0.isEmpty } && Set(standardized).count == standardized.count,
                      "Shot identifiers must be distinct and non-empty.")
        }
    }
}

/// Lenient-by-default, strict-on-unknown-keys JSON decoding shared by the Unify option types.
struct UnifyJSON {
    struct Key: CodingKey, ExpressibleByStringLiteral {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init(stringLiteral value: String) { stringValue = value }
        init?(intValue: Int) { nil }
    }

    private let container: KeyedDecodingContainer<Key>
    private let scope: String

    init(_ decoder: Decoder, scope: String, allowed: [String]) throws {
        container = try decoder.container(keyedBy: Key.self)
        self.scope = scope
        if let key = container.allKeys.map(\.stringValue).sorted().first(where: { !allowed.contains($0) }) {
            throw LuttyError.message("Unknown Unify \(scope) \(key). Use one of: \(allowed.joined(separator: ", ")).")
        }
    }

    func optional<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        do {
            return try container.decodeIfPresent(T.self, forKey: Key(stringValue: key))
        } catch let error as LuttyError {
            throw error
        } catch {
            throw LuttyError.message("Unify \(scope) \(key) has the wrong type.")
        }
    }

    func value<T: Decodable>(_ key: String, _ fallback: T) throws -> T {
        try optional(key) ?? fallback
    }

    func optionalChoice<T: RawRepresentable & CaseIterable>(_ key: String) throws -> T? where T.RawValue == String {
        guard let raw = try optional(key, as: String.self) else { return nil }
        guard let value = T(rawValue: raw) else {
            let names = T.allCases.map(\.rawValue).joined(separator: ", ")
            throw LuttyError.message("Unify \(scope) \(key) must be one of: \(names).")
        }
        return value
    }

    func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ fallback: T) throws -> T where T.RawValue == String {
        try optionalChoice(key) ?? fallback
    }
}
