import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraCubeTests {
    static func cube(_ size: Int, value: String = "0.5 0.25 1", header: String = "") -> String {
        "# made for a test\nTITLE \"x\"\n\(header)LUT_3D_SIZE \(size)\n" + String(repeating: value + "\n", count: size * size * size)
    }
}
