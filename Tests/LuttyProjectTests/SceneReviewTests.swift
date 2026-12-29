#if os(macOS)
import CoreVideo
import Foundation
import ImageIO
@testable import LuttyProject
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SceneReviewTests {
    @Test func removedSectorAcrossAngleBoundary() throws {
        let poses = (0..<12).map { index -> SpatialCameraPose in
            let angle = Float(index) * .pi / 6
            return SpatialCameraPose(viewID: UUID(), translation: [4 + cos(angle), 2, -3 + sin(angle)],
                                     quaternionXYZW: [0, 0, 0, 1])
        }
        let complete = try #require(SceneReview.orbitGaps(poses))
        #expect(complete.isEmpty)
        let gaps = try #require(SceneReview.orbitGaps(poses.filter { $0.viewID != poses[6].viewID }))
        #expect(gaps.count == 1)
        let gap = try #require(gaps.first)
        #expect(gap.from == poses[5].viewID)
        #expect(gap.to == poses[7].viewID)
        #expect(abs(gap.degrees - 60) < 0.01)
        let line = (0..<8).map {
            SpatialCameraPose(viewID: UUID(), translation: [Float($0), 0, 0], quaternionXYZW: [0, 0, 0, 1])
        }
        #expect(SceneReview.orbitGaps(line) == nil)
    }

    @Test func pointStaysOnHollowForeground() throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 3, 3, kCVPixelFormatType_OneComponent8, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        let mask = try #require(buffer)
        try #require(CVPixelBufferLockBaseAddress(mask, []) == kCVReturnSuccess)
        let address = try #require(CVPixelBufferGetBaseAddress(mask))
        for y in 0..<3 {
            for x in 0..<3 {
                address.storeBytes(of: UInt8(x == 1 && y == 1 ? 0 : 7),
                                   toByteOffset: y * CVPixelBufferGetBytesPerRow(mask) + x, as: UInt8.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(mask, [])
        let subjects = try SceneReview.subjects(mask)
        let subject = try #require(subjects.first)
        #expect(subject.instance == 7)
        #expect(subject.areaFraction == 8.0 / 9.0)
        #expect(subject.hotspot.x > 2.0 / 3.0)
        #expect(subject.hotspot.y == 0.5)
    }

    @Test func explicitSelectionOnlyAndNoSourceMetadata() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("private.jpg")
        let output = folder.appendingPathComponent("review.json")
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Private Artist"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let selected = SpatialView(url: source)
        let other = SpatialView(url: folder.appendingPathComponent("missing.jpg"))
        let session = SpatialSession(name: "Private session", views: [other, selected])
        await #expect(throws: ProjectError.self) {
            try await SceneReview.handoff(session, selected: [selected.id], consent: false, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        try await SceneReview.handoff(session, selected: [selected.id], consent: true, to: output)
        let displayed = try #require(SceneReview.image(selected))
        let snapshot = folder.appendingPathComponent("snapshot.json")
        try FileManager.default.moveItem(at: source, to: other.url)
        try await SceneReview.handoff(session, selected: [selected.id], consent: true,
                                      displayedPreview: displayed, to: snapshot)
        let approved = try Data(contentsOf: snapshot)
        try FileManager.default.moveItem(at: other.url, to: source)
        let data = try Data(contentsOf: output)
        #expect(approved == data)
        let payload = try JSONDecoder().decode([String: [Data]].self, from: data)
        #expect(Array(payload.keys) == ["jpegBase64"])
        let previews = try #require(payload["jpegBase64"])
        #expect(previews.count == 1)
        let jpeg = try #require(previews.first)
        #expect(jpeg.range(of: Data("Private Artist".utf8)) == nil)
        #expect(CGImageSourceCreateWithData(jpeg as CFData, nil) != nil)
        await #expect(throws: (any Error).self) {
            try await SceneReview.handoff(session, selected: [selected.id], consent: true, to: output)
        }
        #expect(try Data(contentsOf: output) == data)
    }
}
#endif
