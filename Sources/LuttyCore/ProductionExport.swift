import AVFoundation
import CoreImage
import Darwin
import Foundation

public enum ProductionExport {
    public enum Progress: Sendable {
        case encoding(Double)
        case finalizing
        case remuxing
        case retrying
    }

    public enum FillMode: String, CaseIterable, Codable, Identifiable, Sendable {
        case color, blur, matte
        public var id: Self { self }
        public var title: String {
            switch self {
            case .color: "Color"
            case .blur: "Blur"
            case .matte: "Matte"
            }
        }
    }

    public struct Plan: Codable, Sendable {
        public let width: Int
        public let height: Int
        /// Pixel coordinates in the framed canvas.
        public let crop: CGRect
        public let normalizedCrop: CGRect
        public let codec: String
        public let container: String
        public let backend: String
        public let preservesAlpha: Bool
        public let jpegBackground: String?
        public let fill: FillMode?
        public let matteWidth: Double?
        public let matteColor: String?
        public let framesPerSecond: Double?
        public let duration: Double?
        public let videoBitrate: Int?
        /// Requested AAC bitrate per audio track. PCM masters have no AAC bitrate.
        public let audioBitrate: Int?
        public let audioMode: DeliveryBudget.Audio
        public let jpegQuality: Double?
        public let estimatedBytes: Int64?
        public let targetBytes: Int64?
        public let compressionRatio: Double?
        public let qualityLoss: DeliveryBudget.QualityLoss?
        public let warnings: [String]
    }

    /// Extensions for the requested preset, or an empty array if the preset excludes this media type.
    public static func outputExtensions(source: URL, preset: String, settings: [String: String] = [:]) throws -> [String] {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        return configuration.extensions
    }

