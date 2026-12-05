import Foundation
import LuttyCore

enum ModelCommands {
    static func list(_ command: Invocation) async throws -> [String: Any] {
        let statusFilter = try command.choice(
            command["status"] ?? "all",
            from: ["installed", "available", "bundled", "system", "all"],
            label: "status"
        )
        let store = ModelStore()
        let usage = await store.diskUsage()
        let usageByID = Dictionary(uniqueKeysWithValues: usage.entries.map { ($0.modelID, $0) })

        var models: [[String: Any]] = []
        for model in ModelManifest.models {
            if let feature = command["feature"], !model.features.contains(feature) { continue }
            let delivery = model.delivery.name

            switch model.delivery {
            case .bundled(let resource):
                if statusFilter == "system" { continue }
                let available = ModelInventory.isAvailable(model)
                if (statusFilter == "available" || statusFilter == "installed") && !available { continue }
                models.append([
                    "id": model.id,
                    "displayName": model.displayName,
                    "features": model.features,
                    "delivery": delivery,
                    "status": delivery,
                    "available": available,
                    "version": resource.version,
                    "fileName": resource.fileName,
                    "bundledBytes": resource.byteCount,
                    "sha256": resource.sha256,
                    "license": [
                        "spdx": resource.license.spdx,
                        "upstreamURL": resource.license.upstreamURL,
                        "noticeFile": resource.license.noticeFile,
                    ],
                ])

            case .system:
                if statusFilter == "bundled" || statusFilter == "installed" { continue }
                let available = ModelInventory.isAvailable(model)
                if statusFilter == "available" && !available { continue }
                models.append([
                    "id": model.id,
                    "displayName": model.displayName,
                    "features": model.features,
                    "delivery": delivery,
                    "status": delivery,
                    "available": available,
                ])

            case .download(let package):
                if statusFilter == "bundled" || statusFilter == "system" { continue }
                let modelStatus = await store.status(for: model.id)
                let installedVersion: String?
                if case .installed(let version) = modelStatus {
                    installedVersion = version
                } else {
                    installedVersion = nil
                }
                let available = installedVersion != nil
                if (statusFilter == "installed" || statusFilter == "available") && !available { continue }

                let support = await store.platformSupport(for: model.id)
                let entryUsage = usageByID[model.id]
                var row: [String: Any] = [
                    "id": model.id,
                    "displayName": model.displayName,
                    "features": model.features,
                    "delivery": delivery,
                    "status": modelStatus.name,
                    "available": available,
                    "version": package.version,
                    "installedVersion": installedVersion ?? NSNull(),
                    "weightClass": package.weightClass.rawValue,
                    "minMacOS": package.minMacOS,
                    "requiresAppleSilicon": package.requiresAppleSilicon,
                    "supported": support.supported,
                    "unsupportedReason": support.reason ?? NSNull(),
                    "downloadBytes": package.downloadBytes,
                    "installedBytes": entryUsage?.installedBytes ?? 0,
                    "partialBytes": entryUsage?.partialBytes ?? 0,
                    "components": package.components.map(\.name),
                    "license": [
                        "spdx": package.license.spdx,
                        "copyright": package.license.copyright,
                        "upstreamURL": package.license.upstreamURL,
                        "noticeID": package.license.noticeID ?? model.id,
                    ],
                ]
                if case .corrupt(let reason) = modelStatus {
                    row["corruptReason"] = reason
                }
                models.append(row)
            }
        }

        return [
            "modelsDirectory": store.rootDirectory.path,
            "totalInstalledBytes": usage.totalInstalledBytes,
            "totalPartialBytes": usage.totalPartialBytes,
            "models": models,
        ]
    }

    static func fetch(_ command: Invocation) async throws -> [String: Any] {
        let all = command["all"] != nil
        let force = command["force"] != nil
        guard all == command.arguments.isEmpty else {
            throw CLIError.usage(command.command.usage)
        }

        let targets: [ModelDescriptor]
        if all {
            targets = ModelManifest.models.filter {
                if case .download = $0.delivery { return true }
                return false
            }
        } else {
            targets = try resolveUniqueModels(command.arguments)
        }

        let store = ModelStore()
        let reporter = StderrProgressReporter()
        var fetched: [[String: Any]] = []
        var skipped: [[String: String]] = []

        for model in targets {
            switch model.delivery {
            case .bundled, .system:
                skipped.append(["id": model.id, "reason": model.delivery.name])
            case .download:
                do {
                    let result = try await store.install(model.id, force: force) { progress in
                        reporter.report(progress)
                    }
                    fetched.append([
                        "id": result.modelID,
                        "version": result.version,
                        "action": result.action.rawValue,
                        "downloadedBytes": result.downloadedBytes,
                        "installedBytes": result.installedBytes,
                        "compileMilliseconds": result.compileMilliseconds,
                        "path": result.path.path,
                    ])
                } catch let error as ModelStoreError {
                    throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
                }
            }
        }

        return [
            "fetched": fetched,
            "skipped": skipped,
            "failures": [] as [[String: Any]],
        ]
    }

