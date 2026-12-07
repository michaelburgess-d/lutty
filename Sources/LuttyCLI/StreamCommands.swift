import Foundation
import LuttyCore
import LuttyRecord

enum StreamCommands {
    static func run(_ command: Invocation, workspace: String?) throws -> Any {
        switch command.command.id {
        case "stream sizes":
            return sizes()
        case "stream status":
            return try status(workspace: workspace)
        case "stream help":
            return try help(command)
        default:
            throw CLIError.usage("Unknown stream command: \(command.command.id).")
        }
    }

    // MARK: - stream sizes

    private static func sizes() -> [String: Any] {
        let presets: [[String: Any]] = StreamDisplayPreset.allCases.map { preset in
            var entry: [String: Any] = [
                "id": preset.rawValue,
                "title": preset.title,
                "aspect": preset.aspect,
                "isDefault": preset.isDefault,
                "summary": preset.summary,
            ]
            if let fixed = preset.fixedSize {
                entry["width"] = fixed.width
                entry["height"] = fixed.height
                entry["formatted"] = fixed.formatted
            }
            return entry
        }

        return [
            "defaultPreset": StreamDisplayPreset.defaultPreset.rawValue,
            "defaultSize": StreamDisplaySize.fullHD.formatted,
            "presets": presets,
            "frameRates": StreamFrameRate.allCases.map(\.rawValue),
            "defaultFrameRate": StreamFrameRate.defaultRate.rawValue,
            "customBounds": [
                "minWidth": StreamDisplaySize.minDimension,
                "maxWidth": StreamDisplaySize.maxDimension,
                "minHeight": StreamDisplaySize.minDimension,
                "maxHeight": StreamDisplaySize.maxDimension,
                "evenOnly": true,
            ] as [String: Any],
        ]
    }

    // MARK: - stream status

    private static func status(workspace: String?) throws -> [String: Any] {
        let systemStatus = StreamVirtualDisplayProbe.currentStatus()
        let workspaceStream: WorkspaceState.StreamState
        if let workspace {
            let url = URL(fileURLWithPath: WorkspaceState.path(workspace))
            let snapshot = try WorkspaceLock.loadSnapshot(at: url)
            workspaceStream = snapshot.stream ?? WorkspaceState.StreamState()
        } else {
            workspaceStream = WorkspaceState.StreamState()
        }

        let displays: [[String: Any]] = systemStatus.displays.map { display in
            [
                "displayID": Int(display.displayID),
                "name": display.name,
                "widthPixels": display.widthPixels,
                "heightPixels": display.heightPixels,
                "pointPixelScale": display.pointPixelScale,
                "refreshRateHz": display.refreshRateHz,
                "isMain": display.isMain,
                "isVirtual": display.isVirtual,
            ]
        }

        let configuration: [String: Any] = [
            "preset": workspaceStream.preset,
            "width": workspaceStream.width,
            "height": workspaceStream.height,
            "formatted": workspaceStream.formatted,
            "fps": workspaceStream.fps,
            "outputMode": workspaceStream.outputMode,
            "showSafeArea": workspaceStream.showSafeArea,
            "pointerGuard": workspaceStream.pointerGuard,
            "recordToo": workspaceStream.recordToo,
            "connectApp": workspaceStream.connectApp,
        ]

        return [
            "virtualDisplayRuntimeAvailable": systemStatus.virtualDisplayRuntimeAvailable,
            "activeVirtualDisplayIDs": systemStatus.activeVirtualDisplayIDs.map { Int($0) },
            "fallbackOrder": systemStatus.fallbackOrder,
            "displays": displays,
            "onAir": workspaceStream.onAir,
            "configuration": configuration,
        ]
    }

    // MARK: - stream help

    private static func help(_ command: Invocation) throws -> [String: Any] {
        let app: StreamConnectApp
        do {
            app = try StreamConnectApp.validated(command.arguments[0])
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
        let guide = StreamConnectGuide.guide(for: app)
        return [
            "app": guide.app.cliID,
            "title": guide.title,
            "shareTargetName": guide.shareTargetName,
            "steps": guide.steps,
            "audioNote": guide.audioNote,
            "cameraTip": guide.cameraTip,
            "notes": guide.notes,
        ]
    }
}
