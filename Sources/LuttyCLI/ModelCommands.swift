import Foundation
import LuttyCore
import os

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
                if statusFilter == "system" || statusFilter == "installed" { continue }
                let available = ModelInventory.isAvailable(model)
                if statusFilter == "available" && !available { continue }
                models.append([
                    "id": model.id,
                    "displayName": model.displayName,
                    "features": model.features,
                    "delivery": delivery,
                    "status": delivery,
                    "available": available,
                    "updateAvailable": false,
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
                    "updateAvailable": false,
                ])

            case .download(let package):
                let modelStatus = await store.status(for: model.id)
                let support = await store.platformSupport(for: model.id)
                let entryUsage = usageByID[model.id]

                if case .bundled(let bundledVersion) = modelStatus {
                    if statusFilter == "system" || statusFilter == "installed" { continue }
                    let available = support.supported
                    if statusFilter == "available" && !available { continue }
                    let bundledBytes = (entryUsage?.bundledBytes ?? 0) > 0
                        ? (entryUsage?.bundledBytes ?? package.downloadBytes)
                        : package.downloadBytes
                    models.append([
                        "id": model.id,
                        "displayName": model.displayName,
                        "features": model.features,
                        "delivery": "bundled",
                        "status": "bundled",
                        "available": available,
                        "version": package.version,
                        "installedVersion": bundledVersion,
                        "updateAvailable": modelStatus.hasUpdateAvailable(latestVersion: package.version),
                        "weightClass": package.weightClass.rawValue,
                        "minMacOS": package.minMacOS,
                        "requiresAppleSilicon": package.requiresAppleSilicon,
                        "supported": support.supported,
                        "unsupportedReason": support.reason ?? NSNull(),
                        "downloadBytes": package.downloadBytes,
                        "bundledBytes": bundledBytes,
                        "installedBytes": entryUsage?.installedBytes ?? 0,
                        "partialBytes": entryUsage?.partialBytes ?? 0,
                        "components": package.components.map(\.name),
                        "license": [
                            "spdx": package.license.spdx,
                            "copyright": package.license.copyright,
                            "upstreamURL": package.license.upstreamURL,
                            "noticeID": package.license.noticeID ?? model.id,
                        ],
                    ])
                    continue
                }

                if statusFilter == "bundled" || statusFilter == "system" { continue }
                let installedVersion: String?
                if case .installed(let version) = modelStatus {
                    installedVersion = version
                } else {
                    installedVersion = nil
                }
                let available = installedVersion != nil && support.supported
                if (statusFilter == "installed" || statusFilter == "available") && !available { continue }

                var row: [String: Any] = [
                    "id": model.id,
                    "displayName": model.displayName,
                    "features": model.features,
                    "delivery": delivery,
                    "status": modelStatus.name,
                    "available": available,
                    "version": package.version,
                    "installedVersion": installedVersion ?? NSNull(),
                    "updateAvailable": modelStatus.hasUpdateAvailable(latestVersion: package.version),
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
            "totalBundledBytes": usage.totalBundledBytes,
            "totalPartialBytes": usage.totalPartialBytes,
            "totalStagingBytes": usage.totalStagingBytes,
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
        var failures: [[String: String]] = []

        for model in targets {
            switch model.delivery {
            case .bundled, .system:
                skipped.append(["id": model.id, "reason": model.delivery.name])
            case .download:
                if case .bundled = await store.status(for: model.id) {
                    skipped.append(["id": model.id, "reason": "bundled"])
                    continue
                }
                if all {
                    let support = await store.platformSupport(for: model.id)
                    if !support.supported {
                        skipped.append([
                            "id": model.id,
                            "reason": support.reason ?? "unsupported",
                        ])
                        continue
                    }
                }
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
                    failures.append([
                        "id": model.id,
                        "code": error.cliErrorCode,
                        "message": error.localizedDescription,
                    ])
                } catch {
                    failures.append([
                        "id": model.id,
                        "code": "E_OPERATION",
                        "message": error.localizedDescription,
                    ])
                }
            }
        }

        let payload: [String: Any] = [
            "fetched": fetched,
            "skipped": skipped,
            "failures": failures,
        ]

        if !failures.isEmpty {
            let codes = Set(failures.compactMap { $0["code"] })
            let primaryCode = codes.count == 1 ? (codes.first ?? "E_OPERATION") : (failures[0]["code"] ?? "E_OPERATION")
            let primaryMessage: String
            if failures.count == 1 {
                primaryMessage = failures[0]["message"] ?? "Model fetch failed."
            } else {
                let firstID = failures[0]["id"] ?? "model"
                let firstMessage = failures[0]["message"] ?? "Model fetch failed."
                primaryMessage = "\(failures.count) of \(targets.count) model(s) failed to fetch: \(firstID): \(firstMessage)"
            }
            throw try partialFailureError(code: primaryCode, message: primaryMessage, result: payload)
        }

        return payload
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
                let status = await store.status(for: model.id)
                if case .bundled = status { continue }
                if status != .notInstalled {
                    removable.append(model)
                }
            }
            targets = removable
        } else {
            targets = try resolveUniqueModels(command.arguments)
        }

        var removed: [[String: Any]] = []
        var skipped: [[String: String]] = []
        var totalFreed: Int64 = 0
        for model in targets {
            do {
                let result = try await store.remove(model.id)
                if !result.didRemove {
                    skipped.append(["id": model.id, "reason": "notInstalled"])
                    continue
                }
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
            "skipped": skipped,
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
                    switch status {
                    case .bundled, .installed, .corrupt:
                        selected.append(model)
                    case .notInstalled, .partial:
                        break
                    }
                }
            }
            models = selected
        } else {
            models = try resolveUniqueModels(command.arguments)
        }

        var checked: [[String: Any]] = []
        var skipped: [[String: String]] = []
        var failures: [(id: String, code: String, message: String)] = []
        for model in models {
            switch model.delivery {
            case .system:
                skipped.append(["id": model.id, "reason": "system-managed"])
            case .bundled(let resource):
                do {
                    try ModelInventory.verify(resource)
                    checked.append(["id": model.id, "version": resource.version, "valid": true, "reason": NSNull()])
                } catch {
                    let code: String
                    let message: String
                    switch error {
                    case .missing(let msg): (code, message) = ("E_MODEL_MISSING", msg)
                    case .checksum(let msg): (code, message) = ("E_MODEL_CHECKSUM", msg)
                    case .runtime(let msg): (code, message) = ("E_MODEL_RUNTIME", msg)
                    }
                    checked.append([
                        "id": model.id,
                        "version": resource.version,
                        "valid": false,
                        "code": code,
                        "reason": message,
                    ])
                    failures.append((id: model.id, code: code, message: message))
                }
            case .download:
                do {
                    let result = try await store.verify(model.id)
                    checked.append([
                        "id": result.modelID,
                        "version": result.version,
                        "valid": result.valid,
                        "reason": result.reason ?? NSNull(),
                    ])
                    if !result.valid {
                        let reason = result.reason ?? "Model '\(model.id)' failed verification."
                        failures.append((id: model.id, code: "E_MODEL_CHECKSUM", message: reason))
                    }
                } catch let error as ModelStoreError {
                    let installedVersion = await store.installedVersion(for: model.id)
                    checked.append([
                        "id": model.id,
                        "version": installedVersion ?? NSNull(),
                        "valid": false,
                        "code": error.cliErrorCode,
                        "reason": error.localizedDescription,
                    ])
                    failures.append((id: model.id, code: error.cliErrorCode, message: error.localizedDescription))
                } catch {
                    let installedVersion = await store.installedVersion(for: model.id)
                    checked.append([
                        "id": model.id,
                        "version": installedVersion ?? NSNull(),
                        "valid": false,
                        "code": "E_OPERATION",
                        "reason": error.localizedDescription,
                    ])
                    failures.append((id: model.id, code: "E_OPERATION", message: error.localizedDescription))
                }
            }
        }

        let allValid = failures.isEmpty && checked.allSatisfy { ($0["valid"] as? Bool) == true }
        let payload: [String: Any] = [
            "valid": allValid,
            "checked": checked,
            "skipped": skipped,
        ]

        if !allValid {
            let codes = Set(failures.map(\.code))
            let primaryCode: String
            if codes.count == 1 {
                primaryCode = codes.first ?? "E_MODEL_CHECKSUM"
            } else if codes.contains("E_MODEL_CHECKSUM") {
                primaryCode = "E_MODEL_CHECKSUM"
            } else {
                primaryCode = failures.first?.code ?? "E_MODEL_CHECKSUM"
            }
            let primaryMessage: String
            if failures.count == 1 {
                primaryMessage = failures[0].message
            } else if let first = failures.first {
                primaryMessage = "\(failures.count) of \(checked.count) model(s) failed verification: \(first.id): \(first.message)"
            } else {
                primaryMessage = "One or more models failed verification."
            }
            throw try partialFailureError(code: primaryCode, message: primaryMessage, result: payload)
        }

        return payload
    }

    private static func partialFailureError(code: String, message: String, result: [String: Any]) throws -> CLIError {
        let data = try JSONSerialization.data(withJSONObject: result)
        return .partialFailure(code, message, data)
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

    private final class StderrProgressReporter: Sendable {
        private struct State: Sendable {
            var lastStage: ModelInstallProgress.Stage?
            var lastComponent: String?
            var lastPercent: Int = -1
            var lastEmitTime: ContinuousClock.Instant?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func report(_ progress: ModelInstallProgress) {
            let percent = Int((progress.fraction * 100).rounded(.down))
            let now = ContinuousClock.now

            let shouldEmit: Bool = state.withLock { state in
                let stageChanged = progress.stage != state.lastStage || progress.componentName != state.lastComponent
                let enoughTime: Bool
                if let lastEmitTime = state.lastEmitTime {
                    enoughTime = lastEmitTime.duration(to: now) >= .milliseconds(250)
                } else {
                    enoughTime = true
                }
                let percentJumped = abs(percent - state.lastPercent) >= 5 || percent == 100
                let emit = stageChanged || (progress.stage == .downloading && enoughTime && percentJumped)
                if emit {
                    state.lastStage = progress.stage
                    state.lastComponent = progress.componentName
                    state.lastPercent = percent
                    state.lastEmitTime = now
                }
                return emit
            }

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