    static func remove(_ command: Invocation) async throws -> [String: Any] {
        let all = command["all"] != nil
        guard all == command.arguments.isEmpty else {
            throw CLIError.usage(command.command.usage)
        }

        let store = ModelStore()
        let targets: [ModelDescriptor]
        if all {
            var removable: [ModelDescriptor] = []
            for model in ModelManifest.models {
                guard case .download = model.delivery else { continue }
                if await store.status(for: model.id) != .notInstalled {
                    removable.append(model)
                }
            }
            targets = removable
        } else {
            targets = try resolveUniqueModels(command.arguments)
        }

        var removed: [[String: Any]] = []
        var totalFreed: Int64 = 0
        for model in targets {
            do {
                let result = try await store.remove(model.id)
                totalFreed += result.freedBytes
                removed.append([
                    "id": result.modelID,
                    "version": result.version ?? NSNull(),
                    "freedBytes": result.freedBytes,
                ])
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }
        }

        return [
            "removed": removed,
            "freedBytes": totalFreed,
        ]
    }

    static func verify(_ command: Invocation) async throws -> [String: Any] {
        let store = ModelStore()
        let models: [ModelDescriptor]
        if command.arguments.isEmpty {
            var selected: [ModelDescriptor] = []
            for model in ModelManifest.models {
                switch model.delivery {
                case .bundled:
                    selected.append(model)
                case .system:
                    continue
                case .download:
                    let status = await store.status(for: model.id)
                    if case .installed = status {
                        selected.append(model)
                    } else if case .corrupt = status {
                        selected.append(model)
                    }
                }
            }
            models = selected
        } else {
            models = try resolveUniqueModels(command.arguments)
        }

        var checked: [[String: Any]] = []
        var skipped: [[String: String]] = []
        for model in models {
            switch model.delivery {
            case .system:
                skipped.append(["id": model.id, "reason": "system-managed"])
            case .bundled(let resource):
                do {
                    try ModelInventory.verify(resource)
                } catch {
                    switch error {
                    case .missing(let message): throw CLIError.failed("E_MODEL_MISSING", message)
                    case .checksum(let message): throw CLIError.failed("E_MODEL_CHECKSUM", message)
                    case .runtime(let message): throw CLIError.failed("E_MODEL_RUNTIME", message)
                    }
                }
                checked.append(["id": model.id, "version": resource.version, "valid": true, "reason": NSNull()])
            case .download:
                do {
                    let result = try await store.verify(model.id)
                    checked.append([
                        "id": result.modelID,
                        "version": result.version,
                        "valid": result.valid,
                        "reason": result.reason ?? NSNull(),
                    ])
                } catch let error as ModelStoreError {
                    throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
                }
            }
        }
        return ["valid": true, "checked": checked, "skipped": skipped]
    }

    private static func resolveUniqueModels(_ ids: [String]) throws -> [ModelDescriptor] {
        var seen: Set<String> = []
        var result: [ModelDescriptor] = []
        for id in ids {
            guard let model = ModelManifest.model(id: id) else {
                throw CLIError.failed("E_MODEL_NOT_FOUND", "Unknown model ID '\(id)'.")
            }
            if seen.insert(id).inserted {
                result.append(model)
            }
        }
        return result
    }

    private final class StderrProgressReporter: @unchecked Sendable {
        private let lock = NSLock()
        private var lastStage: ModelInstallProgress.Stage?
        private var lastComponent: String?
        private var lastPercent: Int = -1
        private var lastEmitTime: ContinuousClock.Instant?

        func report(_ progress: ModelInstallProgress) {
            let percent = Int((progress.fraction * 100).rounded(.down))
            let now = ContinuousClock.now

            lock.lock()
            let stageChanged = progress.stage != lastStage || progress.componentName != lastComponent
            let enoughTime: Bool
            if let lastEmitTime {
                enoughTime = lastEmitTime.duration(to: now) >= .milliseconds(250)
            } else {
                enoughTime = true
            }
            let percentJumped = abs(percent - lastPercent) >= 5 || percent == 100
            let shouldEmit = stageChanged || (progress.stage == .downloading && enoughTime && percentJumped)
            if shouldEmit {
                lastStage = progress.stage
                lastComponent = progress.componentName
                lastPercent = percent
                lastEmitTime = now
            }
            lock.unlock()

            guard shouldEmit else { return }
            let detail: String
            if progress.stage == .downloading {
                let comp = progress.componentName.map { " (\($0))" } ?? ""
                detail = "downloading\(comp) \(percent)% (\(progress.bytesDownloaded)/\(progress.totalBytes) bytes)"
            } else if let comp = progress.componentName {
                detail = "\(progress.stage.rawValue) \(comp)"
            } else {
                detail = progress.stage.rawValue
            }
            FileHandle.standardError.write(Data("[models] \(progress.modelID): \(detail)\n".utf8))
        }
    }
}
