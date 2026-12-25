import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
import LuttyCore
import ScreenCaptureKit
import UniformTypeIdentifiers
import LuttyRecord
import LuttyComposite

enum RecordCommands {
    static func run(_ command: Invocation, workspace: String? = nil) async throws -> Any {
        switch command.command.id {
        case "record devices":
            return await devices()
        case "record plan":
            return try await plan(command)
        case "record run":
            return try await recordRun(command)
        case "record screen-preview":
            return try await screenPreview(command)
        case "record session show":
            return try sessionShow(command)
        case "record session recover":
            return try await sessionRecover(command)
        case "record attach":
            return try await attach(command, workspace: workspace)
        case "record quick":
            return try await quick(command)
        case "record quick status":
            return await quickStatus(command)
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
            "supportsHDR": descriptor.supportsHDR,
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
            "inputChannelCount": descriptor.inputChannelCount.map { $0 as Any } ?? NSNull(),
            "formats": microphoneFormats(descriptor.id),
        ]
        if let modelID = descriptor.modelID { entry["modelID"] = modelID }
        if let manufacturer = descriptor.manufacturer { entry["manufacturer"] = manufacturer }
        if let activeWidth = descriptor.activeWidth { entry["activeWidth"] = activeWidth }
        if let activeHeight = descriptor.activeHeight { entry["activeHeight"] = activeHeight }
        if let activeFrameRate = descriptor.activeFrameRate { entry["activeFrameRate"] = activeFrameRate }
        return entry
    }

