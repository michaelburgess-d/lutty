import LuttyCamera
import LuttyFoundation
import LuttyGeneration
import LuttyRecord
import LuttyTimeline

/// Registers Lutty's compile-time built-in feature plugins into `LuttyPluginRegistry.shared`.
enum LuttyBuiltInPlugins {
    static let all: [any LuttyFeaturePlugin.Type] = [
        GenerationPlugin.self,
        TimelinePlugin.self,
        RecordPlugin.self,
        CameraPlugin.self,
    ]

    static func registerAll(into registry: LuttyPluginRegistry = .shared) {
        for plugin in all {
            registry.registerIfNeeded(plugin)
        }
        assert((try? registry.validateDependencies()) != nil, "Built-in Lutty plugin graph must be valid and acyclic.")
    }
}
