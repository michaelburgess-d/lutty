/// Changing a setting straight from the command palette, one step at a time.
extension SettingDescriptor {
    /// Settings that a quick change can't handle safely: they belong to a control elsewhere, cost money, share
    /// more with a service, or need macOS to ask first. The palette opens these on their Settings page.
    private static let changedOnTheirPage: Set<String> = [
        "ai.generation.defaultMode",
        "ai.generation.stripReferenceMetadata",
        "ai.openRouter.credentialSource",
        "appearance.layout.selector",
        "appearance.layout.showInspector",
        "appearance.notifications.longJobs",
        "appearance.viewer.sdrViewingTransform",
        "editing.crop.guide",
        "editing.timeline.rippleDelete",
    ]

    /// Whether one key press can change the setting where it's listed: an on/off setting, or a short list of choices
    /// that needs no download, network, permission or restart.
    public var changesInPlace: Bool {
        let needsMore: SettingFlags = [.needsRestart, .usesNetwork, .requiresDownload, .requiresPermission]
        guard flags.isDisjoint(with: needsMore), openChoicePrefix == nil,
              !Self.changedOnTheirPage.contains(key) else { return false }
        return switch kind {
        case .bool: true
        case .choice(let choices): choices.count > 1
        default: false
        }
    }

    /// The value one step after `current`: the other of on and off, or the next choice, starting again after the
    /// last. Nil for a setting that doesn't change in place.
    public func nextValue(after current: SettingValue) -> SettingValue? {
        guard changesInPlace else { return nil }
        switch kind {
        case .bool:
            return .bool(!(current.boolValue ?? defaultValue.boolValue ?? false))
        case .choice(let choices):
            let index = choices.firstIndex { $0.value == current.stringValue } ?? -1
            return .string(choices[(index + 1) % choices.count].value)
        default:
            return nil
        }
    }
}