    /// Resolves the dimensions and encoder settings for one destination without writing an output.
    public static func plan(source: URL, grade: Grade, destination: URL, preset: String,
                            aspect: String, settings: [String: String] = [:]) async throws -> Plan {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        let ext = try configuration.checkDestination(destination)
        try checkAspect(aspect)
        guard grade.audio.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        if MediaFormats.isMatroska(source), configuration.isVideo, !grade.timeline.changesPlayback {
            let clip = try await MatroskaMedia.inspect(source, ffprobe: FFmpegTools().ffprobe)
            guard clip.canPrepare, let track = clip.primary,
                  let width = track.track.width, let height = track.track.height, width > 0, height > 0,
                  let duration = clip.format.duration.flatMap(Double.init), duration.isFinite, duration > 0 else {
                throw LuttyError.message("Could not plan an export for the primary MKV video track.")
            }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let result = try configuration.resolve(bounds: bounds, grade: grade, aspect: aspect, ext: ext,
                                                    duration: duration, fps: track.fps ?? 30,
                                                    audioTrackCount: grade.audio.removed ? 0 : clip.acceptedAudio.count,
                                                    sourceWarnings: clip.warnings)
            try ExportVideoSource.validateWriter(for: result)
            return result
        }
        if configuration.isVideo {
            let video = try await ExportVideoSource(source, timeline: grade.timeline)
            let result = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: aspect, ext: ext,
                                                    duration: video.duration.seconds, fps: video.fps,
                                                    audioTrackCount: grade.audio.removed ? 0 : video.audio.count,
                                                    sourceWarnings: video.warnings)
            try ExportVideoSource.validateWriter(for: result)
            return result
        }
        let image = try GradeEngine().openStill(source, lensCorrection: grade.geometry.rawLensCorrection)
        return try configuration.resolve(bounds: image.extent, grade: grade, aspect: aspect, ext: ext)
    }

    /// Writes one file. Pass separate TIFF and JPEG destinations for the two high-def image outputs.
    public static func run(source: URL, grade: Grade, destination: URL, preset: String, aspect: String,
                           includeLocation: Bool, settings: [String: String],
                           progress: (@Sendable (Progress) async -> Void)? = nil) async throws {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        let ext = try configuration.checkDestination(destination)
        try checkAspect(aspect)
        guard grade.audio.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw LuttyError.message("Output already exists at \(destination.path).")
        }
        try Task.checkCancellation()
        let staging = destination.deletingLastPathComponent().appending(path: ".lutty-\(UUID().uuidString).\(ext)")
        let tools = ext == "mkv" ? try FFmpegTools() : nil
        let encodeDestination = tools == nil ? staging : staging.deletingPathExtension().appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        defer { if tools != nil { try? FileManager.default.removeItem(at: encodeDestination) } }
        let engine = GradeEngine()
        let grade = try await engine.preparedGrade(for: source, with: grade)
        if configuration.isVideo {
            let video = try await ExportVideoSource(source, timeline: grade.timeline)
            let audioTrackCount = grade.audio.removed ? 0 : video.audio.count
            var loudness: AudioEditing.LoudnessAnalysis?
            var planningBytes = configuration.delivery.targetBytes
            for attempt in 0..<3 {
                let plan = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: aspect, ext: ext,
                                                     duration: video.duration.seconds, fps: video.fps,
                                                     audioTrackCount: audioTrackCount, planningBytes: planningBytes,
                                                     sourceWarnings: video.warnings)
                if plan.audioMode != .none, loudness == nil {
                    loudness = try await AudioEditing.measureLoudness(for: video.asset, edits: grade.audio)
                }
                try await video.write(to: encodeDestination, configuration: configuration, plan: plan, grade: grade,
                                      engine: engine, loudness: loudness, includeLocation: includeLocation, progress: progress)
                if let tools {
                    await progress?(.remuxing)
                    let audioTracks = plan.audioMode == .none ? 0 : audioTrackCount
                    try await MatroskaMedia.remux(encodeDestination, to: staging, plan: plan, audioTracks: audioTracks,
                                                  includeLocation: includeLocation, tools: tools)
                    try FileManager.default.removeItem(at: encodeDestination)
                }
                guard let target = plan.targetBytes, let budget = planningBytes else { break }
                let actual = try outputSize(staging)
                guard actual > target else { break }
                guard attempt < 2 else {
                    throw LuttyError.message("The video encoder could not fit this clip into the target size.")
                }
                let correction = min(0.84, Double(target) / Double(actual) * 0.88)
                planningBytes = Int64(Double(budget) * correction)
                try FileManager.default.removeItem(at: staging)
                await progress?(.retrying)
            }
        } else {
            let image = try engine.openStill(source, lensCorrection: grade.geometry.rawLensCorrection)
            var imageScale = 1.0
            var qualityCap = 1.0
            for attempt in 0..<6 {
                try Task.checkCancellation()
                let plan = try configuration.resolve(bounds: image.extent, grade: grade, aspect: aspect, ext: ext,
                                                     imageScale: imageScale, qualityCap: qualityCap)
                try autoreleasepool {
                    try writeStill(image, from: source, to: staging, plan: plan, grade: grade, engine: engine,
                                   includeLocation: includeLocation)
                }
                guard let target = plan.targetBytes else { break }
                let actual = try outputSize(staging)
                guard actual > target else { break }
                guard attempt < 5 else {
                    throw LuttyError.message("JPEG data and source metadata could not fit into the target size.")
                }
                qualityCap = max(0.55, (plan.jpegQuality ?? 0.9) - 0.09)
                if attempt > 0 || Double(actual) > 1.8 * Double(target) {
                    imageScale *= min(0.88, sqrt(Double(target) / Double(actual) * 0.80))
                }
                try FileManager.default.removeItem(at: staging)
                await progress?(.retrying)
            }
        }
        try Task.checkCancellation()
        try publish(staging, to: destination)
    }

    static func publish(_ staging: URL, to destination: URL) throws {
        // The final publish must fail if another export claimed the destination while this one encoded.
        let result = staging.withUnsafeFileSystemRepresentation { stagedPath in
            destination.withUnsafeFileSystemRepresentation { outputPath in
                renamex_np(stagedPath, outputPath, UInt32(RENAME_EXCL))
            }
        }
        if result != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    private static func outputSize(_ url: URL) throws -> Int64 {
        // A retry replaces the staged file at the same path. Read fresh attributes for that path.
        guard let size = try FileManager.default.attributesOfItem(atPath: url.path())[.size] as? NSNumber else {
            throw LuttyError.message("Could not measure the encoded file size.")
        }
        return size.int64Value
    }

    private static func checkAspect(_ aspect: String) throws {
        guard ["keep", "set"].contains(aspect) else { throw LuttyError.message("Export aspect must be keep or set.") }
    }

    public static func renderPreview(_ image: CIImage, plan: Plan, grade: Grade, engine: GradeEngine,
                                     time: Double? = nil, size: CGSize? = nil) -> CIImage {
        render(image, plan: plan, grade: grade, engine: engine, opaque: !plan.preservesAlpha, time: time, size: size)
    }

    static func render(_ image: CIImage, plan: Plan, grade: Grade, engine: GradeEngine,
                       opaque: Bool, time: Double? = nil, pictureUnavailable: Bool = false,
                       size: CGSize? = nil) -> CIImage {
        let outputSize = CGSize(width: plan.width, height: plan.height)
        let size = size ?? outputSize
        let canvas: CIImage
        if pictureUnavailable {
            canvas = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        } else {
            var adjusted = grade
            adjusted.crop = .original
            adjusted.cropRectangle = plan.normalizedCrop
            let graded = engine.render(image, with: adjusted, at: time, includeText: false)
            if !opaque && size == graded.extent.size {
                canvas = graded
            } else if !opaque {
                canvas = engine.viewport(graded, size: size, zoom: 1, pan: .zero, background: .clear)
            } else {
                canvas = composeFill(graded, size: size, plan: plan, engine: engine)
            }
        }
        return engine.compositeText(over: canvas, overlays: grade.textOverlays, at: time,
                                    layoutSize: size == outputSize ? nil : outputSize)
    }

    private static func composeFill(_ graded: CIImage, size: CGSize, plan: Plan, engine: GradeEngine) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        switch plan.fill ?? .color {
        case .color:
            let background = jpegBackground(plan.jpegBackground)
            return engine.viewport(graded, size: size, zoom: 1, pan: .zero, background: background)
        case .blur:
            let extent = graded.extent
            guard extent.width > 0, extent.height > 0 else {
                return CIImage(color: .black).cropped(to: bounds)
            }
            let cover = max(size.width / extent.width, size.height / extent.height)
            let dx = (size.width - extent.width * cover) / 2 - extent.minX * cover
            let dy = (size.height - extent.height * cover) / 2 - extent.minY * cover
            let radius = max(1, max(size.width, size.height) * 0.04)
            let covered = graded.transformed(by: CGAffineTransform(a: cover, b: 0, c: 0, d: cover, tx: dx, ty: dy))
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
                .cropped(to: bounds)
            let darkened = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35)).cropped(to: bounds)
                .composited(over: covered)
            guard let transform = GradeEngine.viewportTransform(for: extent, in: size, zoom: 1, pan: .zero) else {
                return darkened
            }
            return graded.transformed(by: transform).composited(over: darkened).cropped(to: bounds)
        case .matte:
            let matteColor = jpegBackground(plan.matteColor ?? plan.jpegBackground ?? "ffffff")
            let background = CIImage(color: matteColor).cropped(to: bounds)
            let borderFraction = min(0.20, max(0, plan.matteWidth ?? 0.04))
            let border = min(size.width, size.height) * borderFraction
            let inner = bounds.insetBy(dx: border, dy: border)
            guard inner.width > 1, inner.height > 1,
                  let transform = GradeEngine.viewportTransform(for: graded.extent, in: inner.size, zoom: 1, pan: .zero) else {
                return engine.viewport(graded, size: size, zoom: 1, pan: .zero, background: matteColor)
            }
            let placed = graded.transformed(by: transform.concatenating(CGAffineTransform(translationX: inner.minX, y: inner.minY)))
            return placed.composited(over: background).cropped(to: bounds)
        }
    }

    private static func jpegBackground(_ value: String?) -> CIColor {
        guard let value, let hex = UInt32(value, radix: 16),
              let color = CGColor(colorSpace: GradeEngine.sRGB, components: [
                  CGFloat(hex >> 16) / 255, CGFloat((hex >> 8) & 0xff) / 255, CGFloat(hex & 0xff) / 255, 1,
              ]) else { return .black }
        return CIColor(cgColor: color)
    }

    static func gradeKeyword(_ grade: Grade) -> String {
        let look = grade.look?.title ?? "Natural"
        let strength = String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), grade.strength)
        return "Lutty | Look=\(look) | Strength=\(strength) | Auto=\(grade.autoMode.title) | Input=\(grade.input.title)"
    }
}

