import CoreGraphics
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct StreamTests {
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

    @Test("The output opens where it was asked to, and leaves no virtual display behind")
    func routerRollbackAndExplicitModes() throws {
        defer { StreamVirtualDisplayExclusion.clear() }
        StreamVirtualDisplayExclusion.clear()

        let main = StreamDisplayTargetInfo(
            displayID: 80_001, name: "Built-in", widthPixels: 2560, heightPixels: 1600, isMain: true, isVirtual: false
        )
        let monitorA = StreamDisplayTargetInfo(
            displayID: 80_002, name: "Monitor A", widthPixels: 1920, heightPixels: 1080, isMain: false, isVirtual: false
        )
        let monitorB = StreamDisplayTargetInfo(
            displayID: 80_003, name: "Monitor B", widthPixels: 2560, heightPixels: 1440, isMain: false, isVirtual: false
        )
        let router = StreamOutputRouter()
        let defaultName = StreamFormatConfiguration.defaultDisplayName

        // A virtual display is kept out of screen capture for as long as it exists. A new size closes the old one first.
        let provider = FakeStreamDisplayProvider(startingVirtualDisplayID: 80_100, realDisplays: [main, monitorA])
        let first = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .fullHD, frameRate: .fps30), provider: provider
        )
        #expect(first.route == .virtualDisplay(displayID: 80_100, name: defaultName, size: .fullHD, frameRate: .fps30))
        #expect(first.fallbackNotice == nil)
        #expect(StreamVirtualDisplayExclusion.isExcluded(80_100))
        let capturable = [CGDirectDisplayID(80_001), 80_100].map {
            RecordScreenDisplayDescriptor(displayID: $0, widthPoints: 1920, heightPoints: 1080, isMain: $0 == 80_001)
        }
        #expect(RecordScreenCaptureHelpers.filterDisplays(capturable).map(\.displayID) == [80_001])
        let resized = try router.recreateForSizeChange(
            currentRoute: first.route,
            updatedConfiguration: StreamFormatConfiguration(size: .qhd, frameRate: .fps60),
            provider: provider
        )
        #expect(resized.route == .virtualDisplay(displayID: 80_101, name: defaultName, size: .qhd, frameRate: .fps60))
        #expect(!StreamVirtualDisplayExclusion.isExcluded(80_100))
        #expect(StreamVirtualDisplayExclusion.isExcluded(80_101))
        router.stopOutput(route: resized.route, provider: provider)
        #expect(!StreamVirtualDisplayExclusion.isExcluded(80_101))
        #expect(provider.events == [
            .createVirtualDisplay(name: defaultName, width: 1920, height: 1080, fps: 30),
            .openOutputWindow(first.route),
            .closeOutputWindow,
            .destroyVirtualDisplay(80_100),
            .createVirtualDisplay(name: defaultName, width: 2560, height: 1440, fps: 60),
            .openOutputWindow(resized.route),
            .closeOutputWindow,
            .destroyVirtualDisplay(80_101),
        ])

        // Automatic falls back to a second monitor, never the main one, whatever went wrong with the virtual display.
        let failure = StreamFormatError.virtualDisplayCreationFailed("frame unavailable")
        let cannotOpen = FakeStreamDisplayProvider(
            failOpenOutputWindowOnVirtual: failure, startingVirtualDisplayID: 80_200, realDisplays: [main, monitorA]
        )
        for fallback in [
            cannotOpen,
            FakeStreamDisplayProvider(isVirtualDisplaySupported: false, realDisplays: [main, monitorA]),
            FakeStreamDisplayProvider(failVirtualDisplayCreationWith: failure, realDisplays: [main, monitorA]),
        ] {
            let result = try router.startOutput(configuration: StreamFormatConfiguration(size: .qhd), provider: fallback)
            #expect(result.route == .realDisplay(displayID: 80_002, name: "Monitor A", actualSize: .fullHD))
            #expect(result.fallbackNotice != nil)
        }
        #expect(cannotOpen.events.contains(.destroyVirtualDisplay(80_200)))
        #expect(!StreamVirtualDisplayExclusion.isExcluded(80_200))

        // With only the main display, it falls back to a window.
        let window = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .hd),
            provider: FakeStreamDisplayProvider(failVirtualDisplayCreationWith: failure, realDisplays: [main])
        )
        #expect(window.route == .outputWindow(size: .hd))
        #expect(window.fallbackNotice != nil)

        // An output the person chose fails instead of opening somewhere else.
        let explicit = FakeStreamDisplayProvider(
            failOpenOutputWindowOnVirtual: failure, startingVirtualDisplayID: 80_300, realDisplays: [main, monitorA]
        )
        #expect(throws: failure) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(size: .fullHD, outputModePreference: .virtualDisplay),
                provider: explicit
            )
        }
        #expect(explicit.events.contains(.destroyVirtualDisplay(80_300)))
        #expect(!StreamVirtualDisplayExclusion.isExcluded(80_300))
        #expect(throws: StreamFormatError.virtualDisplayUnavailable) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(outputModePreference: .virtualDisplay),
                provider: FakeStreamDisplayProvider(isVirtualDisplaySupported: false, realDisplays: [main, monitorA])
            )
        }
        let mainOnly = FakeStreamDisplayProvider(realDisplays: [main])
        #expect(throws: StreamFormatError.noOutputAvailable) {
            _ = try router.startOutput(
                configuration: StreamFormatConfiguration(outputModePreference: .realDisplay), provider: mainOnly
            )
        }
        let chosen = try router.startOutput(
            configuration: StreamFormatConfiguration(outputModePreference: .realDisplay, preferredRealDisplayID: 80_003),
            provider: FakeStreamDisplayProvider(realDisplays: [main, monitorA, monitorB])
        )
        #expect(chosen.route == .realDisplay(displayID: 80_003, name: "Monitor B", actualSize: .qhd))
        #expect(chosen.fallbackNotice == nil)
        let chosenWindow = try router.startOutput(
            configuration: StreamFormatConfiguration(size: .vertical, outputModePreference: .outputWindow),
            provider: mainOnly
        )
        #expect(chosenWindow.route == .outputWindow(size: .vertical))
        #expect(chosenWindow.fallbackNotice == nil)
        #expect(mainOnly.events == [.openOutputWindow(.outputWindow(size: .vertical))])

        verifyScreenFeedRecovery()
    }

    private func verifyScreenFeedRecovery() {
        // First failure on air restarts once; if that restart fails immediately, report and stop retrying.
        var recovery = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        recovery.startFeed(id: 1)
        recovery.feedRunning(id: 1, at: 100)
        #expect(recovery.feedFailed(id: 1, reason: "Screen sharing was stopped.", isOnAir: true, at: 120) == .restartOnce)
        recovery.startFeed(id: 2)
        #expect(recovery.feedFailed(id: 2, reason: "Window closed.", isOnAir: true, at: 121) == .reportFailure("Window closed."))
        // Never loops restarts after reporting failure.
        #expect(recovery.feedFailed(id: 2, reason: "Window closed.", isOnAir: true, at: 122) == .ignore)

        // Stopping again soon after a restart started running reports failure instead of looping.
        var quickDrop = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        quickDrop.startFeed(id: 1)
        #expect(quickDrop.feedFailed(id: 1, reason: "Dropped.", isOnAir: true, at: 10) == .restartOnce)
        quickDrop.startFeed(id: 2)
        quickDrop.feedRunning(id: 2, at: 11)
        #expect(quickDrop.feedFailed(id: 2, reason: "Dropped again.", isOnAir: true, at: 15) == .reportFailure("Dropped again."))

        // Staying healthy past the recovery grace window allows a fresh single retry later, still without looping.
        var recovered = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        recovered.startFeed(id: 1)
        #expect(recovered.feedFailed(id: 1, reason: "Glitch.", isOnAir: true, at: 10) == .restartOnce)
        recovered.startFeed(id: 2)
        recovered.feedRunning(id: 2, at: 11)
        #expect(recovered.feedFailed(id: 2, reason: "Later drop.", isOnAir: true, at: 25) == .restartOnce)
        recovered.startFeed(id: 3)
        #expect(recovered.feedFailed(id: 3, reason: "Still gone.", isOnAir: true, at: 26) == .reportFailure("Still gone."))

        // Choosing a source again after failure allows a fresh single retry.
        recovered.resetForSourceChange()
        recovered.startFeed(id: 4)
        #expect(recovered.feedFailed(id: 4, reason: "New drop.", isOnAir: true, at: 30) == .restartOnce)

        // A callback from an old feed generation never affects the active feed.
        var stale = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        stale.startFeed(id: 1)
        stale.startFeed(id: 2)
        #expect(stale.feedFailed(id: 1, reason: "Old feed.", isOnAir: true, at: 20) == .ignore)
        #expect(stale.activeFeedID == 2)
        #expect(stale.failedReason == nil)
        #expect(stale.feedFailed(id: 2, reason: "Current feed.", isOnAir: true, at: 21) == .restartOnce)

        // A deliberate stop is never treated as a failure.
        var stopped = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        stopped.startFeed(id: 1)
        stopped.deliberateStop()
        #expect(stopped.feedFailed(id: 1, reason: "Stopped.", isOnAir: true, at: 20) == .ignore)

        // Off-air failures never trigger an automatic on-air restart.
        var offAir = ScreenFeedRecovery(recoveryGraceSeconds: 10)
        offAir.startFeed(id: 1)
        #expect(offAir.feedFailed(id: 1, reason: "Closed.", isOnAir: false, at: 20) == .ignore)

        // The notice names the screen or window in plain words.
        let notice = ScreenFeedNotice(sourceName: "VS Code — App.swift", reason: "Screen sharing was stopped.")
        #expect(notice.message == "VS Code — App.swift stopped showing. Screen sharing was stopped.")

        // After waking while on air, missing outputs go off air with the matching off-air notice.
        let virtualRoute = StreamOutputRoute.virtualDisplay(
            displayID: 81_001, name: "Lutty Stream", size: .fullHD, frameRate: .fps30
        )
        #expect(UnexpectedOffAir.afterWake(route: virtualRoute, onlineDisplayIDs: [81_001], outputWindowOpen: true) == nil)
        #expect(UnexpectedOffAir.afterWake(route: virtualRoute, onlineDisplayIDs: [], outputWindowOpen: true) == .virtualDisplayClosed)
        #expect(UnexpectedOffAir.afterWake(route: virtualRoute, onlineDisplayIDs: [81_001], outputWindowOpen: false) == .virtualDisplayClosed)

        let realRoute = StreamOutputRoute.realDisplay(displayID: 81_002, name: "Studio Display", actualSize: .qhd)
        #expect(UnexpectedOffAir.afterWake(route: realRoute, onlineDisplayIDs: [81_002], outputWindowOpen: true) == nil)
        #expect(UnexpectedOffAir.afterWake(route: realRoute, onlineDisplayIDs: [], outputWindowOpen: true)
            == .outputFailed("Studio Display isn’t connected."))

        let windowRoute = StreamOutputRoute.outputWindow(size: .fullHD)
        #expect(UnexpectedOffAir.afterWake(route: windowRoute, onlineDisplayIDs: [], outputWindowOpen: true) == nil)
        #expect(UnexpectedOffAir.afterWake(route: windowRoute, onlineDisplayIDs: [], outputWindowOpen: false) == .outputWindowClosed)
    }
}
