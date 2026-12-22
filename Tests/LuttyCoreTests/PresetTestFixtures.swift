import CoreImage
import Foundation
import LuttyTestSupport
@testable import LuttyCore

/// Lightroom and darktable presets built in memory, and rendering through a loaded style.

/// Lightroom keeps sliders as attributes and point curves as elements.
func lightroomStyle(_ attributes: String, elements: String = "", processVersion: String? = "15.4") throws -> Cube {
    let version = processVersion.map { #"crs:ProcessVersion="\#($0)""# } ?? ""
    return try StylePresets.xmp(Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(version) \(attributes)>
              \(elements)
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """.utf8), name: "Preset")
}

/// darktable stores each module's settings as hexadecimal bytes of a C structure.
enum DarktableFixture {
    static func words(_ values: UInt32...) -> Data {
        values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    }

    static func floats(_ values: Float...) -> Data { values.reduce(into: Data()) { $0.append(words($1.bitPattern)) } }

    /// Version 6 settings of the exposure module.
    static func exposure(stops: Float, black: Float = 0) -> Data {
        words(0) + floats(black, stops, 50, -4) + words(0)
    }

    /// Settings of the lut3d module for a table in a file. Version 3 adds an embedded table, empty here.
    static func lut3D(_ path: String, colorSpace: UInt32 = 2, interpolation: UInt32 = 0, version: Int = 3) -> Data {
        let name = Data(path.utf8)
        let settings = name + Data(count: 512 - name.count) + words(colorSpace, interpolation)
        return version == 3 ? settings + words(0) + Data(count: 12_288 + 128) : settings
    }

    static func module(_ operation: String, version: Int, _ settings: Data, enabled: Bool = true) -> String {
        """
        <plugin><num>0</num><module>\(version)</module><operation>\(operation)</operation>
        <op_params>\(settings.map { String(format: "%02x", $0) }.joined())</op_params><enabled>\(enabled ? 1 : 0)</enabled>
        <blendop_params></blendop_params><blendop_version>11</blendop_version><multi_priority>0</multi_priority></plugin>
        """
    }

    static func file(_ modules: String...) -> Data {
        Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <darktable_style version="1.0"><info><name>Style</name><description></description></info>
            <style>\(modules.joined())</style></darktable_style>
            """.utf8)
    }

    /// One stop brighter and nothing else, which Lutty applies to scene light.
    static func plusOneStop() throws -> Cube {
        try StylePresets.darktable(file(module("exposure", version: 6, exposure(stops: 1))), name: "Plus one", library: [])
    }
}

/// Encoded Rec.709 colours through a style.
func styledRow(_ style: Cube, _ colours: [SIMD3<Float>], engine: GradeEngine = GradeEngine()) -> [SIMD3<Float>] {
    engine.readRow(style.apply(to: pixelRow(colours)))
}

func grey(_ value: Float) -> SIMD3<Float> { SIMD3(repeating: value) }
