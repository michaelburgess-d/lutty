import Foundation

/// Compact print sizes surfaced in Photo Output Settings (`UX-099`), mapping 1:1 to existing `print-*` preset IDs.
public enum ExportPrintSize: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case size4x6 = "print-4x6"
    case size5x7 = "print-5x7"
    case size8x10 = "print-8x10"
    case sizeA4 = "print-a4"

    public var id: Self { self }

    public var presetID: String { rawValue }

    public var title: String {
        switch self {
        case .size4x6: "4×6"
        case .size5x7: "5×7"
        case .size8x10: "8×10"
        case .sizeA4: "A4"
        }
    }

    public init?(presetID: String) {
        self.init(rawValue: presetID)
    }
}

/// High-level delivery kind used to organise export presets between Photo and Video workflows.
public enum ExportMediaKind: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case photo
    case video

    public var id: Self { self }

    public var title: String {
        switch self {
        case .photo: "Photo"
        case .video: "Video"
        }
    }

    public var systemImage: String {
        switch self {
        case .photo: "photo"
        case .video: "film"
        }
    }
}

/// Functional grouping for built-in export presets.
public enum ExportPresetCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case general
    case social
    case web
    case print
    case master
    case custom
    case utility

    public var id: Self { self }

    public var title: String {
        switch self {
        case .general: "General"
        case .social: "Social"
        case .web: "Web"
        case .print: "Print"
        case .master: "Master"
        case .custom: "Custom"
        case .utility: "Utility"
        }
    }

    /// Section heading shown in Photo and Video preset grids.
    public func sectionTitle(for kind: ExportMediaKind) -> String {
        switch (kind, self) {
        case (_, .general): "General"
        case (.photo, .social), (.video, .social): "Social & Messaging"
        case (.photo, .web): "Web & Portfolio"
        case (.video, .web): "YouTube & Web"
        case (_, .print): "Print (300 DPI)"
        case (.photo, .master): "Masters & HDR"
        case (.video, .master): "Masters & Stills"
        case (_, .custom): "Custom & Saved"
        case (_, .utility): "Utility"
        }
    }

    /// Ordered UI sections for a given media kind.
    public static func uiCategories(for kind: ExportMediaKind) -> [ExportPresetCategory] {
        switch kind {
        case .photo: [.general, .social, .web, .print, .master, .custom]
        case .video: [.general, .social, .web, .master, .custom]
        }
    }
}

/// Target sizing metadata for an export preset.
public struct ExportPresetDimensions: Codable, Equatable, Hashable, Sendable {
    public let width: Int?
    public let height: Int?
    public let longEdge: Int?
    public let autoOrient: Bool
    public let label: String

    public init(
        width: Int? = nil,
        height: Int? = nil,
        longEdge: Int? = nil,
        autoOrient: Bool = false,
        label: String
    ) {
        self.width = width
        self.height = height
        self.longEdge = longEdge
        self.autoOrient = autoOrient
        self.label = label
    }
}

