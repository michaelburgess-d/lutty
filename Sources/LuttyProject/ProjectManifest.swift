import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Dynamic coding key shared by the lossless `unknownFields` Codable conformances in the Project module,
/// mirroring the `LibrarySnapshot` pattern in `LibraryModels.swift`.
struct ProjectAnyCodingKey: CodingKey {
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

/// Decodes every key outside `knownKeys` into a lossless JSON value map so newer additive fields survive
/// a decode/encode round-trip through an older build untouched.
func projectDecodeUnknownFields(from decoder: Decoder, knownKeys: Set<String>) throws -> [String: LibraryJSONValue] {
    let dynamic = try decoder.container(keyedBy: ProjectAnyCodingKey.self)
    var extra: [String: LibraryJSONValue] = [:]
    for key in dynamic.allKeys where !knownKeys.contains(key.stringValue) {
        extra[key.stringValue] = try dynamic.decode(LibraryJSONValue.self, forKey: key)
    }
    return extra
}

/// Re-encodes preserved unknown fields alongside the known keys, in sorted key order for stable files.
func projectEncodeUnknownFields(_ fields: [String: LibraryJSONValue], to encoder: Encoder, knownKeys: Set<String>) throws {
    guard !fields.isEmpty else { return }
    var dynamic = encoder.container(keyedBy: ProjectAnyCodingKey.self)
    for key in fields.keys.sorted() where !knownKeys.contains(key) {
        if let value = fields[key] {
            try dynamic.encode(value, forKey: ProjectAnyCodingKey(key))
        }
    }
}

/// Where a project's original media lives. `referenced` keeps originals in place (Lutty's read-only
/// camera-card guarantee); `managed` copies them inside the `.luttyproj` package.
public enum MediaStorageMode: String, Codable, CaseIterable, Hashable, Sendable {
    case referenced
    case managed
}

/// Capability identifiers recorded in a manifest so older builds refuse unsupported projects read-only
/// instead of silently dropping data.
public enum ProjectCapability: Sendable {
    public static let v1 = "project.v1"
    public static let supported: Set<String> = [v1]
}

/// A durable reference to a folder outside (or beside) the project package: absolute path first, then a
/// path relative to the package's parent folder, then a security-scoped bookmark.
public struct ProjectFolderRef: Codable, Equatable, Hashable, Sendable {
    public var absolutePath: String
    public var siblingRelativePath: String?
    public var bookmarkData: Data?
    public var includeSubfolders: Bool

    public init(
        absolutePath: String,
        siblingRelativePath: String? = nil,
        bookmarkData: Data? = nil,
        includeSubfolders: Bool = false
    ) {
        self.absolutePath = absolutePath
        self.siblingRelativePath = siblingRelativePath
        self.bookmarkData = bookmarkData
        self.includeSubfolders = includeSubfolders
    }
}

/// One media file belonging to a project. Resolution tries the package-relative path (managed media),
/// then the sibling-relative path (media kept beside the package, so moving both together just works),
/// then the absolute path and bookmark, verifying the result against `fingerprint` when present.
public struct ProjectMediaRef: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var packageRelativePath: String?
    public var siblingRelativePath: String?
    public var absolutePath: String
    public var bookmarkData: Data?
    public var fingerprint: UnifyFileFingerprint?
    public var addedAt: Date
    public var roleHint: String?
    /// True when the person added this file themselves, so opening another folder leaves it in the project. Nil for a
    /// file that came with a folder.
    public var addedIndividually: Bool?

    public init(
        id: UUID = UUID(),
        packageRelativePath: String? = nil,
        siblingRelativePath: String? = nil,
        absolutePath: String,
        bookmarkData: Data? = nil,
        fingerprint: UnifyFileFingerprint? = nil,
        addedAt: Date = Date(),
        roleHint: String? = nil,
        addedIndividually: Bool? = nil
    ) {
        self.id = id
        self.packageRelativePath = packageRelativePath
        self.siblingRelativePath = siblingRelativePath
        self.absolutePath = absolutePath
        self.bookmarkData = bookmarkData
        self.fingerprint = fingerprint
        self.addedAt = addedAt
        self.roleHint = roleHint
        self.addedIndividually = addedIndividually
    }
}

