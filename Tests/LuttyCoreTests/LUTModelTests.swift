import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

private func modelRow(_ pixels: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func modelRender(_ image: CIImage, engine: GradeEngine = GradeEngine()) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "LuttyLUTModelTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A 3D `.cube` (red fastest) of `transform` on a small grid.
private func cubeText(size: Int, title: String? = nil, _ transform: (SIMD3<Float>) -> SIMD3<Float>) -> String {
    var lines: [String] = []
    if let title { lines.append("TITLE \"\(title)\"") }
    lines.append("LUT_3D_SIZE \(size)")
    let last = Float(size - 1)
    for b in 0..<size {
        for g in 0..<size {
            for r in 0..<size {
                let out = transform(SIMD3(Float(r) / last, Float(g) / last, Float(b) / last))
                lines.append(String(format: "%.6f %.6f %.6f", out.x, out.y, out.z))
            }
        }
    }
    return lines.joined(separator: "\n")
}

/// Lutty's own Standard rendering of S-Log3 / S-Gamut3.Cine code values, as a technical LUT.
private func sLog3ToDisplay(_ code: SIMD3<Float>) -> SIMD3<Float> {
    SonyColor.toRec709(SIMD3(SonyColor.decode(code.x), SonyColor.decode(code.y), SonyColor.decode(code.z)))
}

private func sCurve(_ x: Float) -> Float {
    let pivot: Float = 0.41
    return x < pivot ? pivot * pow(x / pivot, 2) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), 2)
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct LUTModelTests {
    // MARK: - Neutral ramp analysis and role suggestion

    @Test func neutralRampClassifiesLogCreativeAndIdentityTables() throws {
        let technical = try Cube(text: cubeText(size: 33, title: "Camera Technical", sLog3ToDisplay), name: "t")
        let analysis = try #require(technical.analysis)
        #expect(analysis.character == .logToDisplay)
        #expect(analysis.consistentWithSLog3)
        #expect(technical.suggestedRole == "input")
        #expect(technical.metadata?.inputEncoding == .log)
        #expect(technical.metadata?.outputEncoding == .displayRec709)
        #expect(technical.importNotice?.contains("under Conversion") == true)
        #expect(analysis.warnings.isEmpty)

        let creative = try Cube(text: cubeText(size: 17) { SIMD3(sCurve($0.x), sCurve($0.y), sCurve($0.z)) },
                                name: "Contrast")
        #expect(creative.analysis?.character == .creative)
        #expect(creative.suggestedRole == "creative")
        #expect(creative.metadata?.inputEncoding == .unknown)

        let identity = try Cube(text: cubeText(size: 2) { $0 }, name: "Identity")
        #expect(identity.analysis?.character == .nearIdentity)
        #expect(identity.importNotice == nil)

        // Names declare encodings without changing the ramp classification.
        let named = try Cube(text: cubeText(size: 2, title: "S-Log3 to Rec709") { $0 }, name: "x")
        #expect(named.metadata?.inputEncoding == .sLog3)
        #expect(named.metadata?.outputEncoding == .displayRec709)
        #expect(named.analysis?.character == .nearIdentity)
    }

    @Test func neutralRampFlagsReversalsAndClipping() throws {
        let reversing = try Cube(text: "LUT_1D_SIZE 4\n0 0 0\n0.5 0.5 0.5\n0.3 0.3 0.3\n1 1 1\n", name: "Dip")
        let reversal = try #require(reversing.analysis)
        #expect(reversal.nonMonotonic)
        #expect(reversal.warnings.contains { $0.contains("reverses") })

        let rows = (0..<256).map { index -> String in
            let y = min(1, max(0, (Float(index) / 255 - 0.1) * 1.5))
            return String(format: "%.6f %.6f %.6f", y, y, y)
        }
        let clipping = try Cube(text: "LUT_1D_SIZE 256\n" + rows.joined(separator: "\n"), name: "Clip")
        let clip = try #require(clipping.analysis)
        #expect(clip.character == .creative)
        #expect(clip.clipsShadows && clip.clipsHighlights)
        #expect(!clip.nonMonotonic)
        #expect(clipping.importNotice?.contains("clip") == true)
    }

    @Test func gradeWarnsAboutDoubledAndMismatchedLogTransforms() throws {
        let technical = try Cube(text: cubeText(size: 33, sLog3ToDisplay), name: "Technical")
        let identity = try Cube(text: cubeText(size: 2) { $0 }, name: "Identity")

        var grade = Grade()
        grade.input = .slog3Cine
        grade.look = technical
        #expect(grade.rendersScene)
        #expect(grade.lutWarnings.count == 1)
        #expect(grade.lutWarnings.first?.contains("doubles the log transform") == true)

        grade.technicalLook = technical
        #expect(grade.lutWarnings.first?.contains("applied twice") == true)

        grade.look = nil
        #expect(grade.lutWarnings.isEmpty)
        grade.technicalLook = identity
        #expect(grade.lutWarnings.first?.contains("does not look like a log-to-display") == true)

        var display = Grade()
        display.look = technical
        let warning = try #require(display.lutWarnings.first)
        #expect(warning.contains("set Input Profile to the camera’s log format"))
        #expect(warning.contains("choose this LUT under Conversion"))
    }

    // MARK: - Technical .3dl and Hald, metadata

    @Test func threeDLAndHaldCanBeTechnicalAndCarryMetadata() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var lines = ["0 1023"]
        for r in 0...1 {
            for g in 0...1 {
                for b in 0...1 { lines.append("\(r * 1023) \(g * 1023) \(b * 1023)") }
            }
        }
        let url = folder.appending(path: "identity.3dl")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let threeDL = try Cube(file: url, library: [], cache: nil)
        #expect(threeDL.canBeTechnical)
        #expect(threeDL.metadata?.outputBitDepth == 10)
        #expect(threeDL.metadata?.outsideDomain == .extrapolate)
        #expect(threeDL.analysis?.character == .nearIdentity)

        var grade = Grade()
        grade.input = .slog3Cine
        grade.technicalLook = threeDL
        #expect(!grade.rendersScene)

        let shaper = try Cube(text: """
            LUT_1D_SIZE 2
            LUT_1D_INPUT_RANGE 0 2
            LUT_3D_SIZE 2
            LUT_3D_INPUT_RANGE 0 1
            0 0 0
            1 1 1
            0 0 0
            1 0 0
            0 1 0
            1 1 0
            0 0 1
            1 0 1
            0 1 1
            1 1 1
            """, name: "Shaper")
        #expect(shaper.metadata?.domainMax == SIMD3(repeating: 2))
        #expect(shaper.metadata?.cubeDomainMax == SIMD3(repeating: 1))
        #expect(shaper.metadata?.shaperSize == 2)
    }

    // MARK: - Outside the domain

    @Test func importedTablesExtrapolateAlongTheColourRayWhileCLFClamps() throws {
        let identity = try Cube(text: cubeText(size: 5) { $0 }, name: "Identity")
        let scaled = try Cube(text: cubeText(size: 9) { $0 * 0.8 }, name: "Scaled")
        let probes: [SIMD3<Float>] = [SIMD3(1.5, 0.75, 0.3), SIMD3(2, 1, 0.5), SIMD3(0.4, 0.5, 0.6)]
        let identityOut = modelRender(identity.apply(to: modelRow(probes)))
        let scaledOut = modelRender(scaled.apply(to: modelRow(probes)))
        for (index, probe) in probes.enumerated() {
            // Channel ratios survive, so over-range highlights keep their hue.
            #expect(simd_reduce_max(simd_abs(identityOut[index] - probe)) < 0.002)
            #expect(simd_reduce_max(simd_abs(scaledOut[index] - probe * 0.8)) < 0.002)
            let cpu = try #require(scaled.evaluate(probe))
            #expect(simd_reduce_max(simd_abs(cpu - scaledOut[index])) < 0.002)
        }

        let curve = try Cube(text: "LUT_1D_SIZE 3\n0 0 0\n0.5 0.4 0.5\n1 0.8 1\n", name: "Curve")
        let curveOut = modelRender(curve.apply(to: modelRow([SIMD3(1.25, 1.25, -0.2)])))[0]
        #expect(simd_reduce_max(simd_abs(curveOut - SIMD3(1.25, 1.0, 0))) < 0.002)

        let clf = try StyleCLF.cube(Data("""
            <ProcessList id="range" compCLFversion="3.0">
              <Range inBitDepth="32f" outBitDepth="32f"><maxInValue>1</maxInValue><maxOutValue>1</maxOutValue></Range>
            </ProcessList>
            """.utf8), name: "Range")
        #expect(clf.metadata?.outsideDomain == .clamp)
        let clamped = modelRender(clf.apply(to: modelRow([SIMD3(1.5, 0.5, 0.25)])))[0]
        #expect(simd_reduce_max(simd_abs(clamped - SIMD3(1, 0.5, 0.25))) < 0.002)
    }

    // MARK: - Binary parse cache

    @Test func parseCacheReusesBinaryEntriesAndInvalidatesSafely() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cacheFolder = folder.appending(path: "cache")
        let text = cubeText(size: 9) { SIMD3(sCurve($0.x), $0.y * 0.9, sqrt($0.z)) }
        let data = Data(text.utf8)

        let cache = LUTParseCache(directory: cacheFolder)
        let fresh = try cache.content(data, ext: "cube")
        _ = try cache.content(data, ext: "cube")
        #expect(cache.parses == 1)

        let reopened = LUTParseCache(directory: cacheFolder)
        let stored = try reopened.content(data, ext: "cube")
        #expect(reopened.diskHits == 1 && reopened.parses == 0)
        #expect(stored.tables.count == fresh.tables.count)
        #expect(stored.tables[0].storage == fresh.tables[0].storage)
        #expect(stored.metadata == fresh.metadata)
        let probe = modelRow([SIMD3(0.2, 0.6, 0.9), SIMD3(1.3, 0.2, 0.1)])
        let freshPixels = modelRender(Cube(parsed: fresh.resolved(name: "a")).apply(to: probe))
        let storedPixels = modelRender(Cube(parsed: stored.resolved(name: "a")).apply(to: probe))
        #expect(freshPixels == storedPixels)

        // Different bytes give a different key, so an edited file is parsed again.
        let edited = Data(text.replacingOccurrences(of: "LUT_3D_SIZE 9", with: "LUT_3D_SIZE 9\n# edited").utf8)
        _ = try reopened.content(edited, ext: "cube")
        #expect(reopened.parses == 1)

        // A damaged entry is discarded and the file is parsed again.
        let entry = try #require(reopened.fileURL(for: LUTParseCache.key(for: data, ext: "cube")))
        var bytes = try Data(contentsOf: entry)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: entry)
        let third = LUTParseCache(directory: cacheFolder)
        _ = try third.content(data, ext: "cube")
        #expect(third.diskHits == 0 && third.parses == 1)

        // The content key ignores the file name, so fallback titles still follow each file.
        let first = folder.appending(path: "First.cube")
        let second = folder.appending(path: "Second.cube")
        try data.write(to: first)
        try data.write(to: second)
        #expect(try Cube(file: first, library: [], cache: third).title == "First")
        #expect(try Cube(file: second, library: [], cache: third).title == "Second")
        #expect(third.parses == 1)
    }

    @Test func parseCacheRejectsUnboundedDescriptorLengthsAndReparses() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data(cubeText(size: 2) { $0 }.utf8)
        let cache = LUTParseCache(directory: folder)
        let valid = try cache.content(data, ext: "cube")
        let key = LUTParseCache.key(for: data, ext: "cube")
        let entry = try #require(cache.fileURL(for: key))
        let file = try Data(contentsOf: entry)
        let prefix = LUTParseCache.magic.count + 8
        let headerLength = file.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: prefix - 4, as: UInt32.self)))
        }
        let decoded = try JSONSerialization.jsonObject(with: file.subdata(in: prefix ..< prefix + headerLength))
        var header = try #require(decoded as? [String: Any])
        let tables = try #require(header["tables"] as? [[String: Any]])
        let table = try #require(tables.first)
        let length = try #require(table["byteCount"] as? Int)
        let payload = file.suffix(from: prefix + headerLength)

        // Preserve the valid payload digest. One header overflows checked addition, the other
        // balances an oversized first table with a negative second length.
        var overflow = table
        overflow["byteCount"] = Int.max
        var oversized = table
        oversized["dimension"] = 3
        oversized["byteCount"] = StyleTable.valueCount(dimension: 3, isCurve: false) * MemoryLayout<Float>.size
        var negative = table
        negative["byteCount"] = length - (try #require(oversized["byteCount"] as? Int))
        var short = table
        short["isCurve"] = true
        short["byteCount"] = StyleTable.valueCount(dimension: 2, isCurve: true) * MemoryLayout<Float>.size
        for descriptors in [[table, overflow], [oversized, negative], [short]] {
            header["tables"] = descriptors
            let json = try JSONSerialization.data(withJSONObject: header)
            var malformed = Data(file.prefix(prefix - 4))
            withUnsafeBytes(of: UInt32(json.count).littleEndian) { malformed.append(contentsOf: $0) }
            malformed.append(json)
            malformed.append(payload)
            #expect(LUTParseCache.decode(malformed, key: key) == nil)
            try malformed.write(to: entry, options: .atomic)
            cache.clearMemory()
            let reparsed = try cache.content(data, ext: "cube")
            #expect(reparsed.tables.first?.storage == valid.tables.first?.storage)
        }
        #expect(cache.diskHits == 0 && cache.parses == 4)
    }

    // MARK: - darktable scene-referred exposure

    @Test func darktableExposureActsOnSceneLightBeforeTheLogRendering() throws {
        var params = Data()
        for word in [UInt32(0), Float(0).bitPattern, Float(1).bitPattern, Float(50).bitPattern,
                     Float(-4).bitPattern, 0] {
            withUnsafeBytes(of: word.littleEndian) { params.append(contentsOf: $0) }
        }
        let hex = params.map { String(format: "%02x", $0) }.joined()
        let xml = """
        <darktable_style version="1.0"><info><name>Plus one</name></info><style>
        <plugin><num>0</num><module>6</module><operation>exposure</operation><op_params>\(hex)</op_params>
        <enabled>1</enabled><blendop_params></blendop_params><multi_priority>0</multi_priority></plugin>
        </style></darktable_style>
        """
        let style = try StylePresets.darktable(Data(xml.utf8), name: "Plus one", library: [])
        #expect(style.sceneExposureGain == 2)

        let codes = modelRow([SIMD3(repeating: 0.41), SIMD3(0.5, 0.45, 0.4), SIMD3(repeating: 0.6)])
        let engine = GradeEngine()
        var withStyle = Grade()
        withStyle.input = .slog3Cine
        withStyle.autoMode = .off
        withStyle.look = style
        var withExposure = Grade()
        withExposure.input = .slog3Cine
        withExposure.autoMode = .off
        withExposure.picture.exposure = 1
        let styled = modelRender(engine.render(codes, with: withStyle), engine: engine)
        let exposed = modelRender(engine.render(codes, with: withExposure), engine: engine)
        for (a, b) in zip(styled, exposed) {
            #expect(simd_reduce_max(simd_abs(a - b)) < 0.0005)
        }
    }
}
