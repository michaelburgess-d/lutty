import Foundation
@testable import LuttyCamera
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraSettingTests {
    @Test("Names match the camera's display", arguments: [
        (CameraSetting.iso, 0xFF_FFFF, "auto"), (.iso, 0x1000_0032, "50"), (.iso, 400, "400"),
        (.shutter, 0x1_0064, "1/100"), (.shutter, 0x12C_000A, "30s"), (.shutter, 0x4_000A, "0.4s"), (.shutter, 0, "bulb"),
        (.aperture, 180, "f/1.8"), (.aperture, 1100, "f/11"),
        (.exposureCompensation, 0xFED4, "-0.3"), (.exposureCompensation, 1000, "+1"), (.exposureCompensation, 0, "0"),
        (.whiteBalance, 0x8012, "temperature"), (.drive, 0x18012, "continuous-lo"), (.log, 0x501, "on"),
        (.monitorLook, 0x110, "user16"), (.pictureProfile, 0xB, "pp11"), (.drive, 0x58310, "0x58310"),
    ])
    func names(setting: CameraSetting, raw: UInt64, name: String) {
        #expect(setting.name(for: raw) == name)
        #expect(setting.raw(from: name, among: [raw]) == raw)
    }

    @Test("Typed values find the camera's nearest spelling")
    func typed() {
        #expect(CameraSetting.iso.raw(from: "50", among: [0x1000_0032, 100]) == 0x1000_0032)
        #expect(CameraSetting.iso.raw(from: "AUTO", among: [0xFF_FFFF]) == 0xFF_FFFF)
        #expect(CameraSetting.shutter.raw(from: "0.01", among: [0x1_0064]) == 0x1_0064)
        #expect(CameraSetting.shutter.raw(from: "30", among: [0x12C_000A]) == 0x12C_000A)
        #expect(CameraSetting.shutter.raw(from: "1/99999", among: [0x1_0064]) == nil)
        #expect(CameraSetting.aperture.raw(from: "2.8", among: []) == 280)
        #expect(CameraSetting.exposureCompensation.raw(from: "-0.3", among: [0xFED4]) == 0xFED4)
        #expect(CameraSetting.colourTemperature.raw(from: "5600K", among: []) == 5600)
        #expect(CameraSetting.drive.raw(from: "0x58310", among: [0x58310]) == 0x58310)
        #expect(CameraSetting.drive.raw(from: "0x58310", among: [1]) == nil)
        for text in ["", "/", "1/0", "nan", "-1", "f"] {
            #expect(CameraSetting.shutter.raw(from: text, among: [0x1_0064]) == nil)
            #expect(CameraSetting.aperture.raw(from: text, among: [180]) == nil)
        }
    }

    @Test("The first original wins, separately for each mode")
    func journal() {
        let photo = SettingsJournal.Context(program: 1, log: 0), movie = SettingsJournal.Context(program: 0x78053, log: 1)
        var journal = SettingsJournal()
        journal.record(CameraSetting.iso.code, original: 100, in: photo)
        journal.record(CameraSetting.iso.code, original: 200, in: photo)
        journal.record(CameraSetting.iso.code, original: 800, in: movie)
        journal.record(PropertyCode.logMode, original: 1, in: movie)
        #expect(journal.entries.map(\.original) == [100, 800])
        #expect(journal.contexts(startingAt: photo) == [photo, movie])
        #expect(journal.logProgram == 0x78053)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraCubeTests {
    static func cube(_ size: Int, value: String = "0.5 0.25 1", header: String = "") -> String {
        "# made for a test\nTITLE \"x\"\n\(header)LUT_3D_SIZE \(size)\n" + String(repeating: value + "\n", count: size * size * size)
    }

    @Test("A valid look is rewritten in the form the camera is known to accept")
    func canonical() throws {
        let cube = try CameraCube(text: Self.cube(17, value: "1.2 0.123456789 -0.5"), name: "My look.cube")
        let lines = String(decoding: cube.file, as: UTF8.self).components(separatedBy: "\r\n")
        #expect(lines[0] == "TITLE \"My look\"")
        #expect(lines[1] == "LUT_3D_SIZE 17")
        #expect(lines[4] == "1.000000 0.123457 0.000000")
        #expect(lines.count == 4 + 17 * 17 * 17 + 1)
        #expect(cube.limitedValues == 2 * 17 * 17 * 17)
        #expect(try CameraCube(text: String(decoding: cube.file, as: UTF8.self), name: "My look.cube").file == cube.file)
    }

    @Test("Looks the camera cannot take are refused", arguments: [
        cube(16), cube(65).prefix(200).description, "LUT_3D_SIZE 17\n0 0 0\n", cube(17) + "0 0 0\n", cube(17, value: "nan 0 0"),
        cube(17, value: "0 0"), cube(17, value: "a b c"), "LUT_1D_SIZE 4\n" + cube(17), cube(17, header: "DOMAIN_MAX 2 2 2\n"), "",
        "0 0 0\n", cube(17, header: "LUT_3D_SIZE 17\n"),
    ])
    func refused(text: String) {
        #expect(throws: CameraError.self) { try CameraCube(text: text, name: "a.cube") }
    }

    @Test("Names follow the camera's rules", arguments: [
        ".hidden.cube", "look.txt", ".cube", "Zoë.cube", "a/b.cube", String(repeating: "n", count: 59) + ".cube",
    ])
    func names(name: String) {
        #expect(throws: CameraError.self) { try CameraCube(text: Self.cube(17), name: name) }
    }

    @Test("The longest name is accepted")
    func longestName() throws {
        #expect(try CameraCube(text: Self.cube(17), name: String(repeating: "n", count: 58) + ".cube").name.count == 63)
    }
}