/// Per-project view restoration state: where the user left off. Additive fields from newer builds are
/// preserved losslessly in `unknownFields`.
public struct ProjectViewState: Codable, Equatable, Sendable {
    public var lastPage: String?
    public var selectedMediaID: UUID?
    public var mediaSort: String?
    public var mediaGroup: String?
    public var mediaKind: String?
    public var mediaSearch: String?
    public var composeSection: String?
    public var recordSection: String?
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        lastPage: String? = nil,
        selectedMediaID: UUID? = nil,
        mediaSort: String? = nil,
        mediaGroup: String? = nil,
        mediaKind: String? = nil,
        mediaSearch: String? = nil,
        composeSection: String? = nil,
        recordSection: String? = nil,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.lastPage = lastPage
        self.selectedMediaID = selectedMediaID
        self.mediaSort = mediaSort
        self.mediaGroup = mediaGroup
        self.mediaKind = mediaKind
        self.mediaSearch = mediaSearch
        self.composeSection = composeSection
        self.recordSection = recordSection
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case lastPage
        case selectedMediaID
        case mediaSort
        case mediaGroup
        case mediaKind
        case mediaSearch
        case composeSection
        case recordSection
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastPage = try container.decodeIfPresent(String.self, forKey: .lastPage)
        selectedMediaID = try container.decodeIfPresent(UUID.self, forKey: .selectedMediaID)
        mediaSort = try container.decodeIfPresent(String.self, forKey: .mediaSort)
        mediaGroup = try container.decodeIfPresent(String.self, forKey: .mediaGroup)
        mediaKind = try container.decodeIfPresent(String.self, forKey: .mediaKind)
        mediaSearch = try container.decodeIfPresent(String.self, forKey: .mediaSearch)
        composeSection = try container.decodeIfPresent(String.self, forKey: .composeSection)
        recordSection = try container.decodeIfPresent(String.self, forKey: .recordSection)
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(lastPage, forKey: .lastPage)
        try container.encodeIfPresent(selectedMediaID, forKey: .selectedMediaID)
        try container.encodeIfPresent(mediaSort, forKey: .mediaSort)
        try container.encodeIfPresent(mediaGroup, forKey: .mediaGroup)
        try container.encodeIfPresent(mediaKind, forKey: .mediaKind)
        try container.encodeIfPresent(mediaSearch, forKey: .mediaSearch)
        try container.encodeIfPresent(composeSection, forKey: .composeSection)
        try container.encodeIfPresent(recordSection, forKey: .recordSection)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Canonical `project.json` manifest inside every `.luttyproj` package (Plan 101 §4.2). Unknown additive
/// top-level keys from newer builds round-trip losslessly through `unknownFields`.
public struct ProjectManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var kind: ProjectKind
    public var createdAt: Date
    public var modifiedAt: Date
    public var mediaStorageMode: MediaStorageMode
    public var linkedFolder: ProjectFolderRef?
    public var mediaItems: [ProjectMediaRef]
    /// Files the person removed. Reading the linked folder leaves them out. Their edits stay saved, for when they are
    /// added again. A file listed in `mediaItems` is never listed here once saved.
    public var removedMedia: [RemovedProjectMedia]
    public var includesExamples: Bool
    public var tabOverrides: ProjectTabOverrides
    public var viewState: ProjectViewState
    public var requiredCapabilities: Set<String>
    /// Where the package was when its files were last written. Paths inside the package are stored in full, so when
    /// it is opened somewhere else they are updated from here.
    public var packagePath: String?
    /// Files that were relinked and are listed here already, while the edits, Reel and Composite may still name the old
    /// ones. Opening the project finishes it. See `ProjectRelink`.
    public var pendingMoves: ProjectPathRemap?
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        schemaVersion: Int = ProjectManifest.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        kind: ProjectKind,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        mediaStorageMode: MediaStorageMode = .referenced,
        linkedFolder: ProjectFolderRef? = nil,
        mediaItems: [ProjectMediaRef] = [],
        removedMedia: [RemovedProjectMedia] = [],
        includesExamples: Bool = false,
        tabOverrides: ProjectTabOverrides = .init(),
        viewState: ProjectViewState = .init(),
        requiredCapabilities: Set<String> = [ProjectCapability.v1],
        packagePath: String? = nil,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.kind = kind
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.mediaStorageMode = mediaStorageMode
        self.linkedFolder = linkedFolder
        self.mediaItems = mediaItems
        self.removedMedia = removedMedia
        self.includesExamples = includesExamples
        self.tabOverrides = tabOverrides
        self.viewState = viewState
        self.requiredCapabilities = requiredCapabilities
        self.packagePath = packagePath
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case id
        case name
        case kind
        case createdAt
        case modifiedAt
        case mediaStorageMode
        case linkedFolder
        case mediaItems
        case removedMedia
        case includesExamples
        case tabOverrides
        case viewState
        case requiredCapabilities
        case packagePath
        case pendingMoves
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decode(ProjectKind.self, forKey: .kind)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? createdAt
        mediaStorageMode = try container.decodeIfPresent(MediaStorageMode.self, forKey: .mediaStorageMode) ?? .referenced
        linkedFolder = try container.decodeIfPresent(ProjectFolderRef.self, forKey: .linkedFolder)
        mediaItems = try container.decodeIfPresent([ProjectMediaRef].self, forKey: .mediaItems) ?? []
        removedMedia = try container.decodeIfPresent([RemovedProjectMedia].self, forKey: .removedMedia) ?? []
        includesExamples = try container.decodeIfPresent(Bool.self, forKey: .includesExamples) ?? false
        tabOverrides = try container.decodeIfPresent(ProjectTabOverrides.self, forKey: .tabOverrides) ?? .init()
        viewState = try container.decodeIfPresent(ProjectViewState.self, forKey: .viewState) ?? .init()
        requiredCapabilities = Set(try container.decodeIfPresent([String].self, forKey: .requiredCapabilities) ?? [])
        packagePath = try container.decodeIfPresent(String.self, forKey: .packagePath)
        pendingMoves = try container.decodeIfPresent(ProjectPathRemap.self, forKey: .pendingMoves)
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(modifiedAt, forKey: .modifiedAt)
        try container.encode(mediaStorageMode, forKey: .mediaStorageMode)
        try container.encodeIfPresent(linkedFolder, forKey: .linkedFolder)
        try container.encode(mediaItems, forKey: .mediaItems)
        if !removedMedia.isEmpty { try container.encode(removedMedia, forKey: .removedMedia) }
        try container.encode(includesExamples, forKey: .includesExamples)
        try container.encode(tabOverrides, forKey: .tabOverrides)
        try container.encode(viewState, forKey: .viewState)
        try container.encode(requiredCapabilities.sorted(), forKey: .requiredCapabilities)
        try container.encodeIfPresent(packagePath, forKey: .packagePath)
        try container.encodeIfPresent(pendingMoves, forKey: .pendingMoves)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }

    /// Tab visibility for this project, from its kind and saved overrides.
    public var tabPolicy: ProjectTabPolicy {
        ProjectTabPolicy(kind: kind, overrides: tabOverrides)
    }

    /// Returns a normalised copy (name trimmed, files that are back taken off `removedMedia`) after checking the schema
    /// version, name, required capabilities and package-relative media paths. Throws `ProjectError`; callers must not mutate a
    /// package whose manifest fails validation.
    public func validated(supportedCapabilities: Set<String> = ProjectCapability.supported) throws -> ProjectManifest {
        guard schemaVersion >= 1, schemaVersion <= Self.currentSchemaVersion else {
            throw ProjectError.unsupportedSchemaVersion(
                found: schemaVersion, maxSupported: Self.currentSchemaVersion)
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProjectError.invalidPackage("The project name is empty.")
        }
        let unsupported = requiredCapabilities.subtracting(supportedCapabilities).sorted()
        guard unsupported.isEmpty else {
            throw ProjectError.unsupportedCapabilities(unsupported)
        }
        for item in mediaItems {
            guard let relativePath = item.packageRelativePath else { continue }
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
            guard !relativePath.hasPrefix("/"), !relativePath.hasPrefix("~"),
                  !components.contains("..") else {
                throw ProjectError.invalidPackage(
                    "A media file has an unsafe path inside the package (\"\(relativePath)\").")
            }
        }
        var copy = self
        copy.name = trimmedName
        copy.removedMedia = RemovedProjectMedia.list(removedMedia, without: mediaItems.map(\.absolutePath))
        return copy
    }
}
