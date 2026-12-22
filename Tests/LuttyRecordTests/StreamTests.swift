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
    }
}
