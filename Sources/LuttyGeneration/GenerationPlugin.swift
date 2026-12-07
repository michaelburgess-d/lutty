import LuttyFoundation

/// Compile-time feature plugin descriptor for Lutty's AI Generation subsystem.
public enum GenerationPlugin: LuttyFeaturePlugin {
    public static let descriptor = LuttyPluginDescriptor(
        id: .generation,
        displayName: "AI Generation",
        summary: "Cloud image/video generation catalog, credential transport, ledger, and reference media pipeline.",
        capabilities: [.inspectorPanel, .stageCanvas, .cliCommands, .settingsGroup, .backgroundJobs, .aiProvider],
        settingsPrefixes: ["ai."],
        cliCommandPrefixes: ["generate "]
    )
}
