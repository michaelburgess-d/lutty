import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

private func renderPatches(_ patches: [SIMD3<Float>], with cube: Cube) -> [SIMD3<Float>] {
    let values: [Float] = patches.flatMap { [$0.x, $0.y, $0.z, 1] }
    let image = CIImage(
        bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
        bytesPerRow: values.count * MemoryLayout<Float>.size,
        size: CGSize(width: patches.count, height: 1),
        format: .RGBAf,
        colorSpace: nil
    )
    let outputImage = cube.apply(to: image)
    let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf.rawValue])
    var result = [Float](repeating: 0, count: patches.count * 4)
    context.render(
        outputImage,
        toBitmap: &result,
        rowBytes: patches.count * 4 * MemoryLayout<Float>.size,
        bounds: image.extent,
        format: .RGBAf,
        colorSpace: nil
    )
    return (0..<patches.count).map { SIMD3(result[$0 * 4], result[$0 * 4 + 1], result[$0 * 4 + 2]) }
}

private func writeTempFile(name: String, contents: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyCLFTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appending(path: name)
    try contents.write(to: file, atomically: true, encoding: .utf8)
    return file
}

@Test(.fastTest, .timeLimit(.minutes(1))) func identityCLFAndMetadataImport() throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <ProcessList id="urn:test:identity-v3" name="ACES Identity" compCLFversion="3.0" xmlns="urn:AMPAS:CLF:v3.0">
      <Description>Pass-through identity transform</Description>
      <InputDescriptor>ACES2065-1</InputDescriptor>
      <OutputDescriptor>ACES2065-1</OutputDescriptor>
      <Info>
        <AppRelease>Lutty Tests</AppRelease>
      </Info>
      <Matrix id="m1" inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">
          1 0 0
          0 1 0
          0 0 1
        </Array>
      </Matrix>
    </ProcessList>
    """

    let data = Data(xml.utf8)
    let parsed = try StyleCLF.parse(data)
    #expect(parsed.id == "urn:test:identity-v3")
    #expect(parsed.name == "ACES Identity")
    #expect(parsed.compCLFVersion == "3.0")
    #expect(parsed.inputDescriptor == "ACES2065-1")
    #expect(parsed.outputDescriptor == "ACES2065-1")
    #expect(parsed.descriptions == ["Pass-through identity transform"])
    #expect(parsed.nodes.count == 1)

    let file = try writeTempFile(name: "identity.clf", contents: xml)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    let cube = try Cube(file: file)
    #expect(cube.kind == .clf)
    #expect(cube.title == "ACES Identity")
    #expect(cube.canBeTechnical == true)
    #expect(cube.metadata?.comments.contains("InputDescriptor: ACES2065-1") == true)
    #expect(cube.metadata?.comments.contains("OutputDescriptor: ACES2065-1") == true)

    let patches: [SIMD3<Float>] = [
        SIMD3(0.0, 0.0, 0.0),
        SIMD3(0.18, 0.18, 0.18),
        SIMD3(0.25, 0.5, 0.75),
        SIMD3(0.9, 0.1, 0.4),
        SIMD3(1.0, 1.0, 1.0),
    ]
    let rendered = renderPatches(patches, with: cube)
    for (input, output) in zip(patches, rendered) {
        #expect(simd_reduce_max(simd_abs(output - input)) < 0.0001)
    }

    // Empty ProcessList also behaves as identity.
    let emptyXML = """
    <ProcessList id="empty" compCLFversion="3.0">
      <InputDescriptor>sRGB</InputDescriptor>
      <OutputDescriptor>sRGB</OutputDescriptor>
    </ProcessList>
    """
    let emptyCube = try StyleCLF.cube(Data(emptyXML.utf8), name: "Empty")
    let emptyRendered = renderPatches(patches, with: emptyCube)
    for (input, output) in zip(patches, emptyRendered) {
        #expect(simd_reduce_max(simd_abs(output - input)) < 0.0001)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func matrixAndLUT1DChainMatchesHandComputedValues() throws {
    // 3x4 Matrix followed by a 3-channel 5-entry LUT1D.
    // Matrix:
    //   r1 = 0.6*r + 0.2*g + 0.0*b + 0.10
    //   g1 = 0.1*r + 0.7*g + 0.1*b + 0.05
    //   b1 = 0.0*r + 0.1*g + 0.8*b + 0.00
    // LUT1D (5 entries at knots 0, 0.25, 0.5, 0.75, 1.0):
    //   R: y = x^2        -> [0.0, 0.0625, 0.25, 0.5625, 1.0]
    //   G: y = sqrt(x)    -> [0.0, 0.5, 0.70710678, 0.86602540, 1.0]
    //   B: y = 0.5*x+0.25 -> [0.25, 0.375, 0.5, 0.625, 0.75]
    let xml = """
    <ProcessList id="matrix-lut1d" name="Matrix + LUT1D" compCLFversion="3.0" xmlns="urn:AMPAS:CLF:v3.0">
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 4">
          0.6 0.2 0.0 0.10
          0.1 0.7 0.1 0.05
          0.0 0.1 0.8 0.00
        </Array>
      </Matrix>
      <LUT1D inBitDepth="32f" outBitDepth="32f">
        <Array dim="5 3">
          0.0000 0.00000000 0.250
          0.0625 0.50000000 0.375
          0.2500 0.70710678 0.500
          0.5625 0.86602540 0.625
          1.0000 1.00000000 0.750
        </Array>
      </LUT1D>
    </ProcessList>
    """

    let data = Data(xml.utf8)
    let processList = try StyleCLF.parse(data)
    let cube = try StyleCLF.cube(data, name: "Chain")

    // Hand-computed test points:
    // Point 1: (0.5, 0.25, 0.5)
    //   Matrix:
    //     r1 = 0.6*0.5 + 0.2*0.25 + 0.10 = 0.30 + 0.05 + 0.10 = 0.45
    //     g1 = 0.1*0.5 + 0.7*0.25 + 0.1*0.5 + 0.05 = 0.05 + 0.175 + 0.05 + 0.05 = 0.325
    //     b1 = 0.1*0.25 + 0.8*0.5 = 0.025 + 0.40 = 0.425
    //   LUT1D (linear interp between 5 knots, step 0.25):
    //     R: 0.45 is 80% from knot 1 (0.25 -> 0.0625) to knot 2 (0.5 -> 0.25):
    //        0.0625 + 0.8 * (0.25 - 0.0625) = 0.0625 + 0.15 = 0.2125
    //     G: 0.325 is 30% from knot 1 (0.25 -> 0.5) to knot 2 (0.5 -> 0.70710678):
    //        0.5 + 0.3 * (0.70710678 - 0.5) = 0.562132034
    //     B: 0.425 -> 0.5 * 0.425 + 0.25 = 0.4625
    let p1 = SIMD3<Float>(0.5, 0.25, 0.5)
    let expected1 = SIMD3<Float>(0.2125, 0.562132034, 0.4625)

    // Point 2: (0.0, 1.0, 0.25)
    //   Matrix:
    //     r1 = 0.2 + 0.10 = 0.30 (20% from 0.25 to 0.5 -> 0.0625 + 0.2*0.1875 = 0.10)
    //     g1 = 0.7 + 0.025 + 0.05 = 0.775 (10% from 0.75 to 1.0 -> 0.86602540 + 0.1*(1 - 0.86602540) = 0.87942286)
    //     b1 = 0.1 + 0.2 = 0.30 -> 0.5*0.30 + 0.25 = 0.40
    let p2 = SIMD3<Float>(0.0, 1.0, 0.25)
    let expected2 = SIMD3<Float>(0.10, 0.87942286, 0.40)

    // Verify CPU evaluation.
    let cpu1 = processList.evaluate(SIMD3(Double(p1.x), Double(p1.y), Double(p1.z)))
    let cpu2 = processList.evaluate(SIMD3(Double(p2.x), Double(p2.y), Double(p2.z)))
    #expect(abs(cpu1.x - Double(expected1.x)) < 1e-6)
    #expect(abs(cpu1.y - Double(expected1.y)) < 1e-6)
    #expect(abs(cpu1.z - Double(expected1.z)) < 1e-6)
    #expect(abs(cpu2.x - Double(expected2.x)) < 1e-6)
    #expect(abs(cpu2.y - Double(expected2.y)) < 1e-6)
    #expect(abs(cpu2.z - Double(expected2.z)) < 1e-6)

    // Verify Core Image baked rendering matches hand-computed values.
    let rendered = renderPatches([p1, p2], with: cube)
    #expect(simd_reduce_max(simd_abs(rendered[0] - expected1)) < 0.0002)
    #expect(simd_reduce_max(simd_abs(rendered[1] - expected2)) < 0.0002)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func lut3DMatchesEquivalentCubeFile() throws {
    // Asymmetric 5x5x5 3D LUT so any R/B ordering bug immediately fails.
    let size = 5
    func colorFunc(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
        SIMD3(
            min(1, 0.75 * r + 0.15 * g + 0.10 * b * b),
            min(1, 0.10 * r * r + 0.80 * g + 0.10 * b),
            min(1, 0.05 * r + 0.20 * g + 0.75 * sqrt(b))
        )
    }

    // Build .cube text (Red fastest, Blue slowest).
    var cubeLines = ["TITLE \"Asymmetric Test\"", "LUT_3D_SIZE \(size)"]
    for b in 0..<size {
        for g in 0..<size {
            for r in 0..<size {
                let c = colorFunc(Float(r) / Float(size - 1), Float(g) / Float(size - 1), Float(b) / Float(size - 1))
                cubeLines.append(String(format: "%.6f %.6f %.6f", c.x, c.y, c.z))
            }
        }
    }
    let cubeText = cubeLines.joined(separator: "\n")

    // Build CLF <LUT3D> XML (Blue fastest, Red slowest).
    var clfEntries: [String] = []
    for r in 0..<size {
        for g in 0..<size {
            for b in 0..<size {
                let c = colorFunc(Float(r) / Float(size - 1), Float(g) / Float(size - 1), Float(b) / Float(size - 1))
                clfEntries.append(String(format: "%.6f %.6f %.6f", c.x, c.y, c.z))
            }
        }
    }
    let clfXML = """
    <ProcessList id="lut3d-match" name="Asymmetric Test" compCLFversion="3.0" xmlns="urn:AMPAS:CLF:v3.0">
      <LUT3D inBitDepth="32f" outBitDepth="32f" interpolation="tetrahedral">
        <Array dim="\(size) \(size) \(size) 3">
          \(clfEntries.joined(separator: "\n"))
        </Array>
      </LUT3D>
    </ProcessList>
    """

    let cubeFile = try writeTempFile(name: "asym.cube", contents: cubeText)
    let clfFile = try writeTempFile(name: "asym.clf", contents: clfXML)
    defer {
        try? FileManager.default.removeItem(at: cubeFile.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: clfFile.deletingLastPathComponent())
    }

    let fromCube = try Cube(file: cubeFile)
    let fromCLF = try Cube(file: clfFile)

    let patches: [SIMD3<Float>] = [
        SIMD3(0.0, 0.0, 0.0),
        SIMD3(1.0, 0.0, 0.0),
        SIMD3(0.0, 1.0, 0.0),
        SIMD3(0.0, 0.0, 1.0),
        SIMD3(0.13, 0.47, 0.89),
        SIMD3(0.82, 0.21, 0.37),
        SIMD3(0.35, 0.77, 0.12),
        SIMD3(0.5, 0.5, 0.5),
        SIMD3(1.0, 1.0, 1.0),
    ]

    let cubeOut = renderPatches(patches, with: fromCube)
    let clfOut = renderPatches(patches, with: fromCLF)
    for (a, b) in zip(cubeOut, clfOut) {
        #expect(simd_reduce_max(simd_abs(a - b)) < 0.00001)
    }

    // Verify CPU tetrahedral matches Core Image tetrahedral.
    let parsed = try StyleCLF.parse(Data(clfXML.utf8))
    for (patch, rendered) in zip(patches, clfOut) {
        let cpu = parsed.evaluate(SIMD3(Double(patch.x), Double(patch.y), Double(patch.z)))
        #expect(abs(Float(cpu.x) - rendered.x) < 0.00005)
        #expect(abs(Float(cpu.y) - rendered.y) < 0.00005)
        #expect(abs(Float(cpu.z) - rendered.z) < 0.00005)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func trilinearLUT3DResamplesAcrossChannels() throws {
    // R × G differs from tetrahedral interpolation of the same 2x2x2 lattice.
    let xml = """
    <ProcessList id="trilinear" compCLFversion="3.0">
      <LUT3D inBitDepth="32f" outBitDepth="32f">
        <Array dim="2 2 2 3">
          0 0 0
          0 0 1
          0 1 0
          0 1 1
          0 0 0
          0 0 1
          1 1 0
          1 1 1
        </Array>
      </LUT3D>
    </ProcessList>
    """
    let cube = try StyleCLF.cube(Data(xml.utf8), name: "Trilinear")
    let patch = SIMD3<Float>(0.371, 0.613, 0.82)
    let expected = SIMD3(patch.x * patch.y, patch.y, patch.z)
    let output = try #require(renderPatches([patch], with: cube).first)
    #expect(simd_reduce_max(simd_abs(output - expected)) < 0.00025)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func bitDepthScalingAcrossNodes() throws {
    // Node 1: Matrix 10i -> 12i: scales 10i (0..1023) to 12i (0..4095) with 0.5 gain + 409.5 offset (+0.1 normalized).
    //   m = 0.5 * (4095 / 1023), offset = 409.5
    //   So normalized x -> 0.5 * x + 0.1
    // Node 2: LUT1D 12i -> 10i: outputs 10i values [0, 1023] linearly (identity in normalized space).
    // Node 3: Range 10i -> 32f (noClamp): maps 0..1023 -> 0..1, scaling to 32f.
    // Plus test mismatched adjacent bit depths: Node 4 Matrix 8i -> 16i (identity: 65535/255 = 257).
    let scale10to12 = 4095.0 / 1023.0
    let gain = 0.5 * scale10to12
    let xml = """
    <ProcessList id="bitdepth-chain" name="BitDepth Test" compCLFversion="3.0">
      <Matrix inBitDepth="10i" outBitDepth="12i">
        <Array dim="3 4">
          \(gain) 0 0 409.5
          0 \(gain) 0 409.5
          0 0 \(gain) 409.5
        </Array>
      </Matrix>
      <LUT1D inBitDepth="12i" outBitDepth="10i">
        <Array dim="2 1">
          0
          1023
        </Array>
      </LUT1D>
      <Range inBitDepth="10i" outBitDepth="32f" style="noClamp">
        <minInValue>0</minInValue>
        <maxInValue>1023</maxInValue>
        <minOutValue>0</minOutValue>
        <maxOutValue>1</maxOutValue>
      </Range>
      <Matrix inBitDepth="8i" outBitDepth="16i">
        <Array dim="3 3">
          257 0 0
          0 257 0
          0 0 257
        </Array>
      </Matrix>
    </ProcessList>
    """

    let data = Data(xml.utf8)
    let parsed = try StyleCLF.parse(data)
    let cube = try StyleCLF.cube(data, name: "BitDepth")

    let patches: [SIMD3<Float>] = [
        SIMD3(0.0, 0.2, 0.4),
        SIMD3(0.5, 0.8, 1.0),
    ]
    let rendered = renderPatches(patches, with: cube)
    for (patch, out) in zip(patches, rendered) {
        let expected = patch * 0.5 + SIMD3(repeating: 0.1)
        let cpu = parsed.evaluate(SIMD3(Double(patch.x), Double(patch.y), Double(patch.z)))
        #expect(abs(Float(cpu.x) - expected.x) < 1e-5)
        #expect(abs(Float(cpu.y) - expected.y) < 1e-5)
        #expect(abs(Float(cpu.z) - expected.z) < 1e-5)
        #expect(simd_reduce_max(simd_abs(out - expected)) < 0.0002)
    }

    // LUT3D with 10i -> 12i integer values.
    let lut3DXML = """
    <ProcessList id="lut3d-int" compCLFversion="3.0">
      <LUT3D inBitDepth="10i" outBitDepth="12i" interpolation="trilinear">
        <Array dim="2 2 2 3">
          0 0 0
          0 0 4095
          0 4095 0
          0 4095 4095
          4095 0 0
          4095 0 4095
          4095 4095 0
          4095 4095 4095
        </Array>
      </LUT3D>
    </ProcessList>
    """
    let lut3DCube = try StyleCLF.cube(Data(lut3DXML.utf8), name: "IntLUT3D")
    let intRendered = renderPatches([SIMD3(0.25, 0.5, 0.75)], with: lut3DCube)
    #expect(simd_reduce_max(simd_abs(intRendered[0] - SIMD3(0.25, 0.5, 0.75))) < 0.0001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func rangeClampingNoClampAndExtendedDomainShaper() throws {
    // 10-bit legal-to-full Range with Clamp vs noClamp.
    func rangeXML(style: String) -> String {
        """
        <ProcessList id="range-\(style)" compCLFversion="3.0">
          <Range inBitDepth="10i" outBitDepth="10i" style="\(style)">
            <minInValue>64</minInValue>
            <maxInValue>940</maxInValue>
            <minOutValue>0</minOutValue>
            <maxOutValue>1023</maxOutValue>
          </Range>
        </ProcessList>
        """
    }

    let clamped = try StyleCLF.parse(Data(rangeXML(style: "Clamp").utf8))
    let unclamped = try StyleCLF.parse(Data(rangeXML(style: "noClamp").utf8))

    // Below legal black (32 / 1023): clamped -> 0, unclamped -> negative.
    let subBlack = SIMD3<Double>(repeating: 32.0 / 1023.0)
    #expect(clamped.evaluate(subBlack).x == 0.0)
    #expect(unclamped.evaluate(subBlack).x < -0.03)

    // Above legal white (1000 / 1023): clamped -> 1, unclamped -> > 1.
    let superWhite = SIMD3<Double>(repeating: 1000.0 / 1023.0)
    #expect(clamped.evaluate(superWhite).x == 1.0)
    #expect(unclamped.evaluate(superWhite).x > 1.05)

    // Midpoint (502 / 1023) -> 0.5 in both.
    let mid = SIMD3<Double>(repeating: 502.0 / 1023.0)
    #expect(abs(clamped.evaluate(mid).x - 0.5) < 1e-6)
    #expect(abs(unclamped.evaluate(mid).x - 0.5) < 1e-6)

    // Extended domain [0, 16] via leading Range -> 1D shaper -> 3D LUT (Matrix).
    let extendedXML = """
    <ProcessList id="extended-shaper" name="HDR Shaper" compCLFversion="3.0">
      <Range inBitDepth="32f" outBitDepth="32f" style="Clamp">
        <minInValue>0.0</minInValue>
        <maxInValue>16.0</maxInValue>
        <minOutValue>0.0</minOutValue>
        <maxOutValue>1.0</maxOutValue>
      </Range>
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">
          1 0 0
          0 1 0
          0 0 1
        </Array>
      </Matrix>
    </ProcessList>
    """
    let extData = Data(extendedXML.utf8)
    let extParsed = try StyleCLF.parse(extData)
    #expect(extParsed.inputDomain.low == 0.0)
    #expect(extParsed.inputDomain.high == 16.0)

    let extCube = try StyleCLF.cube(extData, name: "Extended")
    #expect(extCube.metadata?.domainMax == SIMD3(repeating: 16.0))
    #expect(extCube.metadata?.shaperSize != nil)

    let oneSidedXML = """
    <ProcessList id="single-bound" compCLFversion="3.0">
      <Range inBitDepth="32f" outBitDepth="32f">
        <maxInValue>4</maxInValue>
        <maxOutValue>4</maxOutValue>
      </Range>
    </ProcessList>
    """
    let oneSided = try StyleCLF.cube(Data(oneSidedXML.utf8), name: "Single Bound")
    let oneSidedOutput = try #require(renderPatches([SIMD3(0.5, 2, 5)], with: oneSided).first)
    #expect(simd_reduce_max(simd_abs(oneSidedOutput - SIMD3(0.5, 2, 4))) < 0.0005)

    // Scene-linear HDR patches above 1.0 are preserved without clipping at 1.0!
    let hdrPatches: [SIMD3<Float>] = [
        SIMD3(0.0, 2.0, 4.0),
        SIMD3(8.0, 12.0, 16.0),
    ]
    let hdrRendered = renderPatches(hdrPatches, with: extCube)
    #expect(simd_reduce_max(simd_abs(hdrRendered[0] - SIMD3(0.0, 0.125, 0.25))) < 0.0005)
    #expect(simd_reduce_max(simd_abs(hdrRendered[1] - SIMD3(0.5, 0.75, 1.0))) < 0.0005)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func logStylesIncludingCameraLogToLinAndSLog3() throws {
    // S-Log3 cameraLogToLin and cameraLinToLog match SonyColor reference values.
    let slog3ToLinXML = """
    <ProcessList id="slog3-to-lin" compCLFversion="3.0">
      <Log inBitDepth="32f" outBitDepth="32f" style="cameraLogToLin">
        <LogParams base="10"
                   logSideSlope="0.25562072336265884"
                   logSideOffset="0.41055718475073316"
                   linSideSlope="5.263157894736842"
                   linSideOffset="0.05263157894736842"
                   linSideBreak="0.01125"
                   linearSlope="6.621943711775822"/>
      </Log>
    </ProcessList>
    """
    let linToSLog3XML = """
    <ProcessList id="lin-to-slog3" compCLFversion="3.0">
      <Log inBitDepth="32f" outBitDepth="32f" style="cameraLinToLog">
        <LogParams base="10"
                   logSideSlope="0.25562072336265884"
                   logSideOffset="0.41055718475073316"
                   linSideSlope="5.263157894736842"
                   linSideOffset="0.05263157894736842"
                   linSideBreak="0.01125"
                   linearSlope="6.621943711775822"/>
      </Log>
    </ProcessList>
    """

    let toLin = try StyleCLF.parse(Data(slog3ToLinXML.utf8))
    let toLog = try StyleCLF.parse(Data(linToSLog3XML.utf8))

    // 95/1023 -> 0.0 (black), 420/1023 -> 0.18 (18% gray).
    #expect(abs(toLin.evaluate(SIMD3(repeating: 95.0 / 1023.0)).x) < 1e-6)
    #expect(abs(toLin.evaluate(SIMD3(repeating: 420.0 / 1023.0)).x - 0.18) < 1e-6)

    // Round-trip both below and above linSideBreak.
    for v in [0.0, 0.005, 0.01125, 0.18, 1.0, 5.0] {
        let encoded = toLog.evaluate(SIMD3(repeating: v))
        let decoded = toLin.evaluate(encoded)
        #expect(abs(decoded.x - v) < 1e-6)
    }

    // ACEScct with omitted linearSlope (auto C1 continuity) + log2/antiLog2/log10/antiLog10/linToLog/logToLin.
    let roundTripXML = """
    <ProcessList id="log-roundtrip" compCLFversion="3.0">
      <Log inBitDepth="32f" outBitDepth="32f" style="cameraLinToLog">
        <LogParams base="2" logSideSlope="0.05707762557" logSideOffset="0.55479452055" linSideBreak="0.0078125"/>
      </Log>
      <Log inBitDepth="32f" outBitDepth="32f" style="cameraLogToLin">
        <LogParams base="2" logSideSlope="0.05707762557" logSideOffset="0.55479452055" linSideBreak="0.0078125"/>
      </Log>
      <Log inBitDepth="32f" outBitDepth="32f" style="log2"/>
      <Log inBitDepth="32f" outBitDepth="32f" style="antiLog2"/>
      <Log inBitDepth="32f" outBitDepth="32f" style="log10"/>
      <Log inBitDepth="32f" outBitDepth="32f" style="antiLog10"/>
      <Log inBitDepth="32f" outBitDepth="32f" style="linToLog">
        <LogParams base="2" logSideSlope="0.1" logSideOffset="0.5" linSideSlope="1.0" linSideOffset="0.01"/>
      </Log>
      <Log inBitDepth="32f" outBitDepth="32f" style="logToLin">
        <LogParams base="2" logSideSlope="0.1" logSideOffset="0.5" linSideSlope="1.0" linSideOffset="0.01"/>
      </Log>
    </ProcessList>
    """
    let rt = try StyleCLF.parse(Data(roundTripXML.utf8))
    for v in [0.002, 0.0078125, 0.18, 0.9] {
        let out = rt.evaluate(SIMD3(repeating: v))
        #expect(abs(out.x - v) < 1e-6)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func exponentBasicAndMonCurveStyles() throws {
    // sRGB monCurveFwd and monCurveRev round-trip + toe slope verification.
    let fwdXML = """
    <ProcessList id="srgb-eotf" compCLFversion="3.0">
      <Exponent inBitDepth="32f" outBitDepth="32f" style="monCurveFwd">
        <ExponentParams exponent="2.4" offset="0.055"/>
      </Exponent>
    </ProcessList>
    """
    let revXML = """
    <ProcessList id="srgb-oetf" compCLFversion="3.0">
      <Exponent inBitDepth="32f" outBitDepth="32f" style="monCurveRev">
        <ExponentParams exponent="2.4" offset="0.055"/>
      </Exponent>
    </ProcessList>
    """
    let fwd = try StyleCLF.parse(Data(fwdXML.utf8))
    let rev = try StyleCLF.parse(Data(revXML.utf8))

    // In sRGB toe, linear value for x=0.02 is ~0.02 / 12.92 = 0.001548.
    let toe = fwd.evaluate(SIMD3(repeating: 0.02)).x
    #expect(abs(toe - 0.02 / 12.92) < 1e-5)

    // Round-trip across toe, break, midtones, and white.
    for v in [-0.05, 0.0, 0.02, 0.0392857, 0.18, 0.5, 1.0] {
        let linear = fwd.evaluate(SIMD3(repeating: v))
        let back = rev.evaluate(linear)
        #expect(abs(back.x - v) < 1e-6)
    }

    // Basic styles with negative handling & per-channel exponents.
    let basicXML = """
    <ProcessList id="basic-exp" compCLFversion="3.0">
      <Exponent inBitDepth="32f" outBitDepth="32f" style="basicMirrorFwd">
        <ExponentParams exponent="2.0" channel="R"/>
        <ExponentParams exponent="1.0" channel="G"/>
        <ExponentParams exponent="0.5" channel="B"/>
      </Exponent>
    </ProcessList>
    """
    let basic = try StyleCLF.parse(Data(basicXML.utf8))
    let out = basic.evaluate(SIMD3(-0.5, 0.4, 0.25))
    #expect(abs(out.x - (-0.25)) < 1e-6)
    #expect(abs(out.y - 0.4) < 1e-6)
    #expect(abs(out.z - 0.5) < 1e-6)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func ascCDLForwardAndReverseStyles() throws {
    let fwdXML = """
    <ProcessList id="cdl-fwd" compCLFversion="3.0">
      <ASC_CDL inBitDepth="32f" outBitDepth="32f" style="Fwd">
        <SOPNode>
          <Slope>1.2 1.0 0.8</Slope>
          <Offset>0.05 -0.05 0.10</Offset>
          <Power>1.1 1.0 0.9</Power>
        </SOPNode>
        <SatNode>
          <Saturation>0.5</Saturation>
        </SatNode>
      </ASC_CDL>
    </ProcessList>
    """
    let fwd = try StyleCLF.parse(Data(fwdXML.utf8))
    let input = SIMD3<Double>(0.5, 0.5, 0.5)
    // SOP:
    //   r = (0.5*1.2 + 0.05)^1.1 = 0.65^1.1
    //   g = (0.5*1.0 - 0.05)^1.0 = 0.45
    //   b = (0.5*0.8 + 0.10)^0.9 = 0.50^0.9
    let r = pow(0.65, 1.1)
    let g = 0.45
    let b = pow(0.50, 0.9)
    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let expected = SIMD3(luma + 0.5 * (r - luma), luma + 0.5 * (g - luma), luma + 0.5 * (b - luma))
    let actual = fwd.evaluate(input)
    #expect(abs(actual.x - expected.x) < 1e-6)
    #expect(abs(actual.y - expected.y) < 1e-6)
    #expect(abs(actual.z - expected.z) < 1e-6)

    // FwdNoClamp + RevNoClamp round-trip including negative and > 1 inputs.
    let roundTripXML = """
    <ProcessList id="cdl-rt" compCLFversion="3.0">
      <ASC_CDL inBitDepth="32f" outBitDepth="32f" style="FwdNoClamp">
        <SOPNode>
          <Slope>1.2 1.0 0.8</Slope>
          <Offset>0.05 -0.05 0.10</Offset>
          <Power>1.1 1.0 0.9</Power>
        </SOPNode>
        <SatNode>
          <Saturation>0.75</Saturation>
        </SatNode>
      </ASC_CDL>
      <ASC_CDL inBitDepth="32f" outBitDepth="32f" style="RevNoClamp">
        <SOPNode>
          <Slope>1.2 1.0 0.8</Slope>
          <Offset>0.05 -0.05 0.10</Offset>
          <Power>1.1 1.0 0.9</Power>
        </SOPNode>
        <SatNode>
          <Saturation>0.75</Saturation>
        </SatNode>
      </ASC_CDL>
    </ProcessList>
    """
    let rt = try StyleCLF.parse(Data(roundTripXML.utf8))
    let testVal = SIMD3<Double>(-0.2, 0.4, 1.5)
    let rtOut = rt.evaluate(testVal)
    #expect(abs(rtOut.x - testVal.x) < 1e-6)
    #expect(abs(rtOut.y - testVal.y) < 1e-6)
    #expect(abs(rtOut.z - testVal.z) < 1e-6)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func lut1DHalfDomainAndRawHalfs() throws {
    // Exhaustive round-trip verification of all 65,536 IEEE-754 binary16 bit patterns.
    for bits in UInt16.min...UInt16.max {
        let f = StyleCLF.halfBitsToFloat(bits)
        if !f.isNaN {
            #expect(StyleCLF.floatToHalfBits(f) == bits)
        }
    }

    // Build a 65536-entry halfDomain + rawHalfs LUT1D encoding y = 0.5 * x + 0.1 for finite x.
    var entries: [String] = []
    entries.reserveCapacity(65_536)
    for bits in UInt16.min...UInt16.max {
        let x = StyleCLF.halfBitsToFloat(bits)
        let outBits: UInt16
        if x.isFinite {
            let y = 0.5 * x + 0.1
            outBits = StyleCLF.floatToHalfBits(y)
        } else {
            outBits = bits
        }
        entries.append(String(outBits))
    }

    let xml = """
    <ProcessList id="half-domain" name="Half Domain LUT1D" compCLFversion="3.0">
      <LUT1D inBitDepth="16f" outBitDepth="16f" halfDomain="true" rawHalfs="true">
        <Array dim="65536 1">
          \(entries.joined(separator: " "))
        </Array>
      </LUT1D>
    </ProcessList>
    """

    let data = Data(xml.utf8)
    let parsed = try StyleCLF.parse(data)
    let out = parsed.evaluate(SIMD3(0.0, 0.5, 1.0))
    #expect(abs(out.x - 0.1) < 0.001)
    #expect(abs(out.y - 0.35) < 0.001)
    #expect(abs(out.z - 0.6) < 0.001)

    let lower = 0.5
    let upper = lower + 1.0 / 2048
    let midpoint = parsed.evaluate(SIMD3(repeating: (lower + upper) / 2)).x
    let lowerValue = parsed.evaluate(SIMD3(repeating: lower)).x
    let upperValue = parsed.evaluate(SIMD3(repeating: upper)).x
    #expect(upperValue > lowerValue)
    #expect(abs(midpoint - (lowerValue + upperValue) / 2) < 1e-9)

    let ctfXML = xml.replacingOccurrences(of: "compCLFversion=\"3.0\"", with: "version=\"1.7\"")
        .replacingOccurrences(of: "16f", with: "32f")
    let ctf = try StyleCLF.parse(Data(ctfXML.utf8))
    #expect(ctf.evaluate(SIMD3(0.0, 0.5, 1.0)) == out)

    let cube = try StyleCLF.cube(data, name: "HalfDomain")
    let rendered = renderPatches([SIMD3(0.0, 0.5, 1.0)], with: cube)
    #expect(simd_reduce_max(simd_abs(rendered[0] - SIMD3(0.1, 0.35, 0.6))) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autodeskCTFExtensionAndIndexMapImport() throws {
    let ctfXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <ProcessList id="ctf-test" name="CTF Curve" version="1.7">
      <InputDescriptor>Log</InputDescriptor>
      <OutputDescriptor>Linear</OutputDescriptor>
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3 3">1 0 0 0 1 0 0 0 1</Array>
      </Matrix>
      <LUT1D inBitDepth="32f" outBitDepth="32f">
        <IndexMap dim="3">0.0@0 0.25@2 1.0@3</IndexMap>
        <Array dim="4 1">
          0.0
          0.2
          0.8
          1.0
        </Array>
      </LUT1D>
      <Gamma inBitDepth="32f" outBitDepth="32f" style="basicFwd">
        <GammaParams gamma="2"/>
      </Gamma>
    </ProcessList>
    """

    let file = try writeTempFile(name: "curve.ctf", contents: ctfXML)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    let cube = try Cube(file: file)
    #expect(cube.kind == .clf)
    #expect(cube.title == "CTF Curve")

    // At x = 0.25, IndexMap maps to index 2 -> value 0.8.
    // At x = 0.125 (halfway between 0.0@0 and 0.25@2), IndexMap maps to index 1 -> value 0.2.
    // Gamma then squares those values.
    let rendered = renderPatches([SIMD3(0.0, 0.125, 0.25)], with: cube)
    #expect(simd_reduce_max(simd_abs(rendered[0] - SIMD3(0.0, 0.04, 0.64))) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unsupportedNodesAndMalformedXMLFailClearly() {
    // Unsupported process node must throw an error naming the node.
    let unsupportedXML = """
    <ProcessList id="unsupported" compCLFversion="3.0">
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">1 0 0 0 1 0 0 0 1</Array>
      </Matrix>
      <FixedFunction inBitDepth="32f" outBitDepth="32f" style="ACES_Glow_03"/>
    </ProcessList>
    """
    do {
        _ = try StyleCLF.parse(Data(unsupportedXML.utf8))
        Issue.record("Expected unsupported FixedFunction node to throw.")
    } catch let error as LuttyError {
        #expect(error.localizedDescription.contains("FixedFunction"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }

    // Malformed XML.
    let malformed = "<ProcessList id=\"broken\"><Matrix><Array dim=\"3 3\">1 0 0"
    for invalidXML in [malformed, "<ProcessList/> <ProcessList/>"] {
        do {
            _ = try StyleCLF.parse(Data(invalidXML.utf8))
            Issue.record("Expected malformed XML to throw.")
        } catch {
            #expect(error.localizedDescription.contains("Malformed"))
        }
    }

    // Wrong root element.
    let wrongRoot = "<NotAProcessList/>"
    #expect(throws: LuttyError.self) {
        _ = try StyleCLF.parse(Data(wrongRoot.utf8))
    }

    // Wrong array element count.
    let shortArray = """
    <ProcessList id="short" compCLFversion="3.0">
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">1 0 0 0 1</Array>
      </Matrix>
    </ProcessList>
    """
    #expect(throws: LuttyError.self) {
        _ = try StyleCLF.parse(Data(shortArray.utf8))
    }

    // halfDomain requires inBitDepth="16f".
    let badHalfDomain = """
    <ProcessList id="bad-half" compCLFversion="3.0">
      <LUT1D inBitDepth="32f" outBitDepth="32f" halfDomain="true">
        <Array dim="2 1">0 1</Array>
      </LUT1D>
    </ProcessList>
    """
    #expect(throws: LuttyError.self) {
        _ = try StyleCLF.parse(Data(badHalfDomain.utf8))
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func clfConstantAxisKeepsAFiniteTrailingDomain() throws {
    let xml = """
    <ProcessList id="constant-axis" compCLFversion="3.0">
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 4">
          0 0 0 33554432
          0 1 0 0
          0 0 1 0
        </Array>
      </Matrix>
      <Exponent inBitDepth="32f" outBitDepth="32f" style="basicPassThruFwd">
        <ExponentParams exponent="1" channel="R"/>
        <ExponentParams exponent="2" channel="G"/>
        <ExponentParams exponent="1" channel="B"/>
      </Exponent>
    </ProcessList>
    """
    let file = try writeTempFile(name: "constant-axis.clf", contents: xml)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let parsed = try StyleCLF.parse(Data(xml.utf8))
    let tables = try StyleCLF.bake(parsed, cubeSize: 2)
    #expect(tables.count == 2)
    for table in tables {
        let span = table.high - table.low
        #expect((0..<3).allSatisfy { span[$0].isFinite && span[$0] > 0 })
    }
    let window = try Cube(file: file, cache: nil)
    let patches: [SIMD3<Float>] = [SIMD3(0.1, 0.25, 0.75), SIMD3(0.8, 0.5, 0.25)]
    let rendered = renderPatches(patches, with: cube)
    for (patch, pixel) in zip(patches, rendered) {
        let expected = SIMD3<Float>(parsed.evaluate(SIMD3<Double>(patch)))
        let sampled = StyleTable.evaluate(tables, patch)
        #expect(expected.x == 33_554_432)
        for output in [sampled, pixel] {
            #expect((0..<3).allSatisfy { output[$0].isFinite })
            #expect(abs(output.x - expected.x) <= 4)
            #expect(abs(output.y - expected.y) < 0.0001)
            #expect(abs(output.z - expected.z) < 0.0001)
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func clfExplicitDescriptorsKeepTheirDirection() throws {
    let xml = """
    <ProcessList id="reverse" name="S-Log3 to Rec709" compCLFversion="3.0">
      <InputDescriptor>Rec709</InputDescriptor>
      <OutputDescriptor>S-Log3</OutputDescriptor>
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">1 0 0 0 1 0 0 0 1</Array>
      </Matrix>
    </ProcessList>
    """
    let file = try writeTempFile(name: "reverse.clf", contents: xml)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let cache = LUTParseCache(directory: file.deletingLastPathComponent())
    for _ in 0..<2 {
        let cube = try Cube(file: file, cache: cache)
        #expect(cube.metadata?.inputEncoding == .displayRec709)
        #expect(cube.metadata?.outputEncoding == .sLog3)
        #expect(cube.analysis?.character == .nearIdentity)
        cache.clearMemory()
    }
    #expect(cache.diskHits == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func clfRejectsAnUnrepresentableDerivedBakeSpan() throws {
    let xml = """
    <ProcessList id="large-shaper-output" compCLFversion="3.0">
      <Range inBitDepth="32f" outBitDepth="32f">
        <minInValue>0</minInValue><maxInValue>1</maxInValue>
        <minOutValue>-2e38</minOutValue><maxOutValue>2e38</maxOutValue>
      </Range>
      <Matrix inBitDepth="32f" outBitDepth="32f">
        <Array dim="3 3">1 0 0 0 1 0 0 0 1</Array>
      </Matrix>
    </ProcessList>
    """
    let parsed = try StyleCLF.parse(Data(xml.utf8))
    do {
        _ = try StyleCLF.bake(parsed, cubeSize: 2)
        Issue.record("A derived input span outside the renderer's numeric range was baked.")
    } catch let error as LuttyError {
        #expect(error.localizedDescription.contains("CLF bake input domain must have finite, positive spans"))
    }
}
