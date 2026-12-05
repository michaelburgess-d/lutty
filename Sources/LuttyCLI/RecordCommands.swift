import AVFoundation
import CoreMedia
import Darwin
import Foundation
import LuttyCore

enum RecordCommands {
    static func run(_ command: Invocation) async throws -> Any {
        switch command.command.id {
        case "record devices":
            return await devices()
        case "record plan":
            return try await plan(command)
        case "record run":
            return try await recordRun(command)
        case "record session show":
            return try sessionShow(command)
        case "record session recover":
            return try await sessionRecover(command)
        default:
            throw CLIError.usage("Unknown record command: \(command.command.id).")
        }
    }

    // MARK: - record devices

    private static func devices() async -> [String: Any] {
        let authorizer = SystemRecordCapturePermissionAuthorizer()
        let cameraAuth = authorizer.authorizationStatus(for: .camera)
        let micAuth = authorizer.authorizationStatus(for: .microphone)
        let screenAuth = authorizer.authorizationStatus(for: .screen)

        let discovery = SystemRecordCaptureDeviceDiscovery()
        let cameras = discovery.devices(for: .camera).map(describeCameraDevice)
        let microphones = discovery.devices(for: .microphone).map(describeMicrophoneDevice)

        let screenPayload: [String: Any]
        if screenAuth == .authorized {
            let screenDiscovery = SystemRecordScreenTargetDiscovery(
                authorizer: authorizer,
                operationTimeout: .seconds(5)
            )
            do {
                let targets = try await screenDiscovery.discoverTargets(
                    excludingDesktopWindows: true,
                    onScreenWindowsOnly: true
                )
                screenPayload = describeScreenTargets(targets)
            } catch {
                screenPayload = unavailableScreenPayload(reason: error.localizedDescription)
            }
        } else {
            screenPayload = unavailableScreenPayload(
                reason: "Screen recording permission is not granted (status: \(screenAuth.rawValue))."
            )
        }

        return [
            "permissions": [
                "camera": cameraAuth.rawValue,
                "microphone": micAuth.rawValue,
                "screen": screenAuth.rawValue,
            ],
            "cameras": cameras,
            "microphones": microphones,
            "screen": screenPayload,
        ]
    }

    private static func unavailableScreenPayload(reason: String) -> [String: Any] {
        [
            "available": false,
            "unavailable": reason,
            "displays": [] as [[String: Any]],
            "windows": [] as [[String: Any]],
            "applications": [] as [[String: Any]],
        ]
    }

    private static func describeCameraDevice(_ descriptor: RecordCaptureDeviceDescriptor) -> [String: Any] {
        var entry: [String: Any] = [
            "id": descriptor.id,
            "name": descriptor.name,
            "isDefault": descriptor.isDefault,
            "isConnected": descriptor.isConnected,
            "isExternal": descriptor.isExternal,
            "isContinuityCamera": descriptor.isContinuityCamera,
            "isDeskViewCamera": descriptor.isDeskViewCamera,
            "formats": cameraFormatSummaries(uniqueID: descriptor.id),
        ]
        if let modelID = descriptor.modelID { entry["modelID"] = modelID }
        if let manufacturer = descriptor.manufacturer { entry["manufacturer"] = manufacturer }
        if let activeWidth = descriptor.activeWidth { entry["activeWidth"] = activeWidth }
        if let activeHeight = descriptor.activeHeight { entry["activeHeight"] = activeHeight }
        if let activeFrameRate = descriptor.activeFrameRate { entry["activeFrameRate"] = activeFrameRate }
        return entry
    }