/// Single-source-of-truth metadata record for a built-in export preset.
public struct ExportPresetDefinition: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let tileTitle: String
    public let summary: String
    public let detail: String
    public let category: ExportPresetCategory
    public let supportedKinds: [ExportMediaKind]
    public let uiSection: ExportMediaKind
    public let stillExtensions: [String]
    public let videoExtensions: [String]
    public let container: String
    public let dpi: Int?
    public let dimensions: ExportPresetDimensions
    public let aspect: String
    public let fps: [Int]?
    public let audioKbps: Int?
    /// Whether the preset writes the place a file was taken unless told otherwise. No built-in preset does:
    /// location is left out until a person asks for it.
    public let defaultIncludeLocation: Bool
    public let autoOrientFixedSize: Bool
    public let isLegacyAlias: Bool

    public init(
        id: String,
        title: String,
        tileTitle: String,
        summary: String,
        detail: String,
        category: ExportPresetCategory,
        supportedKinds: [ExportMediaKind],
        uiSection: ExportMediaKind,
        stillExtensions: [String],
        videoExtensions: [String],
        container: String,
        dpi: Int? = nil,
        dimensions: ExportPresetDimensions,
        aspect: String,
        fps: [Int]? = nil,
        audioKbps: Int? = nil,
        defaultIncludeLocation: Bool = false,
        autoOrientFixedSize: Bool = false,
        isLegacyAlias: Bool = false
    ) {
        self.id = id
        self.title = title
        self.tileTitle = tileTitle
        self.summary = summary
        self.detail = detail
        self.category = category
        self.supportedKinds = supportedKinds
        self.uiSection = uiSection
        self.stillExtensions = stillExtensions
        self.videoExtensions = videoExtensions
        self.container = container
        self.dpi = dpi
        self.dimensions = dimensions
        self.aspect = aspect
        self.fps = fps
        self.audioKbps = audioKbps
        self.defaultIncludeLocation = defaultIncludeLocation
        self.autoOrientFixedSize = autoOrientFixedSize
        self.isLegacyAlias = isLegacyAlias
    }

    public var supportsPhoto: Bool { supportedKinds.contains(.photo) }
    public var supportsVideo: Bool { supportedKinds.contains(.video) }
    public var isDualMedia: Bool { supportsPhoto && supportsVideo }
    public var isSocialPreset: Bool { category == .social }
    public var isPrintPreset: Bool { category == .print }

    /// Numeric target aspect ratio (`width / height`) when the preset fixes both dimensions.
    public var targetAspectRatio: Double? {
        guard let w = dimensions.width, let h = dimensions.height, w > 0, h > 0 else { return nil }
        return Double(w) / Double(h)
    }

    /// Deciding-attribute 2-line tile subtitle distinguishing neighbouring presets without hovering (`UX-099`).
    /// Full pixel dimensions remain in `summary` for tooltips.
    public func tileSubtitle(for kind: ExportMediaKind) -> String {
        switch id {
        case ExportPresetCatalog.originalID:
            return kind == .photo ? "Full size · JPEG" : "Full size · MP4"
        case "instagram-feed":
            return kind == .photo ? "4:5 · JPEG" : "4:5 · 30 fps · MP4"
        case "instagram-portrait":
            return "3:4 · portrait grid"
        case "instagram-square":
            return "1:1 · classic square"
        case "instagram-reel":
            return "9:16 · up to 60 fps · HDR option"
        case "instagram-story":
            return "9:16 · 30 fps · photo or video"
        case "vertical-hd":
            return "9:16 · high bitrate"
        case "whatsapp":
            return kind == .photo ? "1600 px · JPEG" : "720p · ≤16 MB"
        case "whatsapp-480p":
            return "480p · longer clips · ≤16 MB"
        case "social-wide":
            return "2048 px · JPEG"
        case "web-2048":
            return "2048 px · 72 DPI"
        case "web-email":
            return "≤500 KB"
        case "portfolio-4k":
            return "3840 px · Display P3"
        case "png-alpha":
            return "PNG · Alpha"
        case "print-4x6", "print-5x7", "print-8x10", "print-a4":
            return "300 DPI · auto orientation"
        case "high-def-image":
            return "16-bit TIFF + JPEG"
        case "archival-tiff":
            return "16-bit TIFF · P3"
        case "hdr-heif":
            return "10-bit HDR HEIF"
        case "youtube-1080p":
            return "16:9 · 1080p · MP4"
        case "youtube-4k":
            return "16:9 · 4K · up to 60 fps"
        case "high-def-video":
            return "ProRes / HEVC"
        case "poster-frame":
            return "JPEG / PNG still"
        case "custom-photo":
            return "JPEG / HEIF / PNG / TIFF"
        case "custom-video":
            return "MP4 / MOV / MKV"
        case "custom":
            return "Format and size"
        default:
            return summary
        }
    }

    public func supports(isVideo: Bool) -> Bool {
        supportedKinds.contains(isVideo ? .video : .photo)
    }
}

