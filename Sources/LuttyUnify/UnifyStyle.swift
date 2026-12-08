import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// How one segment hands over to the next.
public enum UnifyTransition: String, CaseIterable, Codable, Identifiable, Sendable {
    case cut
    case dissolve
    case fadeBlack = "fade-black"
    case slide
    case flash

    public var id: Self { self }
    public var title: String {
        switch self {
        case .cut: "Cut"
        case .dissolve: "Dissolve"
        case .fadeBlack: "Fade Through Black"
        case .slide: "Slide"
        case .flash: "Flash Cut"
        }
    }

    /// Dissolves and slides show both segments at once, so their segments overlap.
    public var overlaps: Bool { self == .dissolve || self == .slide }
}

/// Camera movement over a photo.
public enum UnifyMotion: String, CaseIterable, Codable, Identifiable, Sendable {
    case none
    case gentle
    case drift
    case push
    case punch

    public var id: Self { self }
    public var title: String {
        switch self {
        case .none: "None"
        case .gentle: "Gentle Ken Burns"
        case .drift: "Slow Drift"
        case .push: "Push In"
        case .punch: "Punch Zoom"
        }
    }
}

/// Mean-luma class of an item's picture before any creative look.
public enum UnifyBrightness: String, CaseIterable, Codable, Sendable {
    case dark
    case mid
    case bright

    public static let darkThreshold = 0.28
    public static let brightThreshold = 0.58

    /// Classify a display-referred Rec.709 mean luma.
    public init(luma: Double) {
        self = luma < Self.darkThreshold ? .dark : (luma > Self.brightThreshold ? .bright : .mid)
    }
}

/// A creative look chosen for one segment: a stock look plus picture deltas added to the base adjustments.
public struct UnifyLook: Codable, Equatable, Sendable {
    /// Stable `StockLook` raw value, or nil for no creative look.
    public var stock: String?
    public var strength: Double
    public var picture: PictureAdjustments
    public var title: String

    public init(stock: StockLook? = nil, strength: Double = 1, picture: PictureAdjustments = .init(), title: String? = nil) {
        self.stock = stock?.rawValue
        self.strength = strength
        self.picture = picture
        self.title = title ?? stock?.title ?? "No Look"
    }

    public var stockLook: StockLook? { stock.flatMap(StockLook.init(rawValue:)) }

    func scaled(by amount: Double) -> Self {
        var result = self
        result.strength = strength * amount
        result.picture = picture.scaled(by: amount)
        return result
    }
}

/// The per-style defaults for pacing, transitions, motion and audio.
public struct UnifyRecipe: Equatable, Sendable {
    public var photoSeconds: Double
    public var maxClipSeconds: Double
    public var transition: UnifyTransition
    public var transitionSeconds: Double
    public var motion: UnifyMotion
    /// Fade from black at the start and to black at the end.
    public var edgeFadeSeconds: Double
    public var keepsClipAudio = true
    public var bassDB = 0.0
    public var trebleDB = 0.0
    public var noiseReduction = 0.0
    public var targetSeconds: Double?
    public var letterbox = false
    public var beforeAfter = false
    public var beatSync = false
    public var titleFont = "HelveticaNeue-Light"
    public var subtitleFont = "HelveticaNeue"
}

