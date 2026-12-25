import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Lossless JSON value AST used to preserve additive unknown keys from newer Lutty versions.
public enum LibraryJSONValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([LibraryJSONValue])
    case object([String: LibraryJSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        // Decode Bool before Int before Double to avoid NSNumber bridging bugs.
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .int(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .double(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([LibraryJSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: LibraryJSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unsupported JSON value in library payload."
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

private struct AnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }

    init(_ stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
}

/// Capability identifiers recorded in v2 libraries so older builds refuse unsupported features without mutating data.
public enum LibraryCapability: Sendable {
    public static let smartMasksV1 = "smartMasks.v1"
    public static let shotMatchV1 = "shotMatch.v1"
    public static let stabilisationV1 = "stabilisation.v1"
    public static let reelCoverV1 = "reelCover.v1"
    public static let depthEffectsV1 = "depthEffects.v1"
    public static let retouchOperationsV1 = "retouchOperations.v1"
    public static let videoFXAndMotionV1 = "videoFXAndMotion.v1"
    public static let editSnapshotsV1 = "editSnapshots.v1"
    public static let virtualCopiesV1 = "virtualCopies.v1"
    public static let voiceReplacementsV1 = "voiceReplacements.v1"
    public static let pictureReplacementsV1 = "pictureReplacements.v1"

    public static let supported: Set<String> = [
        smartMasksV1,
        shotMatchV1,
        stabilisationV1,
        reelCoverV1,
        depthEffectsV1,
        retouchOperationsV1,
        videoFXAndMotionV1,
        editSnapshotsV1,
        virtualCopiesV1,
        voiceReplacementsV1,
        pictureReplacementsV1,
    ]

    /// Lists a library no longer keeps. One that still names them opens, and forgets them at its next save.
    static let retired: Set<String> = ["compositeProjects.v1", "customStyles.v1"]

    public static func required(for edit: LibrarySnapshot.Edit) -> Set<String> {
        var result: Set<String> = []
        if let layers = edit.styleLayers,
           layers.contains(where: { $0.mask == .smart || $0.smartMask != nil }) {
            result.insert(smartMasksV1)
        }
        if edit.shotMatch != nil ||
            edit.shotGrades?.overrides.values.contains(where: { $0.shotMatch != nil }) == true {
            result.insert(shotMatchV1)
        }
        if let stabilisation = edit.stabilisation, !stabilisation.isDefault {
            result.insert(stabilisationV1)
        }
        if edit.reelCover != nil {
            result.insert(reelCoverV1)
        }
        if let depth = edit.picture?.depth, !depth.isIdentity {
            result.insert(depthEffectsV1)
        }
        if let ops = edit.retouchOperations, !ops.isEmpty {
            result.insert(retouchOperationsV1)
        }
        if (edit.clipMotion?.isNeutral == false) || (edit.videoFX?.isEmpty == false) {
            result.insert(videoFXAndMotionV1)
        }
        if let snapshots = edit.snapshots, !snapshots.isEmpty {
            result.insert(editSnapshotsV1)
            for snapshot in snapshots { result.formUnion(required(for: snapshot.edit)) }
        }
        if edit.virtualCopy != nil {
            result.insert(virtualCopiesV1)
        }
        if let audio = edit.audio, audio.hasVoiceReplacements {
            result.insert(voiceReplacementsV1)
        }
        if let replacements = edit.pictureReplacements, !replacements.isEmpty {
            result.insert(pictureReplacementsV1)
        }
        return result
    }
}

/// Canonical filesystem path normalization and SQLite B-Tree prefix range helpers for library keys.
public enum LibraryPathKey: Sendable {
    public static func normalizedFilePath(_ path: String) -> String {
        CanonicalPath.standardized(path)
    }

    public static func normalizedFolderPath(_ path: String) -> String {
        if CanonicalPath.isStandardized(path) { return path }
        var standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        while standardized.count > 1, standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    public static func parentDirectoryPath(forFilePath path: String) -> String {
        let parent = URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent().path
        return normalizedFolderPath(parent)
    }

    /// Returns an exact UTF-8 BINARY half-open range `[dir + "/", dir + "0")` for recursive folder queries,
    /// or `nil` when `folderPath` normalizes to `"/"`.
    public static func recursivePrefixRange(forFolderPath folderPath: String) -> (lowerBound: String, upperBound: String)? {
        let dir = normalizedFolderPath(folderPath)
        guard dir != "/" else { return nil }
        return (lowerBound: dir + "/", upperBound: dir + "0")
    }

    /// Returns `true` when `filePath` is strictly inside `folderPath` (directly or in a descendant directory),
    /// using UTF-8 byte prefixes to match SQLite's `BINARY` collation.
    public static func isDescendant(filePath: String, ofFolderPath folderPath: String) -> Bool {
        let normalizedFile = normalizedFilePath(filePath)
        let normalizedFolder = normalizedFolderPath(folderPath)
        if normalizedFolder == "/" {
            return normalizedFile != "/" && normalizedFile.utf8.starts(with: "/".utf8)
        }
        return normalizedFile.utf8.starts(with: (normalizedFolder + "/").utf8)
    }
}

/// Full persisted library snapshot, wire-compatible with v1 `workspace.snapshot` JSON and lossless for unknown keys.
public struct LibrarySnapshot: Sendable, Equatable {
    /// Persisted folder-level input, Auto, Enhance on Open, and Analyse on Open defaults.
    public struct FolderSettings: Codable, Sendable, Equatable {
        public var input: String?
        public var auto: String?
        /// Enhance on Open for the folder itself. Nil (off) in older snapshots. Never copied into `inheritedDefaults`,
        /// so a file keeps no Enhance setting of its own when it is moved or the folder setting changes.
        public var enhance: Bool?
        /// Analyse on Open for the folder itself. Nil (off) in older snapshots. Never copied into `inheritedDefaults`,
        /// so a file keeps no Analyse setting of its own when it is moved or the folder setting changes.
        public var analyzeOnOpen: Bool?
        /// Unknown additive fields preserved losslessly across decode/encode round-trips.
        public var unknownFields: [String: LibraryJSONValue]

        public init(
            input: String? = nil,
            auto: String? = nil,
            enhance: Bool? = nil,
            analyzeOnOpen: Bool? = nil,
            unknownFields: [String: LibraryJSONValue] = [:]
        ) {
            self.input = input
            self.auto = auto
            self.enhance = enhance
            self.analyzeOnOpen = analyzeOnOpen
            self.unknownFields = unknownFields
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case input
            case auto
            case enhance
            case analyzeOnOpen
        }

        private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            input = try container.decodeIfPresent(String.self, forKey: .input)
            auto = try container.decodeIfPresent(String.self, forKey: .auto)
            enhance = try container.decodeIfPresent(Bool.self, forKey: .enhance)
            analyzeOnOpen = try container.decodeIfPresent(Bool.self, forKey: .analyzeOnOpen)

            let dynamic = try decoder.container(keyedBy: AnyCodingKey.self)
            var extra: [String: LibraryJSONValue] = [:]
            for key in dynamic.allKeys where !Self.knownKeys.contains(key.stringValue) {
                extra[key.stringValue] = try dynamic.decode(LibraryJSONValue.self, forKey: key)
            }
            unknownFields = extra
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(input, forKey: .input)
            try container.encodeIfPresent(auto, forKey: .auto)
            try container.encodeIfPresent(enhance, forKey: .enhance)
            try container.encodeIfPresent(analyzeOnOpen, forKey: .analyzeOnOpen)

            if !unknownFields.isEmpty {
                var dynamic = encoder.container(keyedBy: AnyCodingKey.self)
                for key in unknownFields.keys.sorted() where !Self.knownKeys.contains(key) {
                    if let value = unknownFields[key] {
                        try dynamic.encode(value, forKey: AnyCodingKey(key))
                    }
                }
            }
        }
    }

    /// Persisted per-file edit record.
    public struct Edit: Codable, Sendable, Equatable {
        public var bookmark: Data?
        public var input: String
        public var look: String?
        public var lookLink: UUID?
        public var technical: String?
        public var strength: Double
        public var crop: String
        public var rectangle: CGRect?
        public var customCropRatio: Double?
        public var cropVariants: [String: CGRect]?
        public var geometry: PictureGeometry?
        public var auto: String
        public var autoBias: AutoBias?
        public var shotMatch: ShotMatchLayer?
        public var picture: PictureAdjustments?
        public var retouch: [RetouchSpot]?
        public var retouchOperations: [RetouchOperation]?
        public var styleLayers: [StyleLayerDecision]?
        public var textOverlays: [TextOverlay]?
        public var timeline: TimelineEdits?
        public var shotGrades: ShotGrades?
        public var audio: AudioEdits?
        public var rendering: String?
        public var stabilisation: StabilisationSettings?
        public var clipMotion: ClipMotion?
        public var videoFX: [VideoFXSpan]?
        public var pictureReplacements: [PictureReplacement]?
        public var reelCover: ReelCover?
        /// Named copies of earlier edits. Anything that saves a new edit for a file has to keep these.
        public var snapshots: [EditSnapshot]?
        /// Set when this is a virtual copy’s edit. Anything that saves a new edit for it has to keep this.
        public var virtualCopy: VirtualCopy?
        /// Unknown additive fields preserved losslessly across decode/encode round-trips.
        public var unknownFields: [String: LibraryJSONValue]

        public init(
            bookmark: Data? = nil,
            input: String = InputProfile.display.rawValue,
            look: String? = nil,
            lookLink: UUID? = nil,
            technical: String? = nil,
            strength: Double = 1,
            crop: String = FrameCrop.original.rawValue,
            rectangle: CGRect? = nil,
            customCropRatio: Double? = nil,
            cropVariants: [String: CGRect]? = nil,
            geometry: PictureGeometry? = nil,
            auto: String = AutoMode.folderDefault.rawValue,
            autoBias: AutoBias? = nil,
            shotMatch: ShotMatchLayer? = nil,
            picture: PictureAdjustments? = nil,
            retouch: [RetouchSpot]? = nil,
            retouchOperations: [RetouchOperation]? = nil,
            styleLayers: [StyleLayerDecision]? = nil,
            textOverlays: [TextOverlay]? = nil,
            timeline: TimelineEdits? = nil,
            shotGrades: ShotGrades? = nil,
            audio: AudioEdits? = nil,
            rendering: String? = nil,
            stabilisation: StabilisationSettings? = nil,
            clipMotion: ClipMotion? = nil,
            videoFX: [VideoFXSpan]? = nil,
            pictureReplacements: [PictureReplacement]? = nil,
            reelCover: ReelCover? = nil,
            unknownFields: [String: LibraryJSONValue] = [:]
        ) {
            self.bookmark = bookmark
            self.input = input
            self.look = look
            self.lookLink = lookLink
            self.technical = technical
            self.strength = strength
            self.crop = crop
            self.rectangle = rectangle
            self.customCropRatio = customCropRatio
            self.cropVariants = cropVariants
            self.geometry = geometry
            self.auto = auto
            self.autoBias = autoBias
            self.shotMatch = shotMatch
            self.picture = picture
            self.retouch = retouch
            self.retouchOperations = retouchOperations
            self.styleLayers = styleLayers
            self.textOverlays = textOverlays
            self.timeline = timeline
            self.shotGrades = shotGrades
            self.audio = audio
            self.rendering = rendering
            self.stabilisation = stabilisation
            self.clipMotion = clipMotion
            self.videoFX = videoFX
            self.pictureReplacements = pictureReplacements
            self.reelCover = reelCover
            self.unknownFields = unknownFields
        }

        /// Reconstructs a `Grade` for `file` from this saved edit record.
        public func grade(for file: URL, resolveStyle: (String) -> Cube?) -> Grade {
            var restored = Grade()
            restored.input = (InputProfile(rawValue: input) ?? .display).supported(for: file)
            if GradeEngine.isVideo(file) {
                restored.technicalLook = technical.flatMap(resolveStyle)
            }
            if let technical, let cube = restored.technicalLook, StockLook(rawValue: technical) == nil {
                restored.layerStyles[technical] = cube
            } else if restored.technicalLook == nil {
                restored.unresolvedTechnicalStyle = technical
            }
            restored.rendering = rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
            restored.look = look.flatMap(resolveStyle)
            if let look, let cube = restored.look, StockLook(rawValue: look) == nil {
                restored.layerStyles[look] = cube
            } else if restored.look == nil {
                restored.unresolvedCreativeStyle = look
            }
            restored.lookLink = lookLink
            restored.strength = strength
            if let named = FrameCrop(rawValue: crop == "original" ? FrameCrop.original.rawValue : crop) {
                restored.crop = named
                restored.customCropRatio = FrameCrop.validCustomRatio(customCropRatio)
            } else if let ratio = FrameCrop.parseRatio(crop) {
                restored.crop = .custom
                restored.customCropRatio = FrameCrop.validCustomRatio(customCropRatio ?? ratio)
            } else {
                restored.crop = .original
                restored.customCropRatio = FrameCrop.validCustomRatio(customCropRatio)
            }
            restored.cropRectangle = rectangle
            restored.cropVariants = cropVariants ?? [:]
            restored.geometry = geometry ?? PictureGeometry()
            restored.autoMode = AutoMode(rawValue: auto) ?? .folderDefault
            restored.autoBias = autoBias
            restored.shotMatch = shotMatch
            restored.picture = picture ?? PictureAdjustments()
            restored.retouch = retouch ?? []
            restored.retouchOperations = retouchOperations ?? []
            restored.styleLayers = styleLayers ?? []
            for key in Set(restored.styleLayers.compactMap(\.styleKey))
                where StockLook(rawValue: key) == nil && restored.layerStyles[key] == nil {
                if let cube = resolveStyle(key) { restored.layerStyles[key] = cube }
            }
            restored.textOverlays = textOverlays ?? []
            restored.timeline = timeline ?? TimelineEdits()
            restored.shotGrades = shotGrades ?? ShotGrades()
            restored.audio = audio ?? AudioEdits()
            if GradeEngine.isVideo(file) {
                if let stabilisation { restored.stabilisation = stabilisation.clamped }
                if let clipMotion { restored.clipMotion = clipMotion }
                if let videoFX { restored.videoFX = videoFX }
                if let pictureReplacements { restored.pictureReplacements = pictureReplacements }
            }
            restored.reelCover = reelCover
            return restored
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case bookmark
            case input
            case look
            case lookLink
            case technical
            case strength
            case crop
            case rectangle
            case customCropRatio
            case cropVariants
            case geometry
            case auto
            case autoBias
            case shotMatch
            case picture
            case retouch
            case retouchOperations
            case styleLayers
            case textOverlays
            case timeline
            case shotGrades
            case audio
            case rendering
            case stabilisation
            case clipMotion
            case videoFX
            case pictureReplacements
            case reelCover
            case snapshots
            case virtualCopy
        }

        private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
            input = try container.decode(String.self, forKey: .input)
            look = try container.decodeIfPresent(String.self, forKey: .look)
            lookLink = try container.decodeIfPresent(UUID.self, forKey: .lookLink)
            technical = try container.decodeIfPresent(String.self, forKey: .technical)
            strength = try container.decode(Double.self, forKey: .strength)
            crop = try container.decode(String.self, forKey: .crop)
            rectangle = try container.decodeIfPresent(CGRect.self, forKey: .rectangle)
            customCropRatio = try container.decodeIfPresent(Double.self, forKey: .customCropRatio)
            cropVariants = try container.decodeIfPresent([String: CGRect].self, forKey: .cropVariants)
            geometry = try container.decodeIfPresent(PictureGeometry.self, forKey: .geometry)
            auto = try container.decode(String.self, forKey: .auto)
            autoBias = try container.decodeIfPresent(AutoBias.self, forKey: .autoBias)
            shotMatch = try container.decodeIfPresent(ShotMatchLayer.self, forKey: .shotMatch)
            picture = try container.decodeIfPresent(PictureAdjustments.self, forKey: .picture)
            retouch = try container.decodeIfPresent([RetouchSpot].self, forKey: .retouch)
            retouchOperations = try container.decodeIfPresent([RetouchOperation].self, forKey: .retouchOperations)
            styleLayers = try container.decodeIfPresent([StyleLayerDecision].self, forKey: .styleLayers)
            textOverlays = try container.decodeIfPresent([TextOverlay].self, forKey: .textOverlays)
            timeline = try container.decodeIfPresent(TimelineEdits.self, forKey: .timeline)
            shotGrades = try container.decodeIfPresent(ShotGrades.self, forKey: .shotGrades)
            audio = try container.decodeIfPresent(AudioEdits.self, forKey: .audio)
            rendering = try container.decodeIfPresent(String.self, forKey: .rendering)
            stabilisation = try container.decodeIfPresent(StabilisationSettings.self, forKey: .stabilisation)
            clipMotion = try container.decodeIfPresent(ClipMotion.self, forKey: .clipMotion)
            videoFX = try container.decodeIfPresent([VideoFXSpan].self, forKey: .videoFX)
            pictureReplacements = try container.decodeIfPresent([PictureReplacement].self, forKey: .pictureReplacements)
            reelCover = try container.decodeIfPresent(ReelCover.self, forKey: .reelCover)
            snapshots = try container.decodeIfPresent([EditSnapshot].self, forKey: .snapshots)
            virtualCopy = try container.decodeIfPresent(VirtualCopy.self, forKey: .virtualCopy)

            let dynamic = try decoder.container(keyedBy: AnyCodingKey.self)
            var extra: [String: LibraryJSONValue] = [:]
            for key in dynamic.allKeys where !Self.knownKeys.contains(key.stringValue) {
                extra[key.stringValue] = try dynamic.decode(LibraryJSONValue.self, forKey: key)
            }
            unknownFields = extra
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(bookmark, forKey: .bookmark)
            try container.encode(input, forKey: .input)
            try container.encodeIfPresent(look, forKey: .look)
            try container.encodeIfPresent(lookLink, forKey: .lookLink)
            try container.encodeIfPresent(technical, forKey: .technical)
            try container.encode(strength, forKey: .strength)
            try container.encode(crop, forKey: .crop)
            try container.encodeIfPresent(rectangle, forKey: .rectangle)
            try container.encodeIfPresent(customCropRatio, forKey: .customCropRatio)
            try container.encodeIfPresent(cropVariants, forKey: .cropVariants)
            try container.encodeIfPresent(geometry, forKey: .geometry)
            try container.encode(auto, forKey: .auto)
            try container.encodeIfPresent(autoBias, forKey: .autoBias)
            try container.encodeIfPresent(shotMatch, forKey: .shotMatch)
            try container.encodeIfPresent(picture, forKey: .picture)
            try container.encodeIfPresent(retouch, forKey: .retouch)
            try container.encodeIfPresent(retouchOperations, forKey: .retouchOperations)
            try container.encodeIfPresent(styleLayers, forKey: .styleLayers)
            try container.encodeIfPresent(textOverlays, forKey: .textOverlays)
            try container.encodeIfPresent(timeline, forKey: .timeline)
            try container.encodeIfPresent(shotGrades, forKey: .shotGrades)
            try container.encodeIfPresent(audio, forKey: .audio)
            try container.encodeIfPresent(rendering, forKey: .rendering)
            try container.encodeIfPresent(stabilisation, forKey: .stabilisation)
            if let clipMotion, !clipMotion.isNeutral {
                try container.encode(clipMotion, forKey: .clipMotion)
            }
            if let videoFX, !videoFX.isEmpty {
                try container.encode(videoFX, forKey: .videoFX)
            }
            if let pictureReplacements, !pictureReplacements.isEmpty {
                try container.encode(pictureReplacements, forKey: .pictureReplacements)
            }
            try container.encodeIfPresent(reelCover, forKey: .reelCover)
            try container.encodeIfPresent(snapshots, forKey: .snapshots)
            try container.encodeIfPresent(virtualCopy, forKey: .virtualCopy)

            if !unknownFields.isEmpty {
                var dynamic = encoder.container(keyedBy: AnyCodingKey.self)
                for key in unknownFields.keys.sorted() where !Self.knownKeys.contains(key) {
                    if let value = unknownFields[key] {
                        try dynamic.encode(value, forKey: AnyCodingKey(key))
                    }
                }
            }
        }

        /// Returns a copy with `bookmark` cleared so v2 `media_edits.edit_json` never duplicates bookmark BLOB data.
        public func withoutBookmark() -> Edit {
            var copy = self
            copy.bookmark = nil
            return copy
        }
    }

    /// Persisted per-file moments record paired with an optional security-scoped bookmark.
    public struct MomentRecord: Codable, Sendable, Equatable {
        public let moments: ClipMoments
        public var bookmark: Data?

        public init(moments: ClipMoments, bookmark: Data? = nil) {
            self.moments = moments
            self.bookmark = bookmark
        }
    }

    public var edits: [String: Edit]
    public var momentsByFile: [String: MomentRecord]?
    public var recentFolders: [String]
    public var defaults: [String: FolderSettings]
    public var styles: [String]
    public var page: String?
    public var inheritedDefaults: [String: FolderSettings]?
    public var enhanceByFile: [String: EnhanceRecord]?
    public var placeNames: [String: String]?
    public var marks: [String: MediaMark]?
    public var profileGridOrder: [String: [String]]?
    public var cameraClocks: [String: Double]?
    public var postNotes: [String: PostNotes]?
    /// What the camera wrote in each photo. A photo with an entry is never read again.
    public var cameraFacts: [String: CameraFacts]?

    public init(
        edits: [String: Edit] = [:],
        momentsByFile: [String: MomentRecord]? = nil,
        recentFolders: [String] = [],
        defaults: [String: FolderSettings] = [:],
        styles: [String] = [],
        page: String? = nil,
        inheritedDefaults: [String: FolderSettings]? = nil,
        enhanceByFile: [String: EnhanceRecord]? = nil,
        placeNames: [String: String]? = nil,
        marks: [String: MediaMark]? = nil,
        profileGridOrder: [String: [String]]? = nil,
        cameraClocks: [String: Double]? = nil,
        postNotes: [String: PostNotes]? = nil,
        cameraFacts: [String: CameraFacts]? = nil
    ) {
        self.edits = edits
        self.momentsByFile = momentsByFile
        self.recentFolders = recentFolders
        self.defaults = defaults
        self.styles = styles
        self.page = page
        self.inheritedDefaults = inheritedDefaults
        self.enhanceByFile = enhanceByFile
        self.placeNames = placeNames
        self.marks = marks
        self.profileGridOrder = profileGridOrder
        self.cameraClocks = cameraClocks
        self.postNotes = postNotes
        self.cameraFacts = cameraFacts
    }
}

/// Global non-per-file library metadata loaded at startup without scanning historical media rows.
public struct LibraryGlobalState: Equatable, Sendable {
    public var recentFolders: [String]
    public var defaults: [String: LibrarySnapshot.FolderSettings]
    public var styles: [String]
    public var page: String?
    public var placeNames: [String: String]?
    public var profileGridOrder: [String: [String]]?
    public var cameraClocks: [String: Double]?
    public var requiredCapabilities: Set<String>

    public init(
        recentFolders: [String] = [],
        defaults: [String: LibrarySnapshot.FolderSettings] = [:],
        styles: [String] = [],
        page: String? = nil,
        placeNames: [String: String]? = nil,
        profileGridOrder: [String: [String]]? = nil,
        cameraClocks: [String: Double]? = nil,
        requiredCapabilities: Set<String> = []
    ) {
        self.recentFolders = recentFolders
        self.defaults = defaults
        self.styles = styles
        self.page = page
        self.placeNames = placeNames
        self.profileGridOrder = profileGridOrder
        self.cameraClocks = cameraClocks
        self.requiredCapabilities = requiredCapabilities
    }
}

/// Per-file library state scoped to one folder, subfolder tree, or explicit file set.
public struct LibraryFolderSlice: Equatable, Sendable {
    public var edits: [String: LibrarySnapshot.Edit]
    public var momentsByFile: [String: LibrarySnapshot.MomentRecord]
    public var marks: [String: MediaMark]
    public var enhanceByFile: [String: EnhanceRecord]
    public var inheritedDefaults: [String: LibrarySnapshot.FolderSettings]
    public var postNotes: [String: PostNotes]
    /// What the camera wrote in each photo. A photo with an entry is never read again.
    public var cameraFacts: [String: CameraFacts]

    public init(
        edits: [String: LibrarySnapshot.Edit] = [:],
        momentsByFile: [String: LibrarySnapshot.MomentRecord] = [:],
        marks: [String: MediaMark] = [:],
        enhanceByFile: [String: EnhanceRecord] = [:],
        inheritedDefaults: [String: LibrarySnapshot.FolderSettings] = [:],
        postNotes: [String: PostNotes] = [:],
        cameraFacts: [String: CameraFacts] = [:]
    ) {
        self.edits = edits
        self.momentsByFile = momentsByFile
        self.marks = marks
        self.enhanceByFile = enhanceByFile
        self.inheritedDefaults = inheritedDefaults
        self.postNotes = postNotes
        self.cameraFacts = cameraFacts
    }

    public mutating func merge(_ other: LibraryFolderSlice) {
        for (path, edit) in other.edits { edits[path] = edit }
        for (path, moments) in other.momentsByFile { momentsByFile[path] = moments }
        for (path, mark) in other.marks { marks[path] = mark }
        for (path, enhance) in other.enhanceByFile { enhanceByFile[path] = enhance }
        for (path, defaults) in other.inheritedDefaults { inheritedDefaults[path] = defaults }
        for (path, notes) in other.postNotes { postNotes[path] = notes }
        for (path, facts) in other.cameraFacts { cameraFacts[path] = facts }
    }

    public mutating func removeVirtualCopies() {
        edits = edits.filter { !VirtualCopyKey.isCopy($0.key) }
        momentsByFile = momentsByFile.filter { !VirtualCopyKey.isCopy($0.key) }
        marks = marks.filter { !VirtualCopyKey.isCopy($0.key) }
        enhanceByFile = enhanceByFile.filter { !VirtualCopyKey.isCopy($0.key) }
        inheritedDefaults = inheritedDefaults.filter { !VirtualCopyKey.isCopy($0.key) }
        postNotes = postNotes.filter { !VirtualCopyKey.isCopy($0.key) }
        cameraFacts = cameraFacts.filter { !VirtualCopyKey.isCopy($0.key) }
    }

    public func merged(with other: LibraryFolderSlice) -> LibraryFolderSlice {
        var copy = self
        copy.merge(other)
        return copy
    }

    public func applying(_ batch: LibraryMutationBatch, matching filter: ((String) -> Bool)? = nil) -> LibraryFolderSlice {
        func accepts(_ path: String) -> Bool {
            filter?(path) ?? true
        }

        var result = self

        for path in batch.deleteEdits where accepts(path) {
            result.edits.removeValue(forKey: path)
        }
        for (path, edit) in batch.upsertEdits where accepts(path) {
            result.edits[path] = edit
        }
        for (path, bookmark) in batch.updateEditBookmarks where accepts(path) {
            if var existing = result.edits[path] {
                existing.bookmark = bookmark
                result.edits[path] = existing
            }
        }

        for path in batch.deleteMoments where accepts(path) {
            result.momentsByFile.removeValue(forKey: path)
        }
        for (path, record) in batch.upsertMoments where accepts(path) {
            result.momentsByFile[path] = record
        }
        for (path, bookmark) in batch.updateMomentsBookmarks where accepts(path) {
            if var existing = result.momentsByFile[path] {
                existing.bookmark = bookmark
                result.momentsByFile[path] = existing
            }
        }

        for path in batch.deleteMarks where accepts(path) {
            result.marks.removeValue(forKey: path)
        }
        for (path, mark) in batch.upsertMarks where accepts(path) {
            if mark == .unmarked {
                result.marks.removeValue(forKey: path)
            } else {
                result.marks[path] = mark
            }
        }

        for path in batch.deleteEnhance where accepts(path) {
            result.enhanceByFile.removeValue(forKey: path)
        }
        for (path, record) in batch.upsertEnhance where accepts(path) {
            if record.isEmpty {
                result.enhanceByFile.removeValue(forKey: path)
            } else {
                result.enhanceByFile[path] = record
            }
        }

        for path in batch.deleteInheritedDefaults where accepts(path) {
            result.inheritedDefaults.removeValue(forKey: path)
        }
        for (path, settings) in batch.upsertInheritedDefaults where accepts(path) {
            result.inheritedDefaults[path] = settings
        }

        for path in batch.deletePostNotes where accepts(path) {
            result.postNotes.removeValue(forKey: path)
        }
        for (path, notes) in batch.upsertPostNotes where accepts(path) {
            if notes.caption.isEmpty && notes.altText.isEmpty {
                result.postNotes.removeValue(forKey: path)
            } else {
                result.postNotes[path] = notes
            }
        }

        for path in batch.deleteCameraFacts where accepts(path) {
            result.cameraFacts.removeValue(forKey: path)
        }
        for (path, facts) in batch.upsertCameraFacts where accepts(path) {
            result.cameraFacts[path] = facts
        }

        return result
    }
}

/// Primary-key presence check across all per-file tables for a single file path.
public struct LibraryFileRecordPresence: Equatable, Sendable {
    public var hasEdit: Bool
    public var hasMoments: Bool
    public var hasMark: Bool
    public var hasEnhance: Bool
    public var inheritedDefaults: LibrarySnapshot.FolderSettings?
    public var hasPostNotes: Bool
    public var hasVirtualCopies: Bool

    public init(
        hasEdit: Bool = false,
        hasMoments: Bool = false,
        hasMark: Bool = false,
        hasEnhance: Bool = false,
        inheritedDefaults: LibrarySnapshot.FolderSettings? = nil,
        hasPostNotes: Bool = false,
        hasVirtualCopies: Bool = false
    ) {
        self.hasEdit = hasEdit
        self.hasMoments = hasMoments
        self.hasMark = hasMark
        self.hasEnhance = hasEnhance
        self.inheritedDefaults = inheritedDefaults
        self.hasPostNotes = hasPostNotes
        self.hasVirtualCopies = hasVirtualCopies
    }

    public var hasAnyDecision: Bool {
        hasEdit || hasMoments || hasMark || hasEnhance || hasPostNotes || hasVirtualCopies ||
            (inheritedDefaults != nil && inheritedDefaults != LibrarySnapshot.FolderSettings())
    }
}

/// Combined per-file persisted record used for missing-media and sample reconciliation.
public struct LibraryTrackedFile: Equatable, Sendable {
    public var filePath: String
    public var edit: LibrarySnapshot.Edit?
    public var moments: LibrarySnapshot.MomentRecord?
    public var mark: MediaMark?
    public var enhance: EnhanceRecord?
    public var postNotes: PostNotes?

    public init(
        filePath: String,
        edit: LibrarySnapshot.Edit? = nil,
        moments: LibrarySnapshot.MomentRecord? = nil,
        mark: MediaMark? = nil,
        enhance: EnhanceRecord? = nil,
        postNotes: PostNotes? = nil
    ) {
        self.filePath = filePath
        self.edit = edit
        self.moments = moments
        self.mark = mark
        self.enhance = enhance
        self.postNotes = postNotes
    }

    public var bookmark: Data? { edit?.bookmark ?? moments?.bookmark }
}

/// Dirty-row mutation batch committed atomically in a single `BEGIN IMMEDIATE` SQLite transaction.
public struct LibraryMutationBatch: Equatable, Sendable {
    public var upsertEdits: [String: LibrarySnapshot.Edit]
    public var deleteEdits: Set<String>
    public var updateEditBookmarks: [String: Data?]

    public var upsertMoments: [String: LibrarySnapshot.MomentRecord]
    public var deleteMoments: Set<String>
    public var updateMomentsBookmarks: [String: Data?]

    public var upsertMarks: [String: MediaMark]
    public var deleteMarks: Set<String>

    public var upsertEnhance: [String: EnhanceRecord]
    public var deleteEnhance: Set<String>

    public var upsertInheritedDefaults: [String: LibrarySnapshot.FolderSettings]
    public var deleteInheritedDefaults: Set<String>

    public var upsertPostNotes: [String: PostNotes]
    public var deletePostNotes: Set<String>
    public var upsertCameraFacts: [String: CameraFacts]
    public var deleteCameraFacts: Set<String>

    public var upsertFolderDefaults: [String: LibrarySnapshot.FolderSettings]
    public var deleteFolderDefaults: Set<String>

    public var replacePlaceNames: [String: String]??
    public var recentFolders: [String]?
    public var styles: [String]?
    public var page: String??
    public var profileGridOrder: [String: [String]]??
    public var cameraClocks: [String: Double]??
    public var extraRequiredCapabilities: Set<String>

    public init(
        upsertEdits: [String: LibrarySnapshot.Edit] = [:],
        deleteEdits: Set<String> = [],
        updateEditBookmarks: [String: Data?] = [:],
        upsertMoments: [String: LibrarySnapshot.MomentRecord] = [:],
        deleteMoments: Set<String> = [],
        updateMomentsBookmarks: [String: Data?] = [:],
        upsertMarks: [String: MediaMark] = [:],
        deleteMarks: Set<String> = [],
        upsertEnhance: [String: EnhanceRecord] = [:],
        deleteEnhance: Set<String> = [],
        upsertInheritedDefaults: [String: LibrarySnapshot.FolderSettings] = [:],
        deleteInheritedDefaults: Set<String> = [],
        upsertPostNotes: [String: PostNotes] = [:],
        deletePostNotes: Set<String> = [],
        upsertCameraFacts: [String: CameraFacts] = [:],
        deleteCameraFacts: Set<String> = [],
        upsertFolderDefaults: [String: LibrarySnapshot.FolderSettings] = [:],
        deleteFolderDefaults: Set<String> = [],
        replacePlaceNames: [String: String]?? = nil,
        recentFolders: [String]? = nil,
        styles: [String]? = nil,
        page: String?? = nil,
        profileGridOrder: [String: [String]]?? = nil,
        cameraClocks: [String: Double]?? = nil,
        extraRequiredCapabilities: Set<String> = []
    ) {
        self.upsertEdits = upsertEdits
        self.deleteEdits = deleteEdits
        self.updateEditBookmarks = updateEditBookmarks
        self.upsertMoments = upsertMoments
        self.deleteMoments = deleteMoments
        self.updateMomentsBookmarks = updateMomentsBookmarks
        self.upsertMarks = upsertMarks
        self.deleteMarks = deleteMarks
        self.upsertEnhance = upsertEnhance
        self.deleteEnhance = deleteEnhance
        self.upsertInheritedDefaults = upsertInheritedDefaults
        self.deleteInheritedDefaults = deleteInheritedDefaults
        self.upsertPostNotes = upsertPostNotes
        self.deletePostNotes = deletePostNotes
        self.upsertCameraFacts = upsertCameraFacts
        self.deleteCameraFacts = deleteCameraFacts
        self.upsertFolderDefaults = upsertFolderDefaults
        self.deleteFolderDefaults = deleteFolderDefaults
        self.replacePlaceNames = replacePlaceNames
        self.recentFolders = recentFolders
        self.styles = styles
        self.page = page
        self.profileGridOrder = profileGridOrder
        self.cameraClocks = cameraClocks
        self.extraRequiredCapabilities = extraRequiredCapabilities
    }

    public var isEmpty: Bool {
        upsertEdits.isEmpty &&
            deleteEdits.isEmpty &&
            updateEditBookmarks.isEmpty &&
            upsertMoments.isEmpty &&
            deleteMoments.isEmpty &&
            updateMomentsBookmarks.isEmpty &&
            upsertMarks.isEmpty &&
            deleteMarks.isEmpty &&
            upsertEnhance.isEmpty &&
            deleteEnhance.isEmpty &&
            upsertInheritedDefaults.isEmpty &&
            deleteInheritedDefaults.isEmpty &&
            upsertPostNotes.isEmpty &&
            deletePostNotes.isEmpty &&
            upsertCameraFacts.isEmpty &&
            deleteCameraFacts.isEmpty &&
            upsertFolderDefaults.isEmpty &&
            deleteFolderDefaults.isEmpty &&
            replacePlaceNames == nil &&
            recentFolders == nil &&
            styles == nil &&
            page == nil &&
            profileGridOrder == nil &&
            cameraClocks == nil &&
            extraRequiredCapabilities.isEmpty
    }

    public mutating func setEdit(_ edit: LibrarySnapshot.Edit, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        deleteEdits.remove(key)
        updateEditBookmarks.removeValue(forKey: key)
        upsertEdits[key] = edit
    }

    public mutating func removeEdit(forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        upsertEdits.removeValue(forKey: key)
        updateEditBookmarks.removeValue(forKey: key)
        deleteEdits.insert(key)
    }

    public mutating func setEditBookmark(_ bookmark: Data?, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        if var pending = upsertEdits[key] {
            pending.bookmark = bookmark
            upsertEdits[key] = pending
        } else if !deleteEdits.contains(key) {
            updateEditBookmarks[key] = bookmark
        }
    }

    public mutating func setMoments(_ record: LibrarySnapshot.MomentRecord, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        deleteMoments.remove(key)
        updateMomentsBookmarks.removeValue(forKey: key)
        upsertMoments[key] = record
    }

    public mutating func removeMoments(forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        upsertMoments.removeValue(forKey: key)
        updateMomentsBookmarks.removeValue(forKey: key)
        deleteMoments.insert(key)
    }

    public mutating func setMomentsBookmark(_ bookmark: Data?, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        if var pending = upsertMoments[key] {
            pending.bookmark = bookmark
            upsertMoments[key] = pending
        } else if !deleteMoments.contains(key) {
            updateMomentsBookmarks[key] = bookmark
        }
    }

    public mutating func setMark(_ mark: MediaMark, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        if mark == .unmarked {
            upsertMarks.removeValue(forKey: key)
            deleteMarks.insert(key)
        } else {
            deleteMarks.remove(key)
            upsertMarks[key] = mark
        }
    }

    public mutating func setEnhance(_ record: EnhanceRecord, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        if record.isEmpty {
            upsertEnhance.removeValue(forKey: key)
            deleteEnhance.insert(key)
        } else {
            deleteEnhance.remove(key)
            upsertEnhance[key] = record
        }
    }

    public mutating func setInheritedDefaults(_ settings: LibrarySnapshot.FolderSettings, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        deleteInheritedDefaults.remove(key)
        upsertInheritedDefaults[key] = settings
    }

    public mutating func removeInheritedDefaults(forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        upsertInheritedDefaults.removeValue(forKey: key)
        deleteInheritedDefaults.insert(key)
    }

    public mutating func setPostNotes(_ notes: PostNotes, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        if notes.caption.isEmpty && notes.altText.isEmpty {
            upsertPostNotes.removeValue(forKey: key)
            deletePostNotes.insert(key)
        } else {
            deletePostNotes.remove(key)
            upsertPostNotes[key] = notes
        }
    }

    public mutating func removePostNotes(forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        upsertPostNotes.removeValue(forKey: key)
        deletePostNotes.insert(key)
    }

    public mutating func setCameraFacts(_ facts: CameraFacts, forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        deleteCameraFacts.remove(key)
        upsertCameraFacts[key] = facts
    }

    public mutating func removeCameraFacts(forFilePath path: String) {
        let key = LibraryPathKey.normalizedFilePath(path)
        upsertCameraFacts.removeValue(forKey: key)
        deleteCameraFacts.insert(key)
    }

    public mutating func setFolderDefaults(_ settings: LibrarySnapshot.FolderSettings, forFolderPath path: String) {
        let key = LibraryPathKey.normalizedFolderPath(path)
        deleteFolderDefaults.remove(key)
        upsertFolderDefaults[key] = settings
    }

    public mutating func removeFolderDefaults(forFolderPath path: String) {
        let key = LibraryPathKey.normalizedFolderPath(path)
        upsertFolderDefaults.removeValue(forKey: key)
        deleteFolderDefaults.insert(key)
    }

    public mutating func removeAllRecords(forFilePath path: String) {
        removeEdit(forFilePath: path)
        removeMoments(forFilePath: path)
        setMark(.unmarked, forFilePath: path)
        setEnhance(EnhanceRecord(), forFilePath: path)
        removeInheritedDefaults(forFilePath: path)
        removePostNotes(forFilePath: path)
        removeCameraFacts(forFilePath: path)
    }

    public mutating func merge(_ newer: LibraryMutationBatch) {
        for path in newer.deleteEdits {
            removeEdit(forFilePath: path)
        }
        for (path, edit) in newer.upsertEdits {
            setEdit(edit, forFilePath: path)
        }
        for (path, bookmark) in newer.updateEditBookmarks {
            setEditBookmark(bookmark, forFilePath: path)
        }

        for path in newer.deleteMoments {
            removeMoments(forFilePath: path)
        }
        for (path, record) in newer.upsertMoments {
            setMoments(record, forFilePath: path)
        }
        for (path, bookmark) in newer.updateMomentsBookmarks {
            setMomentsBookmark(bookmark, forFilePath: path)
        }

        for path in newer.deleteMarks {
            setMark(.unmarked, forFilePath: path)
        }
        for (path, mark) in newer.upsertMarks {
            setMark(mark, forFilePath: path)
        }

        for path in newer.deleteEnhance {
            setEnhance(EnhanceRecord(), forFilePath: path)
        }
        for (path, record) in newer.upsertEnhance {
            setEnhance(record, forFilePath: path)
        }

        for path in newer.deleteInheritedDefaults {
            removeInheritedDefaults(forFilePath: path)
        }
        for (path, settings) in newer.upsertInheritedDefaults {
            setInheritedDefaults(settings, forFilePath: path)
        }

        for path in newer.deletePostNotes {
            removePostNotes(forFilePath: path)
        }
        for (path, notes) in newer.upsertPostNotes {
            setPostNotes(notes, forFilePath: path)
        }

        for path in newer.deleteCameraFacts {
            removeCameraFacts(forFilePath: path)
        }
        for (path, facts) in newer.upsertCameraFacts {
            setCameraFacts(facts, forFilePath: path)
        }

        for path in newer.deleteFolderDefaults {
            removeFolderDefaults(forFolderPath: path)
        }
        for (path, settings) in newer.upsertFolderDefaults {
            setFolderDefaults(settings, forFolderPath: path)
        }

        if let value = newer.replacePlaceNames {
            replacePlaceNames = value
        }
        if let value = newer.recentFolders {
            recentFolders = value
        }
        if let value = newer.styles {
            styles = value
        }
        if let value = newer.page {
            page = value
        }
        if let value = newer.profileGridOrder {
            profileGridOrder = value
        }
        if let value = newer.cameraClocks {
            cameraClocks = value
        }
        extraRequiredCapabilities.formUnion(newer.extraRequiredCapabilities)
    }
}

/// Errors thrown by `LibraryStore`; user-facing descriptions never include raw filesystem paths.
public enum LibraryStoreError: LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case unsupportedVersion(Int32)
    case unsupportedCapabilities([String])
    case corruptLibrary(String)
    case sqlite(code: Int32, operation: String)
    case payloadTooLarge

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason):
            "The Lutty library is unavailable (\(reason))."
        case .unsupportedVersion(let version):
            "The Lutty library (schema version \(version)) requires a newer version of Lutty."
        case .unsupportedCapabilities(let capabilities):
            "The Lutty library requires features not supported by this version of Lutty (\(capabilities.joined(separator: ", ")))."
        case .corruptLibrary(let reason):
            "The Lutty library could not be read safely (\(reason)). The original file was left untouched."
        case .sqlite(let code, let operation):
            "The Lutty library encountered a database error during \(operation) (SQLite error \(code))."
        case .payloadTooLarge:
            "A Lutty library record exceeds the maximum supported size."
        }
    }
}