    private static func cameraFormatSummaries(uniqueID: String) -> [[String: Any]] {
        guard let device = AVCaptureDevice(uniqueID: uniqueID) else { return [] }
        struct FormatKey: Hashable {
            let width: Int
            let height: Int
            let maxFPS: Int
        }
        var seen: Set<FormatKey> = []
        var summaries: [FormatKey] = []
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let width = Int(dims.width)
            let height = Int(dims.height)
            guard width > 0, height > 0 else { continue }
            let maxRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
            let key = FormatKey(width: width, height: height, maxFPS: max(1, Int(maxRate.rounded())))
            if seen.insert(key).inserted {
                summaries.append(key)
            }
        }
        summaries.sort { lhs, rhs in
            let lhsArea = lhs.width * lhs.height
            let rhsArea = rhs.width * rhs.height
            if lhsArea != rhsArea { return lhsArea > rhsArea }
            return lhs.maxFPS > rhs.maxFPS
        }
        return summaries.prefix(12).map { key in
            ["width": key.width, "height": key.height, "maxFrameRate": key.maxFPS]
        }
    }

    private static func describeMicrophoneDevice(_ descriptor: RecordCaptureDeviceDescriptor) -> [String: Any] {
        var entry: [String: Any] = [
            "id": descriptor.id,
            "name": descriptor.name,
            "isDefault": descriptor.isDefault,
            "isConnected": descriptor.isConnected,
            "isExternal": descriptor.isExternal,
            "formats": [
                ["sampleRate": Int(RecordPlanner.audioSampleRate), "channels": RecordPlanner.microphoneChannels],
            ],
        ]
        if let modelID = descriptor.modelID { entry["modelID"] = modelID }
        if let manufacturer = descriptor.manufacturer { entry["manufacturer"] = manufacturer }
        if let activeWidth = descriptor.activeWidth { entry["activeWidth"] = activeWidth }
        if let activeHeight = descriptor.activeHeight { entry["activeHeight"] = activeHeight }
        if let activeFrameRate = descriptor.activeFrameRate { entry["activeFrameRate"] = activeFrameRate }
        return entry
    }

    private static func describeScreenTargets(_ targets: RecordScreenShareableTargets) -> [String: Any] {
        let displays: [[String: Any]] = targets.displays.map { display in
            let native = display.nativePixelSize
            return [
                "id": display.displayID,
                "name": display.name,
                "isMain": display.isMain,
                "widthPoints": display.widthPoints,
                "heightPoints": display.heightPoints,
                "pointPixelScale": display.pointPixelScale,
                "pixelWidth": native.width,
                "pixelHeight": native.height,
            ]
        }
        let windows: [[String: Any]] = targets.windows.map { window in
            var row: [String: Any] = [
                "id": window.windowID,
                "displayName": window.displayName,
                "isOnScreen": window.isOnScreen,
                "isActive": window.isActive,
                "width": Int(window.frame.width.rounded()),
                "height": Int(window.frame.height.rounded()),
            ]
            if let nativePixels = RecordScreenCaptureSizing.nativePixelSize(for: window, displays: targets.displays) {
                row["pixelWidth"] = nativePixels.width
                row["pixelHeight"] = nativePixels.height
            }
            if let title = window.title { row["title"] = title }
            if let ownerName = window.ownerName { row["ownerName"] = ownerName }
            if let bundleID = window.ownerBundleIdentifier { row["ownerBundleIdentifier"] = bundleID }
            return row
        }
        let applications: [[String: Any]] = targets.applications.map { app in
            [
                "bundleIdentifier": app.bundleIdentifier,
                "name": app.name,
                "processID": app.processID,
            ]
        }
        return [
            "available": true,
            "displays": displays,
            "windows": windows,
            "applications": applications,
        ]
    }

    // MARK: - record plan

    private static func plan(_ command: Invocation) async throws -> Any {
        let (plan, _) = try await buildPlan(command)
        var payload = (try json(plan) as? [String: Any]) ?? [:]
        payload["recordPointerLog"] = plan.settings.recordPointerLog
        payload["showsCursor"] = plan.settings.showsCursor
        if RecordDiskSpace.isVolumeMissing(for: plan.sessionFolder) {
            var warnings = (payload["warnings"] as? [String]) ?? []
            warnings.append("Destination volume is not mounted: \(plan.sessionFolder.path)")
            payload["warnings"] = warnings
        }
        return payload
    }

    // MARK: - record run

    private enum RunStopReason: Sendable {
        case durationCompleted
        case signal(Int32)
        case allStreamsFaulted(RecordStreamKind, RecordInterruption)
        case diskSpaceLow(Double)
    }

    private static func recordRun(_ command: Invocation) async throws -> Any {
        guard let rawDuration = command["duration"] else {
            throw CLIError.usage("--duration SECONDS is required.")
        }
        let duration = try command.number(rawDuration, in: 0.1...86_400, label: "duration")
        let (plan, metadata) = try await buildPlan(command)

        if RecordDiskSpace.isVolumeMissing(for: plan.sessionFolder) {
            throw CLIError.failed(
                "E_IO",
                "Destination volume is not mounted: \(plan.sessionFolder.path)"
            )
        }
        if let initialFreeBytes = RecordDiskSpace.availableBytes(near: plan.sessionFolder) {
            let initialMinutes = plan.recordingMinutesRemaining(freeBytes: initialFreeBytes)
            if RecordDiskSafety.status(minutesRemaining: initialMinutes) == .stop {
                throw CLIError.failed(
                    "E_RECORD",
                    String(
                        format: "Not enough free disk space to start recording (%.2f min remaining; minimum is %.1f min).",
                        initialMinutes,
                        RecordDiskSafety.stopMinutes
                    )
                )
            }
        }

        let config: RecordLiveCaptureConfiguration
        do {
            config = try plan.liveCaptureConfiguration(
                permissionPolicy: .checkOnly,
                operationTimeout: .seconds(15),
                cameraSourceDevice: metadata.camera,
                microphoneSourceDevice: metadata.microphone,
                screenSourceDevice: metadata.screen
            )
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }

        let sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "Lutty CLI is recording"
        )
        defer { ProcessInfo.processInfo.endActivity(sleepActivity) }

        let (stopStream, stopContinuation) = AsyncStream<RunStopReason>.makeStream(
            bufferingPolicy: .bufferingOldest(16)
        )
        var interrupts: [(Int32, sigaction, DispatchSourceSignal)] = []
        defer {
            stopContinuation.finish()
            for (number, previous, source) in interrupts.reversed() {
                source.cancel()
                var previous = previous
                sigaction(number, &previous, nil)
            }
        }
        for number in [SIGINT, SIGTERM] {
            var previous = sigaction()
            var ignored = sigaction()
            ignored.__sigaction_u.__sa_handler = SIG_IGN
            sigemptyset(&ignored.sa_mask)
            guard sigaction(number, &ignored, &previous) == 0 else {
                throw CLIError.failed("E_RECORD", "Could not install signal handler for signal \(number) (errno \(errno)).")
            }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                stopContinuation.yield(.signal(number))
            }
            interrupts.append((number, previous, source))
            await withCheckedContinuation { (registered: CheckedContinuation<Void, Never>) in
                source.setRegistrationHandler { registered.resume() }
                source.resume()
            }
        }

        let coordinator = RecordLiveCaptureCoordinator()
        do {
            try await coordinator.start(
                configuration: config,
                onStreamFault: { stream, interruption in
                    Task {
                        let remaining = await coordinator.liveStreams()
                        if remaining.isEmpty {
                            stopContinuation.yield(.allStreamsFaulted(stream, interruption))
                        }
                    }
                }
            )
        } catch let error as RecordCaptureAdapterError {
            throw mapCaptureError(error)
        } catch let error as RecordSessionError {
            throw CLIError.failed("E_RECORD", error.localizedDescription)
        } catch {
            throw CLIError.failed("E_RECORD", error.localizedDescription)
        }

        let monitorURL = await coordinator.activeTakeDirectory() ?? plan.sessionFolder
        let timerTask = Task<Void, Never> {
            do {
                try await Task.sleep(for: .seconds(duration))
                stopContinuation.yield(.durationCompleted)
            } catch {
                // Cancelled when recording stops early.
            }
        }
        let diskMonitorTask = Task<Void, Never> {
            while !Task.isCancelled {
                if RecordDiskSpace.isVolumeMissing(for: monitorURL) {
                    stopContinuation.yield(.diskSpaceLow(0))
                    return
                }
                if let freeBytes = RecordDiskSpace.availableBytes(near: monitorURL) {
                    let minutesLeft = plan.recordingMinutesRemaining(freeBytes: freeBytes)
                    if RecordDiskSafety.status(minutesRemaining: minutesLeft) == .stop {
                        stopContinuation.yield(.diskSpaceLow(minutesLeft))
                        return
                    }
                }
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
        defer {
            timerTask.cancel()
            diskMonitorTask.cancel()
        }

        var iterator = stopStream.makeAsyncIterator()
        guard let reason = await iterator.next() else {
            await coordinator.cancel()
            throw CLIError.failed("E_CANCELLED", "Recording was cancelled before completion.")
        }

        switch reason {
        case .durationCompleted:
            do {
                let session = try await coordinator.stop()
                return try sessionJSON(session)
            } catch let error as RecordCaptureAdapterError {
                throw mapCaptureError(error)
            } catch {
                throw CLIError.failed("E_RECORD", error.localizedDescription)
            }

        case let .signal(number):
            let signalName = number == SIGINT ? "SIGINT" : "SIGTERM"
            let interruption = RecordInterruption(
                reason: number == SIGINT ? .userCancelled : .processTerminated,
                detail: "Recording stopped cleanly on \(signalName)."
            )
            do {
                let session = try await coordinator.stop(interruption: interruption)
                return try sessionJSON(session)
            } catch let error as RecordCaptureAdapterError {
                throw mapCaptureError(error)
            } catch {
                throw CLIError.failed("E_RECORD", error.localizedDescription)
            }

        case let .diskSpaceLow(minutesRemaining):
            let interruption = RecordInterruption(
                reason: .diskSpaceLow,
                detail: String(
                    format: "Free disk space dropped to %.2f min remaining (threshold %.1f min).",
                    minutesRemaining,
                    RecordDiskSafety.stopMinutes
                )
            )
            do {
                let session = try await coordinator.stop(interruption: interruption)
                return try sessionJSON(session)
            } catch let error as RecordCaptureAdapterError {
                throw mapCaptureError(error)
            } catch {
                throw CLIError.failed("E_RECORD", error.localizedDescription)
            }

        case let .allStreamsFaulted(lastStream, lastInterruption):
            let detail = "All capture streams faulted (last: \(lastStream.rawValue)): \(lastInterruption.detail ?? lastInterruption.reason.rawValue)"
            let interruption = RecordInterruption(reason: lastInterruption.reason, detail: detail)
            _ = try? await coordinator.stop(interruption: interruption)
            throw CLIError.failed("E_RECORD", detail)
        }
    }

    // MARK: - record session show / recover

    private static func sessionShow(_ command: Invocation) throws -> [String: Any] {
        let folderPath = WorkspaceState.path(command.arguments[0])
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)

        let inspection: RecordTakeInspection
        do {
            inspection = try RecordSession.inspect(takeDirectory: folderURL)
        } catch let error as RecordSessionError {
            switch error {
            case .ioFailed:
                throw CLIError.failed("E_IO", error.localizedDescription)
            default:
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
        } catch {
            throw CLIError.failed("E_INVALID", error.localizedDescription)
        }

        return try formatTakeInspection(inspection, folderURL: folderURL)
    }

    private static func sessionRecover(_ command: Invocation) async throws -> [String: Any] {
        let folderPath = WorkspaceState.path(command.arguments[0])
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)

        let inspection: RecordTakeInspection
        do {
            inspection = try await RecordCaptureWriter.recoverUnfinishedTake(at: folderURL)
        } catch let error as RecordSessionError {
            switch error {
            case .ioFailed:
                throw CLIError.failed("E_IO", error.localizedDescription)
            case .takeAlreadyOwned:
                throw CLIError.failed("E_RECORD", error.localizedDescription)
            default:
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
        } catch let error as RecordCaptureWriterError {
            switch error {
            case .invalidConfiguration, .invalidSample, .invalidStopTime:
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            default:
                throw CLIError.failed("E_RECORD", error.localizedDescription)
            }
        } catch {
            throw CLIError.failed("E_RECORD", error.localizedDescription)
        }

        return try formatTakeInspection(inspection, folderURL: folderURL)
    }

    private static func formatTakeInspection(
        _ inspection: RecordTakeInspection,
        folderURL: URL
    ) throws -> [String: Any] {
        let streamSummaries: [[String: Any]] = inspection.streams.map { item in
            var row: [String: Any] = [
                "kind": item.stream.kind.rawValue,
                "status": item.stream.status.rawValue,
                "writerOutcome": item.stream.writerOutcome.rawValue,
                "fileObservation": describeFileObservation(item.fileObservation),
                "codecPlayability": describeCodecPlayability(item.codecPlayability),
            ]
            if let fileName = item.stream.fileName {
                row["fileName"] = fileName
            }
            if case let .regularReadable(observed) = item.fileObservation {
                row["byteCount"] = observed.byteCount
            }
            return row
        }

        let allDeclaredFilesReadable = inspection.streams.allSatisfy { item in
            item.stream.fileName == nil || item.hasReadableRegularFile
        }

        var validation: [String: Any] = [
            "valid": true,
            "version": inspection.session.version,
            "status": inspection.session.status.rawValue,
            "streamCount": inspection.streams.count,
            "attachmentCount": inspection.session.attachments.count,
            "cueCount": inspection.session.cues.count,
            "allDeclaredFilesReadable": allDeclaredFilesReadable,
            "streams": streamSummaries,
        ]
        if let layoutID = inspection.session.layoutID {
            validation["layoutID"] = layoutID
        }
        if let pointerLogFileName = inspection.session.pointerLogFileName {
            validation["pointerLogFileName"] = pointerLogFileName
        }

        return [
            "folder": folderURL.path,
            "manifest": try sessionJSON(inspection.session),
            "validation": validation,
        ]
    }

    // MARK: - Shared Plan Parsing & Helpers

    private struct DiscoveredMetadata {
        let camera: RecordDeviceMetadata?
        let microphone: RecordDeviceMetadata?
        let screen: RecordDeviceMetadata?
    }

    private static func buildPlan(_ command: Invocation) async throws -> (RecordPlan, DiscoveredMetadata) {
        let settings = try parsePlanSettings(command)

        let discovery = SystemRecordCaptureDeviceDiscovery()
        let cameraDescriptor: RecordCaptureDeviceDescriptor?
        if let cameraID = settings.cameraDeviceID {
            cameraDescriptor = discovery.device(withID: cameraID, for: .camera)
        } else {
            cameraDescriptor = nil
        }

        let microphoneDescriptor: RecordCaptureDeviceDescriptor?
        if let micID = settings.microphoneDeviceID {
            microphoneDescriptor = discovery.device(withID: micID, for: .microphone)
        } else {
            microphoneDescriptor = nil
        }

        var screenPixelSize: RecordScreenPixelSize?
        var screenDeviceMetadata: RecordDeviceMetadata?
        if let screenChoice = settings.screen {
            let authorizer = SystemRecordCapturePermissionAuthorizer()
            if authorizer.authorizationStatus(for: .screen) == .authorized {
                let screenDiscovery = SystemRecordScreenTargetDiscovery(
                    authorizer: authorizer,
                    operationTimeout: .seconds(3)
                )
                let onScreenWindowsOnly: Bool
                switch screenChoice {
                case .display:
                    onScreenWindowsOnly = true
                case .window, .application:
                    onScreenWindowsOnly = false
                }
                if let targets = try? await screenDiscovery.discoverTargets(
                    excludingDesktopWindows: true,
                    onScreenWindowsOnly: onScreenWindowsOnly
                ) {
                    let target = screenChoice.captureTarget
                    screenDeviceMetadata = targets.deviceMetadata(for: target)
                    screenPixelSize = RecordScreenCaptureSizing.nativePixelSize(
                        for: target,
                        in: targets
                    )
                }
            }
        }

        let date = Date()
        let expectedSessionFolder = settings.sessionsFolder.appendingPathComponent(
            RecordTakeNaming.sessionFolderName(name: settings.name, date: date),
            isDirectory: true
        )
        let existingTakeNumbers = readExistingTakeNumbers(in: expectedSessionFolder)

        let plan: RecordPlan
        do {
            plan = try RecordPlanner.plan(
                settings,
                camera: cameraDescriptor,
                screenPixelSize: screenPixelSize,
                existingTakeNumbers: existingTakeNumbers,
                date: date
            )
        } catch let error as RecordPlanError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.failed("E_RECORD", error.localizedDescription)
        }

        let metadata = DiscoveredMetadata(
            camera: cameraDescriptor?.deviceMetadata,
            microphone: microphoneDescriptor?.deviceMetadata,
            screen: screenDeviceMetadata
        )
        return (plan, metadata)
    }

    private static func parsePlanSettings(_ command: Invocation) throws -> RecordPlanSettings {
        guard let rawFolder = command["folder"] else {
            throw CLIError.usage("--folder PATH is required.")
        }
        let sessionsFolder = URL(fileURLWithPath: WorkspaceState.path(rawFolder), isDirectory: true)

        let displayArg = command["display"]
        let windowArg = command["window"]
        let appArg = command["app"]
        if windowArg != nil && (displayArg != nil || appArg != nil) {
            throw CLIError.usage("Do not combine --window with --display or --app.")
        }

        let parsedDisplayID: UInt32?
        if let displayArg {
            guard let id = UInt32(displayArg) else {
                throw CLIError.usage("--display must be an unsigned integer display ID.")
            }
            parsedDisplayID = id
        } else {
            parsedDisplayID = nil
        }

        let screenChoice: RecordScreenChoice?
        if let appArg {
            let trimmed = appArg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--app requires a non-empty bundle identifier.")
            }
            screenChoice = .application(bundleIdentifier: trimmed, displayID: parsedDisplayID)
        } else if let windowArg {
            guard let id = UInt32(windowArg) else {
                throw CLIError.usage("--window must be an unsigned integer window ID.")
            }
            screenChoice = .window(id: id)
        } else if let parsedDisplayID {
            screenChoice = .display(id: parsedDisplayID)
        } else {
            screenChoice = nil
        }

        let fpsString = try command.choice(command["screen-fps"] ?? "30", from: ["30", "60"], label: "screen-fps")
        let screenFrameRate = Int(fpsString) ?? 30

        let cameraCodecRaw = try command.choice(
            command["camera-codec"] ?? "hevc",
            from: RecordVideoCodecChoice.allCases.map(\.rawValue),
            label: "camera-codec"
        )
        let screenCodecRaw = try command.choice(
            command["screen-codec"] ?? "hevc",
            from: RecordVideoCodecChoice.allCases.map(\.rawValue),
            label: "screen-codec"
        )
        let cameraCodec = RecordVideoCodecChoice(rawValue: cameraCodecRaw) ?? .hevc
        let screenCodec = RecordVideoCodecChoice(rawValue: screenCodecRaw) ?? .hevc

        let backgroundPath = command["background"].map(WorkspaceState.path)
        let contentPaths: [String]
        if let rawContent = command["content"] {
            contentPaths = rawContent
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map(WorkspaceState.path)
        } else {
            contentPaths = []
        }

        return RecordPlanSettings(
            cameraDeviceID: command["camera"],
            microphoneDeviceID: command["microphone"],
            screen: screenChoice,
            systemAudio: command["system-audio"] != nil,
            separateVoiceFile: command["voice-wav"] != nil,
            cameraCodec: cameraCodec,
            screenCodec: screenCodec,
            screenFrameRate: screenFrameRate,
            screenFullRetina: command["full-retina"] != nil,
            showsCursor: command["hide-cursor"] == nil,
            recordPointerLog: command["pointer-log"] != nil,
            backgroundPath: backgroundPath,
            contentPaths: contentPaths,
            copyAttachments: command["copy-attachments"] != nil,
            layoutID: command["layout"] ?? "presenter",
            sessionsFolder: sessionsFolder,
            name: command["name"] ?? RecordTakeNaming.defaultSessionName
        )
    }

    private static func readExistingTakeNumbers(in sessionFolder: URL) -> [Int] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: sessionFolder.path) else {
            return []
        }
        return entries.compactMap(RecordTakeNaming.takeNumber(from:))
    }

    private static func sessionJSON(_ session: RecordSession) throws -> Any {
        let data = try session.encode()
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    private static func describeFileObservation(_ observation: RecordFileObservation) -> String {
        switch observation {
        case .noDeclaredFile:
            return "no-declared-file"
        case .missing:
            return "missing"
        case .regularReadable:
            return "regular-readable"
        case let .rejectedTarget(reason):
            switch reason {
            case .symlink: return "rejected-symlink"
            case .nonRegularFile: return "rejected-non-regular-file"
            case .invalidFileName: return "rejected-invalid-filename"
            }
        case let .unreadable(errno):
            return "unreadable(errno:\(errno))"
        }
    }

    private static func describeCodecPlayability(_ playability: RecordCodecPlayability) -> String {
        switch playability {
        case .unverified:
            return "unverified"
        case .playable:
            return "playable"
        case let .unplayable(detail):
            return "unplayable(\(detail))"
        }
    }

    private static func mapCaptureError(_ error: RecordCaptureAdapterError) -> CLIError {
        switch error {
        case .permissionDenied:
            return .failed("E_PERMISSION", error.localizedDescription)
        case .deviceNotFound:
            return .failed("E_DEVICE", error.localizedDescription)
        case .backendTimedOut:
            return .failed("E_TIMEOUT", error.localizedDescription)
        case .invalidConfiguration:
            return .usage(error.localizedDescription)
        default:
            return .failed("E_RECORD", error.localizedDescription)
        }
    }
}
