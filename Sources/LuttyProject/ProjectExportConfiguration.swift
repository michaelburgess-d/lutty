import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Where a project's exports are written by default (Plan 103 §2.1). Persisted in `export.json` so the
/// choice is made once per project, not re-asked on every export.
public enum ProjectExportDestination: Codable, Equatable, Hashable, Sendable {
    /// `Exports/<Project Name>/` beside a saved `.luttyproj` package (or the scratch fallbacks).
    case projectExportsFolder
    /// An `export/` folder beside each source file (single-file `.mediaEdit` exports).
    case besideSource
    /// A user-chosen folder, held as a durable folder reference.
    case customFolder(ProjectFolderRef)
}

/// Delivery format for a Photo & Video project export.
public enum MediaEditExportMode: String, Codable, CaseIterable, Hashable, Sendable {
    case presets
    case carousel
    case exportSet
}

/// Which files a Photo & Video project export covers.
public enum MediaEditExportScope: String, Codable, CaseIterable, Hashable, Sendable {
    case current
    case selected
    case shown
    case picked
}

/// Photo & Video (`.mediaEdit`) export choices: the single source of truth shared by the Export tab and
/// Batch's Export summary card (Plan 103 §3.1). Preset identifiers reference `ExportPresetCatalog`.
/// Unknown fields round-trip losslessly.
public struct MediaEditExportSettings: Codable, Equatable, Sendable {
    public var scope: MediaEditExportScope
    public var mode: MediaEditExportMode
    public var photoPresetID: String
    public var videoPresetID: String
    public var activePresetID: String
    public var selectedExportSetID: UUID?
    public var aspect: String
    public var fillMode: String
    public var includeMetadata: Bool
    public var stripGPS: Bool
    public var dpi: Int?
    public var carouselFrame: String
    public var carouselUseGridOrder: Bool
    public var carouselSplitEnabled: Bool
    public var writeCaptionSidecar: Bool
    public var exportReelCover: Bool
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        scope: MediaEditExportScope = .current,
        mode: MediaEditExportMode = .presets,
        photoPresetID: String = ExportPresetCatalog.originalID,
        videoPresetID: String = ExportPresetCatalog.originalID,
        activePresetID: String = ExportPresetCatalog.originalID,
        selectedExportSetID: UUID? = nil,
        aspect: String = "Original",
        fillMode: String = "Fit (pad)",
        includeMetadata: Bool = true,
        stripGPS: Bool = true,
        dpi: Int? = nil,
        carouselFrame: String = "Feed 4:5",
        carouselUseGridOrder: Bool = true,
        carouselSplitEnabled: Bool = false,
        writeCaptionSidecar: Bool = false,
        exportReelCover: Bool = false,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.scope = scope
        self.mode = mode
        self.photoPresetID = photoPresetID
        self.videoPresetID = videoPresetID
        self.activePresetID = activePresetID
        self.selectedExportSetID = selectedExportSetID
        self.aspect = aspect
        self.fillMode = fillMode
        self.includeMetadata = includeMetadata
        self.stripGPS = stripGPS
        self.dpi = dpi
        self.carouselFrame = carouselFrame
        self.carouselUseGridOrder = carouselUseGridOrder
        self.carouselSplitEnabled = carouselSplitEnabled
        self.writeCaptionSidecar = writeCaptionSidecar
        self.exportReelCover = exportReelCover
        self.unknownFields = unknownFields
    }

    /// What a value missing from a saved project means. Projects saved before new ones started with the
    /// original size and no location keep the defaults they were saved under, so these must never change.
    static let savedProjectDefaults = MediaEditExportSettings(
        photoPresetID: "instagram-feed",
        videoPresetID: "instagram-reel",
        activePresetID: "instagram-feed",
        stripGPS: false
    )

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case scope
        case mode
        case photoPresetID
        case videoPresetID
        case activePresetID
        case selectedExportSetID
        case aspect
        case fillMode
        case includeMetadata
        case stripGPS
        case dpi
        case carouselFrame
        case carouselUseGridOrder
        case carouselSplitEnabled
        case writeCaptionSidecar
        case exportReelCover
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.savedProjectDefaults
        scope = try container.decodeIfPresent(MediaEditExportScope.self, forKey: .scope) ?? defaults.scope
        mode = try container.decodeIfPresent(MediaEditExportMode.self, forKey: .mode) ?? defaults.mode
        photoPresetID = try container.decodeIfPresent(String.self, forKey: .photoPresetID) ?? defaults.photoPresetID
        videoPresetID = try container.decodeIfPresent(String.self, forKey: .videoPresetID) ?? defaults.videoPresetID
        activePresetID = try container.decodeIfPresent(String.self, forKey: .activePresetID) ?? defaults.activePresetID
        selectedExportSetID = try container.decodeIfPresent(UUID.self, forKey: .selectedExportSetID)
        aspect = try container.decodeIfPresent(String.self, forKey: .aspect) ?? defaults.aspect
        fillMode = try container.decodeIfPresent(String.self, forKey: .fillMode) ?? defaults.fillMode
        includeMetadata = try container.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? defaults.includeMetadata
        stripGPS = try container.decodeIfPresent(Bool.self, forKey: .stripGPS) ?? defaults.stripGPS
        dpi = try container.decodeIfPresent(Int.self, forKey: .dpi)
        carouselFrame = try container.decodeIfPresent(String.self, forKey: .carouselFrame) ?? defaults.carouselFrame
        carouselUseGridOrder = try container.decodeIfPresent(Bool.self, forKey: .carouselUseGridOrder) ?? defaults.carouselUseGridOrder
        carouselSplitEnabled = try container.decodeIfPresent(Bool.self, forKey: .carouselSplitEnabled) ?? defaults.carouselSplitEnabled
        writeCaptionSidecar = try container.decodeIfPresent(Bool.self, forKey: .writeCaptionSidecar) ?? defaults.writeCaptionSidecar
        exportReelCover = try container.decodeIfPresent(Bool.self, forKey: .exportReelCover) ?? defaults.exportReelCover
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scope, forKey: .scope)
        try container.encode(mode, forKey: .mode)
        try container.encode(photoPresetID, forKey: .photoPresetID)
        try container.encode(videoPresetID, forKey: .videoPresetID)
        try container.encode(activePresetID, forKey: .activePresetID)
        try container.encodeIfPresent(selectedExportSetID, forKey: .selectedExportSetID)
        try container.encode(aspect, forKey: .aspect)
        try container.encode(fillMode, forKey: .fillMode)
        try container.encode(includeMetadata, forKey: .includeMetadata)
        try container.encode(stripGPS, forKey: .stripGPS)
        try container.encodeIfPresent(dpi, forKey: .dpi)
        try container.encode(carouselFrame, forKey: .carouselFrame)
        try container.encode(carouselUseGridOrder, forKey: .carouselUseGridOrder)
        if carouselSplitEnabled {
            try container.encode(carouselSplitEnabled, forKey: .carouselSplitEnabled)
        }
        try container.encode(writeCaptionSidecar, forKey: .writeCaptionSidecar)
        try container.encode(exportReelCover, forKey: .exportReelCover)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Reel (`.reel`) delivery choices that are not part of `UnifyOptions`: filename, save-panel behaviour and
