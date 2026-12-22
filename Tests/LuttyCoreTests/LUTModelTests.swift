import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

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
    @Test func gradeWarnsAboutDoubledAndMismatchedLogTransforms() throws {
        let technical = try Cube(text: cubeText(size: 17, sLog3ToDisplay), name: "Technical")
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

    @Test func importedTablesExtrapolateAlongTheColourRayWhileCLFClamps() throws {
        let identity = try Cube(text: cubeText(size: 5) { $0 }, name: "Identity")
        let scaled = try Cube(text: cubeText(size: 9) { $0 * 0.8 }, name: "Scaled")
        let probes: [SIMD3<Float>] = [SIMD3(1.5, 0.75, 0.3), SIMD3(2, 1, 0.5), SIMD3(0.4, 0.5, 0.6)]
        let identityOut = styledRow(identity, probes)
        let scaledOut = styledRow(scaled, probes)
        for (index, probe) in probes.enumerated() {
            // Channel ratios survive, so over-range highlights keep their hue.
            #expect(simd_reduce_max(simd_abs(identityOut[index] - probe)) < 0.002)
            #expect(simd_reduce_max(simd_abs(scaledOut[index] - probe * 0.8)) < 0.002)
            let cpu = try #require(scaled.evaluate(probe))
            #expect(simd_reduce_max(simd_abs(cpu - scaledOut[index])) < 0.002)
        }

        let curve = try Cube(text: "LUT_1D_SIZE 3\n0 0 0\n0.5 0.4 0.5\n1 0.8 1\n", name: "Curve")
        let curveOut = styledRow(curve, [SIMD3(1.25, 1.25, -0.2)])[0]
        #expect(simd_reduce_max(simd_abs(curveOut - SIMD3(1.25, 1.0, 0))) < 0.002)

        let clf = try StyleCLF.cube(Data("""
            <ProcessList id="range" compCLFversion="3.0">
              <Range inBitDepth="32f" outBitDepth="32f"><maxInValue>1</maxInValue><maxOutValue>1</maxOutValue></Range>
            </ProcessList>
            """.utf8), name: "Range")
        #expect(clf.metadata?.outsideDomain == .clamp)
        let clamped = styledRow(clf, [SIMD3(1.5, 0.5, 0.25)])[0]
        #expect(simd_reduce_max(simd_abs(clamped - SIMD3(1, 0.5, 0.25))) < 0.002)
    }

    @Test func parseCacheReusesBinaryEntriesAndInvalidatesSafely() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lut-cache") { folder in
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
            let probe = pixelRow([SIMD3(0.2, 0.6, 0.9), SIMD3(1.3, 0.2, 0.1)])
            let freshPixels = GradeEngine().readRow(Cube(parsed: fresh.resolved(name: "a")).apply(to: probe))
            let storedPixels = GradeEngine().readRow(Cube(parsed: stored.resolved(name: "a")).apply(to: probe))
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

            // Neither does an entry whose table lengths don't fit its data, even with a valid checksum.
            let small = Data(cubeText(size: 2) { $0 }.utf8)
            let limited = LUTParseCache(directory: cacheFolder)
            let valid = try limited.content(small, ext: "cube")
            let key = LUTParseCache.key(for: small, ext: "cube")
            let descriptor = try #require(limited.fileURL(for: key))
            let file = try Data(contentsOf: descriptor)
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
                try malformed.write(to: descriptor, options: .atomic)
                limited.clearMemory()
                let reparsed = try limited.content(small, ext: "cube")
                #expect(reparsed.tables.first?.storage == valid.tables.first?.storage)
            }
            #expect(limited.diskHits == 0 && limited.parses == 4)
        }
    }
}
