import LuttyFoundation

/// Compile-time feature plugin descriptor for Lutty's Live Record & Stream Capture subsystem.
public enum RecordPlugin: LuttyFeaturePlugin {
    public static let descriptor = LuttyPluginDescriptor(
        id: .record,
        displayName: "Record & Stream",
        summary: "Multi-source camera, microphone, and screen capture, live muxing, pointer logging, global cues, and streaming.",
        capabilities: [.inspectorPanel, .stageCanvas, .cliCommands, .settingsGroup, .backgroundJobs, .mediaCapture],
        settingsPrefixes: ["record."],
        cliCommandPrefixes: ["record ", "stream "]
    )
}
