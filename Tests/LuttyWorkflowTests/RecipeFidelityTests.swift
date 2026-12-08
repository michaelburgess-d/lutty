import CoreImage
import Darwin
import Foundation
import Testing
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

// Portable recipes and Automation keep what they record: the target's saved crops, the creative slot with its scene
// exposure, and the content of LUTs a preset names. Tiny generated rows, stills and files only.

private func fidelityRow(_ codes: [Float]) -> CIImage {
    let values: [Float] = codes.flatMap { [$0, $0, $0, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: codes.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func fidelityRender(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func largestDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max() ?? .infinity
}

/// The message of the error `body` throws, or nil when it succeeds.
private func failure(_ body: () throws -> Void) -> String? {
    do { try body() } catch { return error.localizedDescription }
    return nil
}

private func fidelityFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "LuttyRecipeFidelity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func littleEndian(_ words: [UInt32]) -> Data {
    var data = Data()
    for word in words { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
    return data
}

private func darktableStyle(_ plugins: [(operation: String, version: Int, params: Data)]) -> Data {
    let body = plugins.enumerated().map { index, plugin in
        let hex = plugin.params.map { String(format: "%02x", $0) }.joined()
        return """
        <plugin><num>\(index)</num><module>\(plugin.version)</module><operation>\(plugin.operation)</operation>
        <op_params>\(hex)</op_params><enabled>1</enabled><blendop_params></blendop_params>
        <multi_priority>0</multi_priority></plugin>
        """
    }.joined()
    return Data("""
    <darktable_style version="1.0"><info><name>Fixture</name></info><style>\(body)</style></darktable_style>
    """.utf8)
}

/// darktable exposure v6: +`ev` stops with no black offset, which Lutty runs on scene light.
private func exposure(_ ev: Float) -> (operation: String, version: Int, params: Data) {
    ("exposure", 6, littleEndian([0, Float(0).bitPattern, ev.bitPattern, Float(50).bitPattern, Float(-4).bitPattern, 0]))
}

/// darktable lut3d v3 naming `file`, indexed with gamma Rec.709 values.
private func lut3d(_ file: String) -> (operation: String, version: Int, params: Data) {
    var params = Data(file.utf8)
    params.append(Data(count: 512 - params.count))
    params.append(littleEndian([2, 0, 0]))
    params.append(Data(count: 12_288 + 128))
    return ("lut3d", 3, params)
}

/// A RawTherapee preset with a tone curve and a film simulation naming `film.cube`.
private let filmPreset = """
[Exposure]
Curve=1;0;0;0.25;0.15;0.75;0.85;1;1;

[Film Simulation]
Enabled=true
ClutFilename=film.cube
Strength=100

"""

/// 2³ tables, red fastest: one swaps red and blue, the other inverts.
private let swapCube = "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n"
private let invertCube = "LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n"

/// A library folder holding the shared preset bytes beside its own `film.cube`, or none.
private func presetLibrary(_ folder: URL, _ name: String, cube: String?) throws -> (path: String, style: Cube) {
    let directory = folder.appending(path: name)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let preset = directory.appending(path: "look.pp3")
    try Data(filmPreset.utf8).write(to: preset)
    var library = [preset]
    if let cube {
        let lut = directory.appending(path: "film.cube")
        try Data(cube.utf8).write(to: lut)
        library.append(lut)
    }
    return (preset.path, try Cube(file: preset, library: library, cache: nil))
}

@Suite(.fastTest, .timeLimit(.minutes(2)))
struct RecipeFidelityTests {
    private let ramp = fidelityRow([0.3, 0.41, 0.5, 0.6, 0.7])

    /// F6: the creative slot runs a darktable exposure on scene light; a layer runs it after the rendering.
    @Test func recipeKeepsTheCreativeSlotAndItsSceneExposure() throws {
        let folder = try fidelityFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "plus.dtstyle")
        try darktableStyle([exposure(1)]).write(to: url)
        let style = try Cube(file: url)
        #expect(style.sceneExposureGain == 2)
        var source = Grade()
        source.input = .slog3Cine
        source.autoMode = .off
        var graded = source
        graded.look = style
        graded.strength = 0.5
        graded.layerStyles[url.path] = style
        let engine = GradeEngine()
        let reference = fidelityRender(engine.render(ramp, with: graded), engine: engine)

        let recipe = try PortableEditRecipe(name: "Plus", grade: graded, groups: [.styles])
        #expect(recipe.version == 2)
        let restored = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
        let applied = try restored.applying(to: source, groups: [.styles], availableStyles: [url.path: style])
        #expect(applied.look?.id == style.id && applied.strength == 0.5 && applied.styleLayers.isEmpty)
        #expect(largestDifference(fidelityRender(engine.render(ramp, with: applied), engine: engine), reference) < 1e-5)

        // A version 1 recipe stored the slot as the first layer. It still applies as it did, as a layer, which on
        // scene light is a different picture.
        let fingerprint = try PortableEditRecipe.styleFingerprint(of: url)
        let layer = String(decoding: try JSONEncoder().encode(
            StyleLayerDecision(name: "Plus", styleKey: fingerprint, strength: 0.5)), as: UTF8.self)
        let legacy = try JSONDecoder().decode(PortableEditRecipe.self, from: Data("""
        {"id":"\(UUID().uuidString)","name":"Plus","version":1,"references":{"\(fingerprint)":"Plus"},"styleLayers":[\(layer)]}
        """.utf8))
        let layered = try legacy.applying(to: graded, groups: [.styles], availableStyles: [url.path: style])
        #expect(layered.look == nil && layered.strength == 1 && layered.styleLayers.first?.styleKey == url.path)
        #expect(largestDifference(fidelityRender(engine.render(ramp, with: layered), engine: engine), reference) > 0.002)

        // A stock look keeps its slot too. A recipe without a slot is still version 1, which older builds read.
        var stock = source
        stock.look = Cube(stock: .warm)
        stock.strength = 0.4
        let stockRecipe = try PortableEditRecipe(name: "Warm", grade: stock, groups: [.styles])
        #expect(stockRecipe.version == 2)
        #expect(try stockRecipe.applying(to: source, groups: [.styles], availableStyles: [:]).look?.stockLook == .warm)
        #expect(try PortableEditRecipe(name: "Lift", grade: source, groups: [.picture]).version == 1)

        // Version gating: version 1 cannot carry a slot, and a newer recipe is refused.
        let slot = #"{"name":"Plus","styleKey":"\#(fingerprint)","strength":0.5}"#
        for (version, message) in [(1, "version 2"), (PortableEditRecipe.currentVersion + 1, "newer version")] {
            let mislabelled = try JSONDecoder().decode(PortableEditRecipe.self, from: Data("""
            {"id":"\(UUID().uuidString)","name":"Plus","version":\(version),"styleLayers":[],"look":\(slot)}
            """.utf8))
            let error = failure { _ = try mislabelled.prepared(groups: [.styles], availableStyles: [url.path: style]) }
            #expect(error?.contains(message) == true, "\(String(describing: error))")
        }
    }

    /// F7: the same preset bytes beside a different same-named LUT is a different style.
    @Test func presetLUTContentIsPartOfTheRecordedStyle() throws {
        let folder = try fidelityFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try presetLibrary(folder, "first", cube: swapCube)
        let second = try presetLibrary(folder, "second", cube: invertCube)
        let missing = try presetLibrary(folder, "missing", cube: nil)
        let swapFingerprint = PortableEditRecipe.fingerprint(of: Data(swapCube.utf8))
        #expect(first.style.lutDependencies == ["film.cube": swapFingerprint])
        #expect(second.style.lutDependencies == ["film.cube": PortableEditRecipe.fingerprint(of: Data(invertCube.utf8))])
        #expect(missing.style.lutDependencies == ["film.cube": Cube.unavailableLUT])
        #expect(try PortableEditRecipe.styleFingerprint(of: URL(fileURLWithPath: first.path))
                    == PortableEditRecipe.styleFingerprint(of: URL(fileURLWithPath: second.path)))

        // The fixture tells the libraries apart in pixels.
        let engine = GradeEngine()
        let colours = CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 1))
        var graded = Grade()
        graded.autoMode = .off
        graded.styleLayers = [StyleLayerDecision(name: "Film", styleKey: first.path, strength: 1)]
        graded.layerStyles[first.path] = first.style
        var other = graded
        other.styleLayers[0].styleKey = second.path
        other.layerStyles = [second.path: second.style]
        let reference = fidelityRender(engine.render(colours, with: graded), engine: engine)
        #expect(largestDifference(reference, fidelityRender(engine.render(colours, with: other), engine: engine)) > 0.1)

        // A portable recipe.
        let recipe = try PortableEditRecipe(name: "Film", grade: graded, groups: [.styles])
        #expect(recipe.version == 2)
        let saved = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
        for library in [second, missing] {
            let error = failure { _ = try saved.prepared(groups: [.styles], availableStyles: [library.path: library.style]) }
            #expect(error?.contains("differ") == true, "\(String(describing: error))")
        }
        let applied = try saved.applying(to: Grade(), groups: [.styles], availableStyles: [
            second.path: second.style, first.path: first.style,
        ])
        #expect(applied.styleLayers.first?.styleKey == first.path)
        var replay = applied
        replay.autoMode = .off
        #expect(largestDifference(fidelityRender(engine.render(colours, with: replay), engine: engine), reference) < 1e-5)
        // Recipes saved before the record match on the preset file alone, as they did.
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any])
        object["version"] = 1
        object.removeValue(forKey: "lutDependencies")
        let legacy = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(try legacy.applying(to: Grade(), groups: [.styles], availableStyles: [second.path: second.style])
                    .styleLayers.first?.styleKey == second.path)

        // An Automation workflow.
        let step = try #require(try AutomationStep.capture(before: Grade(), after: graded, title: "Film",
                                                           availableStyles: [first.path: first.style]))
        let workflow = AutomationWorkflow(name: "Film", steps: [step])
        #expect(workflow.version == 3)
        let encoded = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        let mismatch = failure { _ = try decoded.prepared(availableStyles: [second.path: second.style]) }
        #expect(mismatch?.contains("differ") == true, "\(String(describing: mismatch))")
        let replayed = try decoded.prepared(availableStyles: [first.path: first.style]).apply(to: Grade(), isVideo: false)
        #expect(replayed.styleLayers.first?.styleKey == first.path)
        var document = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        document["version"] = 1
        #expect(throws: LuttyError.self) {
            try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: document)).validate()
        }
        var steps = try #require(document["steps"] as? [[String: Any]])
        steps[0].removeValue(forKey: "lutDependencies")
        document["steps"] = steps
        let older = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: document))
        #expect(older.version == 1)
        #expect(try older.prepared(availableStyles: [second.path: second.style]).apply(to: Grade(), isVideo: false)
                    .styleLayers.first?.styleKey == second.path)
        // Recording into a workflow loaded from an older file raises the version it is written with.
        var extended = older
        extended.steps.append(try #require(try AutomationStep.capture(before: Grade(), after: graded, title: "Again",
                                                                    availableStyles: [first.path: first.style])))
        #expect(throws: Never.self) { try extended.validate() }
        #expect(extended.version == 3)

        // darktable lut3d records its LUT the same way.
        let lut = folder.appending(path: "first/film.cube")
        let darktable = try StylePresets.darktable(darktableStyle([exposure(0.5), lut3d("film.cube")]), name: "Film",
                                                   library: [lut])
        #expect(darktable.lutDependencies == ["film.cube": swapFingerprint])
        let unresolved = try StylePresets.darktable(darktableStyle([exposure(0.5), lut3d("film.cube")]), name: "Film",
                                                    library: [])
        #expect(unresolved.lutDependencies == ["film.cube": Cube.unavailableLUT])
    }

    /// F5: a recipe crop without variants keeps the target's own per-aspect crops.
    @Test func recipeCropWithoutVariantsKeepsTheTargetsVariants() throws {
        var source = Grade()
        source.crop = .wide
        let recipe = try PortableEditRecipe(name: "Wide", grade: source, groups: [.crop])
        #expect(recipe.version == 1)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any])
        #expect((object["crop"] as? [String: Any])?["variants"] == nil)
        var target = Grade()
        target.cropVariants = ["1:1": CGRect(x: 0, y: 0, width: 0.5625, height: 1),
                               "4:5": CGRect(x: 0.55, y: 0, width: 0.45, height: 1)]
        let applied = try recipe.applying(to: target, groups: [.crop], availableStyles: [:])
        #expect(applied.crop == .wide && applied.cropVariants == target.cropVariants)
        #expect(applied.cropVariant(matchingAspect: 1) == target.cropVariants["1:1"])
        #expect(applied.cropVariant(matchingAspect: 0.8) == target.cropVariants["4:5"])
        // A recipe that has variants replaces them.
        var framed = source
        framed.cropVariants = ["9:16": CGRect(x: 0.2, y: 0, width: 0.3, height: 1)]
        let replacing = try PortableEditRecipe(name: "Vertical", grade: framed, groups: [.crop])
        #expect(try replacing.applying(to: target, groups: [.crop], availableStyles: [:]).cropVariants == framed.cropVariants)
    }

    /// F12: the Auto Frame debug variable no longer reaches production code; small pictures still frame safely.
    @Test func autoFrameDebugVariableIsInertOnSmallPictures() {
        setenv("LUTTY_AUTOFRAME_DEBUG", "1", 1)
        defer { unsetenv("LUTTY_AUTOFRAME_DEBUG") }
        let engine = GradeEngine()
        for size in [CGSize(width: 64, height: 36), CGSize(width: 16, height: 16), CGSize(width: 24, height: 13)] {
            let picture = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.7))
                .cropped(to: CGRect(origin: .zero, size: size))
                .composited(over: CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2)))
                .cropped(to: CGRect(origin: .zero, size: size))
            let advice = engine.frameAdvice(for: picture, grade: Grade(), mode: .auto, cues: FrameCues.none)
            #expect(advice.sourceSize.width > 0)
        }
    }
}
