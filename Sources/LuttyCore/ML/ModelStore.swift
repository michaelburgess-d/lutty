import CoreML
import CryptoKit
import Darwin
import Foundation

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
    case unsafePath(String)
    case compilationFailed(modelID: String, component: String, reason: String)
    case downloadFailed(modelID: String, reason: String)
    case ioFailed(String)

    package var cliErrorCode: String {
        switch self {
        case .modelNotFound: "E_MODEL_NOT_FOUND"
        case .notRemovable: "E_MODEL_NOT_REMOVABLE"
        case .checksumMismatch, .sizeMismatch, .verificationFailed, .unsafePath: "E_MODEL_CHECKSUM"
        case .offline: "E_MODEL_OFFLINE"
        case .unsupportedPlatform: "E_MODEL_UNSUPPORTED"
        case .untrustedHost: "E_MODEL_UNTRUSTED_HOST"
        case .insufficientDiskSpace: "E_DISK_SPACE"
        case .missingModel: "E_MODEL_MISSING"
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
    case corrupt(reason: String)

    package var name: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .partial: "partial"
        case .installed: "installed"
        case .corrupt: "corrupt"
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
}

package struct ModelDiskUsage: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package let modelID: String
        package let installedBytes: Int64
        package let partialBytes: Int64
    }

    package let entries: [Entry]
    package let totalInstalledBytes: Int64
    package let totalPartialBytes: Int64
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
}

