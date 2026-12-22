import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import LuttyCore

// Reads real Sony files and prints what was found, how long it took and how much was read. Runs only with
// LUTTY_SONY_PROBE set to clips and raw files separated by colons. With LUTTY_SONY_FFMPEG set to an ffmpeg binary it
// also compares the first frame of each log clip with ffmpeg's decode. Prints no serial number, UMID or place.

@Suite(.serialized, .timeLimit(.minutes(4)))
struct SonyFilesProbeTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static var files: [URL] {
        (environment["LUTTY_SONY_PROBE"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: ProcessInfo.processInfo.environment["LUTTY_SONY_PROBE"] != nil))
    func realFiles() async throws {
        let clock = ContinuousClock()
        for file in Self.files {
            print("SONY \(file.lastPathComponent) \((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) B")
            guard MediaFormats.isVideo(file) else {
                try await raw(file)
                continue
            }
            var info: (info: SonyClipInfo, bytes: Int, reads: Int)?
            let first = try await clock.measure { info = try await SonyClipInfo.readMeasured(file) }
            let second = try await clock.measure { _ = try await SonyClipInfo.read(file) }
            guard let info else { print("  not a Sony clip"); continue }
            print("  \(info.info)")
            print("  read \(info.bytes) B in \(info.reads) reads, \(first) then \(second)")
            let tags = PreviewMedia.CameraLogTags()
            let inspect = await clock.measure { _ = await tags.inspect(file) }
            print("  log tag \(tags.profile(for: file).map { $0?.title ?? "none" } ?? "unread") in \(inspect)")

            let totals = Totals()
            let frames = try await clock.measure {
                _ = try await SonyFrameMetadataReader.forEachFrame(of: file) { index, frame in
                    totals.add(index, gyro: frame.hasGyro ? frame[0xE43B]?.u32(0) ?? 0 : 0)
                    return true
                }
            }
            print("  \(totals.frames) rtmd frames, \(totals.gyro) gyro samples in \(frames)")
            let metadata = try await MediaMetadataReader.read(file)
            print("  metadata \([metadata.make, metadata.model, metadata.lens, metadata.pictureProfile].compactMap { $0 })",
                  metadata.iso ?? 0, metadata.shutterSeconds ?? 0, metadata.aperture ?? 0, metadata.focalLength ?? 0)
            if let look = try await SonyEmbeddedLook.read(file) {
                print("  look \(look.name), \(look.dimension) points, \(look.fileData.count) B of .cube, technical \(look.cube.canBeTechnical)")
                if let path = Self.environment["LUTTY_SONY_LOOK"] {
                    let reference = try Cube(file: URL(fileURLWithPath: path))
                    let worst = (0..<4096).map { index -> Float in
                        let code = SIMD3(Float(index % 16), Float(index / 16 % 16), Float(index / 256)) / 15
                        return simd_abs(look.cube.evaluate(code)! - reference.evaluate(code)!).max()
                    }.max()!
                    print("  look differs from the reference by at most \(worst)")
                }
            }
            if let profile = info.info.logProfile { try await compareWithFFmpeg(file, input: profile) }
        }
    }

