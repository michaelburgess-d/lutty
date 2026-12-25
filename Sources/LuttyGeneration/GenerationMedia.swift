import AVFoundation
import CoreImage
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import LuttyCore
import LuttyFoundation

enum GenerationMedia {
    static let imageLimit = 25 * 1024 * 1024
    static let videoLimit = 256 * 1024 * 1024
    static let videoEditLimit = 50 * 1024 * 1024

    static func imageReference(_ url: URL, stripMetadata: Bool) throws -> String {
        guard url.isFileURL else { throw GenerationError.invalidMedia }
        let file = url.mediaFile
        let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size > 0,
              size <= 128 * 1024 * 1024 else { throw GenerationError.invalidMedia }
        if file.pathExtension.lowercased() == "arw" {
            let engine = GradeEngine()
            return try imageReference(PreviewMedia.scaled(engine.openStill(file, preview: true), longEdge: 1600),
                                      context: engine.context)
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw GenerationError.invalidMedia }
        if !stripMetadata, size <= 8 * 1024 * 1024,
           let ext = rasterExtension(source), let mime = UTType(filenameExtension: ext)?.preferredMIMEType {
            let data = try Data(contentsOf: file)
            return "data:\(mime);base64,\(data.base64EncodedString())"
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw GenerationError.invalidMedia
        }
        let alpha = [.premultipliedFirst, .premultipliedLast, .first, .last].contains(image.alphaInfo)
        let type: UTType = alpha ? .png : .jpeg
        let bytes = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else {
            throw GenerationError.invalidMedia
        }
        let encoding: [CFString: Any] = alpha ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.88]
        CGImageDestinationAddImage(out, image, encoding as CFDictionary)
        guard CGImageDestinationFinalize(out), bytes.length <= 8 * 1024 * 1024,
              let mime = type.preferredMIMEType else { throw GenerationError.invalidMedia }
        return "data:\(mime);base64,\((bytes as Data).base64EncodedString())"
    }

    static func grade(for frame: GenerationReference.VideoFrame) throws -> Grade {
        guard frame.seconds.isFinite, frame.seconds >= 0,
              frame.exposure.isFinite, frame.warmth.isFinite, frame.tint.isFinite,
              InputProfile.videoProfiles.contains(frame.input) else {
            throw GenerationError.invalidRequest("Choose a valid video frame reference.")
        }
        var grade = Grade()
        grade.input = frame.input
        grade.rendering = frame.rendering
        grade.autoMode = .off
        grade.picture.exposure = frame.exposure
        grade.picture.warmth = frame.warmth
        grade.picture.tint = frame.tint
        if let lutURL = frame.technicalLUT {
            guard lutURL.isFileURL else {
                throw GenerationError.invalidRequest("Technical LUT must be a local file.")
            }
            if frame.input.isLog {
                let cube: Cube
                do { cube = try Cube(file: lutURL) }
                catch { throw GenerationError.invalidRequest("Could not load the technical LUT for the reference frame.") }
                guard cube.canBeTechnical else {
                    throw GenerationError.invalidRequest("Choose a supported technical LUT for the reference frame.")
                }
                grade.technicalLook = cube
            }
        }
        return grade
    }

    static func renderedFrame(_ file: URL, frame: GenerationReference.VideoFrame,
                              engine: GradeEngine = GradeEngine()) async throws -> CIImage {
        let grade = try Self.grade(for: frame)
        let timeline = try await VideoFrameTimeline.load(from: file)
        let decoded = try await timeline.frame(at: frame.seconds, input: grade.input)
        let rendered = engine.render(decoded.image, with: grade, includeText: false)
        return PreviewMedia.scaled(rendered, longEdge: 1600)
    }

    static func frameReference(_ file: URL, frame: GenerationReference.VideoFrame) async throws -> String {
        let engine = GradeEngine()
        let rendered = try await renderedFrame(file, frame: frame, engine: engine)
        return try imageReference(rendered, context: engine.context)
    }

    private static func imageReference(_ pixels: CIImage, context: CIContext) throws -> String {
        guard let bytes = context.jpegRepresentation(
            of: pixels.withoutFileDetails, colorSpace: GradeEngine.sRGB,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.88]
        ), bytes.count <= 8 * 1024 * 1024 else { throw GenerationError.invalidMedia }
        return "data:image/jpeg;base64,\(bytes.base64EncodedString())"
    }

    static func videoEditDuration(_ file: URL) async throws -> Int {
        let file = file.mediaFile
        guard file.pathExtension.lowercased() == "mp4",
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let bytes = values.fileSize, (1 ... videoEditLimit).contains(bytes),
              (try? await videoExtension(at: file)) == "mp4" else {
            throw GenerationError.invalidRequest("Choose an MP4 clip up to 50 MiB for FLUX Video Edit.")
        }
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, duration <= 15 else {
            throw GenerationError.invalidRequest("FLUX Video Edit accepts clips up to 15 seconds.")
        }
        return Int(ceil(duration))
    }

    static func videoEditReference(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file.mediaFile)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: videoEditLimit + 1),
              !data.isEmpty, data.count <= videoEditLimit else { throw GenerationError.invalidMedia }
        return "data:video/mp4;base64,\(data.base64EncodedString())"
    }

    static func imageExtension(at url: URL, expected kind: GenerationKind) throws -> String {
        if kind == .svg {
            _ = try SafeGeneratedSVG.load(url)
            return "svg"
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let ext = rasterExtension(source) else { throw GenerationError.invalidMedia }
        return ext
    }

    private static func rasterExtension(_ source: CGImageSource) -> String? {
        guard let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1 ... 8192).contains(width), (1 ... 8192).contains(height),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        switch type {
        case UTType.png.identifier: return "png"
        case UTType.jpeg.identifier: return "jpg"
        case UTType.webP.identifier: return "webp"
        case UTType.gif.identifier: return "gif"
        default: return nil
        }
    }

    static func videoExtension(at url: URL) async throws -> String {
        let file = url.mediaFile
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 12) ?? Data()
        guard header.count == 12, header.subdata(in: 4 ..< 8) == Data("ftyp".utf8) else {
            throw GenerationError.invalidMedia
        }
        let isQuickTime = header.suffix(4) == Data("qt  ".utf8)
        let asset = AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: isQuickTime ? "video/quicktime" : "video/mp4"])
        let tracks = try? await asset.loadTracks(withMediaType: .video)
        guard tracks?.isEmpty == false else { throw GenerationError.invalidMedia }
        return isQuickTime ? "mov" : "mp4"
    }

    /// Install a transfer or authenticate an identical stage left by an interrupted ledger update.
    static func installStage(_ transfer: URL, at staged: URL, kind: GenerationKind) throws {
        if renamex_np(transfer.path, staged.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == EEXIST else { throw GenerationError.storage }
        let directory = try openDirectory(staged.deletingLastPathComponent())
        defer { close(directory) }
        let limit = kind == .video ? videoLimit : imageLimit
        guard try digest(transfer.lastPathComponent, in: directory, limit: limit)
            == digest(staged.lastPathComponent, in: directory, limit: limit) else { throw GenerationError.storage }
    }

    static func publish(staged: URL, record: StoredGenerationJob) async throws -> [URL] {
        guard let ext = record.stagedExtension,
              ["png", "jpg", "webp", "gif", "svg", "mov", "mp4"].contains(ext),
              let key = record.publicationKey, key.count == 32 else { throw GenerationError.storage }
        let files = FileManager.default
        let base = record.destination
        let stem = "generated-" + record.job.id.uuidString.lowercased()
        let final = base.appending(path: stem, directoryHint: .notDirectory)
        let originalName = "result." + ext
        let derivativeName = ["svg", "webp", "gif"].contains(ext) ? "result-preview.png" : nil
        let names = [originalName] + (derivativeName.map { [$0] } ?? [])
        let urls = names.map { final.appending(path: $0) }
        let originalLimit = record.job.kind == .video ? videoLimit : imageLimit
        let previewLimit = 272 * 1024 * 1024 // A lossless 8192² 8-bit RGBA preview plus PNG overhead.
        let receiptName = ".lutty-result"
        let authKey = SymmetricKey(data: key)
        let stageDirectory = try openDirectory(staged.deletingLastPathComponent())
        defer { close(stageDirectory) }
        let stagedDigest = try digest(staged.lastPathComponent, in: stageDirectory, limit: originalLimit)
        let identity = Data("Lutty.Generation.Result.v1:\(stem)/\(originalName)".utf8)

        func receiptPayload(in directory: Int32) throws -> Data {
            guard try digest(originalName, in: directory, limit: originalLimit) == stagedDigest else {
                throw GenerationError.storage
            }
            var payload = identity
            payload.append(stagedDigest)
            if let derivativeName {
                payload.append(try digest(derivativeName, in: directory, limit: previewLimit))
            }
            return payload
        }

        func recoverPublished() throws -> [URL] {
            do {
                let directory = try openDirectory(final)
                defer { close(directory) }
                let receipt = try openRegular(receiptName, in: directory, limit: 32)
                guard let mac = try receipt.read(upToCount: 33), mac.count == 32,
                      try HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: receiptPayload(in: directory),
                                                                using: authKey) else {
                    throw GenerationError.storage
                }
                return urls
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw GenerationError.publicationConflict(final.path)
            }
        }

        var occupied = stat()
        if lstat(final.path, &occupied) == 0 { return try recoverPublished() }
        let temporary = base.appending(path: ".lutty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temporary) }
        let original = temporary.appending(path: originalName)
        try files.copyItem(at: staged, to: original)
        if let derivativeName {
            let output = temporary.appending(path: derivativeName)
            if ext == "svg" { try await SafeGeneratedSVG.writePreview(for: original, to: output) }
            else { try writeRasterPreview(for: original, to: output) }
        }
        let directory = try openDirectory(temporary)
        defer { close(directory) }
        let payload = try receiptPayload(in: directory)
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: authKey)
        try Data(mac).write(to: temporary.appending(path: receiptName), options: .withoutOverwriting)
        try Task.checkCancellation()
        guard renamex_np(temporary.path, final.path, UInt32(RENAME_EXCL)) != 0 else { return urls }
        switch errno {
        case EEXIST, ENOTEMPTY: return try recoverPublished()
        default: throw GenerationError.storage
        }
    }

    private static func openDirectory(_ url: URL) throws -> Int32 {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw GenerationError.storage }
        return descriptor
    }

    private static func openRegular(_ name: String, in directory: Int32, limit: Int) throws -> FileHandle {
        // Nonblocking open keeps an occupied FIFO from stalling recovery before fstat rejects it.
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw GenerationError.storage }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= off_t(limit) else {
            close(descriptor)
            throw GenerationError.storage
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func digest(_ name: String, in directory: Int32, limit: Int) throws -> Data {
        let file = try openRegular(name, in: directory, limit: limit)
        var hash = SHA256()
        var bytes = 0
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            bytes += chunk.count
            guard bytes <= limit else { throw GenerationError.storage }
            hash.update(data: chunk)
        }
        guard bytes > 0 else { throw GenerationError.storage }
        return Data(hash.finalize())
    }

    private static func writeRasterPreview(for original: URL, to output: URL) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 8192,
        ]
        guard let source = CGImageSourceCreateWithURL(original as CFURL, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let encoder = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw GenerationError.invalidMedia
        }
        CGImageDestinationAddImage(encoder, preview, nil)
        guard CGImageDestinationFinalize(encoder) else { throw GenerationError.storage }
    }
}