package actor ModelStore {
    package static let shared = ModelStore()
    package static let diskHeadroomBytes: Int64 = 256 * 1024 * 1024
    private static let hashChunkSize = 1024 * 1024

    package nonisolated let rootDirectory: URL
    private let manifest: [ModelDescriptor]
    private let transport: any ModelDownloadTransport
    private let compiler: @Sendable (URL) async throws -> URL
    private let freeDiskSpace: @Sendable (URL) throws -> Int64
    private let isOffline: @Sendable () -> Bool
    private let currentMacOSVersion: @Sendable () -> OperatingSystemVersion
    private let isAppleSilicon: @Sendable () -> Bool

    private var activeInstalls: Set<String> = []

    package static func defaultRootDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["LUTTY_MODELS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return appSupport.appending(path: "Lutty/Models", directoryHint: .isDirectory).standardizedFileURL
    }

    package static func defaultCompileModel(at packageURL: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try await MLModel.compileModel(at: packageURL)
        }.value
    }

    package static func defaultAvailableDiskSpace(at directory: URL) throws -> Int64 {
        var candidate = directory.resolvingSymlinksInPath()
        let fm = FileManager.default
        while !fm.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent == candidate { break }
            candidate = parent
        }
        let values = try candidate.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        let important = values.volumeAvailableCapacityForImportantUsage
        let standard = values.volumeAvailableCapacity.map(Int64.init)
        if let important, important > 0 {
            return important
        }
        if let standard {
            return standard
        }
        if let important {
            return important
        }
        throw ModelStoreError.ioFailed("Could not determine available disk space for \(directory.path).")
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

    package static func requiredDiskSpace(for downloadBytes: Int64) -> Int64 {
        // Plan 00 formula: max(2.5 * totalDownloadBytes, totalDownloadBytes + totalInstalledBytes) + 256 MiB
        // (with compiled size ~= download size, 2.5 * downloadBytes dominates).
        let scaled = ((downloadBytes * 5) + 1) / 2
        return scaled + diskHeadroomBytes
    }

    package init(
        rootDirectory: URL? = nil,
        manifest: [ModelDescriptor] = ModelManifest.models,
        transport: any ModelDownloadTransport = URLSessionModelTransport(),
        compiler: @escaping @Sendable (URL) async throws -> URL = ModelStore.defaultCompileModel,
        freeDiskSpace: @escaping @Sendable (URL) throws -> Int64 = ModelStore.defaultAvailableDiskSpace,
        isOffline: @escaping @Sendable () -> Bool = ModelStore.defaultIsOffline,
        currentMacOSVersion: @escaping @Sendable () -> OperatingSystemVersion = { ProcessInfo.processInfo.operatingSystemVersion },
        isAppleSilicon: @escaping @Sendable () -> Bool = ModelStore.defaultIsAppleSilicon
    ) {
        self.rootDirectory = (rootDirectory ?? Self.defaultRootDirectory()).standardizedFileURL
        self.manifest = manifest
        self.transport = transport
        self.compiler = compiler
        self.freeDiskSpace = freeDiskSpace
        self.isOffline = isOffline
        self.currentMacOSVersion = currentMacOSVersion
        self.isAppleSilicon = isAppleSilicon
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

    package func status(for id: String) -> ModelStatus {
        guard let model = descriptor(for: id),
              case .download(let package) = model.delivery else {
            return .notInstalled
        }

        let modelDir = modelDirectory(id: id)
        let activeURL = activePointerURL(id: id)

        if FileManager.default.fileExists(atPath: activeURL.path) {
            do {
                let pointer = try readActivePointer(id: id)
                try Self.validateSinglePathComponent(pointer.version, label: "version")
                let versionDir = modelDir.appending(path: pointer.version, directoryHint: .isDirectory)
                let receiptURL = versionDir.appending(path: "receipt.json")
                let noticeURL = versionDir.appending(path: "NOTICE.txt")
                let compiledDir = versionDir.appending(path: "compiled", directoryHint: .isDirectory)

                guard FileManager.default.fileExists(atPath: receiptURL.path) else {
                    return .corrupt(reason: "Missing receipt.json for version \(pointer.version).")
                }
                let receipt = try readReceipt(at: receiptURL)
                guard receipt.modelID == id, receipt.version == pointer.version else {
                    return .corrupt(reason: "Receipt metadata does not match active version \(pointer.version).")
                }
                guard FileManager.default.fileExists(atPath: noticeURL.path) else {
                    return .corrupt(reason: "Missing NOTICE.txt for version \(pointer.version).")
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: compiledDir.path, isDirectory: &isDir), isDir.boolValue else {
                    return .corrupt(reason: "Missing compiled/ directory for version \(pointer.version).")
                }
                for component in package.components {
                    let componentURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
                    var compDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: componentURL.path, isDirectory: &compDir), compDir.boolValue else {
                        return .corrupt(reason: "Missing compiled component '\(component.name).mlmodelc'.")
                    }
                }
                return .installed(version: pointer.version)
            } catch {
                return .corrupt(reason: error.localizedDescription)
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

    package func installedVersion(for id: String) -> String? {
        if case .installed(let version) = status(for: id) {
            return version
        }
        return nil
    }

    package func installedBytes(for id: String) -> Int64 {
        directoryByteCount(at: modelDirectory(id: id))
    }

    package func noticeURL(for id: String) -> URL? {
        guard case .installed(let version) = status(for: id) else { return nil }
        let url = versionDirectory(id: id, version: version).appending(path: "NOTICE.txt")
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
        guard FileManager.default.fileExists(atPath: activePointerURL(id: id).path) else {
            throw ModelStoreError.missingModel("Model '\(id)' is not installed. Run: lutty-cli models fetch \(id)")
        }
        let pointer = try readActivePointer(id: id)
        try Self.validateSinglePathComponent(pointer.version, label: "version")
        let url = versionDirectory(id: id, version: pointer.version)
            .appending(path: "compiled", directoryHint: .isDirectory)
            .appending(path: "\(component).mlmodelc", directoryHint: .isDirectory)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled component '\(component).mlmodelc'.")
        }
        return url
    }

    package func diskUsage() -> ModelDiskUsage {
        var entries: [ModelDiskUsage.Entry] = []
        var totalInstalled: Int64 = 0
        var totalPartial: Int64 = 0

        for model in manifest {
            guard case .download(let package) = model.delivery else { continue }
            let installed = directoryByteCount(at: modelDirectory(id: model.id))
            let partial = partialBytes(for: model.id, version: package.version)
            entries.append(.init(modelID: model.id, installedBytes: installed, partialBytes: partial))
            totalInstalled += installed
            totalPartial += partial
        }

        return ModelDiskUsage(
            entries: entries,
            totalInstalledBytes: totalInstalled,
            totalPartialBytes: totalPartial
        )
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

        // Wait if another in-process task is already installing the same model.
        while activeInstalls.contains(id) {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(25))
        }
        activeInstalls.insert(id)
        defer { activeInstalls.remove(id) }

        let previousVersion: String?
        switch status(for: id) {
        case .installed(let existingVersion):
            previousVersion = existingVersion
            if !force && existingVersion == package.version {
                if (try? verify(id)) != nil {
                    let versionDir = versionDirectory(id: id, version: existingVersion)
                    let receipt = try? readReceipt(at: versionDir.appending(path: "receipt.json"))
                    return ModelInstallResult(
                        modelID: id,
                        version: existingVersion,
                        action: .alreadyInstalled,
                        downloadedBytes: 0,
                        installedBytes: receipt?.installedBytes ?? directoryByteCount(at: versionDir),
                        compileMilliseconds: 0,
                        path: versionDir
                    )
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

        // 2. Validate manifest paths, names, notice text, and URLs before touching disk or network.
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

        // 3. Offline preflight (before transport)
        if isOffline() {
            throw ModelStoreError.offline("Offline mode is enabled (LUTTY_OFFLINE=1); cannot download model '\(id)'.")
        }

        // 4. Disk space preflight
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let requiredBytes = Self.requiredDiskSpace(for: totalBytes)
        let availableBytes = try freeDiskSpace(rootDirectory)
        if availableBytes < requiredBytes {
            throw ModelStoreError.insufficientDiskSpace(required: requiredBytes, available: availableBytes)
        }

        // 5. Download and verify each file into .downloads/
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

                var alreadyVerified = false
                if let existingSize = regularFileSize(at: partialURL) {
                    if existingSize > file.byteCount {
                        try? FileManager.default.removeItem(at: partialURL)
                    } else if existingSize == file.byteCount {
                        if let (digest, size) = try? Self.sha256AndByteCount(of: partialURL),
                           size == file.byteCount,
                           Self.constantTimeEquals(digest, file.sha256) {
                            alreadyVerified = true
                        } else {
                            try? FileManager.default.removeItem(at: partialURL)
                        }
                    }
                }

                if !alreadyVerified {
                    let sizeBefore = regularFileSize(at: partialURL) ?? 0
                    let baseBytes = completedBytes
                    guard let fileURL = URL(string: file.url) else {
                        throw ModelStoreError.untrustedHost(file.url)
                    }
                    do {
                        try await transport.download(
                            url: fileURL,
                            to: partialURL,
                            expectedBytes: file.byteCount
                        ) { fileProgress in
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

                    let sizeAfter = regularFileSize(at: partialURL) ?? 0
                    if sizeAfter > sizeBefore {
                        downloadedThisRun += (sizeAfter - sizeBefore)
                    }

                    progress?(ModelInstallProgress(
                        modelID: id,
                        stage: .verifying,
                        bytesDownloaded: completedBytes + file.byteCount,
                        totalBytes: totalBytes,
                        componentName: component.name,
                        fileIndex: currentFileNumber,
                        totalFiles: totalFiles
                    ))

                    let (actualDigest, actualSize) = try Self.sha256AndByteCount(of: partialURL)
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

        // 6. Assemble packages in .staging/<id>-<version>-<uuid>/ and compile.
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let stagingDir = stagingDirectory.appending(
            path: "\(id)-\(package.version)-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let compiledDir = stagingDir.appending(path: "compiled", directoryHint: .isDirectory)
        var committed = false
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: stagingDir)
            }
        }

        try FileManager.default.createDirectory(at: compiledDir, withIntermediateDirectories: true)

        progress?(ModelInstallProgress(
            modelID: id, stage: .assembling, bytesDownloaded: totalBytes, totalBytes: totalBytes,
            componentName: nil, fileIndex: totalFiles, totalFiles: totalFiles
        ))

        for entry in verifiedPartials {
            try Task.checkCancellation()
            let packageRoot = stagingDir.appending(path: entry.component.packageName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
            try Self.copyRegularFile(
                from: entry.partialURL,
                into: packageRoot,
                relativePath: entry.file.relativePath
            )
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
                throw ModelStoreError.compilationFailed(
                    modelID: id,
                    component: component.name,
                    reason: error.localizedDescription
                )
            }
            let targetCompiledURL = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
            do {
                if FileManager.default.fileExists(atPath: targetCompiledURL.path) {
                    try FileManager.default.removeItem(at: targetCompiledURL)
                }
                try FileManager.default.moveItem(at: compiledTempURL, to: targetCompiledURL)
            } catch {
                try? FileManager.default.removeItem(at: compiledTempURL)
                throw ModelStoreError.ioFailed("Could not place compiled model '\(component.name).mlmodelc': \(error.localizedDescription)")
            }
            // Reclaim staging .mlpackage space immediately after compilation.
            try? FileManager.default.removeItem(at: stagedPackageURL)
        }
        let compileElapsed = compileStart.duration(to: .now)
        let compileMilliseconds = Int(
            compileElapsed.components.seconds * 1000
                + compileElapsed.components.attoseconds / 1_000_000_000_000_000
        )

        // 7. Write NOTICE.txt and receipt.json
        let noticeURL = stagingDir.appending(path: "NOTICE.txt")
        try Self.writeAtomicFile(Data(noticeText.utf8), to: noticeURL)

        let treeDigest = try Self.computeTreeDigest(at: compiledDir)
        let installedBytes = directoryByteCount(at: compiledDir) + (regularFileSize(at: noticeURL) ?? 0)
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

        // 8. Atomic commit under store-wide POSIX flock
        progress?(ModelInstallProgress(
            modelID: id, stage: .installing, bytesDownloaded: totalBytes, totalBytes: totalBytes,
            componentName: nil, fileIndex: nil, totalFiles: totalFiles
        ))

        let finalVersionDir = versionDirectory(id: id, version: package.version)
        try await withStoreLock {
            let modelDir = modelDirectory(id: id)
            try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

            var backupDir: URL?
            if FileManager.default.fileExists(atPath: finalVersionDir.path) {
                let backup = stagingDirectory.appending(path: "replaced-\(UUID().uuidString)", directoryHint: .isDirectory)
                try Self.renameAtomically(from: finalVersionDir, to: backup)
                backupDir = backup
            }

            do {
                try Self.renameAtomically(from: stagingDir, to: finalVersionDir)
                committed = true
                let activeData = try encoder.encode(ActiveModelPointer(version: package.version))
                try Self.writeAtomicFile(activeData, to: activePointerURL(id: id))
            } catch {
                if let backup = backupDir, !FileManager.default.fileExists(atPath: finalVersionDir.path) {
                    try? Self.renameAtomically(from: backup, to: finalVersionDir)
                }
                throw error
            }

            if let backup = backupDir {
                try? FileManager.default.removeItem(at: backup)
            }
            // Remove partials for this installed version.
            for entry in verifiedPartials {
                try? FileManager.default.removeItem(at: entry.partialURL)
            }
            // Prune previous version directory after upgrade.
            if let old = previousVersion, old != package.version {
                try? FileManager.default.removeItem(at: versionDirectory(id: id, version: old))
            }
        }

        let action: ModelInstallResult.Action = if let previousVersion, previousVersion != package.version {
            .upgraded
        } else {
            .installed
        }

        return ModelInstallResult(
            modelID: id,
            version: package.version,
            action: action,
            downloadedBytes: downloadedThisRun,
            installedBytes: installedBytes,
            compileMilliseconds: compileMilliseconds,
            path: finalVersionDir
        )
    }

    package func remove(_ id: String) async throws -> ModelRemoveResult {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.notRemovable(
                "Model '\(id)' is \(model.delivery.name)-managed and cannot be removed."
            )
        }

        return try await withStoreLock {
            let modelDir = modelDirectory(id: id)
            let version = (try? readActivePointer(id: id))?.version
            var freed: Int64 = directoryByteCount(at: modelDir)
            if FileManager.default.fileExists(atPath: modelDir.path) {
                try FileManager.default.removeItem(at: modelDir)
            }

            var versionsToClean: Set<String> = [package.version]
            if let version { versionsToClean.insert(version) }
            for v in versionsToClean {
                for file in partialFiles(for: id, version: v) {
                    freed += regularFileSize(at: file) ?? 0
                    try? FileManager.default.removeItem(at: file)
                }
            }

            return ModelRemoveResult(modelID: id, version: version, freedBytes: freed)
        }
    }

    package func verify(_ id: String) throws -> ModelVerificationResult {
        guard let model = descriptor(for: id) else {
            throw ModelStoreError.modelNotFound(id)
        }
        guard case .download(let package) = model.delivery else {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Model '\(id)' is not managed by ModelStore.")
        }

        let activeURL = activePointerURL(id: id)
        guard FileManager.default.fileExists(atPath: activeURL.path) else {
            throw ModelStoreError.missingModel("Model '\(id)' is not installed. Run: lutty-cli models fetch \(id)")
        }

        let pointer: ActiveModelPointer
        do {
            pointer = try readActivePointer(id: id)
            try Self.validateSinglePathComponent(pointer.version, label: "version")
        } catch let error as ModelStoreError {
            throw error
        } catch {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Corrupt active.json: \(error.localizedDescription)")
        }

        let versionDir = versionDirectory(id: id, version: pointer.version)
        let receiptURL = versionDir.appending(path: "receipt.json")
        let receipt: ModelReceipt
        do {
            receipt = try readReceipt(at: receiptURL)
        } catch {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing or unreadable receipt.json.")
        }

        guard receipt.modelID == id, receipt.version == pointer.version else {
            throw ModelStoreError.verificationFailed(
                modelID: id,
                reason: "Receipt identifies '\(receipt.modelID)' version '\(receipt.version)', expected '\(id)' version '\(pointer.version)'."
            )
        }

        // Verify receipt's file digests match the pinned manifest.
        var expectedDigests: [String: String] = [:]
        for component in package.components {
            for file in component.files {
                expectedDigests["\(component.packageName)/\(file.relativePath)"] = file.sha256
            }
        }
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

        // Verify NOTICE.txt is a non-empty regular file (no symlinks).
        let noticeURL = versionDir.appending(path: "NOTICE.txt")
        guard let noticeData = try? Self.readRegularFileNoFollow(noticeURL, maxBytes: 1024 * 1024),
              let noticeText = String(data: noticeData, encoding: .utf8),
              !noticeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelStoreError.verificationFailed(modelID: id, reason: "NOTICE.txt is missing or unreadable.")
        }

        // Verify all expected compiled components exist.
        let compiledDir = versionDir.appending(path: "compiled", directoryHint: .isDirectory)
        for component in package.components {
            let componentDir = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: componentDir.path, isDirectory: &isDir), isDir.boolValue else {
                throw ModelStoreError.verificationFailed(modelID: id, reason: "Missing compiled component '\(component.name).mlmodelc'.")
            }
        }

        // Recompute tree digest over compiled/ and compare against receipt.
        let actualTreeDigest = try Self.computeTreeDigest(at: compiledDir)
        guard Self.constantTimeEquals(actualTreeDigest, receipt.treeDigest) else {
            throw ModelStoreError.checksumMismatch(
                modelID: id,
                file: "compiled/",
                expected: receipt.treeDigest,
                actual: actualTreeDigest
            )
        }

        return ModelVerificationResult(modelID: id, version: pointer.version, valid: true, reason: nil)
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

    private func versionDirectory(id: String, version: String) -> URL {
        modelDirectory(id: id).appending(path: version, directoryHint: .isDirectory)
    }

    private func partialFileURL(id: String, version: String, component: String, fileIndex: Int) -> URL {
        downloadsDirectory.appending(path: "\(id)-\(version)-\(component)-\(fileIndex).partial")
    }

    private func partialFiles(for id: String, version: String) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: downloadsDirectory,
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

    private func partialBytes(for id: String, version: String) -> Int64 {
        partialFiles(for: id, version: version).reduce(0) { $0 + (regularFileSize(at: $1) ?? 0) }
    }

    private func readActivePointer(id: String) throws -> ActiveModelPointer {
        let data = try Self.readRegularFileNoFollow(activePointerURL(id: id), maxBytes: 16 * 1024)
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

    // MARK: - Locking

    private func withStoreLock<T>(_ operation: () throws -> T) async throws -> T {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let fd = lockFileURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        }
        guard fd >= 0 else {
            throw ModelStoreError.ioFailed("Could not open store lock at \(lockFileURL.path): errno \(errno).")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Store lock path is not a regular file: \(lockFileURL.path).")
        }

        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EWOULDBLOCK || code == EAGAIN {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            throw ModelStoreError.ioFailed("Could not acquire store lock: errno \(code).")
        }
        defer { _ = flock(fd, LOCK_UN) }

        return try operation()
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

    private static func copyRegularFile(from sourceURL: URL, into rootDir: URL, relativePath: String) throws {
        try validateRelativePath(relativePath)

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
                throw ModelStoreError.ioFailed("Could not inspect staging directory \(current.path): errno \(errno).")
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
            throw ModelStoreError.ioFailed("Could not open verified partial at \(sourceURL.path): errno \(errno).")
        }
        defer { close(srcFD) }
        var srcInfo = stat()
        guard fstat(srcFD, &srcInfo) == 0, (srcInfo.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Source partial is not a regular file: \(sourceURL.path)")
        }

        let dstFD = destinationURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        }
        guard dstFD >= 0 else {
            throw ModelStoreError.ioFailed("Could not create staged file at \(destinationURL.path): errno \(errno).")
        }
        defer { close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: hashChunkSize)
        while true {
            try Task.checkCancellation()
            let readCount = Darwin.read(srcFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw ModelStoreError.ioFailed("Read failed while assembling \(relativePath): errno \(errno).")
            }
            var written = 0
            while written < readCount {
                let writeCount = buffer.withUnsafeBytes { raw in
                    Darwin.write(dstFD, raw.baseAddress!.advanced(by: written), readCount - written)
                }
                if writeCount < 0 {
                    if errno == EINTR { continue }
                    throw ModelStoreError.ioFailed("Write failed while assembling \(relativePath): errno \(errno).")
                }
                written += writeCount
            }
        }
    }

    // MARK: - Hashing & Tree Digest

    package static func sha256AndByteCount(of fileURL: URL) throws -> (sha256: String, byteCount: Int64) {
        let fd = fileURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw ModelStoreError.ioFailed("Could not open file for hashing at \(fileURL.path): errno \(errno).")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Expected regular file for hashing: \(fileURL.path)")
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
                throw ModelStoreError.ioFailed("Read failed while hashing \(fileURL.path): errno \(errno).")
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
            throw ModelStoreError.unsafePath("Expected regular directory at \(directory.path).")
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
                throw ModelStoreError.ioFailed("Could not inspect \(child.path): errno \(errno).")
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

    private static func readRegularFileNoFollow(_ url: URL, maxBytes: Int) throws -> Data {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw ModelStoreError.ioFailed("Could not open \(url.path): errno \(errno).")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Expected regular file at \(url.path).")
        }
        guard info.st_size <= maxBytes else {
            throw ModelStoreError.ioFailed("File at \(url.path) exceeds \(maxBytes) byte limit.")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count <= maxBytes {
            let count = Darwin.read(fd, &buffer, min(buffer.count, maxBytes + 1 - data.count))
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw ModelStoreError.ioFailed("Read failed at \(url.path): errno \(errno).")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw ModelStoreError.ioFailed("File at \(url.path) exceeds \(maxBytes) byte limit.")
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
            throw ModelStoreError.ioFailed("Could not create temporary file at \(tempURL.path): errno \(errno).")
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
                    if errno == EINTR { continue }
                    throw ModelStoreError.ioFailed("Write failed at \(tempURL.path): errno \(errno).")
                }
                written += count
            }
        }
        _ = fsync(fd)
        close(fd)
        closed = true

        try renameAtomically(from: tempURL, to: destination)
    }

    private static func renameAtomically(from source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { errno = EINVAL; return Int32(-1) }
                return Darwin.rename(src, dst)
            }
        }
        guard result == 0 else {
            throw ModelStoreError.ioFailed("Atomic rename from \(source.path) to \(destination.path) failed: errno \(errno).")
        }
    }

    private func regularFileSize(at url: URL) -> Int64? {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        guard result == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    private func directoryByteCount(at directory: URL) -> Int64 {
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
