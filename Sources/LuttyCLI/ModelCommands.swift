import Foundation
import LuttyCore

enum ModelCommands {
    static func list(_ command: Invocation) throws -> [String: Any] {
        let status = try command.choice(command["status"] ?? "all",
                                        from: ["installed", "available", "bundled", "system", "all"],
                                        label: "status")
        let models: [[String: Any]] = ModelManifest.models.compactMap { model in
            if let feature = command["feature"], !model.features.contains(feature) { return nil }
            let delivery = model.delivery.name
            if (status == "bundled" || status == "installed") && delivery != "bundled" { return nil }
            if status == "system" && delivery != "system" { return nil }
            let available = ModelInventory.isAvailable(model)
            if (status == "available" || status == "installed") && !available { return nil }

            var row: [String: Any] = [
                "id": model.id, "displayName": model.displayName, "features": model.features,
                "delivery": delivery, "status": delivery, "available": available,
            ]
            if case .bundled(let resource) = model.delivery {
                row["version"] = resource.version
                row["fileName"] = resource.fileName
                row["bundledBytes"] = resource.byteCount
                row["sha256"] = resource.sha256
                row["license"] = [
                    "spdx": resource.license.spdx, "upstreamURL": resource.license.upstreamURL,
                    "noticeFile": resource.license.noticeFile,
                ]
            }
            return row
        }
        return ["models": models]
    }

    static func verify(_ command: Invocation) throws -> [String: Any] {
        let models: [ModelDescriptor]
        if command.arguments.isEmpty {
            models = ModelManifest.models.filter {
                if case .bundled = $0.delivery { return true }
                return false
            }
        } else {
            models = try command.arguments.map { id in
                guard let model = ModelManifest.models.first(where: { $0.id == id }) else {
                    throw CLIError.failed("E_MODEL_NOT_FOUND", "Unknown model ID '\(id)'.")
                }
                return model
            }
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
            }
        }
        return ["valid": true, "checked": checked, "skipped": skipped]
    }
}
