import CoreML
import CryptoKit
import Darwin
import Foundation
import os

package enum ModelStoreError: Error, LocalizedError, Sendable, Equatable {
    case modelNotFound(String)
    case notRemovable(String)
    case checksumMismatch(modelID: String, file: String, expected: String, actual: String)
    case sizeMismatch(modelID: String, file: String, expected: Int64, actual: Int64)
    case verificationFailed(modelID: String, reason: String)
    case offline(String)
    case unsupportedPlatform(modelID: String, reason: String)
    case untrustedHost(String)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case missingModel(String)
    case modelInUse(String)
    case unsafePath(String)
    case compilationFailed(modelID: String, component: String, reason: String)
    case downloadFailed(modelID: String, reason: String)
    case ioFailed(String)

    package var cliErrorCode: String {
        switch self {
        case .modelNotFound: "E_MODEL_NOT_FOUND"
        case .notRemovable: "E_MODEL_NOT_REMOVABLE"
        case .checksumMismatch, .sizeMismatch, .verificationFailed: "E_MODEL_CHECKSUM"
        case .unsafePath: "E_MODEL_UNSAFE_PATH"
        case .offline: "E_MODEL_OFFLINE"
        case .unsupportedPlatform: "E_MODEL_UNSUPPORTED"
        case .untrustedHost: "E_MODEL_UNTRUSTED_HOST"
        case .insufficientDiskSpace: "E_DISK_SPACE"
        case .missingModel: "E_MODEL_MISSING"
        case .modelInUse: "E_MODEL_IN_USE"
        case .compilationFailed, .downloadFailed, .ioFailed: "E_OPERATION"
        }
    }

    package var errorDescription: String? {
        switch self {
        case .modelNotFound(let id):
            "Unknown model ID '\(id)'."
        case .notRemovable(let message):
            message
        case .checksumMismatch(let modelID, let file, let expected, let actual):
            "SHA-256 mismatch for '\(modelID)' (\(file)): expected \(expected), got \(actual)."
        case .sizeMismatch(let modelID, let file, let expected, let actual):
            "Size mismatch for '\(modelID)' (\(file)): expected \(expected) bytes, got \(actual) bytes."
        case .verificationFailed(let modelID, let reason):
            "Verification failed for '\(modelID)': \(reason)"
        case .offline(let message):
            message
        case .unsupportedPlatform(let modelID, let reason):
            "Model '\(modelID)' is unsupported on this Mac: \(reason)"
        case .untrustedHost(let url):
            "Refused untrusted or non-HTTPS download URL: \(url)"
        case .insufficientDiskSpace(let required, let available):
            "Insufficient disk space: require \(required) bytes, only \(available) bytes available."
        case .missingModel(let message):
            message
        case .modelInUse(let id):
            "Model '\(id)' is currently in use and cannot be removed."
        case .unsafePath(let message):
            "Unsafe model file path: \(message)"
        case .compilationFailed(let modelID, let component, let reason):
            "Core ML compilation failed for '\(modelID)' component '\(component)': \(reason)"
        case .downloadFailed(let modelID, let reason):
            modelID.isEmpty ? "Model download failed: \(reason)" : "Download failed for '\(modelID)': \(reason)"
        case .ioFailed(let message):
            message
        }
    }
}

package enum ModelStatus: Sendable, Equatable {
    case notInstalled
    case partial(downloadedBytes: Int64)
    case installed(version: String)
    case bundled(version: String)
    case corrupt(reason: String)

    package var name: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .partial: "partial"
        case .installed: "installed"
        case .bundled: "bundled"
        case .corrupt: "corrupt"
        }
    }

    /// True when an installed or bundled model is on an older version than the manifest's `latestVersion`.
    package func hasUpdateAvailable(latestVersion: String) -> Bool {
        switch self {
        case .installed(let version), .bundled(let version):
            return version != latestVersion
        case .notInstalled, .partial, .corrupt:
            return false
        }
    }
}

package struct ModelInstallProgress: Sendable, Equatable {
    package enum Stage: String, Sendable, Equatable {
        case preflight
        case downloading
        case verifying
        case assembling
        case compiling
        case installing
    }

    package let modelID: String
    package let stage: Stage
    package let bytesDownloaded: Int64
    package let totalBytes: Int64
    package let componentName: String?
    package let fileIndex: Int?
    package let totalFiles: Int?

    package var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesDownloaded) / Double(totalBytes)))
    }
}

package struct ModelInstallResult: Sendable, Equatable {
    package enum Action: String, Sendable, Equatable {
        case installed
        case upgraded
        case alreadyInstalled
    }

    package let modelID: String
    package let version: String
    package let action: Action
    package let downloadedBytes: Int64
    package let installedBytes: Int64
    package let compileMilliseconds: Int
    package let path: URL
}

package struct ModelRemoveResult: Sendable, Equatable {
    package let modelID: String
    package let version: String?
    package let freedBytes: Int64
    package let didRemove: Bool

    package init(modelID: String, version: String?, freedBytes: Int64, didRemove: Bool = true) {
        self.modelID = modelID
        self.version = version
        self.freedBytes = freedBytes
        self.didRemove = didRemove
    }
}

package struct ModelDiskUsage: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package let modelID: String
        package let installedBytes: Int64
        package let partialBytes: Int64
        package let bundledBytes: Int64

        package init(
            modelID: String,
            installedBytes: Int64,
            partialBytes: Int64,
            bundledBytes: Int64 = 0
        ) {
            self.modelID = modelID
            self.installedBytes = installedBytes
            self.partialBytes = partialBytes
            self.bundledBytes = bundledBytes
        }
    }

    package let entries: [Entry]
    package let totalInstalledBytes: Int64
    package let totalPartialBytes: Int64
    package let totalStagingBytes: Int64
    package let totalBundledBytes: Int64

    package init(
        entries: [Entry],
        totalInstalledBytes: Int64,
        totalPartialBytes: Int64,
        totalStagingBytes: Int64 = 0,
        totalBundledBytes: Int64 = 0
    ) {
        self.entries = entries
        self.totalInstalledBytes = totalInstalledBytes
        self.totalPartialBytes = totalPartialBytes
        self.totalStagingBytes = totalStagingBytes
        self.totalBundledBytes = totalBundledBytes
    }
}

package struct ModelVerificationResult: Sendable, Equatable {
    package let modelID: String
    package let version: String
    package let valid: Bool
    package let reason: String?
}

package struct ModelReceipt: Codable, Sendable, Equatable {
    package let schemaVersion: Int
    package let modelID: String
    package let version: String
    package let fileDigests: [String: String]
    package let treeDigest: String
    package let macOSVersion: String
    package let architecture: String
    package let installedAt: String
    package let installedBytes: Int64
    package let licenseSPDX: String
}

package struct ActiveModelPointer: Codable, Sendable, Equatable {
    package let version: String
    package let directory: String?

    package init(version: String, directory: String? = nil) {
        self.version = version
        self.directory = directory
    }

    package var directoryName: String {
        directory ?? version
    }
}

package struct ActiveModelInstallation: Sendable, Equatable {
    package let modelID: String
    package let version: String
    package let directoryName: String
    package let installDirectory: URL
    package let compiledComponents: [String: URL]
    package let assetsDirectory: URL
    package let receipt: ModelReceipt
    package let weightClass: ModelWeightClass
    package let defaultComputeUnits: ModelComputePreference?
    package let componentComputeUnits: [String: ModelComputePreference]
}

