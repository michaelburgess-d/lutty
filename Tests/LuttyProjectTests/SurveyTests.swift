#if os(macOS)
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SurveyTests {
    @Test func cropMeasureAndInferWithoutReplacingSource() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "survey.xyz")
            let original = Data("""
            0 0 0 255 0 0
            3 4 0 0 255 0
            0 4 0
            3 0 0
            0 0 3
            0.01 0 0
            9 9 9
            """.utf8)
            try original.write(to: file)
            let source = try SurveyCloud.load(file)
            let cloud = try source.selected(minimum: .zero, maximum: SIMD3(3,4,3), voxel: 0.1)
            #expect(cloud.points.count == 5)
            #expect(try cloud.distance(0,1) == 5)
            #expect(cloud.candidates().map(\.axis) == [2,0,1])
            let preview = try SurveyPreview(cloud, view: .xy, depth: true)
            #expect(preview.point(x: 101, y: 761) == 4)
            #expect(throws: (any Error).self) { try cloud.exportMesh(to: file, view: .xy) }
            #expect(throws: (any Error).self) { try preview.save(to: file) }
            #expect(try Data(contentsOf: file) == original)
            let output = folder.appending(path: "provisional.obj")
            #expect(try cloud.exportMesh(to: output, view: .xy) == 2)
        }
    }

    @Test func lasScaleOffsetAndTruncation() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            var data = Data(repeating: 0, count: 227 + 52)
            func put<T>(_ value: T, at index: Int) {
                withUnsafeBytes(of: value) { data.replaceSubrange(index..<(index + $0.count), with: $0) }
            }
            data.replaceSubrange(0..<4, with: "LASF".utf8)
            put(UInt16(227), at: 94)
            put(UInt32(227), at: 96)
            data[104] = 2
            put(UInt16(26), at: 105)
            put(UInt32(2), at: 107)
            for i in 0..<3 { put(0.01, at: 131 + 8*i) }
            put(-17334500.0, at: 155)
            put(UInt16.max, at: 247)
            put(Int32(-300), at: 253)
            put(Int32(400), at: 261)
            let file = folder.appending(path: "survey.las")
            try data.write(to: file)
            let cloud = try SurveyCloud.load(file)
            #expect(cloud.low.x == -17334503)
            #expect(cloud.points[0].color == SIMD3<UInt8>(255,0,0))
            #expect(try cloud.distance(0,1) == 5)
            try data.dropLast().write(to: file)
            #expect(throws: SurveyError.self) { try SurveyCloud.load(file) }
        }
    }

    @Test(arguments: ["ascii", "binary_little_endian", "binary_big_endian"])
    func plyPropertyOrder(_ format: String) async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            var bytes = Data("""
            ply
            format \(format) 1.0
            element vertex 1
            property float z
            property uchar red
            property uchar green
            property uchar blue
            property float y
            property float x
            end_header

            """.utf8)
            func append(_ f: Float) {
                let bits = format == "binary_little_endian" ? f.bitPattern.littleEndian : f.bitPattern.bigEndian
                withUnsafeBytes(of: bits) { bytes.append(contentsOf: $0) }
            }
            if format == "ascii" { bytes.append(Data("3 10 20 30 2 1".utf8)) }
            else { append(3); bytes.append(contentsOf: [10,20,30]); append(2); append(1) }
            let file = folder.appending(path: "survey.ply")
            try bytes.write(to: file)
            let cloud = try SurveyCloud.load(file)
            #expect(cloud.low == SIMD3(1,2,3))
            #expect(cloud.points[0].color == SIMD3<UInt8>(10,20,30))
        }
    }

    private static let brooks = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".build/spatial-fixtures/brooks/ept-data/0-0-0-0.laz")

    @Test(.enabled(if: SurveyCloud.decoder != nil && FileManager.default.fileExists(atPath: SurveyTests.brooks.path),
                   "Requires PDAL or LASzip and the USGS spatial fixtures"))
    func brooksCamp() throws {
        let cloud = try SurveyCloud.load(Self.brooks)
        #expect(cloud.points.count == 19873)
        #expect(abs(cloud.low.x + 17347318.82) < 0.001)
        #expect(abs(cloud.high.y - 8089603.76) < 0.001)
        #expect(abs(cloud.high.z - 971.9) < 0.001)
    }
}
#endif
