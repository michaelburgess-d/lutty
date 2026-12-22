import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One recorded Capture/Stream take belonging to a project, referenced from `record.json`.
public struct ProjectTakeRef: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var packageRelativeDirectory: String?
    public var absoluteDirectory: String
    public var createdAt: Date
    public var durationSeconds: Double?

    public init(
        id: String,
        name: String,
        packageRelativeDirectory: String? = nil,
        absoluteDirectory: String,
        createdAt: Date = Date(),
        durationSeconds: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.packageRelativeDirectory = packageRelativeDirectory
        self.absoluteDirectory = absoluteDirectory
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
    }
}

/// Persisted `record.json` sidecar: capture layout, slot attachments, takes and stream preferences for
/// `.composite` and `.stream` projects. Kept beside (never inside) the Record engine's own state so a
/// project type change preserves it untouched. Unknown fields round-trip losslessly.
public struct ProjectRecordState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var layoutID: String
    public var customLayoutJSON: String?
    public var attachments: [String: ProjectMediaRef]
    public var takes: [ProjectTakeRef]
    public var externalTakesDirectory: ProjectFolderRef?
    public var streamDisplayPreset: String?
    public var streamRecordToo: Bool
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        schemaVersion: Int = ProjectRecordState.currentSchemaVersion,
        layoutID: String = "default",
        customLayoutJSON: String? = nil,
        attachments: [String: ProjectMediaRef] = [:],
        takes: [ProjectTakeRef] = [],
        externalTakesDirectory: ProjectFolderRef? = nil,
        streamDisplayPreset: String? = nil,
        streamRecordToo: Bool = false,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.layoutID = layoutID
        self.customLayoutJSON = customLayoutJSON
        self.attachments = attachments
        self.takes = takes
        self.externalTakesDirectory = externalTakesDirectory
        self.streamDisplayPreset = streamDisplayPreset
        self.streamRecordToo = streamRecordToo
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case layoutID
        case customLayoutJSON
        case attachments
        case takes
        case externalTakesDirectory
        case streamDisplayPreset
        case streamRecordToo
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        layoutID = try container.decodeIfPresent(String.self, forKey: .layoutID) ?? "default"
        customLayoutJSON = try container.decodeIfPresent(String.self, forKey: .customLayoutJSON)
        attachments = try container.decodeIfPresent([String: ProjectMediaRef].self, forKey: .attachments) ?? [:]
        takes = try container.decodeIfPresent([ProjectTakeRef].self, forKey: .takes) ?? []
        externalTakesDirectory = try container.decodeIfPresent(ProjectFolderRef.self, forKey: .externalTakesDirectory)
        streamDisplayPreset = try container.decodeIfPresent(String.self, forKey: .streamDisplayPreset)
        streamRecordToo = try container.decodeIfPresent(Bool.self, forKey: .streamRecordToo) ?? false
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(layoutID, forKey: .layoutID)
        try container.encodeIfPresent(customLayoutJSON, forKey: .customLayoutJSON)
        try container.encode(attachments, forKey: .attachments)
        try container.encode(takes, forKey: .takes)
        try container.encodeIfPresent(externalTakesDirectory, forKey: .externalTakesDirectory)
        try container.encodeIfPresent(streamDisplayPreset, forKey: .streamDisplayPreset)
        try container.encode(streamRecordToo, forKey: .streamRecordToo)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Persisted `batch.json` sidecar: the Batch tab's selection and Apply choices for this project.
/// Export choices deliberately live in `ProjectExportConfiguration.mediaEdit` instead (Plan 103), so
/// Batch and Export can never disagree. Unknown fields round-trip losslessly.
public struct ProjectBatchState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var selectedMediaIDs: [UUID]
    public var applyKind: String
    public var selectedRecipeID: UUID?
    public var selectedWorkflowID: UUID?
    public var autoFocusDepth: Bool
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        schemaVersion: Int = ProjectBatchState.currentSchemaVersion,
        selectedMediaIDs: [UUID] = [],
        applyKind: String = "enhance",
        selectedRecipeID: UUID? = nil,
        selectedWorkflowID: UUID? = nil,
        autoFocusDepth: Bool = false,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.selectedMediaIDs = selectedMediaIDs
        self.applyKind = applyKind
        self.selectedRecipeID = selectedRecipeID
        self.selectedWorkflowID = selectedWorkflowID
        self.autoFocusDepth = autoFocusDepth
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case selectedMediaIDs
        case applyKind
        case selectedRecipeID
        case selectedWorkflowID
        case autoFocusDepth
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        selectedMediaIDs = try container.decodeIfPresent([UUID].self, forKey: .selectedMediaIDs) ?? []
        applyKind = try container.decodeIfPresent(String.self, forKey: .applyKind) ?? "enhance"
        selectedRecipeID = try container.decodeIfPresent(UUID.self, forKey: .selectedRecipeID)
        selectedWorkflowID = try container.decodeIfPresent(UUID.self, forKey: .selectedWorkflowID)
        autoFocusDepth = try container.decodeIfPresent(Bool.self, forKey: .autoFocusDepth) ?? false
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(selectedMediaIDs, forKey: .selectedMediaIDs)
        try container.encode(applyKind, forKey: .applyKind)
        try container.encodeIfPresent(selectedRecipeID, forKey: .selectedRecipeID)
        try container.encodeIfPresent(selectedWorkflowID, forKey: .selectedWorkflowID)
        try container.encode(autoFocusDepth, forKey: .autoFocusDepth)
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}

/// Persisted `unify.json` sidecar for `.reel` projects: a thin lossless wrapper over the Unify thread's
/// `UnifyCommit`. This file never interprets or mutates the commit beyond Codable round-tripping.
public struct ProjectUnifyState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var commit: UnifyCommit
    /// Nobody has picked the Reel's shape and it hasn't taken its first media's yet, so that media still sets it.
    public var canvasFollowsMedia: Bool
    public var unknownFields: [String: LibraryJSONValue]

    public init(
        schemaVersion: Int = ProjectUnifyState.currentSchemaVersion,
        commit: UnifyCommit = UnifyCommit(files: [], options: UnifyOptions()),
        canvasFollowsMedia: Bool = false,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.commit = commit
        self.canvasFollowsMedia = canvasFollowsMedia
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case commit
        case canvasFollowsMedia
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        commit = try container.decodeIfPresent(UnifyCommit.self, forKey: .commit)
            ?? UnifyCommit(files: [], options: UnifyOptions())
        canvasFollowsMedia = try container.decodeIfPresent(Bool.self, forKey: .canvasFollowsMedia) ?? false
        unknownFields = try projectDecodeUnknownFields(from: decoder, knownKeys: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(commit, forKey: .commit)
        if canvasFollowsMedia { try container.encode(true, forKey: .canvasFollowsMedia) }
        try projectEncodeUnknownFields(unknownFields, to: encoder, knownKeys: Self.knownKeys)
    }
}