/// Authoritative catalog of all built-in Photo, Video, and utility export presets.
public enum ExportPresetCatalog {
    /// The preset a new project starts with: the picture's own shape and size, with nothing padded or cropped.
    public static let originalID = "original"

    /// Presets that included location by default before location became opt-in. Export sets and workflows saved
    /// then recorded no choice of their own, so reading one still means "include" for these presets.
    public static let includedLocationBeforeOptIn: Set<String> = [
        "high-def-image", "archival-tiff", "hdr-heif", "high-def-video",
    ]

    /// All built-in presets, including legacy alias `"custom"` and utility `"prototype"`.
    public static let all: [ExportPresetDefinition] = [
        // MARK: General
        ExportPresetDefinition(
            id: originalID,
            title: "Original",
            tileTitle: "Original",
            summary: "Same shape and size · JPEG / MP4",
            detail: "Keeps the picture’s own shape and full size: JPEG for photos, MP4 for video.",
            category: .general,
            supportedKinds: [.photo, .video],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: ["mp4"],
            container: "jpg / mp4",
            dimensions: .init(label: "Cropped source"),
            aspect: "original",
            audioKbps: 320
        ),

        // MARK: Photo & Dual-mode Social
        ExportPresetDefinition(
            id: "instagram-feed",
            title: "Instagram Feed (4:5)",
            tileTitle: "Feed 4:5",
            summary: "1080 × 1350 · JPEG / MP4",
            detail: "4:5 vertical feed post in sRGB JPEG (q 0.85) or H.264 MP4 up to 30 fps.",
            category: .social,
            supportedKinds: [.photo, .video],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: ["mp4"],
            container: "jpg / mp4",
            dimensions: .init(width: 1080, height: 1350, label: "1080 × 1350"),
            aspect: "4:5",
            fps: [24, 25, 30],
            audioKbps: 160
        ),
        ExportPresetDefinition(
            id: "instagram-portrait",
            title: "Instagram Feed (3:4)",
            tileTitle: "Feed 3:4",
            summary: "1080 × 1440 · JPEG",
            detail: "Native 3:4 portrait grid photo in 8-bit sRGB JPEG (q 0.85).",
            category: .social,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: [],
            container: "jpg",
            dimensions: .init(width: 1080, height: 1440, label: "1080 × 1440"),
            aspect: "3:4"
        ),
        ExportPresetDefinition(
            id: "instagram-square",
            title: "Instagram Square (1:1)",
            tileTitle: "Square 1:1",
            summary: "1080 × 1080 · JPEG",
            detail: "Classic 1:1 square photo in 8-bit sRGB JPEG (q 0.85).",
            category: .social,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: [],
            container: "jpg",
            dimensions: .init(width: 1080, height: 1080, label: "1080 × 1080"),
            aspect: "1:1"
        ),
        ExportPresetDefinition(
            id: "instagram-story",
            title: "Instagram Story",
            tileTitle: "Story 9:16",
            summary: "1080 × 1920 · JPEG / MP4",
            detail: "9:16 vertical story in sRGB JPEG (q 0.85) or H.264 MP4 up to 30 fps.",
            category: .social,
            supportedKinds: [.photo, .video],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: ["mp4"],
            container: "jpg / mp4",
            dimensions: .init(width: 1080, height: 1920, label: "1080 × 1920"),
            aspect: "9:16",
            fps: [24, 25, 30],
            audioKbps: 160
        ),
        ExportPresetDefinition(
            id: "whatsapp",
            title: "WhatsApp",
            tileTitle: "WhatsApp",
            summary: "1600 px photo · 1280 px video",
            detail: "Compact sRGB JPEG up to 1600 px for photos, or 1280 px H.264 MP4 targeting 16 MB for video.",
            category: .social,
            supportedKinds: [.photo, .video],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: ["mp4"],
            container: "jpg / mp4",
            dimensions: .init(longEdge: 1600, label: "1600 px photo · 1280 px video"),
            aspect: "original",
            fps: [24, 25, 30],
            audioKbps: 96
        ),
        ExportPresetDefinition(
            id: "social-wide",
            title: "X / Threads / Social",
            tileTitle: "X / Threads",
            summary: "2048 px long edge · JPEG",
            detail: "Aspect-preserving sRGB JPEG (q 0.88) capped at 2048 px for fast social sharing.",
            category: .social,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: [],
            container: "jpg",
            dimensions: .init(longEdge: 2048, label: "2048 px long edge"),
            aspect: "original"
        ),

        // MARK: Photo Web & Portfolio
        ExportPresetDefinition(
            id: "web-2048",
            title: "Web Crisp 2048",
            tileTitle: "Web 2048",
            summary: "2048 px · 72 DPI · JPEG",
            detail: "Retina-ready web and gallery sRGB JPEG (q 0.88) capped at 2048 px and tagged 72 DPI.",
            category: .web,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: [],
            container: "jpg",
            dpi: 72,
            dimensions: .init(longEdge: 2048, label: "2048 px long edge"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "web-email",
            title: "Web Light / Email",
            tileTitle: "Web Email",
            summary: "1280 px · ≤ 500 KB · JPEG",
            detail: "Lightweight sRGB JPEG capped at 1280 px and 500 KB (72 DPI) for email and fast web delivery.",
            category: .web,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg"],
            videoExtensions: [],
            container: "jpg",
            dpi: 72,
            dimensions: .init(longEdge: 1280, label: "1280 px · ≤ 500 KB"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "portfolio-4k",
            title: "Portfolio 4K",
            tileTitle: "Portfolio 4K",
            summary: "3840 px · Display P3 · JPEG / HEIF",
            detail: "High-detail 4K showcase photo in Display P3 JPEG (q 0.92) or HEIF.",
            category: .web,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg", "heic"],
            videoExtensions: [],
            container: "jpg / heic",
            dimensions: .init(longEdge: 3840, label: "3840 px long edge"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "png-alpha",
            title: "Transparent PNG",
            tileTitle: "Transparent PNG",
            summary: "Lossless PNG · Alpha preserved",
            detail: "8-bit or 16-bit Display P3 PNG preserving transparency for masks, stickers, and overlays.",
            category: .web,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["png"],
            videoExtensions: [],
            container: "png",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),

        // MARK: Photo Print (300 DPI)
        ExportPresetDefinition(
            id: "print-4x6",
            title: "Print 4×6 in",
            tileTitle: "4×6 in",
            summary: "1800 × 1200 · 300 DPI · JPEG / TIFF",
            detail: "300 DPI 4×6 inch photo print with automatic landscape/portrait orientation.",
            category: .print,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg", "tiff"],
            videoExtensions: [],
            container: "jpg / tiff",
            dpi: 300,
            dimensions: .init(width: 1800, height: 1200, autoOrient: true, label: "1800 × 1200 · 300 DPI"),
            aspect: "3:2",
            autoOrientFixedSize: true
        ),
        ExportPresetDefinition(
            id: "print-5x7",
            title: "Print 5×7 in",
            tileTitle: "5×7 in",
            summary: "2100 × 1500 · 300 DPI · JPEG / TIFF",
            detail: "300 DPI 5×7 inch photo print with automatic landscape/portrait orientation.",
            category: .print,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg", "tiff"],
            videoExtensions: [],
            container: "jpg / tiff",
            dpi: 300,
            dimensions: .init(width: 2100, height: 1500, autoOrient: true, label: "2100 × 1500 · 300 DPI"),
            aspect: "7:5",
            autoOrientFixedSize: true
        ),
        ExportPresetDefinition(
            id: "print-8x10",
            title: "Print 8×10 in",
            tileTitle: "8×10 in",
            summary: "3000 × 2400 · 300 DPI · TIFF / JPEG",
            detail: "300 DPI 8×10 inch lab print master defaulting to 16-bit TIFF with auto orientation.",
            category: .print,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["tiff", "jpg"],
            videoExtensions: [],
            container: "tiff / jpg",
            dpi: 300,
            dimensions: .init(width: 3000, height: 2400, autoOrient: true, label: "3000 × 2400 · 300 DPI"),
            aspect: "5:4",
            autoOrientFixedSize: true
        ),
        ExportPresetDefinition(
            id: "print-a4",
            title: "Print A4",
            tileTitle: "A4",
            summary: "3508 × 2480 · 300 DPI · TIFF / JPEG",
            detail: "300 DPI ISO A4 print master defaulting to 16-bit TIFF with auto orientation.",
            category: .print,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["tiff", "jpg"],
            videoExtensions: [],
            container: "tiff / jpg",
            dpi: 300,
            dimensions: .init(width: 3508, height: 2480, autoOrient: true, label: "3508 × 2480 · 300 DPI"),
            aspect: "A4",
            autoOrientFixedSize: true
        ),

        // MARK: Photo Masters & HDR
        ExportPresetDefinition(
            id: "high-def-image",
            title: "High-def image",
            tileTitle: "Photo Master",
            summary: "16-bit TIFF + JPEG copy",
            detail: "Full-resolution 16-bit Deflate TIFF paired with a q 0.95 JPEG copy.",
            category: .master,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["tiff", "jpg"],
            videoExtensions: [],
            container: "tiff + jpg",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "archival-tiff",
            title: "Archival TIFF 16-bit",
            tileTitle: "Archival TIFF",
            summary: "16-bit LZW TIFF · Display P3",
            detail: "Single archival 16-bit TIFF in Display P3 (or sRGB / Adobe RGB / ProPhoto RGB) with full metadata.",
            category: .master,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["tiff"],
            videoExtensions: [],
            container: "tiff",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "hdr-heif",
            title: "HDR Still (HEIF 10-bit)",
            tileTitle: "HDR HEIF",
            summary: "10-bit HDR HEIF · Display P3",
            detail: "10-bit Display P3 HEIF preserving HDR highlight headroom for Apple Photos and EDR displays.",
            category: .master,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["heic"],
            videoExtensions: [],
            container: "heic",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "custom-photo",
            title: "Custom Photo",
            tileTitle: "Custom Photo",
            summary: "JPEG / HEIF / PNG / TIFF",
            detail: "Configurable still format, sizing, DPI, colour space, bit depth, metadata privacy, and target size.",
            category: .custom,
            supportedKinds: [.photo],
            uiSection: .photo,
            stillExtensions: ["jpg", "heic", "png", "tiff"],
            videoExtensions: [],
            container: "jpg / heic / png / tiff",
            dimensions: .init(label: "User configurable"),
            aspect: "custom"
        ),

        // MARK: Video Presets
        ExportPresetDefinition(
            id: "instagram-reel",
            title: "Instagram Reel",
            tileTitle: "Reel",
            summary: "1080 × 1920 · Up to 60 fps",
            detail: "Vertical 9:16 Reel in H.264 SDR or opt-in 10-bit HLG HEVC with AAC 160 kbps audio.",
            category: .social,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4"],
            container: "mp4",
            dimensions: .init(width: 1080, height: 1920, label: "1080 × 1920"),
            aspect: "9:16",
            fps: [24, 25, 30, 50, 60],
            audioKbps: 160
        ),
        ExportPresetDefinition(
            id: "vertical-hd",
            title: "Shorts / TikTok 9:16",
            tileTitle: "Shorts / TikTok",
            summary: "1080 × 1920 · Up to 60 fps",
            detail: "High-bitrate 9:16 vertical video for YouTube Shorts and TikTok in H.264, HEVC, or 10-bit HLG.",
            category: .social,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4"],
            container: "mp4",
            dimensions: .init(width: 1080, height: 1920, label: "1080 × 1920"),
            aspect: "9:16",
            fps: [24, 25, 30, 50, 60],
            audioKbps: 160
        ),
        ExportPresetDefinition(
            id: "youtube-1080p",
            title: "YouTube 1080p",
            tileTitle: "YouTube 1080p",
            summary: "1920 × 1080 · HEVC 10-bit / H.264",
            detail: "Full HD 16:9 YouTube delivery with AAC 320 kbps audio and optional HLG HDR.",
            category: .web,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4"],
            container: "mp4",
            dimensions: .init(width: 1920, height: 1080, label: "1920 × 1080"),
            aspect: "16:9",
            fps: [24, 25, 30],
            audioKbps: 320
        ),
        ExportPresetDefinition(
            id: "youtube-4k",
            title: "YouTube 4K",
            tileTitle: "YouTube 4K",
            summary: "3840 × 2160 · Up to 60 fps",
            detail: "Ultra HD 16:9 YouTube delivery in 10-bit HEVC or H.264 with AAC 320 kbps audio.",
            category: .web,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4"],
            container: "mp4",
            dimensions: .init(width: 3840, height: 2160, label: "3840 × 2160"),
            aspect: "16:9",
            fps: [24, 25, 30, 50, 60],
            audioKbps: 320
        ),
        ExportPresetDefinition(
            id: "whatsapp-480p",
            title: "WhatsApp 480p",
            tileTitle: "WhatsApp 480p",
            summary: "854 × 480 · Compact MP4",
            detail: "Compact 480p H.264 MP4 targeting 16 MB for longer WhatsApp video clips.",
            category: .social,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4"],
            container: "mp4",
            dimensions: .init(width: 854, height: 480, label: "854 × 480"),
            aspect: "original",
            fps: [24, 25, 30],
            audioKbps: 64
        ),
        ExportPresetDefinition(
            id: "high-def-video",
            title: "High-def video",
            tileTitle: "Video Master",
            summary: "ProRes 422 / HEVC 10-bit MOV",
            detail: "Full-resolution video master in Apple ProRes 422 or 10-bit HEVC with PCM audio.",
            category: .master,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mov"],
            container: "mov",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "poster-frame",
            title: "Poster Frame",
            tileTitle: "Poster Frame",
            summary: "Video still · JPEG / PNG",
            detail: "Exports a single graded poster frame still at the chosen timestamp.",
            category: .master,
            supportedKinds: [.photo, .video],
            uiSection: .video,
            stillExtensions: ["jpg", "png"],
            videoExtensions: ["jpg", "png"],
            container: "jpg / png",
            dimensions: .init(label: "Cropped source"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "custom-video",
            title: "Custom Video",
            tileTitle: "Custom Video",
            summary: "MP4 / MOV / MKV",
            detail: "Configurable video container, codec, dynamic range, resolution, bitrate, and target size.",
            category: .custom,
            supportedKinds: [.video],
            uiSection: .video,
            stillExtensions: [],
            videoExtensions: ["mp4", "mov", "mkv"],
            container: "mp4 / mov / mkv",
            dimensions: .init(label: "User configurable"),
            aspect: "custom"
        ),

        // MARK: Utility & Legacy Alias
        ExportPresetDefinition(
            id: "prototype",
            title: "Prototype",
            tileTitle: "Prototype",
            summary: "Quick 3 s 1080p MP4 / JPEG",
            detail: "Fast preview render capped to 3 seconds at 1080p for video or q 0.9 JPEG for stills.",
            category: .utility,
            supportedKinds: [.photo, .video],
            uiSection: .video,
            stillExtensions: ["jpg"],
            videoExtensions: ["mp4"],
            container: "jpg / mp4",
            dimensions: .init(label: "Up to 1080p · 3 s video"),
            aspect: "original"
        ),
        ExportPresetDefinition(
            id: "custom",
            title: "Custom",
            tileTitle: "Custom",
            summary: "Legacy dual-media custom alias",
            detail: "Backward-compatible custom preset supporting both still and video settings.",
            category: .custom,
            supportedKinds: [.photo, .video],
            uiSection: .photo,
            stillExtensions: ["jpg", "heic", "png", "tiff"],
            videoExtensions: ["mp4", "mov", "mkv"],
            container: "custom",
            dimensions: .init(label: "User configurable"),
            aspect: "custom",
            isLegacyAlias: true
        ),
    ]

    private static let byID: [String: ExportPresetDefinition] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    private static let photoPresetIDs: [String] = [
        originalID,
        "instagram-feed",
        "instagram-portrait",
        "instagram-square",
        "instagram-story",
        "whatsapp",
        "social-wide",
        "web-2048",
        "web-email",
        "portfolio-4k",
        "png-alpha",
        "print-4x6",
        "print-5x7",
        "print-8x10",
        "print-a4",
        "high-def-image",
        "archival-tiff",
        "hdr-heif",
        "custom-photo",
    ]

    private static let videoPresetIDs: [String] = [
        originalID,
        "instagram-reel",
        "instagram-story",
        "instagram-feed",
        "vertical-hd",
        "youtube-1080p",
        "youtube-4k",
        "whatsapp",
        "whatsapp-480p",
        "high-def-video",
        "poster-frame",
        "custom-video",
    ]

    /// Curated UI presets for Photo (19) or Video (12), excluding legacy aliases and utility presets.
    public static func presets(for kind: ExportMediaKind) -> [ExportPresetDefinition] {
        let ids = kind == .photo ? photoPresetIDs : videoPresetIDs
        return ids.compactMap { byID[$0] }
    }

    /// O(1) lookup for any built-in preset definition by ID.
    public static func definition(for id: String) -> ExportPresetDefinition? {
        byID[id]
    }

    /// Maps legacy `"custom"` to `"custom-photo"` or `"custom-video"` according to media type.
    public static func canonicalID(for id: String, isVideo: Bool) -> String {
        if id == "custom" {
            return isVideo ? "custom-video" : "custom-photo"
        }
        return id
    }

    /// Returns true if `presetID` (built-in or saved `user:` preset) supports exporting the given media type.
    public static func supports(presetID: String, isVideo: Bool) -> Bool {
        if presetID.hasPrefix(UserExportPreset.idPrefix) {
            guard let saved = UserExportPresetStore.shared.preset(id: presetID) else {
                return false
            }
            return saved.mediaKind == (isVideo ? .video : .photo)
        }
        guard let definition = byID[presetID] else { return false }
        return definition.supports(isVideo: isVideo)
    }

    /// True for built-in Instagram photo presets with a fixed output frame (Feed 4:5, Portrait 3:4, Square 1:1, Story 9:16).
    public static func defaultsToFillFrameForPhoto(_ presetID: String) -> Bool {
        guard InstagramPreflight.isInstagramPreset(presetID),
              let definition = byID[presetID] else { return false }
        return definition.supportsPhoto && definition.targetAspectRatio != nil
    }
}

/// Automatic framing rule for built-in export presets: fixed-frame Instagram photo presets default to Fill Frame
/// (`"set"`) while automatic framing is active, and revert to Fit (`"keep"`) when leaving them. Choosing a framing,
/// using a saved preset, or opening a project with saved framing turns automatic framing off until Reset or a new project.
public struct ExportFramingState: Equatable, Sendable {
    public var aspect: String
    public var isAutomatic: Bool

    public init(aspect: String = "keep", isAutomatic: Bool = true) {
        self.aspect = aspect
        self.isAutomatic = isAutomatic
    }

    public static func automaticAspect(for presetID: String, isVideo: Bool, isUserPreset: Bool = false) -> String {
        (!isUserPreset && !isVideo && ExportPresetCatalog.defaultsToFillFrameForPhoto(presetID)) ? "set" : "keep"
    }

    public mutating func updateForPreset(_ presetID: String, isVideo: Bool, isUserPreset: Bool = false) {
        guard isAutomatic else { return }
        aspect = Self.automaticAspect(for: presetID, isVideo: isVideo, isUserPreset: isUserPreset)
    }

    public mutating func choose(aspect: String) {
        self.aspect = aspect
        isAutomatic = false
    }

    public mutating func reset(for presetID: String, isVideo: Bool, isUserPreset: Bool = false) {
        isAutomatic = true
        aspect = Self.automaticAspect(for: presetID, isVideo: isVideo, isUserPreset: isUserPreset)
    }
}