package actor ModelStore {
    package static let shared = ModelStore(analysisCache: AnalysisCache.shared)
    package static let diskHeadroomBytes: Int64 = 256 * 1024 * 1024
    package static let stagingRetentionSeconds: TimeInterval = 3600
    private static let hashChunkSize = 1024 * 1024

    package nonisolated let rootDirectory: URL
    package nonisolated let bundledModelsDirectories: [URL]
    private let manifest: [ModelDescriptor]
    private let transport: any ModelDownloadTransport
    private let compiler: @Sendable (URL) async throws -> URL
    private let freeDiskSpace: @Sendable (URL) throws -> Int64
    private let isOffline: @Sendable () -> Bool
    private let currentMacOSVersion: @Sendable () -> OperatingSystemVersion
    private let isAppleSilicon: @Sendable () -> Bool
    private let activeLeaseChecker: @Sendable (String, String?, String?) -> Bool
    private let analysisCache: AnalysisCache?
    #if DEBUG
    private var beforeStageHook: (@Sendable (String, URL) async throws -> Void)?

    internal func setBeforeStageHook(_ hook: (@Sendable (String, URL) async throws -> Void)?) {
        self.beforeStageHook = hook
    }
    #endif

    package static func defaultRootDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["LUTTY_MODELS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return appSupport.appending(path: "Lutty/Models", directoryHint: .isDirectory).standardizedFileURL
    }

    package static func defaultBundledModelsDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        if let rawOverride = environment["LUTTY_BUNDLED_MODELS_DIR"] {
            let trimmed = rawOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let lowered = trimmed.lowercased()
                if lowered == "none" || lowered == "off" {
                    return []
                }
                return [URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL]
            }
        }

        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appending(path: "Models", directoryHint: .isDirectory))
        }

        var execDirs: [URL] = []
        if let execURL = Bundle.main.executableURL {
            execDirs.append(execURL.standardizedFileURL.deletingLastPathComponent())
            execDirs.append(execURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent())
        }
        if let arg0 = ProcessInfo.processInfo.arguments.first, !arg0.isEmpty {
            let argURL = URL(fileURLWithPath: arg0)
            execDirs.append(argURL.standardizedFileURL.deletingLastPathComponent())
            execDirs.append(argURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent())
        }

        var seenExecDirs: Set<String> = []
        for dir in execDirs {
            let key = dir.standardizedFileURL.path
            guard seenExecDirs.insert(key).inserted else { continue }
            let bundleDir = dir.appending(path: "Lutty_Models.bundle", directoryHint: .isDirectory)
            candidates.append(bundleDir.appending(path: "Contents/Resources/Models", directoryHint: .isDirectory))
            candidates.append(bundleDir.appending(path: "Models", directoryHint: .isDirectory))
            candidates.append(bundleDir)
            candidates.append(dir.appending(path: "Models", directoryHint: .isDirectory))
        }

        var seen: Set<String> = []
        var unique: [URL] = []
        for url in candidates {
            let std = url.standardizedFileURL
            if seen.insert(std.path).inserted {
                unique.append(std)
            }
        }
        return unique
    }

    package static func defaultCompileModel(at packageURL: URL) async throws -> URL {
        try Task.checkCancellation()
        let compileTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let compiledURL = try await MLModel.compileModel(at: packageURL)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: compiledURL)
                throw CancellationError()
            }
            return compiledURL
        }
        return try await withTaskCancellationHandler {
            try await compileTask.value
        } onCancel: {
            compileTask.cancel()
        }
    }

    package static func defaultAvailableDiskSpace(at directory: URL) throws -> Int64 {
        if let available = VolumeSpace.availableBytes(for: directory) {
            return available
        }
        throw ModelStoreError.ioFailed("Could not determine available disk space for \(Self.redactedPath(directory)).")
    }

    package static func defaultIsOffline() -> Bool {
        guard let raw = ProcessInfo.processInfo.environment["LUTTY_OFFLINE"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    package static func defaultIsAppleSilicon() -> Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    package static func requiredDiskSpace(for downloadBytes: Int64, alreadyDownloadedBytes: Int64 = 0) -> Int64 {
        // Plan 00 formula: max(2.5 * totalDownloadBytes, totalDownloadBytes + totalInstalledBytes) + 256 MiB
        // minus bytes already present in verified/partial files for this download.
        let scaled = ((downloadBytes * 5) + 1) / 2
        let clampedExisting = min(max(0, downloadBytes), max(0, alreadyDownloadedBytes))
        return max(0, scaled - clampedExisting) + diskHeadroomBytes
    }

    package init(
        rootDirectory: URL? = nil,
        bundledModelsDirectories: [URL]? = nil,
        manifest: [ModelDescriptor] = ModelManifest.models,
        transport: any ModelDownloadTransport = URLSessionModelTransport(),
        compiler: @escaping @Sendable (URL) async throws -> URL = ModelStore.defaultCompileModel,
        freeDiskSpace: @escaping @Sendable (URL) throws -> Int64 = ModelStore.defaultAvailableDiskSpace,
        isOffline: @escaping @Sendable () -> Bool = ModelStore.defaultIsOffline,
        currentMacOSVersion: @escaping @Sendable () -> OperatingSystemVersion = { ProcessInfo.processInfo.operatingSystemVersion },
        isAppleSilicon: @escaping @Sendable () -> Bool = ModelStore.defaultIsAppleSilicon,
        activeLeaseChecker: @escaping @Sendable (String, String?, String?) -> Bool = ModelLeaseRegistry.defaultHasActiveLease,
        analysisCache: AnalysisCache? = nil
    ) {
        self.rootDirectory = (rootDirectory ?? Self.defaultRootDirectory()).standardizedFileURL
        self.bundledModelsDirectories = (bundledModelsDirectories ?? Self.defaultBundledModelsDirectories()).map(\.standardizedFileURL)
        self.manifest = manifest
        self.transport = transport
        self.compiler = compiler
        self.freeDiskSpace = freeDiskSpace
        self.isOffline = isOffline
        self.currentMacOSVersion = currentMacOSVersion
        self.isAppleSilicon = isAppleSilicon
        self.activeLeaseChecker = activeLeaseChecker
        self.analysisCache = analysisCache
    }

    package func availableDiskSpace() async throws -> Int64 {
        let root = rootDirectory
        let checker = freeDiskSpace
        return try await Self.runOffActor {
            try checker(root)
        }
    }

    package func descriptor(for id: String) -> ModelDescriptor? {
        manifest.first { $0.id == id }
    }

    package func platformSupport(for id: String) -> (supported: Bool, reason: String?) {
        guard let model = descriptor(for: id) else {
            return (false, "Unknown model ID '\(id)'.")
        }
        guard case .download(let package) = model.delivery else {
            return (true, nil)
        }
        return checkPlatformSupport(package)
    }

    private enum BundledInspection {
        case absent
        case valid(modelDir: URL, pointer: ActiveModelPointer, installDir: URL, receipt: ModelReceipt)
        case corrupt(modelDir: URL, reason: String)
    }

    private func inspectBundledModel(
        id: String,
        package: ModelDescriptor.DownloadPackage
    ) -> BundledInspection {
        guard (try? Self.validateSinglePathComponent(id, label: "model ID")) != nil else {
            return .absent
        }

        var firstCorrupt: (modelDir: URL, reason: String)?

        for root in bundledModelsDirectories {
            let modelDir = root.appending(path: id, directoryHint: .isDirectory)
            var dirInfo = stat()
            let dirStat = modelDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &dirInfo)
            }
            if dirStat != 0 {
                if errno == ENOENT || errno == ENOTDIR {
                    continue
                }
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Could not inspect bundled model directory: errno \(errno).")
                }
                continue
            }
            guard (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Bundled model directory is not a regular directory.")
                }
                continue
            }

            let activeURL = modelDir.appending(path: "active.json")
            var activeInfo = stat()
            let activeStat = activeURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &activeInfo)
            }
            guard activeStat == 0 else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Bundled model directory exists without active.json.")
                }
                continue
            }

            let pointer: ActiveModelPointer
            let installDir: URL
            do {
                pointer = try readActivePointer(at: activeURL)
                try Self.validateSinglePathComponent(pointer.version, label: "version")
                try Self.validateSinglePathComponent(pointer.directoryName, label: "directory")
                installDir = modelDir.appending(path: pointer.directoryName, directoryHint: .isDirectory)
            } catch {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Corrupt bundled active.json: \(error.localizedDescription)")
                }
                continue
            }

            // Only serve bundled copies matching the manifest's pinned version.
            guard pointer.version == package.version else {
                continue
            }

            var installInfo = stat()
            let installStat = installDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &installInfo)
            }
            guard installStat == 0, (installInfo.st_mode & S_IFMT) == S_IFDIR else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Bundled install directory '\(pointer.directoryName)' is missing or invalid.")
                }
                continue
            }

            let receiptURL = installDir.appending(path: "receipt.json")
            let receipt: ModelReceipt
            do {
                receipt = try readReceipt(at: receiptURL)
            } catch {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Missing or unreadable bundled receipt.json for version \(pointer.version).")
                }
                continue
            }
            guard receipt.modelID == id, receipt.version == pointer.version else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Bundled receipt metadata does not match active version \(pointer.version).")
                }
                continue
            }

            let noticeURL = installDir.appending(path: "NOTICE.txt")
            guard let noticeData = try? Self.readRegularFileNoFollow(noticeURL, maxBytes: 1024 * 1024),
                  let noticeText = String(data: noticeData, encoding: .utf8),
                  !noticeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Missing or unreadable bundled NOTICE.txt for version \(pointer.version).")
                }
                continue
            }

            let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
            var compiledInfo = stat()
            let compiledStat = compiledDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &compiledInfo)
            }
            guard compiledStat == 0, (compiledInfo.st_mode & S_IFMT) == S_IFDIR else {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Missing bundled compiled/ directory for version \(pointer.version).")
                }
                continue
            }

            var missingComponent: String?
            for component in package.components {
                guard (try? Self.validateSinglePathComponent(component.name, label: "component")) != nil else {
                    missingComponent = component.name
                    break
                }
                let componentURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                var compInfo = stat()
                let compStat = componentURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                    guard let path else { errno = EINVAL; return -1 }
                    return lstat(path, &compInfo)
                }
                if compStat != 0 || (compInfo.st_mode & S_IFMT) != S_IFDIR {
                    missingComponent = component.name
                    break
                }
            }
            if let missingComponent {
                if firstCorrupt == nil {
                    firstCorrupt = (modelDir, "Missing bundled compiled component '\(missingComponent).mlmodelc'.")
                }
                continue
            }

            return .valid(modelDir: modelDir, pointer: pointer, installDir: installDir, receipt: receipt)
        }

        if let firstCorrupt {
            return .corrupt(modelDir: firstCorrupt.modelDir, reason: firstCorrupt.reason)
        }
        return .absent
    }

    private func userManagedStatus(for id: String, package: ModelDescriptor.DownloadPackage) -> ModelStatus {
        let modelDir = modelDirectory(id: id)
        let activeURL = activePointerURL(id: id)

        if FileManager.default.fileExists(atPath: activeURL.path) {
            for attempt in 0..<3 {
                do {
                    let pointer = try readActivePointer(id: id)
                    let installDir = try resolvedInstallDirectory(id: id, pointer: pointer)
                    let receiptURL = installDir.appending(path: "receipt.json")
                    let noticeURL = installDir.appending(path: "NOTICE.txt")
                    let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)

                    let failureReason: String?
                    if !FileManager.default.fileExists(atPath: receiptURL.path) {
                        failureReason = "Missing receipt.json for version \(pointer.version)."
                    } else {
                        let receipt = try readReceipt(at: receiptURL)
                        if receipt.modelID != id || receipt.version != pointer.version {
                            failureReason = "Receipt metadata does not match active version \(pointer.version)."
                        } else if !FileManager.default.fileExists(atPath: noticeURL.path) {
                            failureReason = "Missing NOTICE.txt for version \(pointer.version)."
                        } else {
                            var isDir: ObjCBool = false
                            if !FileManager.default.fileExists(atPath: compiledDir.path, isDirectory: &isDir) || !isDir.boolValue {
                                failureReason = "Missing compiled/ directory for version \(pointer.version)."
                            } else if pointer.version == package.version {
                                var missingComponent: String?
                                for component in package.components {
                                    let componentURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                                    var compDir: ObjCBool = false
                                    if !FileManager.default.fileExists(atPath: componentURL.path, isDirectory: &compDir) || !compDir.boolValue {
                                        missingComponent = component.name
                                        break
                                    }
                                }
                                failureReason = missingComponent.map { "Missing compiled component '\($0).mlmodelc'." }
                            } else {
                                let compiledItems = (try? FileManager.default.contentsOfDirectory(atPath: compiledDir.path)) ?? []
                                let hasCompiledModel = compiledItems.contains { name in
                                    guard name.hasSuffix(".mlmodelc") else { return false }
                                    var compDir: ObjCBool = false
                                    let url = compiledDir.appending(path: name, directoryHint: .isDirectory)
                                    return FileManager.default.fileExists(atPath: url.path, isDirectory: &compDir) && compDir.boolValue
                                }
                                failureReason = hasCompiledModel ? nil : "Missing compiled model components for version \(pointer.version)."
                            }
                        }
                    }

                    if let failureReason {
                        if attempt < 2, let refreshed = try? readActivePointer(id: id), refreshed != pointer {
                            continue
                        }
                        return .corrupt(reason: failureReason)
                    }
                    return .installed(version: pointer.version)
                } catch {
                    if attempt < 2, FileManager.default.fileExists(atPath: activeURL.path) {
                        continue
                    }
                    return .corrupt(reason: error.localizedDescription)
                }
            }
        }

        let partial = partialBytes(for: id, version: package.version)
        if partial > 0 {
            return .partial(downloadedBytes: partial)
        }

        if let children = try? FileManager.default.contentsOfDirectory(atPath: modelDir.path),
           !children.filter({ !$0.hasPrefix(".") }).isEmpty {
            return .corrupt(reason: "Model directory exists without active.json.")
        }

        return .notInstalled
    }

    package func status(for id: String) -> ModelStatus {
        guard let model = descriptor(for: id),
              case .download(let package) = model.delivery else {
            return .notInstalled
        }

        switch inspectBundledModel(id: id, package: package) {
        case .valid(_, let pointer, _, _):
            return .bundled(version: pointer.version)
        case .corrupt(_, let bundledReason):
            let userStatus = userManagedStatus(for: id, package: package)
            if case .installed = userStatus {
                return userStatus
            }
            return .corrupt(reason: bundledReason)
        case .absent:
            return userManagedStatus(for: id, package: package)
        }
    }

    package func installedVersion(for id: String) -> String? {
        switch status(for: id) {
        case .bundled(let version), .installed(let version):
            return version
        default:
            return nil
        }
    }

    /// True when `descriptor` is installed on disk with a version older than or different from the manifest's
    /// pinned version (Plan 96 UX-216 / UX-284).
    package func hasUpdateAvailable(for descriptor: ModelDescriptor) -> Bool {
        guard case .download(let package) = descriptor.delivery else {
            return false
        }
        return status(for: descriptor.id).hasUpdateAvailable(latestVersion: package.version)
    }

    package func hasUpdateAvailable(for id: String) -> Bool {
        guard let model = descriptor(for: id) else { return false }
        return hasUpdateAvailable(for: model)
    }

    package func installedBytes(for id: String) async -> Int64 {
        let dir = modelDirectory(id: id)
        return await Self.runOffActor { Self.directoryByteCount(at: dir) }
    }

    package func bundledBytes(for id: String) async -> Int64 {
        guard let model = descriptor(for: id),
              case .download(let package) = model.delivery,
              case .valid(let modelDir, _, _, _) = inspectBundledModel(id: id, package: package) else {
            return 0
        }
        return await Self.runOffActor { Self.directoryByteCount(at: modelDir) }
    }

    package func partialBytes(for id: String) async -> Int64 {
        guard let model = descriptor(for: id), case .download(let package) = model.delivery else {
            return 0
        }
        let downloads = downloadsDirectory
        let version = package.version
        return await Self.runOffActor {
            Self.partialBytes(in: downloads, id: id, version: version)
        }
    }

    package func noticeURL(for id: String) -> URL? {
        guard let model = descriptor(for: id),
              case .download(let package) = model.delivery else {
            return nil
        }
        if case .valid(_, _, let installDir, _) = inspectBundledModel(id: id, package: package) {
            let url = installDir.appending(path: "NOTICE.txt")
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard case .installed = userManagedStatus(for: id, package: package),
              let pointer = try? readActivePointer(id: id),
              let installDir = try? resolvedInstallDirectory(id: id, pointer: pointer) else {
            return nil
        }
        let url = installDir.appending(path: "NOTICE.txt")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    package func compiledModelURL(id: String, component: String) throws -> URL {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.missingModel("Model '\(id)' is not a downloadable Core ML model.")
        }
        try Self.validateSinglePathComponent(component, label: "component")
        guard package.components.contains(where: { $0.name == component }) else {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Unknown component '\(component)' for model '\(id)'.")
        }

        let bundled = inspectBundledModel(id: id, package: package)
        if case .valid(_, _, let installDir, _) = bundled {
            return installDir
                .appending(path: "compiled", directoryHint: .isDirectory)
                .appending(path: "\(component).mlmodelc", directoryHint: .isDirectory)
        }

        guard FileManager.default.fileExists(atPath: activePointerURL(id: id).path) else {
            if case .corrupt(_, let reason) = bundled {
                throw ModelStoreError.verificationFailed(modelID: id, reason: reason)
            }
            throw ModelStoreError.missingModel("Model '\(id)' is not installed. Run: lutty-cli models fetch \(id)")
        }
        for attempt in 0..<3 {
            let pointer = try readActivePointer(id: id)
            let url = try resolvedInstallDirectory(id: id, pointer: pointer)
                .appending(path: "compiled", directoryHint: .isDirectory)
                .appending(path: "\(component).mlmodelc", directoryHint: .isDirectory)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
            if attempt < 2, let refreshed = try? readActivePointer(id: id), refreshed != pointer {
                continue
            }
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled component '\(component).mlmodelc'.")
        }
        throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled component '\(component).mlmodelc'.")
    }

    package func activeInstallation(id: String) throws -> ActiveModelInstallation {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.missingModel("Model '\(id)' is not a downloadable Core ML model.")
        }

        let bundled = inspectBundledModel(id: id, package: package)
        if case .valid(_, let pointer, let installDir, let receipt) = bundled {
            let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
            var compiledComponents: [String: URL] = [:]
            var componentComputeUnits: [String: ModelComputePreference] = [:]
            for component in package.components {
                compiledComponents[component.name] = compiledDir.appending(
                    path: "\(component.name).mlmodelc",
                    directoryHint: .isDirectory
                )
                if let preference = component.defaultComputeUnits {
                    componentComputeUnits[component.name] = preference
                }
            }
            return ActiveModelInstallation(
                modelID: id,
                version: pointer.version,
                directoryName: pointer.directoryName,
                installDirectory: installDir,
                compiledComponents: compiledComponents,
                assetsDirectory: installDir.appending(path: "assets", directoryHint: .isDirectory),
                receipt: receipt,
                weightClass: package.weightClass,
                defaultComputeUnits: package.defaultComputeUnits,
                componentComputeUnits: componentComputeUnits
            )
        }

        guard FileManager.default.fileExists(atPath: activePointerURL(id: id).path) else {
            if case .corrupt(_, let reason) = bundled {
                throw ModelStoreError.verificationFailed(modelID: id, reason: reason)
            }
            throw ModelStoreError.missingModel("Model '\(id)' is not installed. Run: lutty-cli models fetch \(id)")
        }

        let activeURL = activePointerURL(id: id)
        for attempt in 0..<3 {
            let pointer: ActiveModelPointer
            let installDir: URL
            do {
                pointer = try readActivePointer(id: id)
                installDir = try resolvedInstallDirectory(id: id, pointer: pointer)
            } catch let error as ModelStoreError {
                throw error
            } catch {
                if attempt < 2, FileManager.default.fileExists(atPath: activeURL.path) {
                    continue
                }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Corrupt active.json: \(error.localizedDescription)")
            }

            func pointerChanged() -> Bool {
                attempt < 2 && ((try? readActivePointer(id: id)).map { $0 != pointer } ?? false)
            }

            let receiptURL = installDir.appending(path: "receipt.json")
            let receipt: ModelReceipt
            do {
                receipt = try readReceipt(at: receiptURL)
            } catch {
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing or unreadable receipt.json.")
            }

            guard receipt.modelID == id, receipt.version == pointer.version else {
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(
                    modelID: id,
                    reason: "Receipt identifies '\(receipt.modelID)' version '\(receipt.version)', expected '\(id)' version '\(pointer.version)'."
                )
            }

            let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
            var compiledComponents: [String: URL] = [:]
            var componentComputeUnits: [String: ModelComputePreference] = [:]

            if pointer.version == package.version {
                var missingComponent: String?
                for component in package.components {
                    try Self.validateSinglePathComponent(component.name, label: "component")
                    let componentURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                    var info = stat()
                    let st = componentURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    if st == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                        compiledComponents[component.name] = componentURL
                        if let preference = component.defaultComputeUnits {
                            componentComputeUnits[component.name] = preference
                        }
                    } else {
                        missingComponent = component.name
                        break
                    }
                }

                if let missingComponent {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(
                        modelID: id,
                        reason: "Missing compiled component '\(missingComponent).mlmodelc'."
                    )
                }
            } else {
                var compiledInfo = stat()
                let compiledStat = compiledDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                    guard let path else { errno = EINVAL; return -1 }
                    return lstat(path, &compiledInfo)
                }
                if compiledStat == 0, (compiledInfo.st_mode & S_IFMT) != S_IFDIR {
                    throw ModelStoreError.unsafePath("Compiled directory is not a regular directory.")
                }
                guard compiledStat == 0 else {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(
                        modelID: id,
                        reason: "Missing compiled/ directory for version \(pointer.version)."
                    )
                }
                let computeByName = Dictionary(
                    package.components.compactMap { component in
                        component.defaultComputeUnits.map { (component.name, $0) }
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                let entries = ((try? FileManager.default.contentsOfDirectory(atPath: compiledDir.path)) ?? []).sorted()
                for entry in entries where entry.hasSuffix(".mlmodelc") {
                    let componentName = String(entry.dropLast(".mlmodelc".count))
                    guard !componentName.isEmpty else { continue }
                    try Self.validateSinglePathComponent(componentName, label: "component")
                    let componentURL = compiledDir.appending(path: entry, directoryHint: .isDirectory)
                    var info = stat()
                    let st = componentURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    if st == 0, (info.st_mode & S_IFMT) != S_IFDIR {
                        throw ModelStoreError.unsafePath("Compiled component '\(entry)' is not a regular directory.")
                    }
                    if st == 0 {
                        compiledComponents[componentName] = componentURL
                        if let preference = computeByName[componentName] {
                            componentComputeUnits[componentName] = preference
                        }
                    }
                }
                if compiledComponents.isEmpty {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(
                        modelID: id,
                        reason: "Missing compiled model components for version \(pointer.version)."
                    )
                }
            }

            let assetsDir = installDir.appending(path: "assets", directoryHint: .isDirectory)
            return ActiveModelInstallation(
                modelID: id,
                version: pointer.version,
                directoryName: pointer.directoryName,
                installDirectory: installDir,
                compiledComponents: compiledComponents,
                assetsDirectory: assetsDir,
                receipt: receipt,
                weightClass: package.weightClass,
                defaultComputeUnits: package.defaultComputeUnits,
                componentComputeUnits: componentComputeUnits
            )
        }

        throw ModelStoreError.verificationFailed(modelID: id, reason: "Model changed repeatedly while resolving active installation.")
    }

    package func diskUsage() async -> ModelDiskUsage {
        let root = rootDirectory
        let staging = stagingDirectory
        let downloads = downloadsDirectory
        let targets: [(id: String, version: String, bundledDir: URL?)] = manifest.compactMap { model in
            guard case .download(let package) = model.delivery else { return nil }
            let bundledDir: URL?
            if case .valid(let modelDir, _, _, _) = inspectBundledModel(id: model.id, package: package) {
                bundledDir = modelDir
            } else {
                bundledDir = nil
            }
            return (model.id, package.version, bundledDir)
        }

        return await Self.runOffActor {
            var entries: [ModelDiskUsage.Entry] = []
            var totalInstalled: Int64 = 0
            var totalPartial: Int64 = 0
            var totalBundled: Int64 = 0

            for target in targets {
                let modelDir = root.appending(path: target.id, directoryHint: .isDirectory)
                let installed = Self.directoryByteCount(at: modelDir)
                let partial = Self.partialBytes(in: downloads, id: target.id, version: target.version)
                let bundled = target.bundledDir.map { Self.directoryByteCount(at: $0) } ?? 0
                entries.append(.init(
                    modelID: target.id,
                    installedBytes: installed,
                    partialBytes: partial,
                    bundledBytes: bundled
                ))
                totalInstalled += installed
                totalPartial += partial
                totalBundled += bundled
            }

            let totalStaging = Self.directoryByteCount(at: staging)
            return ModelDiskUsage(
                entries: entries,
                totalInstalledBytes: totalInstalled,
                totalPartialBytes: totalPartial,
                totalStagingBytes: totalStaging,
                totalBundledBytes: totalBundled
            )
        }
    }

    package func install(
        _ id: String,
        force: Bool = false,
        progress: (@Sendable (ModelInstallProgress) -> Void)? = nil
    ) async throws -> ModelInstallResult {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.unsupportedPlatform(
                modelID: id,
                reason: "Model '\(id)' is \(model.delivery.name)-managed and does not need downloading."
            )
        }

        // Validate manifest paths, names, notice text, and URLs before touching disk or locks.
        try Self.validateSinglePathComponent(id, label: "model ID")
        try Self.validateSinglePathComponent(package.version, label: "version")
        for component in package.components {
            try Self.validateSinglePathComponent(component.name, label: "component name")
            try Self.validateSinglePathComponent(component.packageName, label: "package name")
            for file in component.files {
                try Self.validateRelativePath(file.relativePath)
                guard let url = URL(string: file.url) else {
                    throw ModelStoreError.untrustedHost(file.url)
                }
                try ModelHostPolicy.validateInitialURL(url)
            }
        }

        let noticeID = package.license.noticeID ?? id
        guard let noticeText = ModelNotices.text(for: noticeID), !noticeText.isEmpty else {
            throw ModelStoreError.ioFailed("Missing bundled licence notice for '\(noticeID)'.")
        }

        // Bundled Core ML models at the manifest version need zero network and never write into rootDirectory.
        if case .valid(_, let pointer, let installDir, let receipt) = inspectBundledModel(id: id, package: package) {
            let existingBytes: Int64
            if receipt.installedBytes > 0 {
                existingBytes = receipt.installedBytes
            } else {
                existingBytes = await Self.runOffActor { Self.directoryByteCount(at: installDir) }
            }
            return ModelInstallResult(
                modelID: id,
                version: pointer.version,
                action: .alreadyInstalled,
                downloadedBytes: 0,
                installedBytes: existingBytes,
                compileMilliseconds: 0,
                path: installDir
            )
        }

        // Hold per-model POSIX flock for the entire install (download -> verify -> assemble -> compile -> commit).
        // Lock order invariant: always acquire the per-model lock before the store-wide lock.
        return try await withModelLock(id) {
            try Task.checkCancellation()

            // Sweep stale staging directories (> ~1 hour old) and obsolete partials under the store lock.
            try await runGarbageCollection()

            let previousVersion: String?
            switch status(for: id) {
            case .installed(let existingVersion):
                previousVersion = existingVersion
                if !force && existingVersion == package.version {
                    do {
                        _ = try await verify(id)
                        let pointer = try readActivePointer(id: id)
                        let installDir = try resolvedInstallDirectory(id: id, pointer: pointer)
                        let receipt = try? readReceipt(at: installDir.appending(path: "receipt.json"))
                        let existingBytes: Int64
                        if let recorded = receipt?.installedBytes {
                            existingBytes = recorded
                        } else {
                            existingBytes = await Self.runOffActor { Self.directoryByteCount(at: installDir) }
                        }
                        clearSavedResumes(forModelID: id)

                        return ModelInstallResult(
                            modelID: id,
                            version: existingVersion,
                            action: .alreadyInstalled,
                            downloadedBytes: 0,
                            installedBytes: existingBytes,
                            compileMilliseconds: 0,
                            path: installDir
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Existing install failed verification; proceed with clean reinstall.
                    }
                }
            default:
                previousVersion = nil
            }

            let totalBytes = package.downloadBytes
            let totalFiles = package.components.reduce(0) { $0 + $1.files.count }

            progress?(ModelInstallProgress(
                modelID: id, stage: .preflight, bytesDownloaded: 0, totalBytes: totalBytes,
                componentName: nil, fileIndex: nil, totalFiles: totalFiles
            ))

            // 1. Platform preflight
            let support = checkPlatformSupport(package)
            if !support.supported {
                throw ModelStoreError.unsupportedPlatform(modelID: id, reason: support.reason ?? "Unsupported platform.")
            }

            // 2. Offline preflight (before transport)
            if isOffline() {
                throw ModelStoreError.offline("Offline mode is enabled (LUTTY_OFFLINE=1); cannot download model '\(id)'.")
            }

            // 3. Disk space preflight (subtract bytes already present in valid partial/verified files)
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            try Self.ensureDirectoryOrMissingIsNotSymlink(at: downloadsDirectory, label: ".downloads directory")
            try Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDirectory, label: ".staging directory")

            var existingPartialBytes: Int64 = 0
            for component in package.components {
                for (fileIndex, file) in component.files.enumerated() {
                    let partialURL = partialFileURL(id: id, version: package.version, component: component.name, fileIndex: fileIndex)
                    try Self.ensureRegularFileOrMissing(at: partialURL, label: "partial file")
                    if let size = Self.regularFileSize(at: partialURL), size <= file.byteCount {
                        existingPartialBytes += size
                    }
                }
            }
            let requiredBytes = Self.requiredDiskSpace(for: totalBytes, alreadyDownloadedBytes: existingPartialBytes)
            let availableBytes = try freeDiskSpace(rootDirectory)
            if availableBytes < requiredBytes {
                throw ModelStoreError.insufficientDiskSpace(required: requiredBytes, available: availableBytes)
            }

            // 4. Download and verify each file into .downloads/
            try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
            var verifiedPartials: [(component: ModelDescriptor.DownloadPackage.Component, file: ModelDescriptor.DownloadPackage.File, partialURL: URL)] = []
            var completedBytes: Int64 = 0
            var downloadedThisRun: Int64 = 0
            var globalFileIndex = 0

            for component in package.components {
                for (fileIndex, file) in component.files.enumerated() {
                    try Task.checkCancellation()
                    globalFileIndex += 1
                    let currentFileNumber = globalFileIndex
                    let partialURL = partialFileURL(id: id, version: package.version, component: component.name, fileIndex: fileIndex)
                    let fileLabel = "\(component.packageName)/\(file.relativePath)"

                    try Self.ensureRegularFileOrMissing(at: partialURL, label: "partial file")

                    var alreadyVerified = false
                    if let existingSize = Self.regularFileSize(at: partialURL) {
                        if existingSize > file.byteCount {
                            try? FileManager.default.removeItem(at: partialURL)
                        } else if existingSize == file.byteCount {
                            do {
                                let (digest, size) = try await Self.runOffActor {
                                    try Self.sha256AndByteCount(of: partialURL)
                                }
                                if size == file.byteCount, Self.constantTimeEquals(digest, file.sha256) {
                                    alreadyVerified = true
                                } else {
                                    try? FileManager.default.removeItem(at: partialURL)
                                }
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                try? FileManager.default.removeItem(at: partialURL)
                            }
                        }
                    }

                    if !alreadyVerified {
                        let sizeBefore = Self.regularFileSize(at: partialURL) ?? 0
                        let transferCounter = FileTransferCounter(initialSize: sizeBefore)
                        let baseBytes = completedBytes
                        guard let fileURL = URL(string: file.url) else {
                            throw ModelStoreError.untrustedHost(file.url)
                        }
                        let progressHandler: @Sendable (ModelDownloadProgress) -> Void = { fileProgress in
                            transferCounter.record(bytesReceived: fileProgress.bytesReceived)
                            let clamped = min(file.byteCount, max(0, fileProgress.bytesReceived))
                            progress?(ModelInstallProgress(
                                modelID: id,
                                stage: .downloading,
                                bytesDownloaded: baseBytes + clamped,
                                totalBytes: totalBytes,
                                componentName: component.name,
                                fileIndex: currentFileNumber,
                                totalFiles: totalFiles
                            ))
                        }
                        do {
                            if let resumableTransport = transport as? URLSessionModelTransport {
                                try await resumableTransport.downloadResumable(
                                    key: nil,
                                    modelID: id,
                                    displayTitle: model.displayName,
                                    url: fileURL,
                                    to: partialURL,
                                    expectedBytes: file.byteCount,
                                    onProgress: progressHandler
                                )
                            } else {
                                try await transport.download(
                                    url: fileURL,
                                    to: partialURL,
                                    expectedBytes: file.byteCount,
                                    onProgress: progressHandler
                                )
                            }
                        } catch let error as ModelStoreError {
                            switch error {
                            case .downloadFailed(_, let reason):
                                throw ModelStoreError.downloadFailed(modelID: id, reason: reason)
                            case .sizeMismatch(_, _, let expected, let actual):
                                try? FileManager.default.removeItem(at: partialURL)
                                throw ModelStoreError.sizeMismatch(modelID: id, file: fileLabel, expected: expected, actual: actual)
                            default:
                                throw error
                            }
                        }

                        downloadedThisRun += transferCounter.totalTransferred

                        progress?(ModelInstallProgress(
                            modelID: id,
                            stage: .verifying,
                            bytesDownloaded: completedBytes + file.byteCount,
                            totalBytes: totalBytes,
                            componentName: component.name,
                            fileIndex: currentFileNumber,
                            totalFiles: totalFiles
                        ))

                        let (actualDigest, actualSize) = try await Self.runOffActor {
                            try Self.sha256AndByteCount(of: partialURL)
                        }
                        guard actualSize == file.byteCount else {
                            try? FileManager.default.removeItem(at: partialURL)
                            throw ModelStoreError.sizeMismatch(
                                modelID: id,
                                file: fileLabel,
                                expected: file.byteCount,
                                actual: actualSize
                            )
                        }
                        guard Self.constantTimeEquals(actualDigest, file.sha256) else {
                            try? FileManager.default.removeItem(at: partialURL)
                            throw ModelStoreError.checksumMismatch(
                                modelID: id,
                                file: fileLabel,
                                expected: file.sha256,
                                actual: actualDigest
                            )
                        }
                    }

                    completedBytes += file.byteCount
                    verifiedPartials.append((component: component, file: file, partialURL: partialURL))
                }
            }

            #if DEBUG
            if let beforeStageHook {
                for entry in verifiedPartials {
                    try await beforeStageHook(id, entry.partialURL)
                }
            }
            #endif

            // 5. Assemble packages in .staging/<id>-<version>-<uuid>/ (hashing the staged copy) and compile.
            try Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDirectory, label: ".staging directory")
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            let stagingDir = stagingDirectory.appending(
                path: "\(id)-\(package.version)-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            let compiledDir = stagingDir.appending(path: "compiled", directoryHint: .isDirectory)
            var committed = false

            do {
                try FileManager.default.createDirectory(at: compiledDir, withIntermediateDirectories: true)

                progress?(ModelInstallProgress(
                    modelID: id, stage: .assembling, bytesDownloaded: totalBytes, totalBytes: totalBytes,
                    componentName: nil, fileIndex: totalFiles, totalFiles: totalFiles
                ))

                for entry in verifiedPartials {
                    try Task.checkCancellation()
                    let packageRoot = stagingDir.appending(path: entry.component.packageName, directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
                    let fileLabel = "\(entry.component.packageName)/\(entry.file.relativePath)"
                    let (stagedDigest, stagedSize) = try await Self.runOffActor {
                        try Self.copyRegularFileAndHash(
                            from: entry.partialURL,
                            into: packageRoot,
                            relativePath: entry.file.relativePath
                        )
                    }
                    if stagedSize != entry.file.byteCount || !Self.constantTimeEquals(stagedDigest, entry.file.sha256) {
                        try? FileManager.default.removeItem(at: entry.partialURL)
                        throw ModelStoreError.checksumMismatch(
                            modelID: id,
                            file: fileLabel,
                            expected: entry.file.sha256,
                            actual: stagedDigest
                        )
                    }
                }

                // Compile each .mlpackage into compiled/<Component>.mlmodelc
                let compileStart = ContinuousClock.now
                for component in package.components {
                    try Task.checkCancellation()
                    progress?(ModelInstallProgress(
                        modelID: id, stage: .compiling, bytesDownloaded: totalBytes, totalBytes: totalBytes,
                        componentName: component.name, fileIndex: nil, totalFiles: totalFiles
                    ))
                    let stagedPackageURL = stagingDir.appending(path: component.packageName, directoryHint: .isDirectory)
                    let compiledTempURL: URL
                    do {
                        compiledTempURL = try await compiler(stagedPackageURL)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        throw ModelStoreError.compilationFailed(
                            modelID: id,
                            component: component.name,
                            reason: error.localizedDescription
                        )
                    }
                    if Task.isCancelled {
                        await Self.removeItemOffActor(at: compiledTempURL)
                        throw CancellationError()
                    }
                    let targetCompiledURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                    do {
                        if FileManager.default.fileExists(atPath: targetCompiledURL.path) {
                            await Self.removeItemOffActor(at: targetCompiledURL)
                        }
                        try FileManager.default.moveItem(at: compiledTempURL, to: targetCompiledURL)
                    } catch {
                        await Self.removeItemOffActor(at: compiledTempURL)
                        throw ModelStoreError.ioFailed("Could not place compiled model '\(component.name).mlmodelc': \(error.localizedDescription)")
                    }
                    // Reclaim staging .mlpackage space immediately after compilation.
                    await Self.removeItemOffActor(at: stagedPackageURL)
                    try Task.checkCancellation()
                }
                try Task.checkCancellation()

                let compileElapsed = compileStart.duration(to: .now)
                let compileMilliseconds = Int(
                    compileElapsed.components.seconds * 1000
                        + compileElapsed.components.attoseconds / 1_000_000_000_000_000
                )

                // 6. Write NOTICE.txt and receipt.json
                let noticeURL = stagingDir.appending(path: "NOTICE.txt")
                try Self.writeAtomicFile(Data(noticeText.utf8), to: noticeURL)

                let (treeDigest, compiledBytes) = try await Self.runOffActor {
                    let digest = try Self.computeTreeDigest(at: compiledDir)
                    let bytes = Self.directoryByteCount(at: compiledDir)
                    return (digest, bytes)
                }
                let installedBytes = compiledBytes + (Self.regularFileSize(at: noticeURL) ?? 0)
                var fileDigests: [String: String] = [:]
                for component in package.components {
                    for file in component.files {
                        fileDigests["\(component.packageName)/\(file.relativePath)"] = file.sha256
                    }
                }
                let osVersion = currentMacOSVersion()
                let osString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

                let receipt = ModelReceipt(
                    schemaVersion: 1,
                    modelID: id,
                    version: package.version,
                    fileDigests: fileDigests,
                    treeDigest: treeDigest,
                    macOSVersion: osString,
                    architecture: isAppleSilicon() ? "arm64" : "x86_64",
                    installedAt: formatter.string(from: Date()),
                    installedBytes: installedBytes,
                    licenseSPDX: package.license.spdx
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let receiptData = try encoder.encode(receipt)
                try Self.writeAtomicFile(receiptData, to: stagingDir.appending(path: "receipt.json"))

                // 7. Atomic commit under store-wide POSIX flock
                try Task.checkCancellation()
                progress?(ModelInstallProgress(
                    modelID: id, stage: .installing, bytesDownloaded: totalBytes, totalBytes: totalBytes,
                    componentName: nil, fileIndex: nil, totalFiles: totalFiles
                ))

                let installDirName = "\(package.version)-\(UUID().uuidString.prefix(8).lowercased())"
                let modelDir = modelDirectory(id: id)
                let finalInstallDir = modelDir.appending(path: installDirName, directoryHint: .isDirectory)
                var deferredDeletes: [URL] = []

                try await withStoreLock {
                    try Task.checkCancellation()
                    try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

                    let previousPointer = try? readActivePointer(id: id)
                    let previousDirName = previousPointer?.directoryName
                    var movedToFinal = false
                    do {
                        try Self.renameAtomically(from: stagingDir, to: finalInstallDir)
                        movedToFinal = true
                        try Self.syncDirectory(at: modelDir, label: id)
                        let activeData = try encoder.encode(
                            ActiveModelPointer(version: package.version, directory: installDirName)
                        )
                        try Self.writeAtomicFile(activeData, to: activePointerURL(id: id))
                        committed = true
                    } catch {
                        if movedToFinal {
                            try? FileManager.default.removeItem(at: finalInstallDir)
                        }
                        throw error
                    }

                    // Remove partials for this installed version.
                    for entry in verifiedPartials {
                        try? FileManager.default.removeItem(at: entry.partialURL)
                    }
                    // Atomically move previous generation directory out after commit for off-actor deletion,
                    // unless an active runtime lease still pins that generation on disk or the user opted
                    // to keep older versions after a model update.
                    let shouldRemovePrevious = previousPointer?.version == package.version
                        || SettingsStore.shared.bool(for: "models.removeOlderVersionsAfterUpdate")
                    if shouldRemovePrevious,
                       let previousDirName, previousDirName != installDirName,
                       (try? Self.validateSinglePathComponent(previousDirName, label: "directory")) != nil,
                       !activeLeaseChecker(id, previousPointer?.version, previousDirName) {
                        let oldDir = modelDir.appending(path: previousDirName, directoryHint: .isDirectory)
                        if FileManager.default.fileExists(atPath: oldDir.path) {
                            let replacedDir = stagingDirectory.appending(path: "replaced-\(UUID().uuidString)", directoryHint: .isDirectory)
                            if (try? Self.renameAtomically(from: oldDir, to: replacedDir)) != nil {
                                Self.touchModificationDate(at: replacedDir)
                                deferredDeletes.append(replacedDir)
                            } else {
                                deferredDeletes.append(oldDir)
                            }
                        }
                    }
                }

                for url in deferredDeletes {
                    await Self.removeItemOffActor(at: url)
                }

                let action: ModelInstallResult.Action = if let previousVersion, previousVersion != package.version {
                    .upgraded
                } else {
                    .installed
                }

                if action == .upgraded, let cache = analysisCache {
                    let upgradedVersion = package.version
                    await Self.runOffActor {
                        _ = try? cache.invalidate(modelID: id, exceptVersion: upgradedVersion)
                    }
                }

                clearSavedResumes(forModelID: id)

                return ModelInstallResult(
                    modelID: id,
                    version: package.version,
                    action: action,
                    downloadedBytes: downloadedThisRun,
                    installedBytes: installedBytes,
                    compileMilliseconds: compileMilliseconds,
                    path: finalInstallDir
                )
            } catch {
                if !committed {
                    await Self.removeItemOffActor(at: stagingDir)
                }
                throw error
            }
        }
    }

    /// Pauses any active download for `modelID`, persisting resume metadata and `resumeData` to disk.
    @discardableResult
    package func pauseDownload(modelID: String) async -> PersistedDownloadResume? {
        if let paused = await transport.pauseDownload(modelID: modelID) {
            return paused
        }
        guard let model = descriptor(for: modelID),
              case .download(let package) = model.delivery else {
            return nil
        }
        for component in package.components {
            for (fileIndex, _) in component.files.enumerated() {
                let partialURL = partialFileURL(id: modelID, version: package.version, component: component.name, fileIndex: fileIndex)
                if let paused = await transport.pauseDownload(partialURL: partialURL) {
                    return paused
                }
            }
        }
        return nil
    }

    /// Pauses all active downloads (for app quit), persisting resume metadata and `resumeData` to disk.
    @discardableResult
    package func pauseAllDownloads() async -> [PersistedDownloadResume] {
        await transport.pauseAllDownloads()
    }

    /// Lists persisted paused/interrupted download resumes stored on disk.
    package nonisolated func savedResumes() -> [PersistedDownloadResume] {
        transport.savedResumes()
    }

    /// Removes a persisted resume record from disk.
    package nonisolated func clearSavedResume(forKey key: String) {
        transport.clearSavedResume(forKey: key)
    }

    /// Removes all persisted resume records belonging to `modelID`.
    package nonisolated func clearSavedResumes(forModelID modelID: String) {
        for resume in transport.savedResumes() where resume.modelID == modelID {
            transport.clearSavedResume(forKey: resume.key)
        }
    }

    /// Removes an installed or partial downloadable model.
    ///
    /// Acquires the per-model POSIX lock (`<root>/.downloads/<id>.lock`) before mutating the store,
    /// so a `remove` called concurrently with an in-progress `install` waits (honouring cancellation)
    /// until the install finishes or cancels, then removes the resulting files atomically.
    package func remove(_ id: String) async throws -> ModelRemoveResult {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.notRemovable(
                "Model '\(id)' is \(model.delivery.name)-managed and cannot be removed."
            )
        }

        try Self.validateSinglePathComponent(id, label: "model ID")

        if case .valid = inspectBundledModel(id: id, package: package) {
            throw ModelStoreError.notRemovable("Model '\(id)' is bundled in the app and cannot be removed.")
        }

        return try await withModelLock(id) {
            try Task.checkCancellation()
            if activeLeaseChecker(id, nil, nil) {
                throw ModelStoreError.modelInUse(id)
            }
            try await runGarbageCollection()

            var removedStagingDir: URL?
            var version: String?
            var partialFreed: Int64 = 0
            var removedAnyPartial = false

            try await withStoreLock {
                if activeLeaseChecker(id, nil, nil) {
                    throw ModelStoreError.modelInUse(id)
                }
                let modelDir = modelDirectory(id: id)
                version = (try? readActivePointer(id: id))?.version

                var dirInfo = stat()
                let hasModelDir = modelDir.withUnsafeFileSystemRepresentation { path -> Bool in
                    guard let path else { return false }
                    return lstat(path, &dirInfo) == 0
                }
                if hasModelDir {
                    try Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDirectory, label: ".staging directory")
                    try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                    let target = stagingDirectory.appending(path: "removed-\(UUID().uuidString)", directoryHint: .isDirectory)
                    try Self.renameAtomically(from: modelDir, to: target)
                    Self.touchModificationDate(at: target)
                    removedStagingDir = target
                }

                var versionsToClean: Set<String> = [package.version]
                if let version { versionsToClean.insert(version) }
                for v in versionsToClean {
                    for file in partialFiles(for: id, version: v) {
                        partialFreed += Self.regularFileSize(at: file) ?? 0
                        if (try? FileManager.default.removeItem(at: file)) != nil {
                            removedAnyPartial = true
                        }
                    }
                }
            }

            var freed = partialFreed
            if let removedDir = removedStagingDir {
                let dirBytes = await Self.runOffActor { Self.directoryByteCount(at: removedDir) }
                freed += dirBytes
                await Self.removeItemOffActor(at: removedDir)
            }

            clearSavedResumes(forModelID: id)
            let didRemove = removedStagingDir != nil || removedAnyPartial
            return ModelRemoveResult(modelID: id, version: version, freedBytes: freed, didRemove: didRemove)
        }
    }

    package func verify(_ id: String) async throws -> ModelVerificationResult {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Model '\(id)' is not managed by ModelStore.")
        }

        var expectedDigests: [String: String] = [:]
        for component in package.components {
            for file in component.files {
                expectedDigests["\(component.packageName)/\(file.relativePath)"] = file.sha256
            }
        }

        let bundled = inspectBundledModel(id: id, package: package)
        switch bundled {
        case .valid(let bundledModelDir, _, _, _):
            return try await verifyInstallation(
                id: id,
                package: package,
                expectedDigests: expectedDigests,
                modelDir: bundledModelDir,
                isBundled: true
            )
        case .corrupt(let bundledModelDir, _):
            if case .installed = userManagedStatus(for: id, package: package) {
                return try await verifyInstallation(
                    id: id,
                    package: package,
                    expectedDigests: expectedDigests,
                    modelDir: modelDirectory(id: id),
                    isBundled: false
                )
            }
            return try await verifyInstallation(
                id: id,
                package: package,
                expectedDigests: expectedDigests,
                modelDir: bundledModelDir,
                isBundled: true
            )
        case .absent:
            return try await verifyInstallation(
                id: id,
                package: package,
                expectedDigests: expectedDigests,
                modelDir: modelDirectory(id: id),
                isBundled: false
            )
        }
    }

    private func verifyInstallation(
        id: String,
        package: ModelDescriptor.DownloadPackage,
        expectedDigests: [String: String],
        modelDir: URL,
        isBundled: Bool
    ) async throws -> ModelVerificationResult {
        var dirInfo = stat()
        let dirStat = modelDir.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &dirInfo)
        }
        if dirStat == 0, (dirInfo.st_mode & S_IFMT) != S_IFDIR {
            throw ModelStoreError.unsafePath("Model directory is not a regular directory: \(Self.redactedPath(modelDir))")
        }

        let activeURL = modelDir.appending(path: "active.json")
        guard FileManager.default.fileExists(atPath: activeURL.path) else {
            if isBundled {
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Bundled model directory is missing active.json.")
            }
            throw ModelStoreError.missingModel("Model '\(id)' is not installed. Run: lutty-cli models fetch \(id)")
        }

        for attempt in 0..<3 {
            try Task.checkCancellation()
            let pointer: ActiveModelPointer
            let installDir: URL
            do {
                pointer = try readActivePointer(at: activeURL)
                try Self.validateSinglePathComponent(pointer.version, label: "version")
                try Self.validateSinglePathComponent(pointer.directoryName, label: "directory")
                installDir = modelDir.appending(path: pointer.directoryName, directoryHint: .isDirectory)
            } catch let error as ModelStoreError {
                throw error
            } catch {
                if !isBundled, attempt < 2, FileManager.default.fileExists(atPath: activeURL.path) {
                    continue
                }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Corrupt active.json: \(error.localizedDescription)")
            }

            func pointerChanged() -> Bool {
                !isBundled && attempt < 2 && ((try? readActivePointer(at: activeURL)).map { $0 != pointer } ?? false)
            }

            var installInfo = stat()
            let installStat = installDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &installInfo)
            }
            guard installStat == 0, (installInfo.st_mode & S_IFMT) == S_IFDIR else {
                if pointerChanged() { continue }
                if installStat == 0 {
                    throw ModelStoreError.unsafePath("Install directory is not a regular directory: \(Self.redactedPath(installDir))")
                }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing install directory '\(pointer.directoryName)'.")
            }

            let receiptURL = installDir.appending(path: "receipt.json")
            let receipt: ModelReceipt
            do {
                receipt = try readReceipt(at: receiptURL)
            } catch let error as ModelStoreError {
                if case .unsafePath = error { throw error }
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing or unreadable receipt.json.")
            } catch {
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing or unreadable receipt.json.")
            }

            guard receipt.modelID == id, receipt.version == pointer.version else {
                throw ModelStoreError.verificationFailed(
                    modelID: id,
                    reason: "Receipt identifies '\(receipt.modelID)' version '\(receipt.version)', expected '\(id)' version '\(pointer.version)'."
                )
            }

            // When the installed version matches the manifest, verify receipt file digests match the pinned manifest.
            // Older installed versions stay verifiable without failing as damaged while an update is available (UX-216/UX-284).
            if pointer.version == package.version {
                guard receipt.fileDigests.count == expectedDigests.count else {
                    throw ModelStoreError.verificationFailed(modelID: id, reason: "Receipt file list does not match the manifest.")
                }
                for (key, expectedHash) in expectedDigests {
                    guard let recordedHash = receipt.fileDigests[key],
                          Self.constantTimeEquals(recordedHash, expectedHash) else {
                        throw ModelStoreError.checksumMismatch(
                            modelID: id,
                            file: key,
                            expected: expectedHash,
                            actual: receipt.fileDigests[key] ?? "<missing>"
                        )
                    }
                }
            } else if receipt.fileDigests.isEmpty {
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Receipt file digest list is empty for version \(pointer.version).")
            }

            // Verify NOTICE.txt is a non-empty regular file (no symlinks).
            let noticeURL = installDir.appending(path: "NOTICE.txt")
            let noticeData: Data
            do {
                noticeData = try Self.readRegularFileNoFollow(noticeURL, maxBytes: 1024 * 1024)
            } catch let error as ModelStoreError {
                if case .unsafePath = error { throw error }
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "NOTICE.txt is missing or unreadable.")
            } catch {
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "NOTICE.txt is missing or unreadable.")
            }
            guard let noticeText = String(data: noticeData, encoding: .utf8),
                  !noticeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if pointerChanged() { continue }
                throw ModelStoreError.verificationFailed(modelID: id, reason: "NOTICE.txt is missing or unreadable.")
            }

            // Verify all expected compiled components exist as regular directories (no symlinks).
            let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
            if pointer.version == package.version {
                var missingComponent: String?
                for component in package.components {
                    try Self.validateSinglePathComponent(component.name, label: "component")
                    let componentDir = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                    var compInfo = stat()
                    let compStat = componentDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &compInfo)
                    }
                    if compStat == 0, (compInfo.st_mode & S_IFMT) != S_IFDIR {
                        throw ModelStoreError.unsafePath("Compiled component '\(component.name).mlmodelc' is not a regular directory.")
                    }
                    if compStat != 0 {
                        missingComponent = component.name
                        break
                    }
                }
                if let missingComponent {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled component '\(missingComponent).mlmodelc'.")
                }
            } else {
                var compiledInfo = stat()
                let compiledStat = compiledDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                    guard let path else { errno = EINVAL; return -1 }
                    return lstat(path, &compiledInfo)
                }
                if compiledStat == 0, (compiledInfo.st_mode & S_IFMT) != S_IFDIR {
                    throw ModelStoreError.unsafePath("Compiled directory is not a regular directory.")
                }
                guard compiledStat == 0 else {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled/ directory for version \(pointer.version).")
                }
                let entries = (try? FileManager.default.contentsOfDirectory(atPath: compiledDir.path)) ?? []
                var foundCompiled = false
                for entry in entries where entry.hasSuffix(".mlmodelc") {
                    let componentDir = compiledDir.appending(path: entry, directoryHint: .isDirectory)
                    var compInfo = stat()
                    let compStat = componentDir.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &compInfo)
                    }
                    if compStat == 0, (compInfo.st_mode & S_IFMT) != S_IFDIR {
                        throw ModelStoreError.unsafePath("Compiled component '\(entry)' is not a regular directory.")
                    }
                    if compStat == 0 { foundCompiled = true }
                }
                if !foundCompiled {
                    if pointerChanged() { continue }
                    throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled model components for version \(pointer.version).")
                }
            }

            // Recompute tree digest over compiled/ (+ optional assets/) off-actor and compare against receipt.
            let actualTreeDigest: String
            do {
                actualTreeDigest = try await Self.runOffActor {
                    try Self.computeInstallationTreeDigest(at: installDir)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if pointerChanged() { continue }
                throw error
            }
            guard Self.constantTimeEquals(actualTreeDigest, receipt.treeDigest) else {
                if pointerChanged() { continue }
                throw ModelStoreError.checksumMismatch(
                    modelID: id,
                    file: "compiled/",
                    expected: receipt.treeDigest,
                    actual: actualTreeDigest
                )
            }

            return ModelVerificationResult(modelID: id, version: pointer.version, valid: true, reason: nil)
        }
        throw ModelStoreError.verificationFailed(modelID: id, reason: "Model changed repeatedly during verification.")
    }

    // MARK: - Path helpers

    private var lockFileURL: URL { rootDirectory.appending(path: ".lock") }
    private var downloadsDirectory: URL { rootDirectory.appending(path: ".downloads", directoryHint: .isDirectory) }
    private var stagingDirectory: URL { rootDirectory.appending(path: ".staging", directoryHint: .isDirectory) }

    private func modelDirectory(id: String) -> URL {
        rootDirectory.appending(path: id, directoryHint: .isDirectory)
    }

    private func activePointerURL(id: String) -> URL {
        modelDirectory(id: id).appending(path: "active.json")
    }

    private func resolvedInstallDirectory(id: String, pointer: ActiveModelPointer) throws -> URL {
        try Self.validateSinglePathComponent(pointer.version, label: "version")
        try Self.validateSinglePathComponent(pointer.directoryName, label: "directory")
        return modelDirectory(id: id).appending(path: pointer.directoryName, directoryHint: .isDirectory)
    }

    private func partialFileURL(id: String, version: String, component: String, fileIndex: Int) -> URL {
        downloadsDirectory.appending(path: "\(id)-\(version)-\(component)-\(fileIndex).partial")
    }

    private func partialFiles(for id: String, version: String) -> [URL] {
        Self.partialFiles(in: downloadsDirectory, id: id, version: version)
    }

    private func partialBytes(for id: String, version: String) -> Int64 {
        Self.partialBytes(in: downloadsDirectory, id: id, version: version)
    }

    private nonisolated static func partialFiles(in downloadsDir: URL, id: String, version: String) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: downloadsDir,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        let prefix = "\(id)-\(version)-"
        return items.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix(prefix) && name.hasSuffix(".partial")
        }
    }

    private nonisolated static func partialBytes(in downloadsDir: URL, id: String, version: String) -> Int64 {
        partialFiles(in: downloadsDir, id: id, version: version)
            .reduce(0) { $0 + (regularFileSize(at: $1) ?? 0) }
    }

    private func readActivePointer(id: String) throws -> ActiveModelPointer {
        try readActivePointer(at: activePointerURL(id: id))
    }

    private func readActivePointer(at url: URL) throws -> ActiveModelPointer {
        let data = try Self.readRegularFileNoFollow(url, maxBytes: 16 * 1024)
        return try JSONDecoder().decode(ActiveModelPointer.self, from: data)
    }

    private func readReceipt(at url: URL) throws -> ModelReceipt {
        let data = try Self.readRegularFileNoFollow(url, maxBytes: 1024 * 1024)
        return try JSONDecoder().decode(ModelReceipt.self, from: data)
    }

    // MARK: - Platform checks

    private func checkPlatformSupport(_ package: ModelDescriptor.DownloadPackage) -> (supported: Bool, reason: String?) {
        if package.requiresAppleSilicon && !isAppleSilicon() {
            return (false, "Requires Apple silicon (arm64).")
        }
        guard let minimum = Self.parseMacOSVersion(package.minMacOS) else {
            return (false, "Invalid minimum macOS version '\(package.minMacOS)'.")
        }
        let current = currentMacOSVersion()
        let currentTuple = (current.majorVersion, current.minorVersion, current.patchVersion)
        if currentTuple < minimum {
            return (false, "Requires macOS \(package.minMacOS) or newer (running \(current.majorVersion).\(current.minorVersion).\(current.patchVersion)).")
        }
        return (true, nil)
    }

    package static func parseMacOSVersion(_ string: String) -> (Int, Int, Int)? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var nums: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            nums.append(value)
        }
        while nums.count < 3 { nums.append(0) }
        return (nums[0], nums[1], nums[2])
    }

    // MARK: - Garbage Collection

    private func runGarbageCollection(now: Date = Date()) async throws {
        var validPartialNames: Set<String> = []
        var downloadableModelIDs: [String] = []
        for model in manifest {
            guard case .download(let package) = model.delivery else { continue }
            downloadableModelIDs.append(model.id)
            if case .valid = inspectBundledModel(id: model.id, package: package) {
                continue
            }
            for component in package.components {
                for fileIndex in component.files.indices {
                    validPartialNames.insert("\(model.id)-\(package.version)-\(component.name)-\(fileIndex).partial")
                }
            }
        }
        let cutoff = now.timeIntervalSince1970 - Self.stagingRetentionSeconds
        let stagingDir = stagingDirectory
        let downloadsDir = downloadsDirectory

        let staleStagingURLs: [URL] = try await withStoreLock {
            var toDelete: [URL] = []

            // 1. Remove obsolete .partial files whose (id, version, component, index) is not in the manifest.
            // Never remove .lock files.
            var dlInfo = stat()
            let dlExists = downloadsDir.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &dlInfo) == 0 && (dlInfo.st_mode & S_IFMT) == S_IFDIR
            }
            if dlExists, let dlNames = try? FileManager.default.contentsOfDirectory(atPath: downloadsDir.path) {
                for name in dlNames where name.hasSuffix(".partial") {
                    if !validPartialNames.contains(name) {
                        try? FileManager.default.removeItem(at: downloadsDir.appending(path: name))
                    }
                }
            }

            // 2. Sweep .staging children older than ~1 hour (including replaced-*, removed-*, and crashed installs).
            var stInfo = stat()
            let stExists = stagingDir.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &stInfo) == 0 && (stInfo.st_mode & S_IFMT) == S_IFDIR
            }
            if stExists, let stagingNames = try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path) {
                for name in stagingNames {
                    let child = stagingDir.appending(path: name)
                    var info = stat()
                    let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    guard st == 0 else { continue }
                    let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
                    guard mtime < cutoff else { continue }

                    let sweepTarget = stagingDir.appending(path: ".gc-\(UUID().uuidString)")
                    if (try? Self.renameAtomically(from: child, to: sweepTarget)) != nil {
                        Self.touchModificationDate(at: sweepTarget)
                        toDelete.append(sweepTarget)
                    } else {
                        toDelete.append(child)
                    }
                }
            }

            // 3. Sweep orphaned sibling generation directories older than ~1 hour for installed models.
            let canUseStaging = (try? Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDir, label: ".staging directory")) != nil
                && (try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)) != nil
            for modelID in downloadableModelIDs {
                guard let pointer = try? readActivePointer(id: modelID),
                      (try? Self.validateSinglePathComponent(pointer.directoryName, label: "directory")) != nil else {
                    continue
                }
                let modelDir = modelDirectory(id: modelID)
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: modelDir.path) else {
                    continue
                }
                for name in names where !name.hasPrefix(".") && name != pointer.directoryName {
                    let child = modelDir.appending(path: name)
                    var info = stat()
                    let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    guard st == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
                    let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
                    guard mtime < cutoff else { continue }
                    let dirVersion = (try? readReceipt(at: child.appending(path: "receipt.json")))?.version
                    if let dirVersion, dirVersion != pointer.version,
                       !SettingsStore.shared.bool(for: "models.removeOlderVersionsAfterUpdate") {
                        continue
                    }
                    if activeLeaseChecker(modelID, dirVersion, name) {
                        continue
                    }

                    if canUseStaging {
                        let sweepTarget = stagingDir.appending(path: ".gc-\(UUID().uuidString)")
                        if (try? Self.renameAtomically(from: child, to: sweepTarget)) != nil {
                            Self.touchModificationDate(at: sweepTarget)
                            toDelete.append(sweepTarget)
                            continue
                        }
                    }
                    toDelete.append(child)
                }
            }

            return toDelete
        }

        for url in staleStagingURLs {
            await Self.removeItemOffActor(at: url)
        }
    }

    /// Removes unleased superseded generation directories for `id` once active runtime leases drop.
    package func pruneSupersededGenerations(id: String) async {
        guard (try? Self.validateSinglePathComponent(id, label: "model ID")) != nil else {
            return
        }
        let stagingDir = stagingDirectory
        let toDelete: [URL]
        do {
            toDelete = try await withStoreLock {
                guard let pointer = try? readActivePointer(id: id),
                      (try? Self.validateSinglePathComponent(pointer.directoryName, label: "directory")) != nil else {
                    return []
                }
                let modelDir = modelDirectory(id: id)
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: modelDir.path) else {
                    return []
                }
                let canUseStaging = (try? Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDir, label: ".staging directory")) != nil
                    && (try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)) != nil

                var candidates: [URL] = []
                for name in names where !name.hasPrefix(".") && name != pointer.directoryName {
                    let child = modelDir.appending(path: name)
                    var info = stat()
                    let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    guard st == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
                    let dirVersion = (try? readReceipt(at: child.appending(path: "receipt.json")))?.version
                    if let dirVersion, dirVersion != pointer.version,
                       !SettingsStore.shared.bool(for: "models.removeOlderVersionsAfterUpdate") {
                        continue
                    }
                    if activeLeaseChecker(id, dirVersion, name) {
                        continue
                    }
                    if canUseStaging {
                        let sweepTarget = stagingDir.appending(path: ".gc-\(UUID().uuidString)")
                        if (try? Self.renameAtomically(from: child, to: sweepTarget)) != nil {
                            Self.touchModificationDate(at: sweepTarget)
                            candidates.append(sweepTarget)
                            continue
                        }
                    }
                    candidates.append(child)
                }
                return candidates
            }
        } catch {
            return
        }

        for url in toDelete {
            await Self.removeItemOffActor(at: url)
        }
    }

    /// Reclaims redundant user-downloaded copies and partial files in `rootDirectory` for models
    /// currently served from `bundledModelsDirectories` at the manifest version.
    ///
    /// Skips any model that holds an active runtime lease so running inference is never disrupted.
    @discardableResult
    package func pruneRedundantBundledDownloads() async -> Int64 {
        let bundledTargets: [(id: String, package: ModelDescriptor.DownloadPackage)] = manifest
            .compactMap { model in
                guard case .download(let package) = model.delivery else { return nil }
                guard case .valid = inspectBundledModel(id: model.id, package: package) else { return nil }
                return (model.id, package)
            }
            .sorted { $0.id < $1.id }

        var totalFreed: Int64 = 0
        for (id, package) in bundledTargets {
            guard (try? Self.validateSinglePathComponent(id, label: "model ID")) != nil else { continue }
            if activeLeaseChecker(id, nil, nil) { continue }

            let modelDir = modelDirectory(id: id)
            var dirInfo = stat()
            let hasModelDir = modelDir.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &dirInfo) == 0
            }
            let partialPrefix = "\(id)-\(package.version)-"
            let hasPartials = ((try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? [])
                .contains { $0.hasPrefix(partialPrefix) && $0.hasSuffix(".partial") }
            guard hasModelDir || hasPartials else { continue }

            let freedForModel: Int64 = (try? await withModelLock(id) {
                try Task.checkCancellation()
                guard !activeLeaseChecker(id, nil, nil) else { return 0 }
                guard case .valid = inspectBundledModel(id: id, package: package) else { return 0 }

                var removedStagingDir: URL?
                var partialFreed: Int64 = 0

                try await withStoreLock {
                    guard !activeLeaseChecker(id, nil, nil) else { return }

                    var lockedDirInfo = stat()
                    let stillHasModelDir = modelDir.withUnsafeFileSystemRepresentation { path -> Bool in
                        guard let path else { return false }
                        return lstat(path, &lockedDirInfo) == 0
                    }
                    if stillHasModelDir {
                        try Self.ensureDirectoryOrMissingIsNotSymlink(at: stagingDirectory, label: ".staging directory")
                        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                        let target = stagingDirectory.appending(path: "pruned-\(UUID().uuidString)", directoryHint: .isDirectory)
                        try Self.renameAtomically(from: modelDir, to: target)
                        Self.touchModificationDate(at: target)
                        removedStagingDir = target
                    }

                    if let items = try? FileManager.default.contentsOfDirectory(
                        at: downloadsDirectory,
                        includingPropertiesForKeys: nil
                    ) {
                        for file in items {
                            let name = file.lastPathComponent
                            guard name.hasPrefix(partialPrefix), name.hasSuffix(".partial") else { continue }
                            partialFreed += Self.regularFileSize(at: file) ?? 0
                            try? FileManager.default.removeItem(at: file)
                        }
                    }
                }

                var freed = partialFreed
                if let removedDir = removedStagingDir {
                    freed += await Self.runOffActor { Self.directoryByteCount(at: removedDir) }
                    await Self.removeItemOffActor(at: removedDir)
                }
                return freed
            }) ?? 0

            totalFreed += freedForModel
        }
        return totalFreed
    }

    // MARK: - Locking

    private final class FileLockPool: Sendable {
        static let shared = FileLockPool()

        private struct Waiter: Sendable {
            let id: UUID
            let continuation: CheckedContinuation<Void, any Error>
        }

        private struct Entry: Sendable {
            var held = false
            var waiters: [Waiter] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: [String: Entry]())

        func acquire(path: String) async throws {
            try Task.checkCancellation()
            let acquiredImmediately: Bool = state.withLock { table in
                if table[path]?.held != true {
                    var entry = table[path] ?? Entry()
                    entry.held = true
                    table[path] = entry
                    return true
                }
                return false
            }
            if acquiredImmediately { return }

            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    enum Action {
                        case resumeNow
                        case resumeCancelled
                        case parked
                    }
                    let action: Action = state.withLock { table in
                        if Task.isCancelled {
                            return .resumeCancelled
                        }
                        if table[path]?.held != true {
                            var entry = table[path] ?? Entry()
                            entry.held = true
                            table[path] = entry
                            return .resumeNow
                        }
                        var entry = table[path] ?? Entry()
                        entry.waiters.append(Waiter(id: waiterID, continuation: continuation))
                        table[path] = entry
                        return .parked
                    }
                    switch action {
                    case .resumeNow:
                        continuation.resume()
                    case .resumeCancelled:
                        continuation.resume(throwing: CancellationError())
                    case .parked:
                        break
                    }
                }
            } onCancel: {
                let cancelledWaiter: CheckedContinuation<Void, any Error>? = state.withLock { table in
                    guard var entry = table[path],
                          let index = entry.waiters.firstIndex(where: { $0.id == waiterID }) else {
                        return nil
                    }
                    let removed = entry.waiters.remove(at: index)
                    if !entry.held && entry.waiters.isEmpty {
                        table.removeValue(forKey: path)
                    } else {
                        table[path] = entry
                    }
                    return removed.continuation
                }
                cancelledWaiter?.resume(throwing: CancellationError())
            }
        }

        func release(path: String) {
            let next: CheckedContinuation<Void, any Error>? = state.withLock { table in
                guard var entry = table[path] else { return nil }
                if !entry.waiters.isEmpty {
                    let head = entry.waiters.removeFirst()
                    table[path] = entry
                    return head.continuation
                }
                table.removeValue(forKey: path)
                return nil
            }
            next?.resume()
        }
    }

    private nonisolated static func acquireExclusiveLock(at lockURL: URL, label: String) async throws -> (fd: Int32, poolKey: String) {
        let poolKey = lockURL.standardizedFileURL.path
        try await FileLockPool.shared.acquire(path: poolKey)
        do {
            try Task.checkCancellation()
            let parent = lockURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let fd = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            }
            guard fd >= 0 else {
                let code = errno
                if code == ELOOP {
                    throw ModelStoreError.unsafePath("\(label) is a symlink: \(Self.redactedPath(lockURL)).")
                }
                throw ModelStoreError.ioFailed("Could not open \(label) at \(Self.redactedPath(lockURL)): errno \(code).")
            }

            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                throw ModelStoreError.unsafePath("\(label) is not a regular file: \(Self.redactedPath(lockURL)).")
            }

            do {
                var backoffMs = 20
                while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                    let code = errno
                    if code == EINTR {
                        try Task.checkCancellation()
                        continue
                    }
                    if code == EWOULDBLOCK || code == EAGAIN {
                        try Task.checkCancellation()
                        try await Task.sleep(for: .milliseconds(backoffMs))
                        backoffMs = min(250, backoffMs * 2)
                        continue
                    }
                    throw ModelStoreError.ioFailed("Could not acquire \(label): errno \(code).")
                }
                try Task.checkCancellation()
            } catch {
                _ = flock(fd, LOCK_UN)
                close(fd)
                throw error
            }
            return (fd, poolKey)
        } catch {
            FileLockPool.shared.release(path: poolKey)
            throw error
        }
    }

    private func withModelLock<T>(_ id: String, _ operation: () async throws -> T) async throws -> T {
        try Self.validateSinglePathComponent(id, label: "model ID")
        try Self.ensureDirectoryOrMissingIsNotSymlink(at: downloadsDirectory, label: ".downloads directory")
        let lockURL = downloadsDirectory.appending(path: "\(id).lock")
        let lock = try await Self.acquireExclusiveLock(at: lockURL, label: "model lock")
        defer {
            _ = flock(lock.fd, LOCK_UN)
            close(lock.fd)
            FileLockPool.shared.release(path: lock.poolKey)
        }
        return try await operation()
    }

    private func withStoreLock<T>(_ operation: () throws -> T) async throws -> T {
        let lock = try await Self.acquireExclusiveLock(at: lockFileURL, label: "store lock")
        defer {
            _ = flock(lock.fd, LOCK_UN)
            close(lock.fd)
            FileLockPool.shared.release(path: lock.poolKey)
        }
        return try operation()
    }

    // MARK: - Off-actor helpers & transfer tracking

    private final class FileTransferCounter: Sendable {
        private struct State: Sendable {
            var lastReceived: Int64
            var transferred: Int64 = 0
        }

        private let state: OSAllocatedUnfairLock<State>

        init(initialSize: Int64) {
            self.state = OSAllocatedUnfairLock(initialState: State(lastReceived: max(0, initialSize)))
        }

        func record(bytesReceived: Int64) {
            let clamped = max(0, bytesReceived)
            state.withLock { state in
                if clamped < state.lastReceived {
                    state.transferred += clamped
                    state.lastReceived = clamped
                } else {
                    state.transferred += (clamped - state.lastReceived)
                    state.lastReceived = clamped
                }
            }
        }

        var totalTransferred: Int64 {
            state.withLock { $0.transferred }
        }
    }

    private nonisolated static func runOffActor<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private nonisolated static func runOffActor<T: Sendable>(
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await Task.detached(priority: priority) {
            work()
        }.value
    }

    private nonisolated static func removeItemOffActor(at url: URL) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }.value
    }

    private nonisolated static func touchModificationDate(at url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    package nonisolated static func redactedPath(_ url: URL) -> String {
        LuttyLog.redactedPath(url)
    }

    private nonisolated static func ensureDirectoryOrMissingIsNotSymlink(at url: URL, label: String) throws {
        var info = stat()
        let st = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        if st == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw ModelStoreError.unsafePath("\(label) is not a regular directory: \(Self.redactedPath(url))")
            }
        } else if errno != ENOENT {
            throw ModelStoreError.ioFailed("Could not inspect \(label) at \(Self.redactedPath(url)): errno \(errno).")
        }
    }

    private nonisolated static func ensureRegularFileOrMissing(at url: URL, label: String) throws {
        var info = stat()
        let st = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        if st == 0 {
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw ModelStoreError.unsafePath("\(label) is not a regular file: \(Self.redactedPath(url))")
            }
        } else if errno != ENOENT {
            throw ModelStoreError.ioFailed("Could not inspect \(label) at \(Self.redactedPath(url)): errno \(errno).")
        }
    }

    // MARK: - Path & File safety helpers

    package static func validateSinglePathComponent(_ name: String, label: String) throws(ModelStoreError) {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0"),
              name != ".",
              name != ".." else {
            throw .unsafePath("Invalid \(label): '\(name)'.")
        }
    }

    package static func validateRelativePath(_ relativePath: String) throws(ModelStoreError) {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0") else {
            throw .unsafePath(relativePath)
        }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else {
            throw .unsafePath(relativePath)
        }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                throw .unsafePath(relativePath)
            }
        }
    }

    package nonisolated static func copyRegularFileAndHash(
        from sourceURL: URL,
        into rootDir: URL,
        relativePath: String
    ) throws -> (sha256: String, byteCount: Int64) {
        try validateRelativePath(relativePath)

        var rootInfo = stat()
        let rootStat = rootDir.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &rootInfo)
        }
        guard rootStat == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw ModelStoreError.unsafePath("Package root is not a regular directory: \(Self.redactedPath(rootDir))")
        }

        let components = relativePath.split(separator: "/").map(String.init)
        var current = rootDir
        for dirComponent in components.dropLast() {
            current = current.appending(path: dirComponent, directoryHint: .isDirectory)
            var info = stat()
            let st = current.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &info)
            }
            if st == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw ModelStoreError.unsafePath("Non-directory or symlink component in staging path: \(relativePath)")
                }
            } else if errno == ENOENT {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            } else {
                throw ModelStoreError.ioFailed("Could not inspect staging directory \(Self.redactedPath(current)): errno \(errno).")
            }
        }

        let destinationURL = current.appending(path: components.last!)
        let rootPrefix = rootDir.standardizedFileURL.path + "/"
        guard destinationURL.standardizedFileURL.path.hasPrefix(rootPrefix) else {
            throw ModelStoreError.unsafePath("Escapes package root: \(relativePath)")
        }

        let srcFD = sourceURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ModelStoreError.unsafePath("Source partial is a symlink: \(Self.redactedPath(sourceURL))")
            }
            throw ModelStoreError.ioFailed("Could not open verified partial at \(Self.redactedPath(sourceURL)): errno \(code).")
        }
        defer { close(srcFD) }
        var srcInfo = stat()
        guard fstat(srcFD, &srcInfo) == 0, (srcInfo.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Source partial is not a regular file: \(Self.redactedPath(sourceURL))")
        }

        let dstFD = destinationURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        }
        guard dstFD >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ModelStoreError.unsafePath("Destination staging file is a symlink: \(Self.redactedPath(destinationURL))")
            }
            if code == ENOSPC || code == EDQUOT {
                let available = (try? defaultAvailableDiskSpace(at: rootDir)) ?? 0
                throw ModelStoreError.insufficientDiskSpace(required: Int64(srcInfo.st_size), available: available)
            }
            throw ModelStoreError.ioFailed("Could not create staged file at \(Self.redactedPath(destinationURL)): errno \(code).")
        }
        defer { close(dstFD) }

        var hasher = SHA256()
        var totalBytes: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: hashChunkSize)
        while true {
            try Task.checkCancellation()
            let readCount = Darwin.read(srcFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw ModelStoreError.ioFailed("Read failed while assembling \(relativePath): errno \(errno).")
            }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: readCount))
            }
            var written = 0
            while written < readCount {
                let writeCount = buffer.withUnsafeBytes { raw in
                    Darwin.write(dstFD, raw.baseAddress!.advanced(by: written), readCount - written)
                }
                if writeCount < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    if code == ENOSPC || code == EDQUOT {
                        let available = (try? defaultAvailableDiskSpace(at: rootDir)) ?? 0
                        throw ModelStoreError.insufficientDiskSpace(required: Int64(srcInfo.st_size), available: available)
                    }
                    throw ModelStoreError.ioFailed("Write failed while assembling \(relativePath): errno \(code).")
                }
                written += writeCount
            }
            totalBytes += Int64(readCount)
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, totalBytes)
    }

    // MARK: - Hashing & Tree Digest

    package nonisolated static func sha256AndByteCount(of fileURL: URL) throws -> (sha256: String, byteCount: Int64) {
        let fd = fileURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ModelStoreError.unsafePath("Refused to hash symlink: \(Self.redactedPath(fileURL))")
            }
            throw ModelStoreError.ioFailed("Could not open file for hashing at \(Self.redactedPath(fileURL)): errno \(code).")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Expected regular file for hashing: \(Self.redactedPath(fileURL))")
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: hashChunkSize)
        var total: Int64 = 0

        while true {
            try Task.checkCancellation()
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw ModelStoreError.ioFailed("Read failed while hashing \(Self.redactedPath(fileURL)): errno \(errno).")
            }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
            }
            total += Int64(count)
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, total)
    }

    package static func computeTreeDigest(at directory: URL) throws -> String {
        var files: [(relativePath: String, url: URL)] = []
        try collectRegularFiles(in: directory, prefix: "", into: &files)
        files.sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }

        var hasher = SHA256()
        for entry in files {
            let (fileDigest, _) = try sha256AndByteCount(of: entry.url)
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(fileDigest.utf8))
            hasher.update(data: Data([10]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    package static func computeInstallationTreeDigest(at installDir: URL) throws -> String {
        let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
        var files: [(relativePath: String, url: URL)] = []
        try collectRegularFiles(in: compiledDir, prefix: "", into: &files)

        let assetsDir = installDir.appending(path: "assets", directoryHint: .isDirectory)
        var assetsInfo = stat()
        let assetsStat = assetsDir.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &assetsInfo)
        }
        if assetsStat == 0 {
            guard (assetsInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw ModelStoreError.unsafePath("Expected regular assets/ directory at \(Self.redactedPath(assetsDir)).")
            }
            try collectRegularFiles(in: assetsDir, prefix: "assets", into: &files)
        } else if errno != ENOENT {
            throw ModelStoreError.ioFailed("Could not inspect assets/ at \(Self.redactedPath(assetsDir)): errno \(errno).")
        }

        files.sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }
        var hasher = SHA256()
        for entry in files {
            let (fileDigest, _) = try sha256AndByteCount(of: entry.url)
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(fileDigest.utf8))
            hasher.update(data: Data([10]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func collectRegularFiles(
        in directory: URL,
        prefix: String,
        into results: inout [(relativePath: String, url: URL)]
    ) throws {
        var dirInfo = stat()
        let dirStat = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &dirInfo)
        }
        guard dirStat == 0, (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw ModelStoreError.unsafePath("Expected regular directory at \(Self.redactedPath(directory)).")
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        for name in names {
            let child = directory.appending(path: name)
            var info = stat()
            let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return lstat(path, &info)
            }
            guard st == 0 else {
                throw ModelStoreError.ioFailed("Could not inspect \(Self.redactedPath(child)): errno \(errno).")
            }
            let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                results.append((relativePath: relative, url: child))
            case S_IFDIR:
                try collectRegularFiles(in: child, prefix: relative, into: &results)
            default:
                throw ModelStoreError.unsafePath("Unexpected non-regular entry in compiled tree: \(relative)")
            }
        }
    }

    package static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    // MARK: - Low-level file helpers

    package nonisolated static func syncFileDescriptor(_ fd: Int32, label: String) throws {
        while true {
            if fcntl(fd, F_FULLFSYNC) == 0 {
                return
            }
            let code = errno
            if code == EINTR { continue }
            if code == ENOTSUP || code == EINVAL || code == ENOTTY {
                break
            }
            throw ModelStoreError.ioFailed("Could not sync \(label): errno \(code).")
        }
        while true {
            if Darwin.fsync(fd) == 0 {
                return
            }
            let code = errno
            if code == EINTR { continue }
            throw ModelStoreError.ioFailed("Could not sync \(label): errno \(code).")
        }
    }

    private nonisolated static func syncDirectory(at url: URL, label: String) throws {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw ModelStoreError.ioFailed("Could not open directory \(label) for sync at \(Self.redactedPath(url)): errno \(errno).")
        }
        defer { close(fd) }
        try syncFileDescriptor(fd, label: label)
    }

    private static func readRegularFileNoFollow(_ url: URL, maxBytes: Int) throws -> Data {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ModelStoreError.unsafePath("Refused to read symlink at \(Self.redactedPath(url)).")
            }
            throw ModelStoreError.ioFailed("Could not open \(Self.redactedPath(url)): errno \(code).")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Expected regular file at \(Self.redactedPath(url)).")
        }
        guard info.st_size <= maxBytes else {
            throw ModelStoreError.ioFailed("File at \(Self.redactedPath(url)) exceeds \(maxBytes) byte limit.")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count <= maxBytes {
            let count = Darwin.read(fd, &buffer, min(buffer.count, maxBytes + 1 - data.count))
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw ModelStoreError.ioFailed("Read failed at \(Self.redactedPath(url)): errno \(errno).")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw ModelStoreError.ioFailed("File at \(Self.redactedPath(url)) exceeds \(maxBytes) byte limit.")
    }

    private static func writeAtomicFile(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        }
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ModelStoreError.unsafePath("Temporary file path is a symlink: \(Self.redactedPath(tempURL)).")
            }
            if code == ENOSPC || code == EDQUOT {
                let available = (try? defaultAvailableDiskSpace(at: parent)) ?? 0
                throw ModelStoreError.insufficientDiskSpace(required: Int64(data.count), available: available)
            }
            throw ModelStoreError.ioFailed("Could not create temporary file at \(Self.redactedPath(tempURL)): errno \(code).")
        }
        var closed = false
        defer {
            if !closed { close(fd) }
            try? FileManager.default.removeItem(at: tempURL)
        }

        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    if code == ENOSPC || code == EDQUOT {
                        let available = (try? defaultAvailableDiskSpace(at: parent)) ?? 0
                        throw ModelStoreError.insufficientDiskSpace(required: Int64(data.count), available: available)
                    }
                    throw ModelStoreError.ioFailed("Write failed at \(Self.redactedPath(tempURL)): errno \(code).")
                }
                written += count
            }
        }
        try syncFileDescriptor(fd, label: destination.lastPathComponent)
        close(fd)
        closed = true

        try renameAtomically(from: tempURL, to: destination)
        try syncDirectory(at: parent, label: parent.lastPathComponent)
    }

    private static func renameAtomically(from source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { errno = EINVAL; return Int32(-1) }
                return Darwin.rename(src, dst)
            }
        }
        guard result == 0 else {
            throw ModelStoreError.ioFailed("Atomic rename from \(Self.redactedPath(source)) to \(Self.redactedPath(destination)) failed: errno \(errno).")
        }
    }

    private nonisolated static func regularFileSize(at url: URL) -> Int64? {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        guard result == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    private nonisolated static func directoryByteCount(at directory: URL) -> Int64 {
        var info = stat()
        let st = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        guard st == 0 else { return 0 }
        if (info.st_mode & S_IFMT) == S_IFREG {
            return Int64(info.st_size)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return 0 }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        var total: Int64 = 0
        for name in names {
            total += directoryByteCount(at: directory.appending(path: name))
        }
        return total
    }
}