    /// The sample rates and channel counts the microphone offers. Empty when it doesn't say.
    private static func microphoneFormats(_ id: String) -> [[String: Int]] {
        struct Format: Hashable {
            let sampleRate: Int
            let channels: Int
        }
        let offered = (AVCaptureDevice(uniqueID: id)?.formats ?? []).compactMap { format -> Format? in
            guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format.formatDescription)?.pointee,
                  stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else { return nil }
            return Format(sampleRate: Int(stream.mSampleRate.rounded()), channels: Int(stream.mChannelsPerFrame))
        }
        return Set(offered).sorted { ($0.sampleRate, $0.channels) < ($1.sampleRate, $1.channels) }
            .map { ["sampleRate": $0.sampleRate, "channels": $0.channels] }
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
        payload["microphoneChannelMode"] = plan.settings.microphoneChannelMode.rawValue
        payload["cameraHDR"] = plan.settings.cameraHDR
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
        return try await executeLiveCapture(plan: plan, metadata: metadata, duration: duration)
    }

    private static func executeLiveCapture(
        plan: RecordPlan,
        metadata: DiscoveredMetadata,
        duration: Double
    ) async throws -> Any {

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
                // The first signal finishes the files, which can take a while. A second ends the program at once, as if
                // it weren't recording, and leaves a take that `record session recover` can repair.
                for number in [SIGINT, SIGTERM] { signal(number, SIG_DFL) }
                FileHandle.standardError.write(Data("Finishing the recording. Press Ctrl-C again to stop at once.\n".utf8))
                stopContinuation.yield(.signal(number))
            }
            interrupts.append((number, previous, source))
            await withCheckedContinuation { (registered: CheckedContinuation<Void, Never>) in
                source.setRegistrationHandler { registered.resume() }
                source.resume()
            }
        }

        let coordinator = liveCaptureCoordinator()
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
            var result: [String: Any] = ["takeDirectory": monitorURL.path]
            let outcome: String
            do {
                result["session"] = try sessionJSON(try await coordinator.stop(interruption: interruption))
                outcome = "What was recorded is in \(monitorURL.path)."
            } catch {
                outcome = "The files could not be finished. Run record session recover on \(monitorURL.path) to repair them."
            }
            throw CLIError.partialFailure("E_RECORD", "\(detail.hasSuffix(".") ? detail : detail + ".") \(outcome)",
                                          try JSONSerialization.data(withJSONObject: result))
        }
    }

    private static func liveCaptureCoordinator() -> RecordLiveCaptureCoordinator {
        #if DEBUG
        // CLI acceptance records a made-up microphone, so no scenario opens a real one.
        if let behaviour = ProcessInfo.processInfo.environment["LUTTY_TEST_RECORD_MICROPHONE"] {
            return RecordLiveCaptureCoordinator(authorizer: TestMicrophone.Permission(),
                                                avBackendFactory: TestMicrophone.Factory(behaviour: behaviour))
        }
        #endif
        return RecordLiveCaptureCoordinator()
    }

    #if DEBUG
    /// A steady tone in place of a microphone. "fault" stops working after half a second. "slow" takes ten seconds to
    /// stop, and says so when it starts to.
    private final class TestMicrophone: RecordCaptureStreamBackend, @unchecked Sendable {
        struct Permission: RecordCapturePermissionAuthorizer {
            func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus { .authorized }
            func requestAccess(for stream: RecordStreamKind) async -> Bool { true }
        }

        struct Factory: RecordCaptureBackendFactory {
            let behaviour: String

            func makeCameraBackend(deviceID: String?, config: RecordCaptureVideoConfig) throws -> any RecordCaptureStreamBackend {
                throw CLIError.usage("The test microphone has no camera.")
            }

            func makeMicrophoneBackend(deviceID: String?, config: RecordCaptureAudioConfig) throws -> any RecordCaptureStreamBackend {
                TestMicrophone(behaviour: behaviour)
            }
        }

        let streamKind = RecordStreamKind.microphone
        let resolvedDeviceMetadata: RecordDeviceMetadata? = RecordDeviceMetadata(deviceID: "mic-test", displayName: "Test Microphone")
        private let behaviour: String
        private var onEvent: (@Sendable (RecordCaptureStreamEvent) -> Void)?
        private var tone: Task<Void, Never>?

        init(behaviour: String) { self.behaviour = behaviour }

        func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws { self.onEvent = onEvent }

        func start() async throws {
            guard let onEvent else { return }
            let faults = behaviour == "fault"
            tone = Task {
                var sent = 0
                while !Task.isCancelled {
                    guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
                          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_400),
                          let samples = buffer.floatChannelData?[0] else { return }
                    buffer.frameLength = 2_400
                    for index in 0..<2_400 { samples[index] = 0.25 * sin(2 * .pi * 480 * Float(index) / 48_000) }
                    onEvent(.audioBuffer(buffer: buffer, presentationTime: SystemRecordCaptureHostClock().now()))
                    sent += 1
                    if faults, sent == 10 {
                        onEvent(.fault(reason: .deviceDisconnected, detail: "The test microphone was unplugged"))
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        func stop() async {
            tone?.cancel()
            guard behaviour == "slow" else { return }
            FileHandle.standardError.write(Data("Test microphone stopping\n".utf8))
            try? await Task.sleep(for: .seconds(10))
        }
    }
    #endif

    // MARK: - record screen-preview

    private final class ScreenPreviewProbeBridge: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let targetFrames: Int
        private var capturedCount = 0
        private var lastPixelBuffer: CVPixelBuffer?
        private var streamError: Error?
        private var completed = false
        private var onFinish: (@Sendable () -> Void)?

        init(targetFrames: Int, onFinish: @escaping @Sendable () -> Void) {
            self.targetFrames = max(1, targetFrames)
            self.onFinish = onFinish
        }

        func snapshot() -> (frames: Int, pixelBuffer: CVPixelBuffer?, error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            return (capturedCount, lastPixelBuffer, streamError)
        }

        func deactivate() {
            lock.lock()
            completed = true
            onFinish = nil
            lock.unlock()
        }

        func stream(
            _ stream: SCStream,
            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
            of type: SCStreamOutputType
        ) {
            guard type == .screen,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }
            let callback: (@Sendable () -> Void)? = lock.withLock {
                guard !completed else { return nil }
                capturedCount += 1
                lastPixelBuffer = pixelBuffer
                if capturedCount >= targetFrames {
                    completed = true
                    let cb = onFinish
                    onFinish = nil
                    return cb
                }
                return nil
            }
            callback?()
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let callback: (@Sendable () -> Void)? = lock.withLock {
                guard !completed else { return nil }
                streamError = error
                completed = true
                let cb = onFinish
                onFinish = nil
                return cb
            }
            callback?()
        }
    }

    private static func screenPreview(_ command: Invocation) async throws -> [String: Any] {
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

        let target: RecordScreenCaptureTarget
        let targetSource: String
        var targetInfo: [String: Any]
        if let appArg {
            let trimmed = appArg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--app requires a non-empty bundle identifier.")
            }
            target = .application(bundleIdentifier: trimmed, processID: nil, displayID: parsedDisplayID)
            targetSource = "explicit-application"
            targetInfo = ["kind": "application", "bundleIdentifier": trimmed]
            if let parsedDisplayID { targetInfo["displayID"] = parsedDisplayID }
        } else if let windowArg {
            guard let id = UInt32(windowArg) else {
                throw CLIError.usage("--window must be an unsigned integer window ID.")
            }
            target = .window(windowID: id)
            targetSource = "explicit-window"
            targetInfo = ["kind": "window", "windowID": id]
        } else if let parsedDisplayID {
            target = .display(displayID: parsedDisplayID, excludeCurrentProcess: true)
            targetSource = "explicit-display"
            targetInfo = ["kind": "display", "displayID": parsedDisplayID]
        } else {
            let mainID = CGMainDisplayID()
            target = .display(displayID: mainID, excludeCurrentProcess: true)
            targetSource = "default-main-display"
            targetInfo = ["kind": "display", "displayID": mainID]
        }

        let duration = try command["duration"].map { try command.number($0, in: 0.1...60.0, label: "duration") } ?? 1.0
        let targetFrames = try command["frames"].map { try command.integer($0, in: 1...300, label: "frames") } ?? 1
        let fps = try command["fps"].map { try command.number($0, in: 1.0...60.0, label: "fps") } ?? RecordScreenPreviewSupport.defaultPreviewFrameRate
        let maxWidth = try command["max-width"].map { raw -> Int in
            let v = try command.integer(raw, in: 2...3840, label: "max-width")
            guard v.isMultiple(of: 2) else { throw CLIError.usage("--max-width must be an even integer.") }
            return v
        } ?? RecordScreenPreviewSupport.maxPreviewWidth
        let maxHeight = try command["max-height"].map { raw -> Int in
            let v = try command.integer(raw, in: 2...2160, label: "max-height")
            guard v.isMultiple(of: 2) else { throw CLIError.usage("--max-height must be an even integer.") }
            return v
        } ?? RecordScreenPreviewSupport.maxPreviewHeight
        let showsCursor = command["hide-cursor"] == nil
        let checkOnly = command["check"] != nil
        let force = command["force"] != nil

        let outputURL: URL?
        if let rawOut = command["out"] {
            let url = URL(fileURLWithPath: WorkspaceState.path(rawOut))
            guard url.pathExtension.lowercased() == "png" else {
                throw CLIError.usage("Screen preview --out file must use .png.")
            }
            if !force && !checkOnly {
                try Render.requireNewFile(url)
            }
            outputURL = url
        } else {
            outputURL = nil
        }

        let authorizer = SystemRecordCapturePermissionAuthorizer()
        let cameraAuth = authorizer.authorizationStatus(for: .camera)
        let micAuth = authorizer.authorizationStatus(for: .microphone)
        let screenAuth = authorizer.authorizationStatus(for: .screen)
        let bundleID = Bundle.main.bundleIdentifier ?? "com.michaelburgess-d.lutty"
        let permissionsPayload: [String: String] = [
            "camera": cameraAuth.rawValue,
            "microphone": micAuth.rawValue,
            "screen": screenAuth.rawValue,
        ]
        let tccGuidance: [String: Any] = [
            "bundleIdentifier": bundleID,
            "resetCommand": "tccutil reset ScreenCapture \(bundleID)",
            "systemSettingsURL": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "relaunchRequiredAfterGrant": true,
            "adHocSigningNote": "Ad-hoc signed builds change cdhash on each rebuild, which can invalidate macOS Screen Recording TCC grants; use LUTTY_CODESIGN_IDENTITY for stable persistence or run Scripts/record-tcc-check.sh.",
        ]
        let previewPolicy: [String: Any] = [
            "appActiveDoesNotSuspend": true,
            "pausesWhenWindowOccluded": true,
            "maxPreviewWidth": maxWidth,
            "maxPreviewHeight": maxHeight,
            "fps": fps,
            "pixelFormat": "32BGRA",
            "showsCursor": showsCursor,
        ]

        if checkOnly {
            var targetResolved = false
            var filterError: String?
            if screenAuth == .authorized {
                do {
                    let built = try await RecordScreenPreviewSupport.buildPreviewFilter(
                        target: target,
                        prebuiltFilter: nil,
                        operationTimeout: .seconds(3),
                        authorizer: authorizer
                    )
                    let capped = RecordScreenPreviewSupport.cappedPreviewPixelSize(
                        widthPoints: Double(built.contentRect.width),
                        heightPoints: Double(built.contentRect.height),
                        pointPixelScale: built.pointPixelScale,
                        maxWidth: maxWidth,
                        maxHeight: maxHeight
                    )
                    targetResolved = true
                    targetInfo["displayName"] = built.metadata.displayName
                    targetInfo["deviceID"] = built.metadata.deviceID
                    targetInfo["previewPixelSize"] = ["width": capped.width, "height": capped.height]
                } catch {
                    filterError = error.localizedDescription
                }
            }
            var response: [String: Any] = [
                "mode": "check",
                "ready": screenAuth == .authorized && targetResolved,
                "screenAuthorized": screenAuth == .authorized,
                "permissions": permissionsPayload,
                "targetSource": targetSource,
                "target": targetInfo,
                "previewPolicy": previewPolicy,
                "tccGuidance": tccGuidance,
            ]
            if let filterError {
                response["diagnostic"] = filterError
            } else if screenAuth != .authorized {
                response["diagnostic"] = "Screen Recording permission is '\(screenAuth.rawValue)'. Grant Screen Recording in System Settings > Privacy & Security > Screen & System Audio Recording and relaunch Lutty (or run `tccutil reset ScreenCapture \(bundleID)` if stale)."
            }
            return response
        }

        guard screenAuth == .authorized else {
            let message =
                "Screen Recording permission is '\(screenAuth.rawValue)'. "
                + "Live screen preview cannot start in this process without macOS Screen Recording approval. "
                + "Enable access in System Settings > Privacy & Security > Screen & System Audio Recording and relaunch "
                + "(if stale after an ad-hoc rebuild, run `tccutil reset ScreenCapture \(bundleID)` or `Scripts/record-tcc-check.sh`). "
                + "Use `lutty-cli record screen-preview --check` for non-blocking diagnostics."
            throw CLIError.failed("E_PERMISSION", message)
        }

        let built: (
            filter: SCContentFilter,
            contentRect: CGRect,
            pointPixelScale: Double,
            pixelSize: RecordScreenPixelSize,
            metadata: RecordDeviceMetadata
        )
        do {
            built = try await RecordScreenPreviewSupport.buildPreviewFilter(
                target: target,
                prebuiltFilter: nil,
                operationTimeout: .seconds(5),
                authorizer: authorizer
            )
        } catch let error as RecordCaptureAdapterError {
            throw mapCaptureError(error)
        } catch {
            throw CLIError.failed("E_RECORD", error.localizedDescription)
        }

        let pixelSize = RecordScreenPreviewSupport.cappedPreviewPixelSize(
            widthPoints: Double(built.contentRect.width),
            heightPoints: Double(built.contentRect.height),
            pointPixelScale: built.pointPixelScale,
            maxWidth: maxWidth,
            maxHeight: maxHeight
        )
        let scConfig = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: pixelSize,
            showsCursor: showsCursor,
            frameRate: fps,
            maxWidth: maxWidth,
            maxHeight: maxHeight
        )

        let (doneStream, doneContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let bridge = ScreenPreviewProbeBridge(targetFrames: targetFrames) {
            doneContinuation.yield(())
            doneContinuation.finish()
        }
        let sampleQueue = DispatchQueue(label: "lutty.cli.record.screen-preview", qos: .userInitiated)
        let stream = SCStream(filter: built.filter, configuration: scConfig, delegate: bridge)
        let streamBox = CLIScreenStreamBox(stream)
        do {
            try stream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: sampleQueue)
            try await withBoundedTimeout(seconds: 5, operationName: "start screen preview stream") {
                try await streamBox.value.startCapture()
            }
        } catch let cliError as CLIError {
            bridge.deactivate()
            try? stream.removeStreamOutput(bridge, type: .screen)
            throw cliError
        } catch {
            bridge.deactivate()
            try? stream.removeStreamOutput(bridge, type: .screen)
            throw CLIError.failed("E_RECORD", "Failed to start screen preview stream: \(error.localizedDescription)")
        }

        let timeoutTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(duration))
            doneContinuation.yield(())
            doneContinuation.finish()
        }
        var doneIterator = doneStream.makeAsyncIterator()
        _ = await doneIterator.next()
        timeoutTask.cancel()

        bridge.deactivate()
        await stopScreenStreamBounded(streamBox, seconds: 3)
        try? stream.removeStreamOutput(bridge, type: .screen)

        let captured = bridge.snapshot()
        if let streamError = captured.error, captured.frames == 0 {
            throw CLIError.failed("E_RECORD", "Screen preview stream stopped with error: \(streamError.localizedDescription)")
        }

        if let outputURL {
            guard let pixelBuffer = captured.pixelBuffer else {
                throw CLIError.failed("E_TIMEOUT", "No screen preview frames arrived within \(String(format: "%.2f", duration))s.")
            }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let engine = GradeEngine(context: SharedCIContexts.working)
            guard let cgImage = engine.context.createCGImage(
                ciImage,
                from: ciImage.extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            ) else {
                throw CLIError.failed("E_RECORD", "Could not rasterize screen preview frame to PNG.")
            }
            try writeScreenPreviewPNG(cgImage, to: outputURL, force: force)
        }

        targetInfo["displayName"] = built.metadata.displayName
        targetInfo["deviceID"] = built.metadata.deviceID
        var response: [String: Any] = [
            "mode": "capture",
            "ready": true,
            "screenAuthorized": true,
            "permissions": permissionsPayload,
            "targetSource": targetSource,
            "target": targetInfo,
            "framesCaptured": captured.frames,
            "pixelSize": ["width": scConfig.width, "height": scConfig.height],
            "previewPolicy": previewPolicy,
        ]
        if let outputURL {
            response["output"] = outputURL.path
        }
        return response
    }

    private struct CLIScreenStreamBox: @unchecked Sendable {
        let value: SCStream
        init(_ value: SCStream) { self.value = value }
    }

    private static func withBoundedTimeout(
        seconds: Double,
        operationName: String,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw CLIError.failed("E_TIMEOUT", "Timed out waiting to \(operationName) after \(Int(seconds))s.")
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private static func stopScreenStreamBounded(_ streamBox: CLIScreenStreamBox, seconds: Double) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await streamBox.value.stopCapture()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    private static func writeScreenPreviewPNG(_ cgImage: CGImage, to destination: URL, force: Bool) throws {
        let parent = destination.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(parent.path).")
        }
        var destIsDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &destIsDir), destIsDir.boolValue {
            throw CLIError.failed("E_IO", "Cannot overwrite directory at '\(destination.path)'.")
        }

        func encodePNG(to url: URL) throws {
            guard let dest = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw CLIError.failed("E_IO", "Could not create PNG destination at '\(destination.path)'.")
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw CLIError.failed("E_IO", "Could not finalize PNG at '\(destination.path)'.")
            }
        }

        if force {
            let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
            var published = false
            defer {
                if !published {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }
            try encodePNG(to: tempURL)
            if Darwin.rename(tempURL.path, destination.path) != 0 {
                let code = errno
                throw CLIError.failed("E_IO", "Could not write PNG to '\(destination.path)': \(String(cString: strerror(code))).")
            }
            published = true
            return
        }

        let staging = try ExportStaging(beside: destination)
        defer { staging.finish() }
        let stagedFile = staging.url.appending(path: "preview.png")
        try staging.requireUnused(stagedFile)
        try encodePNG(to: stagedFile)
        try staging.recordWritten(stagedFile)
        try Render.withNewOutput(destination) {
            try staging.publish(stagedFile, to: destination)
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

    // MARK: - record attach

    private static func attach(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        guard let workspace else {
            throw CLIError.usage("Provide --workspace FILE before record attach.")
        }
        guard let rawSlot = command["slot"] else {
            throw CLIError.usage("--slot background|content|content1|content2|overlay|clear is required.")
        }
        let rawChosenSlot = try command.choice(
            rawSlot.lowercased(),
            from: ["background", "content", "secondary", "content1", "content2", "overlay", "clear"],
            label: "slot"
        )
        let slot = rawChosenSlot == "secondary" ? "content" : rawChosenSlot

        let lock = try await WorkspaceLock.acquire(workspace)
        var state = try lock.load()

        let before = state.recordAttachments ?? WorkspaceState.RecordAttachmentsState()
        var after = before
        let isClearFlag = command["clear"] != nil
        var resolvedFile: String? = nil

        if slot == "clear" {
            if command["file"] != nil {
                throw CLIError.usage("Do not combine --slot clear with --file.")
            }
            after = WorkspaceState.RecordAttachmentsState()
        } else if isClearFlag {
            switch slot {
            case "background":
                if command["file"] != nil {
                    throw CLIError.usage("Do not combine --clear with --file for --slot background.")
                }
                after.background = nil
            case "content":
                if command["file"] != nil {
                    throw CLIError.usage("Do not combine --clear with --file for --slot content.")
                }
                after.content1 = nil
                after.content2 = nil
            case "content1":
                if command["file"] != nil {
                    throw CLIError.usage("Do not combine --clear with --file for --slot content1.")
                }
                after.content1 = nil
            case "content2":
                if command["file"] != nil {
                    throw CLIError.usage("Do not combine --clear with --file for --slot content2.")
                }
                after.content2 = nil
            case "overlay":
                if let rawFile = command["file"] {
                    let targetPath = WorkspaceState.path(rawFile)
                    resolvedFile = targetPath
                    after.overlays.removeAll { $0 == targetPath }
                } else {
                    after.overlays = []
                }
            default:
                break
            }
        } else {
            guard let targetPath = command["file"].map(WorkspaceState.path) ?? state.current else {
                throw CLIError.failed("E_MEDIA", "Provide --file PATH or select media in the workspace first.")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDir), !isDir.boolValue else {
                throw CLIError.failed("E_MEDIA", "Attachment file not found: \(targetPath).")
            }
            let fileURL = URL(fileURLWithPath: targetPath)
            guard MediaFormats.isStill(fileURL) || MediaFormats.isVideo(fileURL) else {
                throw CLIError.failed("E_MEDIA", "Unsupported record attachment format '\(fileURL.lastPathComponent)'. Choose a still image or video.")
            }
            resolvedFile = targetPath
            switch slot {
            case "background":
                after.background = targetPath
            case "content1":
                after.content1 = targetPath
            case "content2":
                after.content2 = targetPath
            case "content":
                if after.content1 == nil || after.content1 == targetPath {
                    after.content1 = targetPath
                } else if after.content2 == nil {
                    after.content2 = targetPath
                } else {
                    after.content1 = targetPath
                }
            case "overlay":
                guard MediaFormats.isStill(fileURL) else {
                    throw CLIError.failed("E_MEDIA", "Image overlays require a still image.")
                }
                if !after.overlays.contains(targetPath) {
                    after.overlays.append(targetPath)
                }
            default:
                break
            }
        }

        var historyRecorded = false
        if after != before {
            state.recordAttachments = (after == WorkspaceState.RecordAttachmentsState()) ? nil : after
            let label = (slot == "clear" || isClearFlag) ? "Clear Record Attachments" : "Attach Record Media"
            try WorkspaceHistory.recordRecordAttachments(
                command: command.command.id,
                label: label,
                before: before,
                after: after,
                in: &state
            )
            try lock.save(state)
            historyRecorded = true
        }

        let attachmentsPayload: [String: Any] = [
            "background": after.background ?? NSNull(),
            "content1": after.content1 ?? NSNull(),
            "content2": after.content2 ?? NSNull(),
            "overlays": after.overlays,
        ]
        return [
            "slot": slot,
            "file": resolvedFile ?? NSNull(),
            "attachments": attachmentsPayload,
            "historyRecorded": historyRecorded,
        ]
    }

    // MARK: - record quick / record quick status

    private struct SavedPreferencesEnvelope: Decodable {
        struct SavedRecordPreferences: Decodable {
            let camera: String?
            let microphone: String?
            let screen: String?
            let systemAudio: Bool?
            let separateVoiceFile: Bool?
            let cameraCodec: String?
            let screenCodec: String?
            let screenFrameRate: Int?
            let screenFullRetina: Bool?
            let showsCursor: Bool?
            let recordPointerLog: Bool?
            let copyAttachments: Bool?
            let layoutID: String?
            let sessionsFolder: String?
            let name: String?
        }

        let record: SavedRecordPreferences?
    }

    private static func quick(_ command: Invocation) async throws -> [String: Any] {
        guard let rawMode = command["mode"] else {
            throw CLIError.usage("--mode last|desktop|all|window is required.")
        }
        guard let mode = QuickCaptureMode(cliName: rawMode) else {
            throw CLIError.usage("mode must be one of last, desktop, all, window.")
        }

        let planOnly = command["plan-only"] != nil
        let folderOverride = command["folder"].map {
            URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true)
        }
        let nameOverride = command["name"]
        let duration: Double?
        if let rawDuration = command["duration"] {
            duration = try command.number(rawDuration, in: 0.1...86_400, label: "duration")
        } else {
            duration = nil
        }
        if !planOnly && duration == nil {
            throw CLIError.usage("--duration SECONDS is required unless --plan-only is set.")
        }

        let (savedSettings, choices) = loadSavedRecordSetup()
        let (environment, screenTargets, _) = await buildQuickCaptureEnvironment(
            for: savedSettings,
            folderOverride: folderOverride,
            nameOverride: nameOverride
        )

        let resolutionResult = QuickCaptureResolver.resolve(
            mode: mode,
            savedSettings: savedSettings,
            choices: choices,
            environment: environment,
            folderOverride: folderOverride,
            nameOverride: nameOverride
        )

        let resolution: QuickCaptureResolution
        switch resolutionResult {
        case let .success(resolved):
            resolution = resolved
        case let .failure(failure):
            switch failure {
            case .permissionRequired:
                throw CLIError.failed("E_PERMISSION", failure.localizedDescription)
            case let .noSourcesAvailable(message):
                throw CLIError.failed("E_DEVICE", message)
            case .sourceMissing:
                throw CLIError.failed("E_DEVICE", failure.localizedDescription)
            case let .invalidPlan(message):
                throw CLIError.usage(message)
            }
        }

        var payload = try describeQuickCaptureResolution(resolution, planOnly: planOnly)
        if planOnly {
            return payload
        }
        guard let runDuration = duration else {
            throw CLIError.usage("--duration SECONDS is required unless --plan-only is set.")
        }

        let screenMetadata: RecordDeviceMetadata? = resolution.screenDisplay?.deviceMetadata
            ?? resolution.screenWindow?.deviceMetadata
            ?? resolution.settings.screen.flatMap { screenTargets.deviceMetadata(for: $0.captureTarget) }
        let metadata = DiscoveredMetadata(
            camera: resolution.camera?.deviceMetadata,
            microphone: resolution.microphone?.deviceMetadata,
            screen: screenMetadata
        )
        let sessionPayload = try await executeLiveCapture(
            plan: resolution.plan,
            metadata: metadata,
            duration: runDuration
        )
        payload["session"] = sessionPayload
        return payload
    }

    private static func quickStatus(_ command: Invocation) async -> [String: Any] {
        var (savedSettings, choices) = loadSavedRecordSetup()
        let folderOverride = command["folder"].map {
            URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true)
        }
        if let folderOverride {
            savedSettings.sessionsFolder = folderOverride
        }

        let (environment, _, permissionsPayload) = await buildQuickCaptureEnvironment(
            for: savedSettings,
            folderOverride: folderOverride,
            nameOverride: nil
        )

        let store = SettingsStore.shared
        let menuBar: [String: Any] = [
            "enabled": store.bool(for: "record.menuBar.enabled"),
            "afterCapture": store.string(for: "record.menuBar.afterCapture") ?? "review",
            "countdown": store.bool(for: "record.menuBar.countdown"),
            "dropAction": store.string(for: "record.menuBar.dropAction") ?? "open",
            "optionClickAction": store.string(for: "record.menuBar.optionClickAction") ?? "recordLast",
        ]

        let orderedModes: [QuickCaptureMode] = [.last, .desktop, .all, .frontmostWindow]
        let modes: [[String: Any]] = orderedModes.map { mode in
            let availability = QuickCaptureResolver.availability(
                mode: mode,
                savedSettings: savedSettings,
                choices: choices,
                environment: environment
            )
            var row: [String: Any] = [
                "mode": availability.mode.cliName,
                "title": availability.mode.displayTitle,
                "available": availability.isAvailable,
                "summary": availability.summary ?? NSNull(),
                "gaps": availability.gaps.map(describeQuickCaptureGap),
            ]
            if let disabledReason = availability.disabledReason {
                row["disabledReason"] = disabledReason
            } else {
                row["disabledReason"] = NSNull()
            }
            return row
        }

        var savedSetup: [String: Any] = [
            "cameraDeviceID": savedSettings.cameraDeviceID ?? NSNull(),
            "microphoneDeviceID": savedSettings.microphoneDeviceID ?? NSNull(),
            "screen": describeScreenChoice(savedSettings.screen) ?? NSNull(),
            "systemAudio": savedSettings.systemAudio,
            "separateVoiceFile": savedSettings.separateVoiceFile,
            "layoutID": savedSettings.layoutID,
            "sessionsFolder": savedSettings.sessionsFolder.path,
            "name": savedSettings.name,
        ]
        if RecordDiskSpace.isVolumeMissing(for: savedSettings.sessionsFolder) {
            savedSetup["volumeMissing"] = true
        }

        return [
            "menuBar": menuBar,
            "permissions": permissionsPayload,
            "savedSetup": savedSetup,
            "modes": modes,
        ]
    }

    private static func buildQuickCaptureEnvironment(
        for settings: RecordPlanSettings,
        folderOverride: URL?,
        nameOverride: String?,
        date: Date = Date()
    ) async -> (QuickCaptureEnvironment, RecordScreenShareableTargets, [String: String]) {
        let authorizer = SystemRecordCapturePermissionAuthorizer()
        let cameraAuth = authorizer.authorizationStatus(for: .camera)
        let micAuth = authorizer.authorizationStatus(for: .microphone)
        let screenAuth = authorizer.authorizationStatus(for: .screen)
        let permissions = QuickCapturePermissions(
            camera: cameraAuth,
            microphone: micAuth,
            screen: screenAuth
        )

        let discovery = SystemRecordCaptureDeviceDiscovery()
        let cameras = discovery.devices(for: .camera)
        let microphones = discovery.devices(for: .microphone)

        let screenTargets: RecordScreenShareableTargets
        if screenAuth == .authorized {
            let screenDiscovery = SystemRecordScreenTargetDiscovery(
                authorizer: authorizer,
                operationTimeout: .seconds(5)
            )
            screenTargets = (try? await screenDiscovery.discoverTargets(
                excludingDesktopWindows: true,
                onScreenWindowsOnly: true
            )) ?? RecordScreenShareableTargets()
        } else {
            screenTargets = RecordScreenShareableTargets()
        }

        let frontmostWindowID: UInt32? = screenTargets.windows.first(where: { $0.isOnScreen && $0.isActive })?.windowID
            ?? screenTargets.windows.first(where: \.isOnScreen)?.windowID

        let baseFolder = folderOverride ?? settings.sessionsFolder
        let sessionName = nameOverride ?? settings.name
        let expectedSessionFolder = baseFolder.appendingPathComponent(
            RecordTakeNaming.sessionFolderName(name: sessionName, date: date),
            isDirectory: true
        )
        let existingTakeNumbers = readExistingTakeNumbers(in: expectedSessionFolder)

        let environment = QuickCaptureEnvironment(
            cameras: cameras,
            microphones: microphones,
            screenTargets: screenTargets,
            permissions: permissions,
            frontmostWindowID: frontmostWindowID,
            existingTakeNumbers: existingTakeNumbers,
            date: date,
            timeZone: .current
        )
        let permissionsPayload: [String: String] = [
            "camera": cameraAuth.rawValue,
            "microphone": micAuth.rawValue,
            "screen": screenAuth.rawValue,
        ]
        return (environment, screenTargets, permissionsPayload)
    }

    /// The setup Lutty saved, and what else it knows about the chosen sources.
    private static func loadSavedRecordSetup() -> (RecordPlanSettings, CaptureChoices) {
        var defaults = RecordPlanSettings()
        let store: UserDefaults
        if UserDefaults.standard.data(forKey: "LuttyPreferences.v1") != nil {
            store = .standard
        } else if ProcessInfo.processInfo.environment["LUTTY_SETTINGS_DIR"] == nil,
                  let app = UserDefaults(suiteName: "com.michaelburgess-d.lutty") {
            store = app
        } else {
            return (defaults, CaptureChoices())
        }
        guard let rawData = store.data(forKey: "LuttyPreferences.v1"),
              let envelope = try? JSONDecoder().decode(SavedPreferencesEnvelope.self, from: rawData),
              let saved = envelope.record else {
            return (defaults, CaptureChoices())
        }
        let choices = CaptureChoices(
            camera: saved.camera, microphone: saved.microphone, screen: saved.screen,
            deviceNames: store.dictionary(forKey: CaptureChoices.deviceNamesKey) as? [String: String] ?? [:],
            recentScreens: store.data(forKey: CaptureChoices.recentScreensKey)
                .flatMap { try? JSONDecoder().decode([RecordRecentScreenTarget].self, from: $0) } ?? [])

        if let camera = saved.camera {
            defaults.cameraDeviceID = (camera == "none" || camera.isEmpty) ? nil : camera
        }
        if let microphone = saved.microphone {
            defaults.microphoneDeviceID = (microphone == "none" || microphone.isEmpty) ? nil : microphone
        }
        if let screen = saved.screen {
            defaults.screen = parseSavedScreenChoice(screen)
        }
        if let systemAudio = saved.systemAudio {
            defaults.systemAudio = systemAudio
        }
        if let separateVoiceFile = saved.separateVoiceFile {
            defaults.separateVoiceFile = separateVoiceFile
        }
        if let cameraCodec = saved.cameraCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) {
            defaults.cameraCodec = cameraCodec
        }
        if let screenCodec = saved.screenCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) {
            defaults.screenCodec = screenCodec
        }
        if let fps = saved.screenFrameRate, fps == 30 || fps == 60 {
            defaults.screenFrameRate = fps
        }
        if let fullRetina = saved.screenFullRetina {
            defaults.screenFullRetina = fullRetina
        }
        if let showsCursor = saved.showsCursor {
            defaults.showsCursor = showsCursor
        }
        if let recordPointerLog = saved.recordPointerLog {
            defaults.recordPointerLog = recordPointerLog
        }
        if let copyAttachments = saved.copyAttachments {
            defaults.copyAttachments = copyAttachments
        }
        if let layoutID = saved.layoutID, CompositeLayout.builtIn(id: layoutID) != nil {
            defaults.layoutID = layoutID
        }
        if let folder = saved.sessionsFolder, !folder.isEmpty {
            defaults.sessionsFolder = URL(fileURLWithPath: folder, isDirectory: true)
        }
        if let name = saved.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.name = name
        }
        return (defaults, choices)
    }

    private static func parseSavedScreenChoice(_ saved: String) -> RecordScreenChoice? {
        guard saved != "none", let colon = saved.firstIndex(of: ":") else {
            return nil
        }
        let kind = saved[..<colon]
        let value = String(saved[saved.index(after: colon)...])
        switch kind {
        case "display":
            return UInt32(value).map { .display(id: $0) }
        case "window":
            return UInt32(value).map { .window(id: $0) }
        case "app":
            guard !value.isEmpty else { return nil }
            if let at = value.lastIndex(of: "@"),
               let displayID = UInt32(value[value.index(after: at)...]) {
                let bundle = String(value[..<at])
                return bundle.isEmpty ? nil : .application(bundleIdentifier: bundle, displayID: displayID)
            }
            return .application(bundleIdentifier: value, displayID: nil)
        default:
            return nil
        }
    }

    private static func describeScreenChoice(_ choice: RecordScreenChoice?) -> [String: Any]? {
        guard let choice else { return nil }
        switch choice {
        case let .display(id):
            return ["kind": "display", "id": id]
        case let .window(id):
            return ["kind": "window", "id": id]
        case let .application(bundleIdentifier, displayID):
            var row: [String: Any] = ["kind": "application", "bundleIdentifier": bundleIdentifier]
            if let displayID { row["displayID"] = displayID }
            return row
        }
    }

    private static func describeQuickCaptureGap(_ gap: QuickCaptureGap) -> [String: Any] {
        var row: [String: Any] = [
            "stream": gap.stream.rawValue,
            "message": gap.message,
        ]
        if let requestedID = gap.requestedID {
            row["requestedID"] = requestedID
        }
        return row
    }

    private static func describeQuickCaptureResolution(
        _ resolution: QuickCaptureResolution,
        planOnly: Bool
    ) throws -> [String: Any] {
        var sources: [String: Any] = [:]
        if let camera = resolution.camera {
            sources["camera"] = [
                "id": camera.id,
                "name": camera.name,
                "isDefault": camera.isDefault,
            ] as [String: Any]
        } else {
            sources["camera"] = NSNull()
        }
        if let microphone = resolution.microphone {
            sources["microphone"] = [
                "id": microphone.id,
                "name": microphone.name,
                "isDefault": microphone.isDefault,
            ] as [String: Any]
        } else {
            sources["microphone"] = NSNull()
        }
        if let display = resolution.screenDisplay {
            let native = display.nativePixelSize
            sources["screen"] = [
                "kind": "display",
                "id": display.displayID,
                "name": display.name,
                "isMain": display.isMain,
                "pixelWidth": native.width,
                "pixelHeight": native.height,
            ] as [String: Any]
        } else if let window = resolution.screenWindow {
            var row: [String: Any] = [
                "kind": "window",
                "id": window.windowID,
                "displayName": window.displayName,
            ]
            if let title = window.title { row["title"] = title }
            if let ownerName = window.ownerName { row["ownerName"] = ownerName }
            if let bundleID = window.ownerBundleIdentifier { row["ownerBundleIdentifier"] = bundleID }
            sources["screen"] = row
        } else if let screenChoice = describeScreenChoice(resolution.settings.screen) {
            sources["screen"] = screenChoice
        } else {
            sources["screen"] = NSNull()
        }

        var planPayload = (try json(resolution.plan) as? [String: Any]) ?? [:]
        if RecordDiskSpace.isVolumeMissing(for: resolution.plan.sessionFolder) {
            var warnings = (planPayload["warnings"] as? [String]) ?? []
            warnings.append("Destination volume is not mounted: \(resolution.plan.sessionFolder.path)")
            planPayload["warnings"] = warnings
        }

        return [
            "mode": resolution.mode.cliName,
            "title": resolution.mode.displayTitle,
            "planOnly": planOnly,
            "summary": resolution.summary,
            "sources": sources,
            "gaps": resolution.gaps.map(describeQuickCaptureGap),
            "sessionFolder": resolution.plan.sessionFolder.path,
            "takeNumber": resolution.plan.nextTakeNumber,
            "takeFolderName": resolution.plan.takeFolderName,
            "plan": planPayload,
        ]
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
        let content = command.values("content")
        guard !content.contains(where: \.isEmpty) else { throw CLIError.usage("--content needs a path.") }
        let contentPaths = content.map(WorkspaceState.path)

        let micChannelsRaw = try command.choice(
            (command["mic-channels"] ?? RecordMicrophoneChannelMode.monoMix.rawValue).lowercased(),
            from: RecordMicrophoneChannelMode.allCases.map(\.rawValue),
            label: "mic-channels"
        )
        let microphoneChannelMode = RecordMicrophoneChannelMode(rawValue: micChannelsRaw) ?? .monoMix

        let hdrRaw = try command.choice(
            (command["hdr"] ?? "off").lowercased(),
            from: ["on", "off"],
            label: "hdr"
        )
        let cameraHDR = hdrRaw == "on"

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
            name: command["name"] ?? RecordTakeNaming.defaultSessionName,
            microphoneChannelMode: microphoneChannelMode,
            cameraHDR: cameraHDR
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
