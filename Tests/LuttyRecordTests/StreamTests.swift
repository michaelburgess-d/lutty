import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyRecord
@testable import LuttyComposite

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct StreamTests {

    // MARK: - Fake Display Provider

    private final class FakeStreamDisplayProvider: StreamDisplayProvider, @unchecked Sendable {
        enum CallEvent: Equatable, Sendable {
            case createVirtualDisplay(name: String, width: Int, height: Int, fps: Int)
            case destroyVirtualDisplay(CGDirectDisplayID)
            case openOutputWindow(StreamOutputRoute)
            case closeOutputWindow
        }

        private struct State {
            var isVirtualDisplaySupported: Bool
            var failVirtualDisplayCreationWith: Error?
            var failOpenOutputWindowOnVirtual: Error?
            var nextVirtualDisplayID: CGDirectDisplayID
            var realDisplays: [StreamDisplayTargetInfo]
            var events: [CallEvent] = []
        }

        private let state: OSAllocatedUnfairLock<State>

        init(
            isVirtualDisplaySupported: Bool = true,
            failVirtualDisplayCreationWith: Error? = nil,
            failOpenOutputWindowOnVirtual: Error? = nil,
            startingVirtualDisplayID: CGDirectDisplayID = 77_001,
            realDisplays: [StreamDisplayTargetInfo] = []
        ) {
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    isVirtualDisplaySupported: isVirtualDisplaySupported,
                    failVirtualDisplayCreationWith: failVirtualDisplayCreationWith,
                    failOpenOutputWindowOnVirtual: failOpenOutputWindowOnVirtual,
                    nextVirtualDisplayID: startingVirtualDisplayID,
                    realDisplays: realDisplays
                )
            )
        }

        var isVirtualDisplaySupported: Bool {
            state.withLock { $0.isVirtualDisplaySupported }
        }

        var events: [CallEvent] {
            state.withLock { $0.events }
        }

        func createVirtualDisplay(
            name: String,
            size: StreamDisplaySize,
            frameRate: StreamFrameRate
        ) throws -> StreamDisplayTargetInfo {
            try state.withLock { state in
                state.events.append(.createVirtualDisplay(
                    name: name,
                    width: size.width,
                    height: size.height,
                    fps: frameRate.rawValue
                ))
                if let error = state.failVirtualDisplayCreationWith {
                    throw error
                }
                let displayID = state.nextVirtualDisplayID
                state.nextVirtualDisplayID += 1
                return StreamDisplayTargetInfo(
                    displayID: displayID,
                    name: name,
                    widthPixels: size.width,
                    heightPixels: size.height,
                    pointPixelScale: 1.0,
                    refreshRateHz: Double(frameRate.rawValue),
                    isMain: false,
                    isVirtual: true
                )
            }
        }

        func destroyVirtualDisplay(displayID: CGDirectDisplayID) {
            state.withLock { state in
                state.events.append(.destroyVirtualDisplay(displayID))
            }
        }

        func availableRealDisplays(
            excluding excludedDisplayIDs: Set<CGDirectDisplayID>
        ) -> [StreamDisplayTargetInfo] {
            state.withLock { state in
                state.realDisplays.filter { !excludedDisplayIDs.contains($0.displayID) }
            }
        }

        func openOutputWindow(on target: StreamOutputRoute) throws {
            try state.withLock { state in
                state.events.append(.openOutputWindow(target))
                if case .virtualDisplay = target, let error = state.failOpenOutputWindowOnVirtual {
                    throw error
                }
            }
        }

        func closeOutputWindow() {
            state.withLock { state in
                state.events.append(.closeOutputWindow)
            }
        }
    }

    // MARK: - Presets & Sizes

    @Test("StreamDisplayPreset exposes all 7 Plan 83 presets with 1920x1080 Full HD default and parses aliases")
    func displayPresetsAndAliases() {
        #expect(StreamDisplayPreset.allCases.count == 7)
        #expect(StreamDisplayPreset.defaultPreset == .fullHD)
        #expect(StreamDisplayPreset.fullHD.isDefault == true)
        #expect(StreamDisplayPreset.fullHD.fixedSize == StreamDisplaySize.fullHD)
        #expect(StreamDisplayPreset.fullHD.fixedSize?.width == 1920)
        #expect(StreamDisplayPreset.fullHD.fixedSize?.height == 1080)
        #expect(StreamDisplayPreset.fullHD.aspect == "16:9")

        for preset in StreamDisplayPreset.allCases where preset != .fullHD {
            #expect(preset.isDefault == false)
        }

        #expect(StreamDisplayPreset.hd.fixedSize == .hd)
        #expect(StreamDisplayPreset.qhd.fixedSize == .qhd)
        #expect(StreamDisplayPreset.uhd4K.fixedSize == .uhd4K)
        #expect(StreamDisplayPreset.vertical.fixedSize == .vertical)
        #expect(StreamDisplayPreset.vertical.aspect == "9:16")
        #expect(StreamDisplayPreset.square.fixedSize == .square)
        #expect(StreamDisplayPreset.square.aspect == "1:1")
        #expect(StreamDisplayPreset.custom.fixedSize == nil)
        #expect(StreamDisplayPreset.custom.aspect == "Custom")

        #expect(StreamDisplayPreset.parse("full-hd") == .fullHD)
        #expect(StreamDisplayPreset.parse(" FULLHD ") == .fullHD)
        #expect(StreamDisplayPreset.parse("1080p") == .fullHD)
        #expect(StreamDisplayPreset.parse("hd") == .hd)
        #expect(StreamDisplayPreset.parse("720P") == .hd)
        #expect(StreamDisplayPreset.parse("qhd") == .qhd)
        #expect(StreamDisplayPreset.parse("1440p") == .qhd)
        #expect(StreamDisplayPreset.parse("4k") == .uhd4K)
        #expect(StreamDisplayPreset.parse("2160p") == .uhd4K)
        #expect(StreamDisplayPreset.parse("UHD") == .uhd4K)
        #expect(StreamDisplayPreset.parse("vertical") == .vertical)
        #expect(StreamDisplayPreset.parse("portrait") == .vertical)
        #expect(StreamDisplayPreset.parse("9:16") == .vertical)
        #expect(StreamDisplayPreset.parse("square") == .square)
        #expect(StreamDisplayPreset.parse("1:1") == .square)
        #expect(StreamDisplayPreset.parse("custom") == .custom)
        #expect(StreamDisplayPreset.parse("unknown-preset") == nil)
    }

    @Test("StreamDisplaySize validates even bounds and parses preset names and WxH tokens")
    func displaySizeValidationAndParsing() throws {
        let validCustom = try StreamDisplaySize.validated(width: 1600, height: 900)
        #expect(validCustom.width == 1600)
        #expect(validCustom.height == 900)
        #expect(validCustom.matchedPreset == .custom)
        #expect(validCustom.formatted == "1600×900")
        #expect(validCustom.cliToken == "1600x900")
        #expect(validCustom.cgSize == CGSize(width: 1600, height: 900))
        #expect(abs(validCustom.aspectRatio - (16.0 / 9.0)) < 0.0001)

        // Odd dimensions throw oddDimension
        #expect(throws: StreamFormatError.oddDimension(dimension: "width", value: 1921)) {
            _ = try StreamDisplaySize.validated(width: 1921, height: 1080)
        }
        #expect(throws: StreamFormatError.oddDimension(dimension: "height", value: 1081)) {
            _ = try StreamDisplaySize.validated(width: 1920, height: 1081)
        }

        // Below min and above max throw outOfRange
        #expect(throws: StreamFormatError.outOfRange(
            dimension: "width",
            value: 318,
            min: StreamDisplaySize.minDimension,
            max: StreamDisplaySize.maxDimension
        )) {
            _ = try StreamDisplaySize.validated(width: 318, height: 720)
        }
        #expect(throws: StreamFormatError.outOfRange(
            dimension: "height",
            value: 7682,
            min: StreamDisplaySize.minDimension,
            max: StreamDisplaySize.maxDimension
        )) {
            _ = try StreamDisplaySize.validated(width: 1920, height: 7682)
        }

        // Parsing WxH, W×H, and presets
        #expect(try StreamDisplaySize.parse("1280x720") == .hd)
        #expect(try StreamDisplaySize.parse("1920×1080") == .fullHD)
        #expect(try StreamDisplaySize.parse(" 2560 × 1440 ") == .qhd)
        #expect(try StreamDisplaySize.parse("4k") == .uhd4K)
        #expect(try StreamDisplaySize.parse("vertical") == .vertical)
        #expect(try StreamDisplaySize.parse("1280x720").matchedPreset == .hd)

        #expect(throws: StreamFormatError.invalidSizeSpecification("")) {
            _ = try StreamDisplaySize.parse("")
        }
        #expect(throws: StreamFormatError.invalidSizeSpecification("custom")) {
            _ = try StreamDisplaySize.parse("custom")
        }
        #expect(throws: StreamFormatError.invalidSizeSpecification("not-a-size")) {
            _ = try StreamDisplaySize.parse("not-a-size")
        }
    }

    @Test("StreamFrameRate validates 30 and 60 fps and rejects unsupported values")
    func frameRateValidation() throws {
        #expect(StreamFrameRate.defaultRate == .fps30)
        #expect(try StreamFrameRate.validated(30) == .fps30)
        #expect(try StreamFrameRate.validated(60) == .fps60)
        #expect(StreamFrameRate.fps30.title == "30 fps")
        #expect(StreamFrameRate.fps60.title == "60 fps")
        #expect(abs(StreamFrameRate.fps30.frameIntervalSeconds - (1.0 / 30.0)) < 0.0001)
        #expect(abs(StreamFrameRate.fps60.frameIntervalSeconds - (1.0 / 60.0)) < 0.0001)

        #expect(throws: StreamFormatError.unsupportedFrameRate(24)) {
            _ = try StreamFrameRate.validated(24)
        }
        #expect(throws: StreamFormatError.unsupportedFrameRate(120)) {
            _ = try StreamFrameRate.validated(120)
        }
    }

    // MARK: - Connect Guide

    @Test("StreamConnectGuide covers all 5 meeting apps with Plan 83 tips and alias parsing")
    func connectGuidesAndAliases() throws {
        #expect(StreamConnectApp.allCases == [.zoom, .teams, .meet, .slack, .other])
        #expect(StreamConnectApp.parse("zoom") == .zoom)
        #expect(StreamConnectApp.parse("microsoft-teams") == .teams)
        #expect(StreamConnectApp.parse("ms-teams") == .teams)
        #expect(StreamConnectApp.parse("google-meet") == .meet)
        #expect(StreamConnectApp.parse("slack-huddles") == .slack)
        #expect(StreamConnectApp.parse("other") == .other)
        #expect(StreamConnectApp.parse("unknown") == nil)
        #expect(throws: StreamFormatError.unknownConnectApp("discord")) {
            _ = try StreamConnectApp.validated("discord")
        }

        for app in StreamConnectApp.allCases {
            let guide = StreamConnectGuide.guide(for: app)
            #expect(guide.app == app)
            #expect(guide.title == app.title)
            #expect(guide.shareTargetName == StreamFormatConfiguration.defaultDisplayName)
            #expect(!guide.steps.isEmpty)
            #expect(guide.audioNote.contains("microphone"))
            #expect(guide.cameraTip.contains("turn off your camera"))
        }

        let zoom = StreamConnectGuide.guide(for: .zoom)
        #expect(zoom.steps.joined(separator: " ").contains("Optimize for video clip"))

        let teams = StreamConnectGuide.guide(for: .teams)
        #expect(teams.steps.joined(separator: " ").contains("Include sound"))
        #expect(teams.notes.joined(separator: " ").contains("Teams audio driver"))

        let meet = StreamConnectGuide.guide(for: .meet)
        #expect(meet.steps.joined(separator: " ").contains("Also share system audio"))
        #expect(meet.notes.joined(separator: " ").contains("Screen Recording permission"))

        let slack = StreamConnectGuide.guide(for: .slack)
        #expect(slack.steps.joined(separator: " ").contains("Share system audio"))

        let other = StreamConnectGuide.guide(for: .other)
        #expect(other.steps.joined(separator: " ").contains(StreamFormatConfiguration.defaultWindowTitle))
    }

    // MARK: - Output Router & Virtual Display Exclusion

    @Test("StreamOutputRouter registers virtual display exclusion on start and unregisters on stop")
    func routerVirtualDisplayLifecycleAndExclusion() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let provider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            startingVirtualDisplayID: 77_100
        )
        let router = StreamOutputRouter()
        let config = StreamFormatConfiguration(size: .fullHD, frameRate: .fps30)

        let started = try router.startOutput(configuration: config, provider: provider)
        #expect(started.fallbackNotice == nil)
        guard case let .virtualDisplay(displayID, name, size, frameRate) = started.route else {
            Issue.record("Expected virtualDisplay route, got \(started.route)")
            return
        }
        #expect(displayID == 77_100)
        #expect(name == StreamFormatConfiguration.defaultDisplayName)
        #expect(size == .fullHD)
        #expect(frameRate == .fps30)
        #expect(StreamVirtualDisplayExclusion.isExcluded(displayID) == true)

        router.stopOutput(route: started.route, provider: provider)
        #expect(StreamVirtualDisplayExclusion.isExcluded(displayID) == false)
        #expect(provider.events == [
            .createVirtualDisplay(name: StreamFormatConfiguration.defaultDisplayName, width: 1920, height: 1080, fps: 30),
            .openOutputWindow(started.route),
            .closeOutputWindow,
            .destroyVirtualDisplay(77_100)
        ])
    }

    @Test("StreamOutputRouter falls back to secondary real display skipping main when virtual display fails")
    func routerFallsBackToSecondaryRealDisplay() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let mainDisplay = StreamDisplayTargetInfo(
            displayID: 77_200,
            name: "Built-in Retina",
            widthPixels: 3024,
            heightPixels: 1964,
            pointPixelScale: 2.0,
            refreshRateHz: 120.0,
            isMain: true,
            isVirtual: false
        )
        let secondaryDisplay = StreamDisplayTargetInfo(
            displayID: 77_201,
            name: "Studio Display",
            widthPixels: 2560,
            heightPixels: 1440,
            pointPixelScale: 2.0,
            refreshRateHz: 60.0,
            isMain: false,
            isVirtual: false
        )

        let unsupportedProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: false,
            realDisplays: [mainDisplay, secondaryDisplay]
        )
        let router = StreamOutputRouter()
        let result = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .fullHD),
            provider: unsupportedProvider
        )
        #expect(result.fallbackNotice != nil)
        guard case let .realDisplay(displayID, name, actualSize) = result.route else {
            Issue.record("Expected realDisplay fallback, got \(result.route)")
            return
        }
        #expect(displayID == 77_201)
        #expect(name == "Studio Display")
        #expect(actualSize == .qhd)

        // Also falls back when createVirtualDisplay throws at runtime
        let failingProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            failVirtualDisplayCreationWith: StreamFormatError.virtualDisplayCreationFailed("applySettings returned false"),
            realDisplays: [mainDisplay, secondaryDisplay]
        )
        let failedResult = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .fullHD),
            provider: failingProvider
        )
        #expect(failedResult.fallbackNotice != nil)
        #expect(failedResult.route == .realDisplay(displayID: 77_201, name: "Studio Display", actualSize: .qhd))
    }

    @Test("StreamOutputRouter falls back to outputWindow when virtual display fails and no secondary display exists")
    func routerFallsBackToOutputWindow() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let mainOnly = StreamDisplayTargetInfo(
            displayID: 77_300,
            name: "Main Display",
            widthPixels: 2560,
            heightPixels: 1600,
            pointPixelScale: 2.0,
            refreshRateHz: 60.0,
            isMain: true,
            isVirtual: false
        )
        let provider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            failVirtualDisplayCreationWith: StreamFormatError.virtualDisplayCreationFailed("unavailable"),
            realDisplays: [mainOnly]
        )
        let router = StreamOutputRouter()
        let result = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .hd),
            provider: provider
        )
        #expect(result.route == .outputWindow(size: .hd))
        #expect(result.fallbackNotice != nil)
        #expect(result.route.displayID == nil)
        #expect(result.route.outputSize == .hd)
    }

    @Test("StreamOutputRouter.recreateForSizeChange destroys old virtual display BEFORE creating replacement")
    func routerRecreateForSizeChangeOrdersTeardownBeforeCreate() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let provider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            startingVirtualDisplayID: 77_400
        )
        let router = StreamOutputRouter()
        let initialConfig = StreamFormatConfiguration(size: .fullHD, frameRate: .fps30)
        let initial = try router.startOutput(configuration: initialConfig, provider: provider)
        #expect(StreamVirtualDisplayExclusion.isExcluded(77_400) == true)

        let updatedConfig = StreamFormatConfiguration(size: .qhd, frameRate: .fps60)
        let recreated = try router.recreateForSizeChange(
            currentRoute: initial.route,
            updatedConfiguration: updatedConfig,
            provider: provider
        )
        #expect(recreated.fallbackNotice == nil)
        #expect(recreated.route == .virtualDisplay(
            displayID: 77_401,
            name: StreamFormatConfiguration.defaultDisplayName,
            size: .qhd,
            frameRate: .fps60
        ))
        #expect(StreamVirtualDisplayExclusion.isExcluded(77_400) == false)
        #expect(StreamVirtualDisplayExclusion.isExcluded(77_401) == true)

        // Verify strict call order: close + destroy old display strictly precede create new display.
        #expect(provider.events == [
            .createVirtualDisplay(name: StreamFormatConfiguration.defaultDisplayName, width: 1920, height: 1080, fps: 30),
            .openOutputWindow(initial.route),
            .closeOutputWindow,
            .destroyVirtualDisplay(77_400),
            .createVirtualDisplay(name: StreamFormatConfiguration.defaultDisplayName, width: 2560, height: 1440, fps: 60),
            .openOutputWindow(recreated.route)
        ])
    }

    @Test("RecordScreenCaptureHelpers.filterDisplays excludes active virtual display ID cleanly")
    func screenCaptureHelpersFilterExcludesActiveVirtualDisplay() {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let realDisplay = RecordScreenDisplayDescriptor(
            displayID: 77_500,
            widthPoints: 1920,
            heightPoints: 1080,
            pointPixelScale: 2.0,
            isMain: true
        )
        let virtualDisplay = RecordScreenDisplayDescriptor(
            displayID: 77_501,
            widthPoints: 1920,
            heightPoints: 1080,
            pointPixelScale: 1.0,
            isMain: false
        )

        StreamVirtualDisplayExclusion.register(virtualDisplay.displayID)
        let filtered = RecordScreenCaptureHelpers.filterDisplays([realDisplay, virtualDisplay], excluding: [])
        #expect(filtered.map(\.displayID) == [77_500])

        let viaRegistry = StreamVirtualDisplayExclusion.filter([realDisplay, virtualDisplay])
        #expect(viaRegistry.map(\.displayID) == [77_500])
    }

    // MARK: - Frame Delivery Hub

    @Test("StreamFrameDeliveryHub fans out each composed frame once per output and retains late source frames")
    func frameDeliveryHubFanoutAndLateSourceRetention() {
        let hub = StreamFrameDeliveryHub<String>()
        let outputALog = OSAllocatedUnfairLock<[(UInt64, String)]>(initialState: [])
        let outputBLog = OSAllocatedUnfairLock<[(UInt64, String)]>(initialState: [])

        hub.registerOutput(id: "preview") { seq, frame in
            outputALog.withLock { $0.append((seq, frame)) }
        }
        hub.registerOutput(id: "virtual-display") { seq, frame in
            outputBLog.withLock { $0.append((seq, frame)) }
        }

        let seq1 = hub.publishComposedFrame("frame-1")
        let seq2 = hub.publishComposedFrame("frame-2")
        #expect(seq1 == 1)
        #expect(seq2 == 2)
        #expect(hub.publishedFrameCount == 2)

        hub.unregisterOutput(id: "preview")
        let seq3 = hub.publishComposedFrame("frame-3")
        #expect(seq3 == 3)

        let receivedA = outputALog.withLock { $0 }
        let receivedB = outputBLog.withLock { $0 }
        #expect(receivedA.map(\.0) == [1, 2])
        #expect(receivedA.map(\.1) == ["frame-1", "frame-2"])
        #expect(receivedB.map(\.0) == [1, 2, 3])
        #expect(receivedB.map(\.1) == ["frame-1", "frame-2", "frame-3"])
        #expect(hub.registeredOutputIDs == ["virtual-display"])

        // Late-source retention: updating camera keeps prior screen (focus) frame intact.
        hub.updateSourceFrame("screen-t0", for: .focus)
        hub.updateSourceFrame("cam-t0", for: .camera)
        hub.updateSourceFrame("cam-t1", for: .camera)

        let snapshot = hub.currentSourceFrames()
        #expect(snapshot[.focus] == "screen-t0")
        #expect(snapshot[.camera] == "cam-t1")

        hub.clearSourceFrame(for: .focus)
        #expect(hub.sourceFrame(for: .focus) == nil)
        #expect(hub.sourceFrame(for: .camera) == "cam-t1")

        hub.clearAllSources()
        #expect(hub.currentSourceFrames().isEmpty)
    }

    // MARK: - Monitor Policy Stream Continuity

    @Test("RecordMonitorPolicy keeps camera and screen running while Stream is On Air even when occluded or on another tab")
    func monitorPolicyStreamOnAirContinuity() {
        let onAirOccluded = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: false,
            section: .composite,
            phase: .idle,
            appActive: false,
            windowVisible: false,
            previewPaused: true,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: false,
            streamOnAir: true
        ))
        #expect(onAirOccluded.monitorsAllowed == true)
        #expect(onAirOccluded.camera == .run)
        #expect(onAirOccluded.screen == .run)
        #expect(onAirOccluded.microphone == .stop)
        #expect(onAirOccluded.suspensionReason == nil)

        // Stream preview paused while off-air yields pausedByUser
        let streamPaused = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: .stream,
            phase: .idle,
            appActive: true,
            windowVisible: true,
            previewPaused: true,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: true,
            streamOnAir: false
        ))
        #expect(streamPaused.monitorsAllowed == false)
        #expect(streamPaused.camera == .stop)
        #expect(streamPaused.screen == .stop)
        #expect(streamPaused.microphone == .stop)
        #expect(streamPaused.suspensionReason == .pausedByUser)

        // When Record too takes over hardware, preparing/starting/recording transition cleanly even while On Air.
        for phase in [RecordMonitorPhase.preparing, .starting] {
            let transition = RecordMonitorPolicy.evaluate(RecordMonitorInput(
                stageVisible: true,
                section: .stream,
                phase: phase,
                appActive: false,
                windowVisible: false,
                hasCamera: true,
                cameraAuthorized: true,
                hasMicrophone: true,
                microphoneAuthorized: true,
                hasScreen: true,
                screenAuthorizedOrPicker: true,
                streamPreviewActive: true,
                streamOnAir: true
            ))
            #expect(transition.monitorsAllowed == false)
            #expect(transition.camera == .holdForRelease)
            #expect(transition.screen == .holdForRelease)
            #expect(transition.microphone == .holdForRelease)
            #expect(transition.suspensionReason == .recordingTransition)
        }

        let recording = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: .stream,
            phase: .recording,
            appActive: false,
            windowVisible: false,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: true,
            streamOnAir: true
        ))
        #expect(recording.monitorsAllowed == false)
        #expect(recording.camera == .stop)
        #expect(recording.screen == .stop)
        #expect(recording.microphone == .holdForRecording)
        #expect(recording.suspensionReason == .recordingTransition)
    }

    // MARK: - Virtual Display System Probe & Video Frame Tap Box

    @Test("StreamVirtualDisplayProbe.currentStatus reports fallback order and active virtual display IDs safely")
    func virtualDisplayProbeCurrentStatus() {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()
        StreamVirtualDisplayExclusion.register(77_900)

        let status = StreamVirtualDisplayProbe.currentStatus()
        #expect(status.fallbackOrder == ["virtual-display", "real-display", "output-window"])
        #expect(status.activeVirtualDisplayIDs.contains(77_900))
    }

    @Test("RecordVideoFrameTapBox carries CVPixelBuffer and host timestamp across Sendable boundaries")
    func videoFrameTapBoxPreservesPixelBufferAndTimestamp() throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            16,
            16,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        #expect(status == kCVReturnSuccess)
        let pixelBuffer = try #require(buffer)
        let box = RecordVideoFrameTapBox(pixelBuffer: pixelBuffer, hostNanoseconds: 123_456_789)
        #expect(CVPixelBufferGetWidth(box.pixelBuffer) == 16)
        #expect(CVPixelBufferGetHeight(box.pixelBuffer) == 16)
        #expect(box.hostNanoseconds == 123_456_789)
    }

    // MARK: - Review Regression Tests (R1, R4, R7, R9, R10, R11, R12, R13, R17)

    @Test("R1: RecordMonitorPolicy allows live Stream camera/screen in .review while keeping Capture .review stopped")
    func monitorPolicyReviewPhaseStreamAndCapture() {
        // Stream On Air in .review keeps camera & screen running with nil suspensionReason, mic stopped.
        let onAirReview = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: false,
            section: .capture,
            phase: .review,
            appActive: false,
            windowVisible: false,
            previewPaused: true,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: false,
            streamOnAir: true
        ))
        #expect(onAirReview.monitorsAllowed == true)
        #expect(onAirReview.camera == .run)
        #expect(onAirReview.screen == .run)
        #expect(onAirReview.microphone == .stop)
        #expect(onAirReview.suspensionReason == nil)

        // Stream stage preview (off-air) in .review runs camera & screen with nil suspensionReason.
        let streamPreviewReview = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: .stream,
            phase: .review,
            appActive: true,
            windowVisible: true,
            previewPaused: false,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: true,
            streamOnAir: false
        ))
        #expect(streamPreviewReview.monitorsAllowed == true)
        #expect(streamPreviewReview.camera == .run)
        #expect(streamPreviewReview.screen == .run)
        #expect(streamPreviewReview.microphone == .stop)
        #expect(streamPreviewReview.suspensionReason == nil)

        // Stream stage hidden in .review (off-air) stops monitors with .inactiveStage.
        let streamHiddenReview = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: false,
            section: .stream,
            phase: .review,
            appActive: true,
            windowVisible: true,
            previewPaused: false,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: true,
            streamOnAir: false
        ))
        #expect(streamHiddenReview.monitorsAllowed == false)
        #expect(streamHiddenReview.camera == .stop)
        #expect(streamHiddenReview.screen == .stop)
        #expect(streamHiddenReview.suspensionReason == .inactiveStage)

        // Capture in .review stays stopped with .inactiveStage (existing Capture policy preserved).
        let captureReview = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: .capture,
            phase: .review,
            appActive: true,
            windowVisible: true,
            previewPaused: false,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: false,
            streamOnAir: false
        ))
        #expect(captureReview.monitorsAllowed == false)
        #expect(captureReview.camera == .stop)
        #expect(captureReview.screen == .stop)
        #expect(captureReview.microphone == .stop)
        #expect(captureReview.suspensionReason == .inactiveStage)
    }

    @Test("R12: RecordMonitorPolicy reports .windowOccluded when Stream stage preview is off-air and window is occluded")
    func monitorPolicyStreamWindowOccluded() {
        let occluded = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: .stream,
            phase: .idle,
            appActive: false,
            windowVisible: false,
            previewPaused: false,
            hasCamera: true,
            cameraAuthorized: true,
            hasMicrophone: true,
            microphoneAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: true,
            streamOnAir: false
        ))
        #expect(occluded.monitorsAllowed == false)
        #expect(occluded.camera == .stop)
        #expect(occluded.screen == .stop)
        #expect(occluded.suspensionReason == .windowOccluded)
    }

    @Test("R4 & R7: StreamDisplayPlacement converts CG bounds, computes multi-monitor off-corner origin, and clamps pointer to nearest display")
    func displayPlacementGeometryAndPointerClamping() {
        // cocoaFrame returns nil on empty bounds or non-positive primary height
        #expect(StreamDisplayPlacement.cocoaFrame(fromCGDisplayBounds: .zero, primaryDisplayHeight: 1080) == nil)
        #expect(StreamDisplayPlacement.cocoaFrame(
            fromCGDisplayBounds: CGRect(x: 1920, y: 1080, width: 1920, height: 1080),
            primaryDisplayHeight: 0
        ) == nil)

        // Valid CG -> Cocoa Y-flip (primary height 1080, display placed at (1920, 1080, 1920x1080) -> cocoa y = 1080 - 1080 - 1080 = -1080)
        let cocoa = StreamDisplayPlacement.cocoaFrame(
            fromCGDisplayBounds: CGRect(x: 1920, y: 1080, width: 1920, height: 1080),
            primaryDisplayHeight: 1080
        )
        #expect(cocoa == NSRect(x: 1920, y: -1080, width: 1920, height: 1080))

        // Main display itself maps (0, 0, 1920x1080) -> (0, 0, 1920x1080)
        let mainCocoa = StreamDisplayPlacement.cocoaFrame(
            fromCGDisplayBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            primaryDisplayHeight: 1080
        )
        #expect(mainCocoa == NSRect(x: 0, y: 0, width: 1920, height: 1080))

        // offCornerOrigin on empty, single, and multi-monitor arrangements
        #expect(StreamDisplayPlacement.offCornerOrigin(forRealDisplayBounds: []) == .zero)
        let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        #expect(StreamDisplayPlacement.offCornerOrigin(forRealDisplayBounds: [main]) == CGPoint(x: 1728, y: 1117))

        let rightMonitor = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        let belowMonitor = CGRect(x: 0, y: 1117, width: 1920, height: 1080)
        #expect(
            StreamDisplayPlacement.offCornerOrigin(forRealDisplayBounds: [main, rightMonitor])
                == CGPoint(x: 4288, y: 1440)
        )
        #expect(
            StreamDisplayPlacement.offCornerOrigin(forRealDisplayBounds: [main, rightMonitor, belowMonitor])
                == CGPoint(x: 4288, y: 2197)
        )

        // clampedPointerLocation: returns nil outside virtual bounds
        let virtualBounds = CGRect(x: 4288, y: 1440, width: 1920, height: 1080)
        #expect(StreamDisplayPlacement.clampedPointerLocation(
            CGPoint(x: 500, y: 500),
            virtualBounds: virtualBounds,
            realDisplayBounds: [main, rightMonitor]
        ) == nil)

        // Pointer entering virtual display near rightMonitor clamps to rightMonitor (nearest), NOT main
        let clampedNearRight = StreamDisplayPlacement.clampedPointerLocation(
            CGPoint(x: 4295, y: 1450),
            virtualBounds: virtualBounds,
            realDisplayBounds: [main, rightMonitor]
        )
        #expect(clampedNearRight == CGPoint(x: 4286, y: 1438))
    }

    @Test("R9: RecordScreenPreviewSupport preserves QHD/4K dimensions and 60 fps in SCStreamConfiguration")
    func screenPreviewSupportPreservesQHD4KAnd60FPS() {
        let qhdConfig = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 2560, height: 1440),
            showsCursor: true,
            frameRate: 60,
            maxWidth: 2560,
            maxHeight: 1440
        )
        #expect(qhdConfig.width == 2560)
        #expect(qhdConfig.height == 1440)
        #expect(qhdConfig.minimumFrameInterval == CMTime(value: 2000, timescale: 120_000))

        let uhdConfig = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 3840, height: 2160),
            showsCursor: false,
            frameRate: 60,
            maxWidth: 3840,
            maxHeight: 2160
        )
        #expect(uhdConfig.width == 3840)
        #expect(uhdConfig.height == 2160)
        #expect(uhdConfig.showsCursor == false)
        #expect(uhdConfig.minimumFrameInterval == CMTime(value: 2000, timescale: 120_000))
    }

    @Test("R10: CompositeRender.loadNormalizedStill loads synthetic PNG and SVG normalized to origin .zero")
    func loadNormalizedStillLoadsPNGAndSVG() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-stream-still-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Synthetic 16x16 PNG
        let pngURL = tempDir.appendingPathComponent("swatch.png")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            Issue.record("Failed to allocate synthetic bitmap context")
            return
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let cgImage = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(pngURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let engine = GradeEngine()
        let loadedPNG = try #require(CompositeRender.loadNormalizedStill(url: pngURL, inputProfile: .display, engine: engine))
        #expect(loadedPNG.extent.origin == .zero)
        #expect(Int(loadedPNG.extent.width) == 16)
        #expect(Int(loadedPNG.extent.height) == 16)

        // 2. Synthetic SVG
        let svgURL = tempDir.appendingPathComponent("badge.svg")
        let svgText = """
        <svg xmlns="http://www.w3.org/2000/svg" width="32" height="24" viewBox="0 0 32 24">
          <rect x="2" y="2" width="28" height="20" rx="4" fill="#ff5500"/>
        </svg>
        """
        try svgText.write(to: svgURL, atomically: true, encoding: .utf8)
        let loadedSVG = try #require(CompositeRender.loadNormalizedStill(url: svgURL, inputProfile: .display, engine: engine))
        #expect(loadedSVG.extent.origin == .zero)
        #expect(loadedSVG.extent.width > 0)
        #expect(loadedSVG.extent.height > 0)
    }

    @Test("R11: StreamVirtualDisplayProbe verifies selectors and aggregates cross-process virtual display IDs")
    func virtualDisplayProbeSelectorAndAggregation() {
        // Runtime probe is deterministic and never crashes
        let available = StreamVirtualDisplayProbe.isVirtualDisplayRuntimeAvailable
        let status = StreamVirtualDisplayProbe.currentStatus()
        #expect(status.virtualDisplayRuntimeAvailable == available)

        // Cross-process virtual display aggregation merges registered + CG-detected isVirtual IDs sorted & deduplicated
        let displays = [
            StreamDisplayTargetInfo(displayID: 1, name: "Main", widthPixels: 1920, heightPixels: 1080, isMain: true, isVirtual: false),
            StreamDisplayTargetInfo(displayID: 90_002, name: "Lutty Stream", widthPixels: 1920, heightPixels: 1080, isMain: false, isVirtual: true),
            StreamDisplayTargetInfo(displayID: 90_001, name: "Lutty Stream", widthPixels: 1280, heightPixels: 720, isMain: false, isVirtual: true),
        ]
        let aggregated = StreamVirtualDisplayProbe.aggregatedVirtualDisplayIDs(
            registered: [90_001, 90_003],
            displays: displays
        )
        #expect(aggregated == [90_001, 90_002, 90_003])
    }

    @Test("R13: StreamVirtualDisplayExclusion and RecordScreenCaptureHelpers consistently filter virtual displays")
    func screenCaptureExclusionForVirtualDisplays() {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let main = RecordScreenDisplayDescriptor(displayID: 88_001, widthPoints: 1920, heightPoints: 1080, pointPixelScale: 2.0, isMain: true)
        let secondary = RecordScreenDisplayDescriptor(displayID: 88_002, widthPoints: 2560, heightPoints: 1440, pointPixelScale: 2.0, isMain: false)
        let virtualDisp = RecordScreenDisplayDescriptor(displayID: 88_003, widthPoints: 1920, heightPoints: 1080, pointPixelScale: 1.0, isMain: false)

        StreamVirtualDisplayExclusion.register(virtualDisp.displayID)
        #expect(StreamVirtualDisplayExclusion.isExcluded(88_003) == true)
        #expect(StreamVirtualDisplayExclusion.isExcluded(88_001) == false)

        let filtered = RecordScreenCaptureHelpers.filterDisplays([main, secondary, virtualDisp], excluding: [])
        #expect(filtered.map(\.displayID) == [88_001, 88_002])
    }

    @Test("R17: StreamOutputRouter rolls back virtual display when openOutputWindow throws and enforces explicit output modes")
    func routerRollbackAndExplicitModes() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let mainDisplay = StreamDisplayTargetInfo(
            displayID: 80_001, name: "Built-in", widthPixels: 2560, heightPixels: 1600, isMain: true, isVirtual: false
        )
        let secondaryA = StreamDisplayTargetInfo(
            displayID: 80_002, name: "Monitor A", widthPixels: 1920, heightPixels: 1080, isMain: false, isVirtual: false
        )
        let secondaryB = StreamDisplayTargetInfo(
            displayID: 80_003, name: "Monitor B", widthPixels: 2560, heightPixels: 1440, isMain: false, isVirtual: false
        )
        let router = StreamOutputRouter()

        // 1. Rollback in explicit .virtualDisplay mode when openOutputWindow throws
        let throwingProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            failOpenOutputWindowOnVirtual: StreamFormatError.virtualDisplayCreationFailed("frame unavailable"),
            startingVirtualDisplayID: 80_100,
            realDisplays: [mainDisplay, secondaryA]
        )
        #expect(throws: StreamFormatError.virtualDisplayCreationFailed("frame unavailable")) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(size: .fullHD, outputModePreference: .virtualDisplay),
                provider: throwingProvider
            )
        }
        #expect(StreamVirtualDisplayExclusion.isExcluded(80_100) == false)
        #expect(throwingProvider.events.contains(.destroyVirtualDisplay(80_100)))

        // 2. Rollback in .automatic mode cascades cleanly to secondary real display after destroying virtual display
        let autoProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            failOpenOutputWindowOnVirtual: StreamFormatError.virtualDisplayCreationFailed("frame unavailable"),
            startingVirtualDisplayID: 80_101,
            realDisplays: [mainDisplay, secondaryA]
        )
        let cascaded = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .fullHD, outputModePreference: .automatic),
            provider: autoProvider
        )
        #expect(StreamVirtualDisplayExclusion.isExcluded(80_101) == false)
        #expect(autoProvider.events.contains(.destroyVirtualDisplay(80_101)))
        #expect(cascaded.route == .realDisplay(displayID: 80_002, name: "Monitor A", actualSize: .fullHD))
        #expect(cascaded.fallbackNotice != nil)

        // 3. Explicit .virtualDisplay when unsupported throws .virtualDisplayUnavailable
        let noVirtualProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: false,
            realDisplays: [mainDisplay, secondaryA]
        )
        #expect(throws: StreamFormatError.virtualDisplayUnavailable) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(outputModePreference: .virtualDisplay),
                provider: noVirtualProvider
            )
        }

        // 4. Explicit .realDisplay honors preferredRealDisplayID and throws .noOutputAvailable if none connected
        let multiProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            realDisplays: [mainDisplay, secondaryA, secondaryB]
        )
        let preferredOutcome = try router.startOutput(
            configuration: StreamFormatConfiguration(
                outputModePreference: .realDisplay,
                preferredRealDisplayID: 80_003
            ),
            provider: multiProvider
        )
        #expect(preferredOutcome.fallbackNotice == nil)
        #expect(preferredOutcome.route == .realDisplay(displayID: 80_003, name: "Monitor B", actualSize: .qhd))

        let mainOnlyProvider = FakeStreamDisplayProvider(
            isVirtualDisplaySupported: true,
            realDisplays: [mainDisplay]
        )
        #expect(throws: StreamFormatError.noOutputAvailable) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(outputModePreference: .realDisplay),
                provider: mainOnlyProvider
            )
        }

        // 5. Explicit .outputWindow opens Output Window without creating any virtual display
        let windowOutcome = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .vertical, outputModePreference: .outputWindow),
            provider: mainOnlyProvider
        )
        #expect(windowOutcome.fallbackNotice == nil)
        #expect(windowOutcome.route == .outputWindow(size: .vertical))
        #expect(mainOnlyProvider.events == [.openOutputWindow(.outputWindow(size: .vertical))])
    }

    @Test("R17: StreamDisplaySize Codable rejects odd JSON dimensions and clampedEven produces valid even bounds")
    func displaySizeCodableAndClampedEven() throws {
        let oddJSON = Data(#"{"width":1921,"height":1080}"#.utf8)
        #expect(throws: StreamFormatError.oddDimension(dimension: "width", value: 1921)) {
            _ = try JSONDecoder().decode(StreamDisplaySize.self, from: oddJSON)
        }

        let validJSON = Data(#"{"width":1600,"height":900}"#.utf8)
        let decoded = try JSONDecoder().decode(StreamDisplaySize.self, from: validJSON)
        #expect(decoded.width == 1600 && decoded.height == 900)

        let clampedLow = StreamDisplaySize.clampedEven(width: 101, height: 299)
        #expect(clampedLow.width == StreamDisplaySize.minDimension)
        #expect(clampedLow.height == StreamDisplaySize.minDimension)

        let clampedOdd = StreamDisplaySize.clampedEven(width: 1921, height: 1081)
        #expect(clampedOdd.width == 1920)
        #expect(clampedOdd.height == 1080)

        let clampedHigh = StreamDisplaySize.clampedEven(width: 9999, height: 8001)
        #expect(clampedHigh.width == StreamDisplaySize.maxDimension)
        #expect(clampedHigh.height == StreamDisplaySize.maxDimension)
    }

    @Test("Per-mode virtual display serial numbers are distinct across presets and frame rates")
    func virtualDisplaySerialNumbersDistinct() throws {
        var seen: Set<UInt32> = []
        let presets = StreamDisplayPreset.allCases.compactMap(\.fixedSize)
        for size in presets {
            for rate in StreamFrameRate.allCases {
                let serial = StreamVirtualDisplayProbe.virtualDisplaySerialNumber(for: size, frameRate: rate)
                #expect(serial != 0)
                #expect(seen.insert(serial).inserted)
            }
        }
        let custom1 = try StreamDisplaySize.validated(width: 1600, height: 900)
        let custom2 = try StreamDisplaySize.validated(width: 1602, height: 900)
        #expect(
            StreamVirtualDisplayProbe.virtualDisplaySerialNumber(for: custom1, frameRate: .fps30)
                != StreamVirtualDisplayProbe.virtualDisplaySerialNumber(for: custom2, frameRate: .fps30)
        )
    }
}