/// A Unify type ("vibe"): the overall feel of the finished reel.
public enum UnifyStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case slideshow
    case screensaver
    case dayVibe = "day-vibe"
    case nightVibe = "night-vibe"
    case partyVibe = "party-vibe"
    case cinematic
    case memories
    case noir
    case highlights
    case beforeAfter = "before-after"
    case beatSync = "beat-sync"

    public var id: Self { self }

    /// The four starter templates shown initially in the Unify template picker (UX-042).
    public static var starterTemplates: [UnifyStyle] { [.slideshow, .cinematic, .memories, .highlights] }

    /// Templates shown in the expanded Unify template grid; `beforeAfter` and `beatSync` remain as toggles (O-24).
    public static var gridTemplates: [UnifyStyle] { allCases.filter { $0 != .beforeAfter && $0 != .beatSync } }

    public var title: String {
        switch self {
        case .slideshow: "Slideshow"
        case .screensaver: "Screensaver"
        case .dayVibe: "Day Vibe"
        case .nightVibe: "Night Vibe"
        case .partyVibe: "Party Vibe"
        case .cinematic: "Cinematic"
        case .memories: "Memories"
        case .noir: "Noir"
        case .highlights: "Highlights"
        case .beforeAfter: "Before / After"
        case .beatSync: "Beat Sync"
        }
    }

    /// SF Symbol name, available on macOS 14.
    public var icon: String {
        switch self {
        case .slideshow: "photo.on.rectangle.angled"
        case .screensaver: "sparkles.tv"
        case .dayVibe: "sun.max"
        case .nightVibe: "moon.stars"
        case .partyVibe: "party.popper"
        case .cinematic: "film"
        case .memories: "heart.text.square"
        case .noir: "circle.lefthalf.filled"
        case .highlights: "bolt"
        case .beforeAfter: "square.split.2x1"
        case .beatSync: "metronome"
        }
    }

    public var detail: String {
        switch self {
        case .slideshow: "Classic pacing with soft dissolves and a gentle Ken Burns drift."
        case .screensaver: "Long, slow drifts with silent pictures that loop seamlessly."
        case .dayVibe: "Bright, airy colour that lifts dark shots and warms the rest."
        case .nightVibe: "Moody contrast: bright shots turn black and white, dark ones glow with neon colour."
        case .partyVibe: "Fast flash cuts, punchy zooms and saturated club colour."
        case .cinematic: "Widescreen bars, teal and amber grading and slow fades through black."
        case .memories: "Warm, nostalgic tones with soft vignettes and unhurried dissolves."
        case .noir: "Deep black and white with slow pushes and fades through black."
        case .highlights: "A quick 30 second recap with punchy colour and short clips."
        case .beforeAfter: "Each shot starts as the original, then a wipe reveals the finished grade."
        case .beatSync: "Hard cuts that land on the beats of your soundtrack."
        }
    }

    public var recipe: UnifyRecipe {
        switch self {
        case .slideshow:
            UnifyRecipe(photoSeconds: 5, maxClipSeconds: 12, transition: .dissolve, transitionSeconds: 0.8,
                        motion: .gentle, edgeFadeSeconds: 0.6, noiseReduction: 0.25)
        case .screensaver:
            UnifyRecipe(photoSeconds: 12, maxClipSeconds: 20, transition: .dissolve, transitionSeconds: 2.5,
                        motion: .drift, edgeFadeSeconds: 1.5, keepsClipAudio: false, titleFont: "HelveticaNeue-UltraLight")
        case .dayVibe:
            UnifyRecipe(photoSeconds: 4, maxClipSeconds: 8, transition: .dissolve, transitionSeconds: 0.6,
                        motion: .gentle, edgeFadeSeconds: 0.5, noiseReduction: 0.3, titleFont: "AvenirNext-Medium",
                        subtitleFont: "AvenirNext-Regular")
        case .nightVibe:
            UnifyRecipe(photoSeconds: 4.5, maxClipSeconds: 8, transition: .fadeBlack, transitionSeconds: 0.7,
                        motion: .push, edgeFadeSeconds: 0.6, bassDB: 3, trebleDB: -2, titleFont: "AvenirNext-DemiBold",
                        subtitleFont: "AvenirNext-Regular")
        case .partyVibe:
            UnifyRecipe(photoSeconds: 1.6, maxClipSeconds: 3.5, transition: .flash, transitionSeconds: 0.12,
                        motion: .punch, edgeFadeSeconds: 0.3, bassDB: 5, titleFont: "AvenirNext-Heavy",
                        subtitleFont: "AvenirNext-DemiBold")
        case .cinematic:
            UnifyRecipe(photoSeconds: 5, maxClipSeconds: 10, transition: .fadeBlack, transitionSeconds: 1,
                        motion: .push, edgeFadeSeconds: 0.8, noiseReduction: 0.2, letterbox: true,
                        titleFont: "Didot", subtitleFont: "Didot-Italic")
        case .memories:
            UnifyRecipe(photoSeconds: 5.5, maxClipSeconds: 10, transition: .dissolve, transitionSeconds: 1.2,
                        motion: .gentle, edgeFadeSeconds: 0.8, trebleDB: -1, noiseReduction: 0.3,
                        titleFont: "Didot", subtitleFont: "Didot-Italic")
        case .noir:
            UnifyRecipe(photoSeconds: 5, maxClipSeconds: 10, transition: .fadeBlack, transitionSeconds: 0.9,
                        motion: .push, edgeFadeSeconds: 0.8, titleFont: "Didot", subtitleFont: "Didot-Italic")
        case .highlights:
            UnifyRecipe(photoSeconds: 2.2, maxClipSeconds: 4, transition: .dissolve, transitionSeconds: 0.25,
                        motion: .punch, edgeFadeSeconds: 0.4, targetSeconds: 30, titleFont: "HelveticaNeue-Bold",
                        subtitleFont: "HelveticaNeue-Medium")
        case .beforeAfter:
            UnifyRecipe(photoSeconds: 5, maxClipSeconds: 8, transition: .dissolve, transitionSeconds: 0.5,
                        motion: .none, edgeFadeSeconds: 0.5, noiseReduction: 0.2, beforeAfter: true)
        case .beatSync:
            UnifyRecipe(photoSeconds: 2, maxClipSeconds: 4, transition: .cut, transitionSeconds: 0,
                        motion: .punch, edgeFadeSeconds: 0.3, keepsClipAudio: false, beatSync: true,
                        titleFont: "AvenirNext-Heavy", subtitleFont: "AvenirNext-DemiBold")
        }
    }

    /// The deterministic look for the `index`-th item of the reel.
    public func look(for brightness: UnifyBrightness, index: Int) -> UnifyLook {
        func pick(_ looks: [StockLook]) -> StockLook { looks[abs(index) % looks.count] }
        var picture = PictureAdjustments()
        switch self {
        case .slideshow:
            picture.contrast = 0.06
            picture.brilliance = 0.08
            return UnifyLook(picture: picture, title: "Polish")
        case .screensaver:
            picture.vignette = 0.18
            return UnifyLook(stock: .natural, picture: picture)
        case .dayVibe:
            switch brightness {
            case .dark:
                picture.exposure = 0.35
                picture.shadows = 0.3
                return UnifyLook(stock: .luminous, strength: 0.9, picture: picture)
            case .mid:
                picture.brilliance = 0.1
                let stock = pick([.vibrant, .warm])
                return UnifyLook(stock: stock, strength: stock == .vibrant ? 0.75 : 0.7, picture: picture)
            case .bright:
                picture.highlights = -0.3
                return UnifyLook(stock: .warm, strength: 0.45, picture: picture)
            }
        case .nightVibe:
            switch brightness {
            case .bright:
                picture.contrast = 0.2
                picture.exposure = -0.45
                picture.vignette = 0.35
                return UnifyLook(stock: .starkMono, picture: picture)
            case .mid:
                picture.vignette = 0.25
                return UnifyLook(stock: pick([.dramatic, .tealAmber]), strength: 0.85, picture: picture)
            case .dark:
                picture.shadows = -0.12
                picture.vignette = 0.2
                return UnifyLook(stock: pick([.neonDusk, .orangeBlue]), strength: 0.8, picture: picture)
            }
        case .partyVibe:
            picture.saturation = 0.15
            picture.contrast = 0.12
            return UnifyLook(stock: pick([.vibrant, .neonDusk, .violetGold, .orangeBlue]), strength: 0.85, picture: picture)
        case .cinematic:
            picture.contrast = 0.05
            return UnifyLook(stock: pick([.tealAmber, .orangeBlue]), strength: 0.65, picture: picture)
        case .memories:
            picture.vignette = 0.2
            picture.shadows = 0.1
            return UnifyLook(stock: pick([.amber, .roseGold, .quiet]), strength: 0.75, picture: picture)
        case .noir:
            picture.vignette = 0.2
            switch brightness {
            case .dark: return UnifyLook(stock: .silverGelatin, picture: picture)
            case .mid: return UnifyLook(stock: .starkMono, picture: picture)
            case .bright:
                picture.exposure = -0.3
                return UnifyLook(stock: .starkMono, picture: picture)
            }
        case .highlights:
            return UnifyLook(stock: pick([.richContrast, .vibrant]), strength: 0.8)
        case .beforeAfter:
            return UnifyLook(stock: .richContrast, strength: 0.45, title: "Auto Enhance")
        case .beatSync:
            picture.contrast = 0.08
            return UnifyLook(stock: pick([.richContrast, .vibrant]), strength: 0.7, picture: picture)
        }
    }
}

extension PictureAdjustments {
    func scaled(by amount: Double) -> Self {
        var result = self
        for key in Self.toneKeys { result[keyPath: key] *= amount }
        return result
    }

    /// Add deltas on top of these adjustments and clamp each to the range `adjustPicture` honours.
    func adding(_ delta: Self) -> Self {
        var result = self
        for key in Self.toneKeys {
            result[keyPath: key] = Self.clamp(self[keyPath: key] + delta[keyPath: key], to: Self.toneRange(key))
        }
        return result
    }

    /// The picture controls a vibe can adjust. Noise reduction and sharpness are left to the item's own grade.
    static var toneKeys: [WritableKeyPath<Self, Double>] {
        [\.exposure, \.contrast, \.brilliance, \.blackPoint, \.saturation, \.vibrance, \.highlights, \.shadows,
         \.warmth, \.tint, \.definition, \.vignette]
    }

    /// The range `adjustPicture` honours for a tone control.
    static func toneRange(_ key: WritableKeyPath<Self, Double>) -> ClosedRange<Double> {
        if key == \.exposure { return -4...4 }
        if key == \.vignette || key == \.definition { return 0...1 }
        return -1...1
    }
}
