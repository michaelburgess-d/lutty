#if os(macOS)
import Darwin
import Foundation
import ImageIO
import RealityKit
import UniformTypeIdentifiers

public enum SpatialReconstruction {
    /// Keep "Warning:" events alongside the private artifact. Width calibration belongs
    /// to the consumer that knows which model axis corresponds to the measured length.
    public static func build(
        _ session: SpatialSession, to output: URL,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard PhotogrammetrySession.isSupported else {
            throw ProjectError.ioFailed("This Mac does not support Apple Object Capture.")
        }
        let inputs = session.inputs
        let limit = PhotogrammetrySession.limits.maximumNumberOfInputImages
        guard inputs.count >= 3, inputs.count <= limit else {
            throw ProjectError.ioFailed("Select between 3 and \(limit) overlapping photographs.")
        }
        let parent = output.deletingLastPathComponent()
        var info = stat()
        guard isLocalFile(output), output.pathExtension.lowercased() == "usdz",
              !output.hasDirectoryPath, lstat(parent.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR, lstat(output.path, &info) == -1, errno == ENOENT else {
            throw ProjectError.ioFailed("Choose a new USDZ file in an existing private folder.")
        }

        let work = parent.appending(path: ".capture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        let photos = work.appending(path: "Photos", directoryHint: .isDirectory)
        let model = work.appending(path: "Object.usdz")
        try files.createDirectory(at: photos, withIntermediateDirectories: false)
        progress(0, "Preparing photographs")
        try stage(inputs, in: photos, progress: progress)
        try Task.checkCancellation()

        var configuration = PhotogrammetrySession.Configuration()
        configuration.isObjectMaskingEnabled = session.mask
        configuration.sampleOrdering = .unordered
        let capture = try PhotogrammetrySession(input: photos, configuration: configuration)
        let request = PhotogrammetrySession.Request.modelFile(url: model, detail: .reduced)
        try Task.checkCancellation()
        try capture.process(requests: [.poses, request])
        let cancellation = Cancellation(session: capture)
        let poses: [SpatialCameraPose]
        do {
            poses = try await withTaskCancellationHandler {
                try await monitor(capture, request: request, views: session.views.filter(\.included), progress: progress)
            } onCancel: {
                cancellation.session.cancel()
            }
        } catch {
            try Task.checkCancellation()
            capture.cancel()
            throw error
        }
        try Task.checkCancellation()
        // Camera observations stay private alongside the artifact. Only attach a
        // pose when Apple supplies a mapping back to an exact staged filename.
        let observations = output.deletingPathExtension().appendingPathExtension("poses.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(poses).write(to: observations, options: .withoutOverwriting)
        do {
            try Task.checkCancellation()
            try publish(model, to: output)
        } catch {
            try? files.removeItem(at: observations)
            throw error
        }
        progress(1, "Object Capture complete")
    }

    // RealityKit's session predates Sendable. Only cancel crosses into the task handler.
    private struct Cancellation: @unchecked Sendable {
        let session: PhotogrammetrySession
    }

    private static func isLocalFile(_ url: URL) -> Bool {
        url.isFileURL && ((url.host ?? "").isEmpty || url.host == "localhost") && !url.path.utf8.contains(0)
    }

    // Never give RealityKit the source folder. Preserve embedded photo metadata, but
    // don't stage siblings, original filenames, sidecars or links to mutable originals.
    static func stage(
        _ inputs: [URL], in directory: URL, progress: (Double, String) -> Void
    ) throws {
        for (index, url) in inputs.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let name = "View \(index + 1)"
                guard isLocalFile(url),
                      let data = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
                        at: url, fileName: name, maxBytes: 256 * 1024 * 1024),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let identifier = CGImageSourceGetType(source),
                      let type = UTType(identifier as String), type.conforms(to: .image),
                      let suffix = type.preferredFilenameExtension,
                      CGImageSourceGetCount(source) > 0 else {
                    throw ProjectError.ioFailed("\(name) must be a readable local photograph.")
                }
                let file = directory.appending(path: String(format: "%06d", index + 1)).appendingPathExtension(suffix)
                try data.write(to: file, options: .withoutOverwriting)
            }
            progress(0.1 * Double(index + 1) / Double(inputs.count), "Prepared \(index + 1) of \(inputs.count) views")
        }
    }