/// Keep only self-contained vector documents. Rasterization runs over the same validated bytes as the saved original.
enum SafeGeneratedSVG {
    static func load(_ url: URL) throws -> Double {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let bytes = properties.fileSize, (1 ... 4 * 1024 * 1024).contains(bytes) else {
            throw GenerationError.unsupportedSVG
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw GenerationError.unsupportedSVG }
        let lower = text.lowercased()
        guard !lower.contains("<!doctype"), !lower.contains("<!entity"), !lower.contains("<?xml-stylesheet") else {
            throw GenerationError.unsupportedSVG
        }
        let delegate = SVGValidator()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.isSVG else { throw GenerationError.unsupportedSVG }
        return delegate.maximumDimension
    }

    static func writePreview(for url: URL, to output: URL) async throws {
        let limit = 2048
        let resize = try load(url) > Double(limit) ? ["-Z", String(limit)] : []
        let folder = try canonicalPath(output.deletingLastPathComponent())
        let scratch = try canonicalPath(FileManager.default.temporaryDirectory)
        let source = try canonicalPath(url)
        let target = folder + "/" + output.lastPathComponent
        let profile = """
            (version 1)
            (allow default)
            (deny network*)
            (deny file-write*)
            (allow file-write* (subpath (param "OUTPUT")) (subpath (param "TEMPORARY")))
            """
        let arguments = ["-D", "OUTPUT=" + folder, "-D", "TEMPORARY=" + scratch,
                         "-p", profile, "/usr/bin/env", "-i", "/usr/bin/sips"] + resize +
            ["-s", "format", "png", source, "--out", target]
        do {
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask {
                    _ = try await FFmpegCall.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments: arguments,
                                                 title: "render a vector preview")
                }
                tasks.addTask {
                    try await Task.sleep(for: .seconds(20))
                    throw GenerationError.unsupportedSVG
                }
                defer { tasks.cancelAll() }
                _ = try await tasks.next()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GenerationError.unsupportedSVG
        }
        guard let image = CGImageSourceCreateWithURL(output as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1 ... limit).contains(width), (1 ... limit).contains(height) else { throw GenerationError.unsupportedSVG }
    }

    private static func canonicalPath(_ url: URL) throws -> String {
        // Sandbox profiles compare against the kernel's path, including macOS's /private prefix.
        guard let path = realpath(url.path, nil) else { throw GenerationError.storage }
        defer { free(path) }
        return String(cString: path)
    }

    private final class SVGValidator: NSObject, XMLParserDelegate {
        private static let elements: Set<String> = [
            "svg", "g", "defs", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
            "clipPath", "mask", "linearGradient", "radialGradient", "stop", "title", "desc",
        ]
        private static let presentation: Set<String> = [
            "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap",
            "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "stroke-miterlimit", "opacity",
            "clip-path", "clip-rule", "mask", "stop-color", "stop-opacity", "display", "visibility", "vector-effect",
        ]
        private static let structural: Set<String> = [
            "xmlns", "xmlns:xlink", "version", "viewBox", "preserveAspectRatio", "id", "d", "points", "x", "y",
            "x1", "x2", "y1", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy", "fr", "width", "height", "class",
            "offset", "transform", "gradientUnits", "gradientTransform", "spreadMethod", "clipPathUnits",
            "maskUnits", "maskContentUnits",
        ]
        private var depth = 0
        private var count = 0
        private var foundRoot = false
        private(set) var maximumDimension: Double = 0
        var isSVG: Bool { foundRoot && depth == 0 }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            count += 1
            depth += 1
            guard count <= 30_000, depth <= 64, Self.elements.contains(elementName),
                  depth != 1 || elementName == "svg",
                  attributes.allSatisfy({ Self.valid($0.key, value: $0.value) }) else {
                parser.abortParsing()
                return
            }
            if depth == 1 {
                guard let dimensions = Self.viewport(attributes) else {
                    parser.abortParsing()
                    return
                }
                maximumDimension = max(dimensions.width, dimensions.height)
                foundRoot = true
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            parser.abortParsing()
        }

        private static func viewport(_ attributes: [String: String]) -> (width: Double, height: Double)? {
            var naturalWidth = 300.0
            var naturalHeight = 150.0
            if let viewBox = attributes["viewBox"] {
                let fields = viewBox.split { $0.isWhitespace || $0 == "," }
                let values = fields.compactMap { Double($0) }
                guard fields.count == 4, values.count == 4, values.allSatisfy(\.isFinite),
                      values[2] > 0, values[3] > 0 else { return nil }
                naturalWidth = values[2]
                naturalHeight = values[3]
            }
            func dimension(_ key: String, _ fallback: Double) -> Double? {
                guard let value = attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return fallback }
                if value.hasSuffix("%"), let percent = Double(value.dropLast()) { return fallback * percent / 100 }
                return value.hasSuffix("px") ? Double(value.dropLast(2)) : Double(value)
            }
            guard let width = dimension("width", naturalWidth), let height = dimension("height", naturalHeight),
                  (1 ... 8192).contains(width), (1 ... 8192).contains(height), width * height <= 33_554_432 else { return nil }
            return (width, height)
        }

        private static func valid(_ name: String, value: String) -> Bool {
            if name == "xmlns" { return value == "http://www.w3.org/2000/svg" }
            if name == "xmlns:xlink" { return value == "http://www.w3.org/1999/xlink" }
            if name == "style" {
                return value.split(separator: ";").allSatisfy { property in
                    let pair = property.split(separator: ":", maxSplits: 1).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return pair.count == 2 && presentation.contains(pair[0]) && safeValue(pair[1])
                }
            }
            return (structural.contains(name) || presentation.contains(name)) && safeValue(value)
        }

        private static func safeValue(_ value: String) -> Bool {
            let lower = value.lowercased()
            if lower.contains("url") {
                guard lower.hasPrefix("url(#"), lower.hasSuffix(")") else { return false }
                return lower.dropFirst(5).dropLast().allSatisfy {
                    $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".")
                }
            }
            return !value.contains { "\\:@<>{}".contains($0) }
        }
    }
}
