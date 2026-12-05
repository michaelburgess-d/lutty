import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutoBiasTests {
    @Test func capturesOnlyPersonalControlsAndClampsTheSum() throws {
        var baseline = PictureAdjustments()
        baseline.exposure = 1
        baseline.warmth = -0.25
        var adjusted = baseline
        adjusted.exposure = 2
        adjusted.warmth = 0.25
        adjusted.saturation = 0.5
        adjusted.definition = 0.75
        let bias = try AutoBias.difference(from: baseline, to: adjusted)
        #expect(bias.offsets == [.exposure: 1, .warmth: 0.5, .saturation: 0.5])

        var picture = PictureAdjustments()
        picture.exposure = 3.5
        picture.saturation = 0.8
        picture.noiseReduction = 0.1
        let applied = bias.applying(to: picture)
        #expect(applied.exposure == 4)
        #expect(applied.warmth == 0.5)
        #expect(applied.saturation == 1)
        #expect(applied.noiseReduction == 0.1)
        #expect(applied.definition == 0)
        #expect(picture.exposure == 3.5)
    }

    @Test func encodesSliderNamesAndRejectsInvalidOffsets() throws {
        let offset = try AutoBias(offsets: [.warmth: 0.25, .contrast: 0])
        let encoded = try JSONEncoder().encode(offset)
        #expect(String(decoding: encoded, as: UTF8.self) == #"{"warmth":0.25}"#)
        #expect(try JSONDecoder().decode(AutoBias.self, from: encoded) == offset)
        for malformed in [#"{"sharpness":1}"#, #"{"warmth":2.1}"#, #"{"contrast":"0.1"}"#] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(AutoBias.self, from: Data(malformed.utf8))
            }
        }
        #expect(throws: LuttyError.self) { try AutoBias(offsets: [.exposure: .infinity]) }
    }

    @Test(arguments: [InputProfile.display, .slog3Cine])
    func sharedRenderMatchesMovingTheSliders(input: InputProfile) throws {
        let engine = GradeEngine()
        let image = CIImage(color: CIColor(red: 0.46, green: 0.48, blue: 0.53))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let bias = try AutoBias(offsets: [.exposure: 0.25, .warmth: 0.25, .contrast: -0.15, .shadows: 0.1])
        var stored = Grade()
        stored.input = input
        stored.autoMode = .auto
        stored.autoAdjustment = AutoAdjustment(mode: .auto, scope: .still, sampleCount: 64, exposureStops: 0.1)
        stored.autoBias = bias
        var baked = stored
        baked.autoBias = nil
        baked.picture.exposure = 0.25
        baked.picture.warmth = 0.25
        baked.picture.contrast = -0.15
        baked.picture.shadows = 0.1

        func rendered(_ grade: Grade) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 8 * 8 * 4)
            engine.context.render(engine.render(image, with: grade), toBitmap: &data, rowBytes: 8 * 4,
                                  bounds: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            return data
        }

        #expect(rendered(stored) == rendered(baked))
        baked.picture = PictureAdjustments()
        #expect(rendered(stored) != rendered(baked))
        stored.autoMode = .off
        baked.autoMode = .off
        #expect(rendered(stored) == rendered(baked))
    }

    @Test func cameraResolvedCopyStaysFixedWhenStoreChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-copy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AutoBiasStore(directory: folder)
        let camera = try #require(AutoBiasCameraIdentity(make: "Apple", model: "iPhone 17 Pro"))
        let key = AutoBiasKey(camera: camera, kind: .still)
        let original = try AutoBias(offsets: [.warmth: 0.25, .shadows: 0.1])
        let updated = try AutoBias(offsets: [.warmth: -0.5])
        try store.set(.init(key: key, offset: original))

        let resolved = try #require(AutoBiasStore.resolve(try store.entries(), camera: camera, profile: .display, kind: .still))
        let engine = GradeEngine()
        let image = CIImage(color: CIColor(red: 0.46, green: 0.48, blue: 0.53))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        var grade = Grade()
        grade.input = .display
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .still, sampleCount: 64, exposureStops: 0.1)
        grade.autoBias = try resolved.resolvedOffset()

        func rendered(_ grade: Grade) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 8 * 8 * 4)
            engine.context.render(engine.render(image, with: grade), toBitmap: &data, rowBytes: 8 * 4,
                                  bounds: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            return data
        }

        let beforeStoreChange = rendered(grade)
        try store.set(.init(key: key, offset: updated))
        #expect(grade.autoBias == original)
        #expect(rendered(grade) == beforeStoreChange)
        try store.remove(key)
        #expect(grade.autoBias == original)
        #expect(rendered(grade) == beforeStoreChange)
    }
}