    static func publish(_ model: URL, to output: URL) throws {
        var info = stat()
        guard lstat(model.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
              renamex_np(model.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ProjectError.ioFailed("Could not save a complete model to a new USDZ file.")
        }
    }

    private static func monitor(
        _ capture: PhotogrammetrySession, request: PhotogrammetrySession.Request, views: [SpatialView],
        progress: (Double, String) -> Void
    ) async throws -> [SpatialCameraPose] {
        let count = views.count
        var results: [SpatialCameraPose] = []
        var fraction = 0.1
        var finished = false
        var aligned: Int?
        for try await event in capture.outputs {
            try Task.checkCancellation()
            switch event {
            case .inputComplete:
                progress(fraction, "Processing photographs")
            case let .requestProgress(current, value) where current == request && value.isFinite:
                fraction = max(fraction, min(0.99, 0.1 + 0.89 * value))
                progress(fraction, "Reconstructing object")
            case let .requestComplete(_, .poses(poses)):
                aligned = poses.posesBySample.count
                let urls = poses.urlsBySample
                results = poses.posesBySample.keys.sorted().compactMap { sample in
                    guard let pose = poses.posesBySample[sample], let url = urls[sample],
                          let n = Int(url.deletingPathExtension().lastPathComponent),
                          n > 0, n <= count else { return nil }
                    let t = pose.translation, r = pose.rotation.vector
                    return SpatialCameraPose(viewID: views[n - 1].id, translation: [t.x, t.y, t.z],
                                             quaternionXYZW: [r.x, r.y, r.z, r.w])
                }
                if results.count < count {
                    progress(fraction, "Warning: Some views have no linked camera position.")
                }
            case let .requestComplete(current, .modelFile(_)) where current == request:
                finished = true
            case .requestError(.poses, _):
                break // Report missing pose data once, after processing.
            case let .requestError(_, error):
                throw error
            case let .invalidSample(id, _):
                progress(fraction, "Warning: Object Capture rejected sample \(id).")
            case let .skippedSample(id):
                progress(fraction, "Warning: Object Capture skipped sample \(id).")
            case .stitchingIncomplete:
                progress(fraction, "Warning: Object Capture could not stitch all views together.")
            case .automaticDownsampling:
                progress(fraction, "Warning: Object Capture reduced the input resolution.")
            case .processingCancelled:
                throw CancellationError()
            case .processingComplete:
                guard finished else { throw ProjectError.ioFailed("Object Capture produced no model.") }
                if let aligned {
                    let prefix = aligned < count ? "Warning: " : ""
                    progress(fraction, "\(prefix)Object Capture aligned \(aligned) of \(count) views.")
                } else {
                    progress(fraction, "Warning: Object Capture could not report camera poses.")
                }
                progress(fraction, "Warning: Scale is unverified. Unseen surfaces may be missing or inferred.")
                return results
            default:
                break
            }
        }
        throw ProjectError.ioFailed("Object Capture stopped before completing the model.")
    }
}

/// Original Object Capture coordinates, before export scaling or recentering.
public struct SpatialCameraPose: Codable, Sendable {
    public let viewID: UUID
    public let translation: [Float]
    public let quaternionXYZW: [Float]

    public static func read(for model: URL) throws -> [Self] {
        let file = model.deletingPathExtension().appendingPathExtension("poses.json")
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size < 8_000_000 else { return [] }
        return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file)).filter {
            $0.translation.count == 3 && $0.quaternionXYZW.count == 4
        }
    }
}
#endif
