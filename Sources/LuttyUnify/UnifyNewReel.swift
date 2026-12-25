import Foundation
import LuttyCore

/// The shape a new reel starts with, and when Lutty may get it ready before anyone presses Play.
extension UnifyPlan {
    /// The canvas most of `items` were shot for: 9:16 when more than half are upright, 16:9 when more than half are
    /// wide. Nil when neither is true, so the reel keeps the shape it has.
    public static func canvasFollowing(_ items: [UnifyItem]) -> UnifyCanvas? {
        let upright = items.count(where: { $0.width > 0 && $0.height > $0.width })
        let wide = items.count(where: { $0.height > 0 && $0.width > $0.height })
        if upright * 2 > items.count { return .portrait1080 }
        if wide * 2 > items.count { return .landscape1080 }
        return nil
    }
}

extension UnifyOptions {
    /// The options of a new reel made from `sources` in one go: their shape, as the first media sets a new Reel
    /// project's. Only sizes are read, so nothing is decoded. A file that can't be read has no say.
    public static func newReel(of sources: [UnifySource]) async -> UnifyOptions {
        var items: [UnifyItem] = []
        for source in sources {
            guard let size = (try? await MediaMetadataReader.read(source.url))?.pixelSize else { continue }
            let crop = source.grade.cropBounds(in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            items.append(UnifyItem(url: source.url, kind: GradeEngine.isVideo(source.url) ? .clip : .photo,
                                   width: Int(crop.width), height: Int(crop.height)))
        }
        var options = UnifyOptions()
        options.canvas = UnifyPlan.canvasFollowing(items) ?? .newProject
        return options
    }
}

extension UnifyCanvas {
    /// The canvas a new Reel project has until its first media sets one.
    public static let newProject: Self = .portrait1080
    /// The shapes offered while a new reel is still empty.
    public static let newProjectChoices: [Self] = [.portrait1080, .square1080, .landscape1080]
}

/// Whether a reel may be got ready to play while nobody has asked for it.
public struct UnifyIdlePreview: Equatable, Sendable {
    /// The "Get Reels ready to play while idle" setting.
    public var isOn: Bool
    public var reelIsVisible: Bool
    public var lowPowerMode: Bool
    public var thermalState: ProcessInfo.ThermalState
    /// Any export, of this reel or anything else.
    public var isExporting: Bool

    public static let settingKey = "timeline.reelPreviewsWhileIdle"
    /// How long the reel must stay unchanged first.
    public static let delay: Duration = .seconds(1)

    public init(isOn: Bool, reelIsVisible: Bool, lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState,
                isExporting: Bool) {
        self.isOn = isOn
        self.reelIsVisible = reelIsVisible
        self.lowPowerMode = lowPowerMode
        self.thermalState = thermalState
        self.isExporting = isExporting
    }

    public var isAllowed: Bool {
        isOn && reelIsVisible && !lowPowerMode && !isExporting
            && (thermalState == .nominal || thermalState == .fair)
    }
}

extension UnifyOptions {
    /// How long a reel made from a set of picks may run before its shots are shortened.
    public static let shortReelSeconds = 30.0

    /// A reel in `style` that shows every shot as the person finished it. The style sets the pace and nothing else.
    public static func shortReel(_ style: UnifyStyle, canvas: UnifyCanvas) -> UnifyOptions {
        var options = UnifyOptions(style: style)
        options.canvas = canvas
        options.styling = .keepEdits
        return options
    }

    /// These options held to `shortReelSeconds`. A reel that is short already keeps its own pace, because a target
    /// length would stretch it.
    public func keptShort(for items: [UnifyItem]) throws -> UnifyOptions {
        // The same pace in a style without a target length of its own.
        var paced = self
        let own = style.recipe
        paced.style = .slideshow
        paced.targetSeconds = nil
        paced.photoSeconds = photoSeconds ?? own.photoSeconds
        paced.maxClipSeconds = maxClipSeconds ?? own.maxClipSeconds
        paced.transition = recipe.transition
        paced.transitionSeconds = recipe.transitionSeconds
        paced.beatSync = false
        let length = try Unify.plan(items: items, options: paced).duration
        var options = self
        options.targetSeconds = length > Self.shortReelSeconds ? Self.shortReelSeconds
            : own.targetSeconds == nil ? nil : max(Self.targetSecondsRange.lowerBound, length)
        return options
    }
}
