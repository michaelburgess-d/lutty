import LuttyCamera
import LuttyFoundation
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraPluginTests {
    @Test("The camera plugin declares its commands and settings")
    func descriptor() {
        #expect(CameraPlugin.descriptor.id == .camera)
        #expect(CameraPlugin.descriptor.cliCommandPrefixes == ["camera "])
    }
}
