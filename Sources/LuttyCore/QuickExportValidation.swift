import Darwin
import Foundation

/// Shared validation and typed dry-run representation for `QuickExportConfiguration` across App and CLI.
public enum QuickExportDestinationError: Error, LocalizedError, Equatable, Sendable {
    case notFileURL
    case notDirectory(name: String)
    case notWritable(name: String)
    case missing(name: String)
    case unmountedVolume(volumeName: String)
    case invalidParent(name: String)
    case parentNotWritable(name: String)

    public var errorDescription: String? {
        switch self {
        case .notFileURL:
            "The saved export destination must be a local folder."
        case let .notDirectory(name):
            "The saved export destination \(name) is not a folder."
        case let .notWritable(name):
            "The saved export destination \(name) is not writable."
        case let .missing(name):
            "The saved export destination \(name) does not exist."
        case let .unmountedVolume(volumeName):
            "The volume \(volumeName) for the saved export destination is not mounted."
        case let .invalidParent(name):
            "Cannot create the saved export destination because \(name) is not a folder."
        case let .parentNotWritable(name):
            "Cannot create the saved export destination because \(name) is not writable."
        }
    }
}

public enum QuickExportValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidAspect(String)
    case invalidPreset(String)
    case duplicateMemberID(UUID)
    case invalidDestination(QuickExportDestinationError)

    public var errorDescription: String? {
        switch self {
        case let .invalidAspect(aspect):
            "The saved quick export aspect \(aspect) is invalid."
        case let .invalidPreset(preset):
            "The saved quick export preset \(preset) is invalid."
        case .duplicateMemberID:
            "The saved quick export set contains duplicate preset member IDs."
        case let .invalidDestination(error):
            error.errorDescription
        }
    }
}

public struct QuickExportDestinationCheck: Equatable, Sendable {
    public let destination: URL
    public let exists: Bool
    public let willCreate: Bool

    public init(destination: URL, exists: Bool, willCreate: Bool) {
        self.destination = destination
        self.exists = exists
        self.willCreate = willCreate
    }
}

/// Typed JSON primitive for export settings so `export quick --dry-run` emits numbers matching `export plan`
/// while preserving string settings (including six-digit hex colors such as `"000000"`).
public enum QuickExportSettingValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)

    public var jsonObject: Any {
        switch self {
        case let .string(value): value
        case let .int(value): value
        case let .double(value): value
        case let .bool(value): value
        }
    }

    public var stringValue: String {
        switch self {
        case let .string(value): value
        case let .int(value): String(value)
        case let .double(value): String(value)
        case let .bool(value): value ? "true" : "false"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        }
    }
}

/// Typed representation of a `export quick --dry-run` plan payload.
public struct QuickExportDryRunOutput: Codable, Equatable, Sendable {
    public struct Job: Codable, Equatable, Sendable {
        public let file: String
        public let output: String
        public let status: String
        public let preset: String
        public let aspect: String
        public let location: String
        public let settings: [String: QuickExportSettingValue]

        public init(
            file: String,
            output: String,
            status: String = "waiting",
            preset: String,
            aspect: String,
            location: String,
            settings: [String: QuickExportSettingValue]
        ) {
            self.file = file
            self.output = output
            self.status = status
            self.preset = preset
            self.aspect = aspect
            self.location = location
            self.settings = settings
        }
    }

    public let preset: String
    public let aspect: String
    public let location: String
    public let destination: String?
    public let destinationExists: Bool?
    public let willCreateDestination: Bool
    public let settings: [String: QuickExportSettingValue]
    public let stillSettings: [String: QuickExportSettingValue]?
    public let videoSettings: [String: QuickExportSettingValue]?
    public let jobs: [Job]
    public let skipped: [String]

    public init(
        preset: String,
        aspect: String,
        location: String,
        destination: String?,
        destinationExists: Bool?,
        willCreateDestination: Bool,
        settings: [String: QuickExportSettingValue],
        stillSettings: [String: QuickExportSettingValue]? = nil,
        videoSettings: [String: QuickExportSettingValue]? = nil,
        jobs: [Job] = [],
        skipped: [String] = []
    ) {
        self.preset = preset
        self.aspect = aspect
        self.location = location
        self.destination = destination
        self.destinationExists = destinationExists
        self.willCreateDestination = willCreateDestination
        self.settings = settings
        self.stillSettings = stillSettings
        self.videoSettings = videoSettings
        self.jobs = jobs
        self.skipped = skipped
    }
}

public enum QuickExportValidation {
    public static let validAspects: Set<String> = ["keep", "set"]

    private static let integerSettingKeys: Set<String> = [
        "longEdge",
        "bitrate",
        "bitrateKbps",
        "bitDepth",
        "targetBytes",
        "audioKbps",
        "dpi",
    ]

    private static let doubleSettingKeys: Set<String> = [
        "quality",
        "jpegQuality",
        "matteWidth",
        "time",
    ]