extension ProductionExport {
    struct Configuration {
        let id: String
        let isVideo: Bool
        private(set) var extensions: [String]
        let delivery: DeliveryBudget.Request
        private let source: URL
        var fixedSize: CGSize?
        var longEdge: Int?
        var targetAspect: Double?
        var videoCodec: String?
        var videoBitrate: Int?
        var audioBitrate: Int?
        var jpegQuality: Double?
        var jpegBackground: String?
        var fill: FillMode?
        var matteWidth: Double?
        var matteColor: String?
        var acceptedRates: [Int]?

        init(source: URL, preset: String, settings: [String: String]) throws {
            self.source = source
            var settings = settings
            delivery = try DeliveryBudget.Request(reading: &settings)
            id = preset == "instagram-reel" ? "instagram-story" : preset
            isVideo = GradeEngine.isVideo(source)
            guard isVideo || GradeEngine.isStill(source) else {
                throw LuttyError.message("Unsupported export source format.")
            }
            if id != "prototype" {
                if let rawFill = settings.removeValue(forKey: "fill") {
                    guard let mode = FillMode(rawValue: rawFill.lowercased()) else {
                        throw LuttyError.message("Export fill must be color, blur, or matte.")
                    }
                    fill = mode
                }
                if let rawWidth = settings.removeValue(forKey: "matteWidth") {
                    guard let width = Double(rawWidth), width.isFinite, (0...0.2).contains(width) else {
                        throw LuttyError.message("Matte border width must be between 0 and 0.2.")
                    }
                    matteWidth = width
                }
                if let rawColor = settings.removeValue(forKey: "matteColor") {
                    matteColor = try Self.hexColor(rawColor, label: "Matte color")
                }
            }
            switch id {
            case "prototype":
                try Self.checkKeys(settings, allowed: [])
                guard !delivery.hasOptions else {
                    throw LuttyError.message("Target-size and audio settings require a production export preset.")
                }
                extensions = isVideo ? ["mp4"] : ["jpg"]
                if isVideo { videoCodec = "h264"; videoBitrate = 8_000_000 }
                else { jpegQuality = 0.9 }
            case "instagram-feed", "instagram-story":
                try Self.checkKeys(settings, allowed: [])
                extensions = isVideo ? ["mp4"] : ["jpg"]
                let story = id == "instagram-story"
                fixedSize = CGSize(width: 1080, height: story ? 1920 : 1350)
                videoCodec = "h264"
                videoBitrate = story ? 10_000_000 : 8_000_000
                audioBitrate = 160_000
                jpegQuality = 0.85
                acceptedRates = [30]
            case "youtube-1080p", "youtube-4k":
                try Self.checkKeys(settings, allowed: [])
                extensions = isVideo ? ["mp4"] : []
                let uhd = id == "youtube-4k"
                fixedSize = uhd ? CGSize(width: 3840, height: 2160) : CGSize(width: 1920, height: 1080)
                videoCodec = "h264"
                videoBitrate = uhd ? 45_000_000 : 8_000_000
                audioBitrate = 320_000
                acceptedRates = uhd ? [24, 25, 30, 50, 60] : [24, 25, 30]
            case "whatsapp", "whatsapp-480p":
                try Self.checkKeys(settings, allowed: [])
                let compact = id == "whatsapp-480p"
                extensions = isVideo ? ["mp4"] : (compact ? [] : ["jpg"])
                longEdge = compact ? nil : 1280
                videoCodec = "h264"
                videoBitrate = compact ? 1_000_000 : 2_500_000
                audioBitrate = compact ? 64_000 : 96_000
                jpegQuality = 0.75
                if compact { acceptedRates = [24, 25, 30] }
            case "high-def-image":
                try Self.checkKeys(settings, allowed: [])
                extensions = isVideo ? [] : ["tiff", "jpg"]
                jpegQuality = 0.95
            case "high-def-video":
                try Self.checkKeys(settings, allowed: ["codec"])
                let codec = try Self.codec(settings["codec"] ?? "prores-422")
                guard codec == .proRes || codec == .hevc10 else {
                    throw LuttyError.message("High-def video uses prores-422 or hevc-10bit.")
                }
                videoCodec = codec.rawValue
                extensions = isVideo ? ["mov"] : []
            case "custom":
                // Batch settings can name both still and video options for mixed media.
                try Self.checkKeys(settings, allowed: ["codec", "container", "format", "longEdge", "aspect", "quality",
                                                        "jpegQuality", "jpegBackground", "bitrate", "bitrateKbps"])
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                targetAspect = try Self.aspectRatio(settings["aspect"])
                if isVideo {
                    let codec = try Self.codec(settings["codec"] ?? (delivery.targetBytes == nil ? "h264" : "hevc"))
                    let selectedContainer = settings["container"]?.lowercased() ?? (codec.isProRes ? "mov" : "mp4")
                    guard let container = MediaFormats.VideoContainer(rawValue: selectedContainer) else {
                        throw LuttyError.message("Custom video container must be MP4, MOV, or MKV.")
                    }
                    guard codec.supports(container) else {
                        throw LuttyError.message("ProRes requires a MOV container.")
                    }
                    guard !codec.isProRes || delivery.targetBytes == nil else {
                        throw LuttyError.message("Choose H.264 or HEVC for a target-size video export.")
                    }
                    let bps = try Self.integer(settings, "bitrate", range: 1...Int(Int32.max))
                    let kbps = try Self.integer(settings, "bitrateKbps", range: 1...Int(Int32.max) / 1000)
                    guard bps == nil || kbps == nil else {
                        throw LuttyError.message("Choose one custom bitrate setting.")
                    }
                    guard !codec.isProRes || (bps == nil && kbps == nil) else {
                        throw LuttyError.message("Custom ProRes uses the bitrate of its selected profile.")
                    }
                    videoCodec = codec.rawValue
                    videoBitrate = bps ?? kbps.map { $0 * 1000 }
                    if !codec.isProRes {
                        videoBitrate = videoBitrate ?? 8_000_000
                        audioBitrate = 160_000
                    }
                    extensions = [container.rawValue]
                    explicitVideoContainer = settings["container"] != nil
                } else {
                    if let format = settings["format"] {
                        explicitStillFormat = true
                        guard let selected = MediaFormats.StillFormat(name: format) else {
                            throw LuttyError.message("Custom still format must be JPEG, PNG, or TIFF.")
                        }
                        guard selected != .png || delivery.targetBytes == nil else {
                            throw LuttyError.message("PNG export is lossless. Choose JPEG for a target-size image export.")
                        }
                        extensions = [selected.fileExtension]
                    } else {
                        extensions = ["jpg"]
                    }
                    guard settings["quality"] == nil || settings["jpegQuality"] == nil else {
                        throw LuttyError.message("Choose one custom JPEG quality setting.")
                    }
                    let quality = settings["quality"] ?? settings["jpegQuality"] ?? "0.9"
                    guard let value = Double(quality), (0...1).contains(value) else {
                        throw LuttyError.message("Custom JPEG quality must be between 0 and 1.")
                    }
                    jpegQuality = value
                    jpegBackground = try Self.hexColor(settings["jpegBackground"] ?? "000000", label: "JPEG background")
                }
            default:
                throw LuttyError.message("Unknown export preset \(preset).")
            }
            if let fixedSize { targetAspect = fixedSize.width / fixedSize.height }
            if delivery.targetBytes != nil, !extensions.isEmpty, id != "custom" || !isVideo {
                // Social and messaging formats retain H.264 for compatibility; masters and Custom use HEVC.
                if isVideo {
                    videoCodec = ["instagram-feed", "instagram-story", "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p"]
                        .contains(id) ? "h264" : "hevc"
                    extensions = ["mp4"]
                } else {
                    extensions = ["jpg"]
                }
            }
        }

