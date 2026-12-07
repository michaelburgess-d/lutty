import LuttyFoundation

/// Compile-time feature plugin descriptor for Lutty's Visual NLE Timeline subsystem.
public enum TimelinePlugin: LuttyFeaturePlugin {
    public static let descriptor = LuttyPluginDescriptor(
        id: .timeline,
        displayName: "Visual Timeline",
        summary: "Reusable NLE timeline model, single-clip and composite adapters, and timeline editing operations.",
        capabilities: [.stageCanvas, .cliCommands, .settingsGroup],
        settingsPrefixes: ["editing.timeline.", "timeline."],
        cliCommandPrefixes: ["timeline "]
    )
}
