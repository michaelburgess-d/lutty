import LuttyFoundation

/// Compile-time feature plugin descriptor for camera control, card access and wireless delivery.
public enum CameraPlugin: LuttyFeaturePlugin {
    public static let descriptor = LuttyPluginDescriptor(
        id: .camera,
        displayName: "Camera",
        summary: "Tethered capture, live view, card selects, camera looks and wireless photo delivery for Sony cameras.",
        capabilities: [.inspectorPanel, .cliCommands, .settingsGroup, .backgroundJobs, .mediaCapture],
        settingsPrefixes: ["camera."],
        cliCommandPrefixes: ["camera "]
    )
}
