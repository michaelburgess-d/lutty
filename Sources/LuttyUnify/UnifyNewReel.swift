import Foundation

/// The shape a new reel starts with, and when Lutty may render its preview before anyone presses Play.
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

extension UnifyCanvas {
    /// The canvas a new Reel project has until its first media sets one.
    public static let newProject: Self = .portrait1080
    /// The shapes offered while a new reel is still empty.
    public static let newProjectChoices: [Self] = [.portrait1080, .square1080, .landscape1080]
}

/// Whether a reel preview may be rendered while nobody has asked for it.
public struct UnifyIdlePreview: Equatable, Sendable {
    /// The "Prepare Reel previews while idle" setting.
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
