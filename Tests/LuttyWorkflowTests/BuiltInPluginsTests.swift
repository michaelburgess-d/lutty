import LuttyCamera
import LuttyFoundation
import LuttyGeneration
import LuttyRecord
import LuttyTimeline
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct BuiltInPluginsTests {
    @Test("All compile-time built-in feature plugins register with valid acyclic descriptors")
    func builtInPluginsValidateCleanly() throws {
        let registry = LuttyPluginRegistry()
        try registry.register(GenerationPlugin.self)
        try registry.register(TimelinePlugin.self)
        try registry.register(RecordPlugin.self)
        try registry.register(CameraPlugin.self)

        let ordered = try registry.validateDependencies()
        #expect(ordered.map(\.id) == [.generation, .timeline, .record, .camera])
        #expect(registry.plugins(with: .aiProvider).map(\.id) == [.generation])
        #expect(registry.plugins(with: .mediaCapture).map(\.id) == [.record, .camera])
        #expect(registry.plugins(with: .cliCommands).count == 4)
    }
}
