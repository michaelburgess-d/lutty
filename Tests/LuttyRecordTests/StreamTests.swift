import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import LuttyTestSupport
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
}