    /// Validates an explicit Quick Export destination directory.
    ///
    /// - Parameters:
    ///   - destination: The saved directory URL to validate.
    ///   - allowCreatableParent: When `true` (for example during `--dry-run`), accepts a non-existent directory
    ///     if its nearest existing ancestor is a writable directory and not an unmounted `/Volumes/<name>` mount.
    ///     Existing regular files, broken symlinks, and unwritable existing directories are always rejected.
    ///   - fileManager: File manager used for existence and writability checks.
    public static func validateDestination(
        _ destination: URL,
        allowCreatableParent: Bool = false,
        fileManager: FileManager = .default
    ) throws -> QuickExportDestinationCheck {
        guard destination.isFileURL else {
            throw QuickExportDestinationError.notFileURL
        }
        let normalized = destination.standardizedFileURL
        let path = normalized.path
        let displayName = normalized.lastPathComponent.isEmpty ? path : normalized.lastPathComponent

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw QuickExportDestinationError.notDirectory(name: displayName)
            }
            guard fileManager.isWritableFile(atPath: path) else {
                throw QuickExportDestinationError.notWritable(name: displayName)
            }
            return QuickExportDestinationCheck(destination: normalized, exists: true, willCreate: false)
        }

        // A dangling symlink fails `fileExists`, but `createDirectory` cannot replace it with a folder.
        if isSymlinkEntry(atPath: path) {
            throw QuickExportDestinationError.notDirectory(name: displayName)
        }

        if let unmounted = unmountedVolumeName(for: normalized, fileManager: fileManager) {
            throw QuickExportDestinationError.unmountedVolume(volumeName: unmounted)
        }

        guard allowCreatableParent else {
            throw QuickExportDestinationError.missing(name: displayName)
        }

        var ancestor = normalized.deletingLastPathComponent()
        while true {
            let ancestorPath = ancestor.path
            let ancestorName = ancestor.lastPathComponent.isEmpty ? ancestorPath : ancestor.lastPathComponent
            var ancestorIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: ancestorPath, isDirectory: &ancestorIsDir) {
                guard ancestorIsDir.boolValue else {
                    throw QuickExportDestinationError.invalidParent(name: ancestorName)
                }
                guard fileManager.isWritableFile(atPath: ancestorPath) else {
                    throw QuickExportDestinationError.parentNotWritable(name: ancestorName)
                }
                return QuickExportDestinationCheck(destination: normalized, exists: false, willCreate: true)
            }
            if isSymlinkEntry(atPath: ancestorPath) {
                throw QuickExportDestinationError.invalidParent(name: ancestorName)
            }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path {
                throw QuickExportDestinationError.parentNotWritable(name: ancestorName)
            }
            ancestor = next
        }
    }

    /// Validates shared fields (`aspect`, `exportSetMembers`, and optional `destination`) of a `QuickExportConfiguration`.
    public static func validate(
        _ configuration: QuickExportConfiguration,
        allowCreatableParent: Bool = false,
        fileManager: FileManager = .default
    ) throws -> QuickExportDestinationCheck? {
        guard validAspects.contains(configuration.aspect) else {
            throw QuickExportValidationError.invalidAspect(configuration.aspect)
        }
        if let members = configuration.exportSetMembers {
            var seenIDs: Set<UUID> = []
            for member in members {
                guard ExportSet.validPresetIDs.contains(member.preset) || UserExportPreset.isValidID(member.preset) else {
                    throw QuickExportValidationError.invalidPreset(member.preset)
                }
                guard validAspects.contains(member.aspect) else {
                    throw QuickExportValidationError.invalidAspect(member.aspect)
                }
                guard seenIDs.insert(member.id).inserted else {
                    throw QuickExportValidationError.duplicateMemberID(member.id)
                }
            }
        }
        guard let destination = configuration.destination else {
            return nil
        }
        do {
            return try validateDestination(
                destination,
                allowCreatableParent: allowCreatableParent,
                fileManager: fileManager
            )
        } catch let error as QuickExportDestinationError {
            throw QuickExportValidationError.invalidDestination(error)
        }
    }

    /// Converts string-serialized export settings back into typed JSON primitives for known numeric keys.
    public static func typedSettings(from settings: [String: String]) -> [String: QuickExportSettingValue] {
        var typed: [String: QuickExportSettingValue] = [:]
        typed.reserveCapacity(settings.count)
        for (key, raw) in settings {
            if integerSettingKeys.contains(key), let value = Int64(raw) {
                typed[key] = .int(value)
            } else if doubleSettingKeys.contains(key), let value = Double(raw), value.isFinite {
                typed[key] = .double(value)
            } else {
                typed[key] = .string(raw)
            }
        }
        return typed
    }

    /// Convenience bridge returning `[String: Any]` for `JSONSerialization`-based CLI responses.
    public static func jsonSettings(from settings: [String: String]) -> [String: Any] {
        typedSettings(from: settings).mapValues(\.jsonObject)
    }

    /// Builds a typed `QuickExportDryRunOutput` from a configuration, optional destination check, and planned jobs.
    public static func dryRunOutput(
        for configuration: QuickExportConfiguration,
        destinationCheck: QuickExportDestinationCheck? = nil,
        jobs: [QuickExportDryRunOutput.Job] = [],
        skipped: [String] = []
    ) -> QuickExportDryRunOutput {
        QuickExportDryRunOutput(
            preset: configuration.preset,
            aspect: configuration.aspect,
            location: configuration.location ? "include" : "omit",
            destination: configuration.destination?.standardizedFileURL.path,
            destinationExists: destinationCheck?.exists,
            willCreateDestination: destinationCheck?.willCreate ?? false,
            settings: typedSettings(from: configuration.settings),
            stillSettings: configuration.stillSettings.map(typedSettings(from:)),
            videoSettings: configuration.videoSettings.map(typedSettings(from:)),
            jobs: jobs,
            skipped: skipped
        )
    }

    private static func isSymlinkEntry(atPath path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func unmountedVolumeName(for url: URL, fileManager: FileManager) -> String? {
        let components = url.pathComponents
        guard components.count >= 3, components[0] == "/", components[1] == "Volumes" else {
            return nil
        }
        let volumeName = components[2]
        let mountPath = "/Volumes/\(volumeName)"
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: mountPath, isDirectory: &isDir), isDir.boolValue {
            return nil
        }
        return volumeName
    }
}