        func checkDestination(_ url: URL) throws -> String {
            let ext = url.pathExtension.lowercased()
            let normalized = Self.normalizedExtension(ext)
            let customTIFF = id == "custom" && !isVideo && extensions == ["jpg"] && normalized == "tiff"
                && !explicitStillFormat && delivery.targetBytes == nil
            let hevcMP4 = id == "high-def-video" && videoCodec == "hevc-10bit" && normalized == "mp4" && isVideo
            let budgetMOV = delivery.targetBytes != nil && isVideo && extensions.contains("mp4") && normalized == "mov"
                && !explicitVideoContainer
            guard url.isFileURL, extensions.contains(normalized) || customTIFF || hevcMP4 || budgetMOV else {
                throw LuttyError.message("This destination format is unavailable for \(id) and the source media type.")
            }
            if normalized == "mkv" { _ = try FFmpegTools() }
            return ext
        }

        private var explicitStillFormat = false
        private var explicitVideoContainer = false

        func resolve(bounds: CGRect, grade: Grade, aspect: String, ext: String, duration: Double? = nil,
                     fps: Double? = nil, audioTrackCount: Int = 0, planningBytes: Int64? = nil,
                     imageScale: Double = 1, qualityCap: Double = 1, sourceWarnings: [String] = []) throws -> Plan {
            let framing = grade.framing(in: bounds)
            let canvas = framing.canvas
            var crop: CGRect
            if aspect == "set", let targetAspect, let variant = grade.cropVariant(matchingAspect: targetAspect) {
                crop = framing.pixels(framing.fit(variant))
            } else {
                crop = grade.cropBounds(in: bounds)
                if aspect == "set", let targetAspect {
                    let width = min(crop.width, crop.height * targetAspect).rounded(.down)
                    let height = min(crop.height, crop.width / targetAspect).rounded(.down)
                    crop = CGRect(x: (crop.midX - width / 2).rounded(.down), y: (crop.midY - height / 2).rounded(.down),
                                  width: width, height: height)
                }
            }
            guard crop.width > 0, crop.height > 0 else { throw LuttyError.message("Export crop is empty.") }

            var size: CGSize
            if let fixedSize {
                size = fixedSize
            } else if let targetAspect {
                let edge = CGFloat(longEdge ?? Int(max(crop.width, crop.height)))
                size = CGSize(width: edge * min(1, targetAspect), height: edge * min(1, 1 / targetAspect))
            } else {
                let scale: CGFloat
                if isVideo && id == "prototype" {
                    scale = min(1, 1920 / crop.width, 1080 / crop.height)
                } else if id == "whatsapp-480p" {
                    scale = min(1, 854 / max(crop.width, crop.height), 480 / min(crop.width, crop.height))
                } else if let longEdge {
                    let ratio = CGFloat(longEdge) / max(crop.width, crop.height)
                    scale = ratio
                } else {
                    scale = 1
                }
                size = CGSize(width: crop.width * scale, height: crop.height * scale)
            }
            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0,
                  max(size.width, size.height) <= CGFloat(Int32.max) else {
                throw LuttyError.message("Export dimensions are out of range.")
            }
            var outputFPS = fps.map { rate in
                guard let acceptedRates else { return rate }
                return Double(acceptedRates.first { abs(Double($0) - rate) < 0.005 } ?? 30)
            }
            let outputDuration = id == "prototype" ? duration.map { min(3, $0) } : duration
            var bitrate = isVideo ? videoBitrate : nil
            let hasAudio = audioTrackCount > 0 && id != "prototype" && delivery.audio != .none
            var audioMode: DeliveryBudget.Audio = hasAudio ? delivery.audio : .none
            var aac = hasAudio ? (delivery.audioKbps.map { $0 * 1000 } ?? audioBitrate
                ?? (ext != "mov" ? 320_000 : nil)) : nil
            if audioMode == .mono, let rate = aac { aac = min(160_000, rate) }
            var estimatedBytes: Int64?
            var warnings = sourceWarnings
            if ext == "mkv" {
                warnings.append("MKV export needs temporary disk space for the encoded MP4 and the final MKV.")
            }
            var compressionRatio: Double?
            var qualityLoss: DeliveryBudget.QualityLoss?
            var stillQuality = jpegQuality
            if let target = delivery.targetBytes {
                let sourceBytes = try ProductionExport.outputSize(source.resolvingSymlinksInPath())
                if isVideo, let outputDuration, let fps = outputFPS {
                    let result = try delivery.video(size: size, fps: fps, duration: outputDuration,
                                                    audioTrackCount: audioTrackCount, sourceBytes: sourceBytes,
                                                    targetBytes: target, planningBytes: planningBytes ?? target,
                                                    efficientCodec: videoCodec.flatMap(MediaFormats.VideoCodec.init(rawValue:))?.isHEVC == true)
                    size = result.size
                    outputFPS = result.fps
                    bitrate = result.videoBitrate
                    audioMode = result.audioMode
                    aac = result.audioBitrate
                    estimatedBytes = result.estimatedBytes
                    compressionRatio = result.ratio
                    qualityLoss = result.loss
                    warnings += result.warnings
                } else if !isVideo {
                    let result = delivery.image(size: size, sourceBytes: sourceBytes, targetBytes: target)
                    size = CGSize(width: max(1, result.size.width * imageScale), height: max(1, result.size.height * imageScale))
                    stillQuality = min(result.quality, qualityCap)
                    compressionRatio = result.ratio
                    qualityLoss = result.loss
                    warnings += result.warnings
                }
            }
            let alignment = isVideo ? 2 : 1
            let width = Int(size.width.rounded()) / alignment * alignment
            let height = Int(size.height.rounded()) / alignment * alignment
            guard width > 0, height > 0 else { throw LuttyError.message("Export dimensions are too small.") }

            if id == "high-def-video", videoCodec == "hevc-10bit", let outputFPS {
                let bitsPerSecond = (Double(width) * Double(height) * outputFPS * 0.5).rounded()
                guard (1...Double(Int32.max)).contains(bitsPerSecond) else {
                    throw LuttyError.message("High-def HEVC bitrate is out of range.")
                }
                bitrate = Int(bitsPerSecond)
            }
            if delivery.targetBytes == nil, ["whatsapp", "whatsapp-480p"].contains(id), let outputDuration, let average = bitrate {
                let limit: Double = 16_000_000
                let audioBitsPerSecond = Double(aac ?? 0) * Double(hasAudio ? audioTrackCount : 0)
                var estimate = outputDuration * (Double(average) + audioBitsPerSecond) / 8
                if estimate > limit {
                    let fallback = id == "whatsapp-480p" ? 500_000 : 1_200_000
                    bitrate = fallback
                    estimate = outputDuration * (Double(fallback) + audioBitsPerSecond) / 8
                    warnings.append("WhatsApp video bitrate reduced to \(Double(fallback) / 1_000_000) Mbps to target 16 MB.")
                }
                if estimate > limit { warnings.append("Estimated WhatsApp video size still exceeds 16 MB.") }
                if estimate < Double(Int64.max) { estimatedBytes = Int64(estimate.rounded(.up)) }
            }
            if id == "instagram-story", let outputDuration, outputDuration > 90 {
                warnings.append("Instagram Story video exceeds 90 seconds. The whole clip will export.")
            }
            let pixelBudget = isVideo ? 67_108_864 : 120_000_000
            guard width > 0, height > 0, width <= pixelBudget / height else {
                throw LuttyError.message("Export dimensions exceed the pixel budget for this format.")
            }
            let stillFormat = MediaFormats.StillFormat(name: ext) ?? .jpeg
            let normalizedCrop = CGRect(x: (crop.minX - canvas.minX) / canvas.width,
                                        y: (crop.minY - canvas.minY) / canvas.height,
                                        width: crop.width / canvas.width, height: crop.height / canvas.height)
            return Plan(width: width, height: height, crop: crop, normalizedCrop: normalizedCrop,
                        codec: isVideo ? (videoCodec ?? "h264") : stillFormat.rawValue,
                        container: isVideo ? ext : stillFormat.rawValue,
                        backend: isVideo ? (ext == "mkv" ? "ffmpeg" : "avfoundation") : "imageio",
                        preservesAlpha: !isVideo && stillFormat.preservesAlpha,
                        jpegBackground: !isVideo && stillFormat == .jpeg ? (jpegBackground ?? "000000") : nil,
                        fill: fill == .color ? nil : fill, matteWidth: fill == .matte ? matteWidth : nil,
                        matteColor: fill == .matte ? matteColor : nil,
                        framesPerSecond: outputFPS, duration: outputDuration, videoBitrate: bitrate,
                        audioBitrate: aac, audioMode: audioMode, jpegQuality: !isVideo && stillFormat == .jpeg ? stillQuality : nil,
                        estimatedBytes: estimatedBytes, targetBytes: delivery.targetBytes,
                        compressionRatio: compressionRatio, qualityLoss: qualityLoss, warnings: warnings)
        }