    private func raw(_ file: URL) async throws {
        let clock = ContinuousClock()
        var found: SonyRawFile?
        let elapsed = try await clock.measure { found = try await SonyRawFile.read(file) }
        print("  \(found.map { "\($0)" } ?? "not a Sony raw file") in \(elapsed)")
        var jpeg: Data?
        let extracted = try await clock.measure { jpeg = try await SonyRawFile.fullSizeJPEG(of: file) }
        if let jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            print("  JPEG \(jpeg.count) B, \(image.width) x \(image.height) in \(extracted)")
        }
        let metadata = try await MediaMetadataReader.read(file)
        print("  metadata \([metadata.make, metadata.model, metadata.lens].compactMap { $0 })",
              metadata.iso ?? 0, metadata.shutterSeconds ?? 0, metadata.aperture ?? 0, metadata.focalLength ?? 0)
    }

    private func compareWithFFmpeg(_ file: URL, input: InputProfile) async throws {
        guard let tool = Self.environment["LUTTY_SONY_FFMPEG"] else { return }
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let settings = try await GradeEngine.videoPixelSettings(for: track)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        reader.startReading()
        let pixels = try #require(output.copyNextSampleBuffer()?.imageBuffer)
        reader.cancelReading()
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let matrix = CVBufferCopyAttachment(pixels, kCVImageBufferYCbCrMatrixKey, nil) as? String
        print("  frame \(width) x \(height), format \(settings[kCVPixelBufferPixelFormatTypeKey as String] ?? 0), matrix \(matrix ?? "untagged")")

        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-v", "error", "-i", file.path, "-map", "0:v:0", "-frames:v", "1", "-f", "rawvideo", "-"]
        process.standardOutput = pipe
        try process.run()
        let bytes = [UInt8](pipe.fileHandleForReading.readDataToEndOfFile())
        process.waitUntilExit()
        // 4:2:0 as the file stores it, without a conversion.
        guard bytes.count == width * height * 3 / 2 else { print("  ffmpeg gave \(bytes.count) bytes"); return }
        let chroma = (width / 2) * (height / 2), u = width * height, v = u + chroma

        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        // In 10-bit codes: white is 1023 and neutral chroma 512, as full-range 10-bit video defines them.
        var worst = [Double](repeating: 0, count: 2), wrong = [0, 0], offset = [0.0, 0]
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(pixels, plane)!.assumingMemoryBound(to: UInt16.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) / 2
            for y in 0..<(plane == 0 ? height : height / 2) {
                for x in 0..<width {
                    let code = plane == 0 ? bytes[y * width + x] : bytes[(x % 2 == 0 ? u : v) + y * width / 2 + x / 2]
                    let scaled = plane == 0 ? Double(code) * 1023 / 255 : (Double(code) - 128) * 1023 / 255 + 512
                    let difference = Double(base[y * stride + x] >> 6) - scaled
                    worst[plane] = max(worst[plane], abs(difference))
                    offset[plane] += difference
                    if abs(difference) > 0.51 { wrong[plane] += 1 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        print("  10-bit luma differs by at most \(worst[0]), \(offset[0] / Double(width * height)) on average, \(wrong[0]) samples over half")
        print("  10-bit chroma differs by at most \(worst[1]), \(offset[1] / Double(width * height / 2)) on average, \(wrong[1]) samples over half")

        // What the grade receives, against the code values worked out from ffmpeg's samples. Averaged over 16-pixel
        // squares, so the two chroma interpolations do not matter.
        let engine = GradeEngine()
        let image = try await engine.firstVideoFrame(from: file, input: input)
        var rgb = [Float](repeating: 0, count: width * height * 4)
        rgb.withUnsafeMutableBytes {
            engine.context.render(image, toBitmap: $0.baseAddress!, rowBytes: width * 16,
                                  bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
        }
        for (name, red, blue) in [("BT.709", 0.2126, 0.0722), ("BT.601", 0.299, 0.114)] {
            var sum = 0.0, high = 0.0, count = 0.0
            for top in stride(from: 0, to: height - 15, by: 16) {
                for left in stride(from: 0, to: width - 15, by: 16) {
                    var luma = 0.0, cb = 0.0, cr = 0.0, actual = SIMD3<Double>.zero
                    for y in top..<top + 16 {
                        for x in left..<left + 16 {
                            luma += Double(bytes[y * width + x])
                            let index = (y / 2) * (width / 2) + x / 2
                            cb += Double(bytes[u + index]) - 128
                            cr += Double(bytes[v + index]) - 128
                            let offset = (y * width + x) * 4
                            actual += SIMD3(Double(rgb[offset]), Double(rgb[offset + 1]), Double(rgb[offset + 2]))
                        }
                    }
                    (luma, cb, cr) = (luma / 256, cb / 256, cr / 256)
                    let r = luma + 2 * (1 - red) * cr, b = luma + 2 * (1 - blue) * cb
                    let g = (luma - red * r - blue * b) / (1 - red - blue)
                    let difference = simd_abs(actual / 256 * 255 - SIMD3(r, g, b)).max()
                    sum += difference
                    high = max(high, difference)
                    count += 1
                }
            }
            print("  RGB against \(name) full range: mean \(sum / count), worst \(high) of 255")
        }
    }
}

private final class Totals: @unchecked Sendable {
    private(set) var frames = 0
    private(set) var gyro = 0
    func add(_ index: Int, gyro samples: Int) { frames += 1; gyro += samples }
}