/// post notes for the finished movie. Canvas, codec and dynamic range stay in `UnifyOptions` so the
/// Compose and Export tabs edit one model. Unknown fields round-trip losslessly.
public struct ReelExportSettings: Codable, Equatable, Sendable {
    public var filenameStem: String?
    public var askDestinationEachTime: Bool
    public var includeMetadata: Bool
    public var writeCaptionSidecar: Bool
    public var postCaption: String
    public var postAltText: String
    public var exportReelCover: Bool
    public var coverTimeSeconds: Double?
    public var coverGridOffset: Double {
        didSet {
            coverGridOffset = Self.clampedGridOffset(coverGridOffset)
        }
    }
    public var unknownFields: [String: LibraryJSONValue]

    private static func clampedGridOffset(_ value: Double) -> Double {
        value.isFinite ? min(1, max(-1, value)) : 0
    }

    public init(
        filenameStem: String? = nil,
        askDestinationEachTime: Bool = false,
        includeMetadata: Bool = true,
        writeCaptionSidecar: Bool = false,
        postCaption: String = "",
        postAltText: String = "",
        exportReelCover: Bool = false,
        coverTimeSeconds: Double? = nil,
        coverGridOffset: Double = 0,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.filenameStem = filenameStem
        self.askDestinationEachTime = askDestinationEachTime
        self.includeMetadata = includeMetadata
        self.writeCaptionSidecar = writeCaptionSidecar
        self.postCaption = postCaption
        self.postAltText = postAltText
        self.exportReelCover = exportReelCover
        self.coverTimeSeconds = coverTimeSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.coverGridOffset = Self.clampedGridOffset(coverGridOffset)
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case filenameStem
        case askDestinationEachTime
        case includeMetadata
        case writeCaptionSidecar
        case postCaption
        case postAltText
        case exportReelCover
        case coverTimeSeconds
        case coverGridOffset
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filenameStem = try container.decodeIfPresent(String.self, forKey: .filenameStem)
        askDestinationEachTime = try container.decodeIfPresent(Bool.self, forKey: .askDestinationEachTime) ?? false
        includeMetadata = try container.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? true
        writeCaptionSidecar = try container.decodeIfPresent(Bool.self, forKey: .writeCaptionSidecar) ?? false
        postCaption = try container.decodeIfPresent(String.self, forKey: .postCaption) ?? ""
        postAltText = try container.decodeIfPresent(String.self, forKey: .postAltText) ?? ""
        exportReelCover = try container.decodeIfPresent(Bool.self, forKey: .exportReelCover) ?? false
        let decodedCoverTime = try container.decodeIfPresent(Double.self, forKey: .coverTimeSeconds)
        coverTimeSeconds = decodedCoverTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        coverGridOffset = Self.clampedGridOffset(try container.decodeIfPresent(Double.self, forKey: .coverGridOffset) ?? 0)
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(filenameStem, forKey: .filenameStem)
        try container.encode(askDestinationEachTime, forKey: .askDestinationEachTime)
        try container.encode(includeMetadata, forKey: .includeMetadata)
        try container.encode(writeCaptionSidecar, forKey: .writeCaptionSidecar)
        try container.encode(postCaption, forKey: .postCaption)
        try container.encode(postAltText, forKey: .postAltText)
        if exportReelCover {
            try container.encode(exportReelCover, forKey: .exportReelCover)
        }
        try container.encodeIfPresent(coverTimeSeconds, forKey: .coverTimeSeconds)
        let clampedOffset = Self.clampedGridOffset(coverGridOffset)
        if clampedOffset != 0 {
            try container.encode(clampedOffset, forKey: .coverGridOffset)
        }
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Composite (`.composite`) delivery choices that are not part of the Composite project's own output
/// settings: filename, save-panel behaviour, post description and chapter markers. Unknown fields
/// round-trip losslessly.
public struct CompositeExportSettings: Codable, Equatable, Sendable {
    public var filenameStem: String?
    public var askDestinationEachTime: Bool
    public var includeMetadata: Bool
    public var writeCaptionSidecar: Bool
    public var postDescription: String
    public var includeChapterMarkers: Bool
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        filenameStem: String? = nil,
        askDestinationEachTime: Bool = false,
        includeMetadata: Bool = true,
        writeCaptionSidecar: Bool = false,
        postDescription: String = "",
        includeChapterMarkers: Bool = true,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.filenameStem = filenameStem
        self.askDestinationEachTime = askDestinationEachTime
        self.includeMetadata = includeMetadata
        self.writeCaptionSidecar = writeCaptionSidecar
        self.postDescription = postDescription
        self.includeChapterMarkers = includeChapterMarkers
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case filenameStem
        case askDestinationEachTime
        case includeMetadata
        case writeCaptionSidecar
        case postDescription
        case includeChapterMarkers
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filenameStem = try container.decodeIfPresent(String.self, forKey: .filenameStem)
        askDestinationEachTime = try container.decodeIfPresent(Bool.self, forKey: .askDestinationEachTime) ?? false
        includeMetadata = try container.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? true
        writeCaptionSidecar = try container.decodeIfPresent(Bool.self, forKey: .writeCaptionSidecar) ?? false
        postDescription = try container.decodeIfPresent(String.self, forKey: .postDescription) ?? ""
        includeChapterMarkers = try container.decodeIfPresent(Bool.self, forKey: .includeChapterMarkers) ?? true
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(filenameStem, forKey: .filenameStem)
        try container.encode(askDestinationEachTime, forKey: .askDestinationEachTime)
        try container.encode(includeMetadata, forKey: .includeMetadata)
        try container.encode(writeCaptionSidecar, forKey: .writeCaptionSidecar)
        try container.encode(postDescription, forKey: .postDescription)
        try container.encode(includeChapterMarkers, forKey: .includeChapterMarkers)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Persisted `<Project>.luttyproj/export.json`: every delivery choice for a project in one place, so the
/// Export tab, Batch summary card, Compose headers, Quick Export and the CLI all read the same truth.
/// All three kind sections are always present (a project type change keeps the others untouched).
/// Unknown fields round-trip losslessly.
public struct ProjectExportConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var destination: ProjectExportDestination
    public var mediaEdit: MediaEditExportSettings
    public var reel: ReelExportSettings
    public var composite: CompositeExportSettings
    public var lastExport: QuickExportConfiguration?
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        schemaVersion: Int = ProjectExportConfiguration.currentSchemaVersion,
        destination: ProjectExportDestination = .projectExportsFolder,
        mediaEdit: MediaEditExportSettings = .init(),
        reel: ReelExportSettings = .init(),
        composite: CompositeExportSettings = .init(),
        lastExport: QuickExportConfiguration? = nil,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.destination = destination
        self.mediaEdit = mediaEdit
        self.reel = reel
        self.composite = composite
        self.lastExport = lastExport
        self.unknownFields = unknownFields
    }

    /// Starting configuration for a new project of `kind`: project Exports folder destination, the original
    /// shape and size, and no location. `.stream` keeps the same stored defaults (its Export tab is
    /// hidden, but a later project type change then starts from sane values).
    public static func defaultConfiguration(for kind: ProjectKind) -> ProjectExportConfiguration {
        var configuration = ProjectExportConfiguration()
        switch kind {
        case .mediaEdit:
            configuration.mediaEdit.activePresetID = configuration.mediaEdit.photoPresetID
        case .reel:
            configuration.mediaEdit.activePresetID = configuration.mediaEdit.videoPresetID
        case .composite, .stream:
            break
        }
        return configuration
    }

    /// Configuration of a saved project of `kind` that has no `export.json`: the defaults it was made with.
    static func savedProjectConfiguration(for kind: ProjectKind) -> ProjectExportConfiguration {
        var configuration = ProjectExportConfiguration(mediaEdit: .savedProjectDefaults)
        if kind == .reel {
            configuration.mediaEdit.activePresetID = configuration.mediaEdit.videoPresetID
        }
        return configuration
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case destination
        case mediaEdit
        case reel
        case composite
        case lastExport
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        destination = try container.decodeIfPresent(ProjectExportDestination.self, forKey: .destination) ?? .projectExportsFolder
        mediaEdit = try container.decodeIfPresent(MediaEditExportSettings.self, forKey: .mediaEdit)
            ?? .savedProjectDefaults
        reel = try container.decodeIfPresent(ReelExportSettings.self, forKey: .reel) ?? .init()
        composite = try container.decodeIfPresent(CompositeExportSettings.self, forKey: .composite) ?? .init()
        lastExport = try container.decodeIfPresent(QuickExportConfiguration.self, forKey: .lastExport)
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(destination, forKey: .destination)
        try container.encode(mediaEdit, forKey: .mediaEdit)
        try container.encode(reel, forKey: .reel)
        try container.encode(composite, forKey: .composite)
        try container.encodeIfPresent(lastExport, forKey: .lastExport)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}