        private static func hexColor(_ value: String, label: String) throws -> String {
            let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
            guard hex.utf8.count == 6,
                  hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw LuttyError.message("\(label) must be a six-digit RGB color.")
            }
            return hex.lowercased()
        }

        private static func normalizedExtension(_ ext: String) -> String {
            MediaFormats.StillFormat(name: ext)?.fileExtension ?? ext
        }

        private static func checkKeys(_ settings: [String: String], allowed: Set<String>) throws {
            if let key = settings.keys.sorted().first(where: { !allowed.contains($0) }) {
                throw LuttyError.message("Unsupported export setting \(key).")
            }
        }

        private static func integer(_ settings: [String: String], _ key: String,
                                    range: ClosedRange<Int>) throws -> Int? {
            guard let text = settings[key] else { return nil }
            guard let value = Int(text), range.contains(value) else {
                throw LuttyError.message("Invalid export value for \(key).")
            }
            return value
        }

        private static func aspectRatio(_ text: String?) throws -> Double? {
            guard let text, !["original", "free"].contains(text.lowercased()) else { return nil }
            let sides = text.split(separator: ":", omittingEmptySubsequences: false)
            guard sides.count == 2, let width = Double(sides[0]), let height = Double(sides[1]),
                  width.isFinite, height.isFinite, width > 0, height > 0,
                  (width / height).isFinite, width / height > 0 else {
                throw LuttyError.message("Custom aspect must be original, free, or WIDTH:HEIGHT.")
            }
            return width / height
        }

        private static func codec(_ name: String) throws -> MediaFormats.VideoCodec {
            guard let codec = MediaFormats.VideoCodec(name: name) else {
                throw LuttyError.message("Unsupported export codec \(name).")
            }
            return codec
        }
    }
}
