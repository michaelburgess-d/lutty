import AppKit
import CoreGraphics
import Foundation
import LuttyCore
import ObjectiveC
import os
import LuttyRecord
import LuttyDesignSystem

// MARK: - Pure-Swift CGVirtualDisplay ObjC Runtime Bridge

/// Dynamically resolved Objective-C runtime selectors and IMPs for `CGVirtualDisplay`.
///
/// Uses zero private-framework linking and zero C targets. Every class and selector is
/// verified at runtime before invocation, and `+alloc`/`-init*` calls use explicit
/// `Unmanaged<AnyObject>` signatures to preserve exact `+1` ARC retain ownership so
/// releasing the holder inside `autoreleasepool` tears down the virtual display immediately.
private struct VirtualDisplayRuntime {
    typealias AllocIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    typealias InitIMP = @convention(c) (Unmanaged<AnyObject>, Selector) -> Unmanaged<AnyObject>?
    typealias InitWithObjectIMP = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject) -> Unmanaged<AnyObject>?
    typealias InitModeIMP = @convention(c) (Unmanaged<AnyObject>, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
    typealias SetStringIMP = @convention(c) (AnyObject, Selector, NSString) -> Void
    typealias SetUInt32IMP = @convention(c) (AnyObject, Selector, UInt32) -> Void
    typealias SetSizeIMP = @convention(c) (AnyObject, Selector, CGSize) -> Void
    typealias SetQueueIMP = @convention(c) (AnyObject, Selector, DispatchQueue) -> Void
    typealias TerminationBlock = @convention(block) (AnyObject, AnyObject?) -> Void
    typealias SetTerminationHandlerIMP = @convention(c) (AnyObject, Selector, TerminationBlock) -> Void
    typealias SetModesIMP = @convention(c) (AnyObject, Selector, NSArray) -> Void
    typealias ApplySettingsIMP = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
    typealias GetDisplayIDIMP = @convention(c) (AnyObject, Selector) -> UInt32

    let displayClass: AnyClass
    let descriptorClass: AnyClass
    let settingsClass: AnyClass
    let modeClass: AnyClass

    let allocSel: Selector
    let initSel: Selector
    let initWithDescriptorSel: Selector
    let initModeSel: Selector
    let setNameSel: Selector
    let setMaxPixelsWideSel: Selector
    let setMaxPixelsHighSel: Selector
    let setSizeInMillimetersSel: Selector
    let setVendorIDSel: Selector
    let setProductIDSel: Selector
    let setSerialNumSel: Selector
    let setQueueSel: Selector
    let setTerminationHandlerSel: Selector
    let setHiDPISel: Selector
    let setModesSel: Selector
    let applySettingsSel: Selector
    let displayIDSel: Selector

    let descriptorAlloc: AllocIMP
    let descriptorInit: InitIMP
    let setName: SetStringIMP
    let setMaxPixelsWide: SetUInt32IMP
    let setMaxPixelsHigh: SetUInt32IMP
    let setSizeInMillimeters: SetSizeIMP
    let setVendorID: SetUInt32IMP
    let setProductID: SetUInt32IMP
    let setSerialNum: SetUInt32IMP
    let setQueue: SetQueueIMP
    let setTerminationHandler: SetTerminationHandlerIMP

    let modeAlloc: AllocIMP
    let modeInit: InitModeIMP

    let settingsAlloc: AllocIMP
    let settingsInit: InitIMP
    let setHiDPI: SetUInt32IMP
    let setModes: SetModesIMP

    let displayAlloc: AllocIMP
    let displayInitWithDescriptor: InitWithObjectIMP
    let applySettings: ApplySettingsIMP
    let getDisplayID: GetDisplayIDIMP

    private static func classIMP<T>(_ cls: AnyClass, _ selector: Selector, as type: T.Type) -> T? {
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    private static func instanceIMP<T>(_ cls: AnyClass, _ selector: Selector, as type: T.Type) -> T? {
        guard let method = class_getInstanceMethod(cls, selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    static func resolve() -> VirtualDisplayRuntime? {
        guard StreamVirtualDisplayProbe.isVirtualDisplayRuntimeAvailable,
              let displayClass = NSClassFromString("CGVirtualDisplay"),
              let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode") else {
            return nil
        }

        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("init")
        let initWithDescriptorSel = NSSelectorFromString("initWithDescriptor:")
        let initModeSel = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let setNameSel = NSSelectorFromString("setName:")
        let setMaxPixelsWideSel = NSSelectorFromString("setMaxPixelsWide:")
        let setMaxPixelsHighSel = NSSelectorFromString("setMaxPixelsHigh:")
        let setSizeInMillimetersSel = NSSelectorFromString("setSizeInMillimeters:")
        let setVendorIDSel = NSSelectorFromString("setVendorID:")
        let setProductIDSel = NSSelectorFromString("setProductID:")
        let setSerialNumSel = NSSelectorFromString("setSerialNum:")
        let setQueueSel = NSSelectorFromString("setQueue:")
        let setTerminationHandlerSel = NSSelectorFromString("setTerminationHandler:")
        let setHiDPISel = NSSelectorFromString("setHiDPI:")
        let setModesSel = NSSelectorFromString("setModes:")
        let applySettingsSel = NSSelectorFromString("applySettings:")
        let displayIDSel = NSSelectorFromString("displayID")

        guard let descriptorAlloc = classIMP(descriptorClass, allocSel, as: AllocIMP.self),
              let descriptorInit = instanceIMP(descriptorClass, initSel, as: InitIMP.self),
              let setName = instanceIMP(descriptorClass, setNameSel, as: SetStringIMP.self),
              let setMaxPixelsWide = instanceIMP(descriptorClass, setMaxPixelsWideSel, as: SetUInt32IMP.self),
              let setMaxPixelsHigh = instanceIMP(descriptorClass, setMaxPixelsHighSel, as: SetUInt32IMP.self),
              let setSizeInMillimeters = instanceIMP(descriptorClass, setSizeInMillimetersSel, as: SetSizeIMP.self),
              let setVendorID = instanceIMP(descriptorClass, setVendorIDSel, as: SetUInt32IMP.self),
              let setProductID = instanceIMP(descriptorClass, setProductIDSel, as: SetUInt32IMP.self),
              let setSerialNum = instanceIMP(descriptorClass, setSerialNumSel, as: SetUInt32IMP.self),
              let setQueue = instanceIMP(descriptorClass, setQueueSel, as: SetQueueIMP.self),
              let setTerminationHandler = instanceIMP(descriptorClass, setTerminationHandlerSel, as: SetTerminationHandlerIMP.self),
              let modeAlloc = classIMP(modeClass, allocSel, as: AllocIMP.self),
              let modeInit = instanceIMP(modeClass, initModeSel, as: InitModeIMP.self),
              let settingsAlloc = classIMP(settingsClass, allocSel, as: AllocIMP.self),
              let settingsInit = instanceIMP(settingsClass, initSel, as: InitIMP.self),
              let setHiDPI = instanceIMP(settingsClass, setHiDPISel, as: SetUInt32IMP.self),
              let setModes = instanceIMP(settingsClass, setModesSel, as: SetModesIMP.self),
              let displayAlloc = classIMP(displayClass, allocSel, as: AllocIMP.self),
              let displayInitWithDescriptor = instanceIMP(displayClass, initWithDescriptorSel, as: InitWithObjectIMP.self),
              let applySettings = instanceIMP(displayClass, applySettingsSel, as: ApplySettingsIMP.self),
              let getDisplayID = instanceIMP(displayClass, displayIDSel, as: GetDisplayIDIMP.self) else {
            return nil
        }

        return VirtualDisplayRuntime(
            displayClass: displayClass,
            descriptorClass: descriptorClass,
            settingsClass: settingsClass,
            modeClass: modeClass,
            allocSel: allocSel,
            initSel: initSel,
            initWithDescriptorSel: initWithDescriptorSel,
            initModeSel: initModeSel,
            setNameSel: setNameSel,
            setMaxPixelsWideSel: setMaxPixelsWideSel,
            setMaxPixelsHighSel: setMaxPixelsHighSel,
            setSizeInMillimetersSel: setSizeInMillimetersSel,
            setVendorIDSel: setVendorIDSel,
            setProductIDSel: setProductIDSel,
            setSerialNumSel: setSerialNumSel,
            setQueueSel: setQueueSel,
            setTerminationHandlerSel: setTerminationHandlerSel,
            setHiDPISel: setHiDPISel,
            setModesSel: setModesSel,
            applySettingsSel: applySettingsSel,
            displayIDSel: displayIDSel,
            descriptorAlloc: descriptorAlloc,
            descriptorInit: descriptorInit,
            setName: setName,
            setMaxPixelsWide: setMaxPixelsWide,
            setMaxPixelsHigh: setMaxPixelsHigh,
            setSizeInMillimeters: setSizeInMillimeters,
            setVendorID: setVendorID,
            setProductID: setProductID,
            setSerialNum: setSerialNum,
            setQueue: setQueue,
            setTerminationHandler: setTerminationHandler,
            modeAlloc: modeAlloc,
            modeInit: modeInit,
            settingsAlloc: settingsAlloc,
            settingsInit: settingsInit,
            setHiDPI: setHiDPI,
            setModes: setModes,
            displayAlloc: displayAlloc,
            displayInitWithDescriptor: displayInitWithDescriptor,
            applySettings: applySettings,
            getDisplayID: getDisplayID
        )
    }
}

// MARK: - Pointer Guard

/// Keeps the mouse cursor from straying onto Lutty's off-corner virtual Stream display while On Air.
@MainActor
package final class StreamPointerGuard {
    private final class MonitorBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var monitors: [Any] = []

        func replace(with newMonitors: [Any]) {
            lock.lock()
            let previous = monitors
            monitors = newMonitors
            lock.unlock()
            removeOnMain(previous)
        }

        func clear() {
            replace(with: [])
        }

        private func removeOnMain(_ tokens: [Any]) {
            guard !tokens.isEmpty else { return }
            if Thread.isMainThread {
                for token in tokens {
                    NSEvent.removeMonitor(token)
                }
            } else {
                final class TokenCarrier: @unchecked Sendable {
                    let tokens: [Any]
                    init(_ tokens: [Any]) { self.tokens = tokens }
                }
                let carrier = TokenCarrier(tokens)
                DispatchQueue.main.async {
                    for token in carrier.tokens {
                        NSEvent.removeMonitor(token)
                    }
                }
            }
        }
    }

    private let monitorBox = MonitorBox()
    package private(set) var guardedDisplayID: CGDirectDisplayID?

    package var isActive: Bool { guardedDisplayID != nil }

    deinit {
        monitorBox.clear()
    }

    package func activate(displayID: CGDirectDisplayID) {
        deactivate()
        guard displayID != 0 else { return }
        guardedDisplayID = displayID

        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
        ]

        var installed: [Any] = []
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in
            Self.clampCursorIfInside(virtualDisplayID: displayID)
        }) {
            installed.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            Self.clampCursorIfInside(virtualDisplayID: displayID)
            return event
        }) {
            installed.append(local)
        }
        monitorBox.replace(with: installed)
        Self.clampCursorIfInside(virtualDisplayID: displayID)
    }

    package func deactivate() {
        guardedDisplayID = nil
        monitorBox.clear()
    }

    private nonisolated static func clampCursorIfInside(virtualDisplayID: CGDirectDisplayID) {
        guard let location = CGEvent(source: nil)?.location else { return }
        let virtualBounds = CGDisplayBounds(virtualDisplayID)
        guard !virtualBounds.isEmpty, virtualBounds.contains(location) else { return }

        let excluded = StreamVirtualDisplayExclusion.activeDisplayIDs.union([virtualDisplayID])
        let realBounds = Self.onlineRealDisplayBounds(excluding: excluded)
        guard let clamped = StreamDisplayPlacement.clampedPointerLocation(
            location,
            virtualBounds: virtualBounds,
            realDisplayBounds: realBounds
        ) else { return }
        CGWarpMouseCursorPosition(clamped)
    }

    private nonisolated static func onlineRealDisplayBounds(excluding excluded: Set<CGDirectDisplayID>) -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var retrievedCount: UInt32 = 0
        guard CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success else {
            return []
        }
        var results: [CGRect] = []
        results.reserveCapacity(Int(retrievedCount))
        for displayID in buffer.prefix(Int(retrievedCount)) {
            if excluded.contains(displayID) { continue }
            if CGDisplayVendorNumber(displayID) == StreamVirtualDisplayProbe.virtualDisplayVendorID {
                continue
            }
            let bounds = CGDisplayBounds(displayID)
            if !bounds.isEmpty, bounds.width > 0, bounds.height > 0 {
                results.append(bounds)
            }
        }
        return results
    }

    package init() {}
}

// MARK: - Stream Display Provider Implementation

/// Platform implementation of `StreamDisplayProvider` backed by pure-Swift `CGVirtualDisplay`
/// Objective-C runtime creation, CoreGraphics display configuration, and `StreamOutputWindowController`.
package final class StreamDisplayBackend: StreamDisplayProvider, @unchecked Sendable {
    private static let productID: UInt32 = 0x1080

    private let lock = OSAllocatedUnfairLock()
    private var activeGeneration: UInt64 = 0
    private var activeDisplay: AnyObject?
    private var activeDisplayID: CGDirectDisplayID?
    private var onVirtualDisplayTerminated: (@MainActor @Sendable (CGDirectDisplayID) -> Void)?
    private var onOutputWindowUserClosed: (@MainActor @Sendable () -> Void)?
    private let terminationQueue = DispatchQueue(label: "lutty.stream.virtual-display.termination")
    private let windowController: StreamOutputWindowController
    private let surfaceHub: LiveCompositor.SurfaceHub

    package init(
        windowController: StreamOutputWindowController,
        surfaceHub: LiveCompositor.SurfaceHub,
        onVirtualDisplayTerminated: (@MainActor @Sendable (CGDirectDisplayID) -> Void)? = nil,
        onOutputWindowUserClosed: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.windowController = windowController
        self.surfaceHub = surfaceHub
        self.onVirtualDisplayTerminated = onVirtualDisplayTerminated
        self.onOutputWindowUserClosed = onOutputWindowUserClosed
    }

    deinit {
        destroyActiveVirtualDisplay()
    }

    package func setCallbacks(
        onVirtualDisplayTerminated: (@MainActor @Sendable (CGDirectDisplayID) -> Void)?,
        onOutputWindowUserClosed: (@MainActor @Sendable () -> Void)?
    ) {
        lock.lock()
        self.onVirtualDisplayTerminated = onVirtualDisplayTerminated
        self.onOutputWindowUserClosed = onOutputWindowUserClosed
        lock.unlock()
    }

    package var isVirtualDisplaySupported: Bool {
        VirtualDisplayRuntime.resolve() != nil
    }

    package func createVirtualDisplay(
        name: String,
        size: StreamDisplaySize,
        frameRate: StreamFrameRate
    ) throws -> StreamDisplayTargetInfo {
        guard let runtime = VirtualDisplayRuntime.resolve() else {
            throw StreamFormatError.virtualDisplayUnavailable
        }

        destroyActiveVirtualDisplay()

        lock.lock()
        activeGeneration &+= 1
        let generation = activeGeneration
        lock.unlock()

        let created: (display: AnyObject, displayID: CGDirectDisplayID) = try autoreleasepool {
            guard let rawDescriptor = runtime.descriptorAlloc(runtime.descriptorClass, runtime.allocSel),
                  let descriptor = runtime.descriptorInit(rawDescriptor, runtime.initSel)?.takeRetainedValue() else {
                throw StreamFormatError.virtualDisplayCreationFailed("Could not allocate CGVirtualDisplayDescriptor.")
            }

            let mmWidth = max(100.0, Double(size.width) / 96.0 * 25.4)
            let mmHeight = max(100.0, Double(size.height) / 96.0 * 25.4)

            runtime.setName(descriptor, runtime.setNameSel, name as NSString)
            runtime.setMaxPixelsWide(descriptor, runtime.setMaxPixelsWideSel, UInt32(size.width))
            runtime.setMaxPixelsHigh(descriptor, runtime.setMaxPixelsHighSel, UInt32(size.height))
            runtime.setSizeInMillimeters(descriptor, runtime.setSizeInMillimetersSel, CGSize(width: mmWidth, height: mmHeight))
            runtime.setVendorID(descriptor, runtime.setVendorIDSel, StreamVirtualDisplayProbe.virtualDisplayVendorID)
            runtime.setProductID(descriptor, runtime.setProductIDSel, Self.productID)
            let serialNumber = StreamVirtualDisplayProbe.virtualDisplaySerialNumber(for: size, frameRate: frameRate)
            runtime.setSerialNum(descriptor, runtime.setSerialNumSel, serialNumber)
            runtime.setQueue(descriptor, runtime.setQueueSel, terminationQueue)

            let handler: VirtualDisplayRuntime.TerminationBlock = { [weak self] _, _ in
                self?.handleVirtualDisplayTerminated(generation: generation)
            }
            runtime.setTerminationHandler(descriptor, runtime.setTerminationHandlerSel, handler)

            guard let rawMode = runtime.modeAlloc(runtime.modeClass, runtime.allocSel),
                  let mode = runtime.modeInit(
                      rawMode,
                      runtime.initModeSel,
                      UInt32(size.width),
                      UInt32(size.height),
                      Double(frameRate.rawValue)
                  )?.takeRetainedValue() else {
                throw StreamFormatError.virtualDisplayCreationFailed("Could not allocate CGVirtualDisplayMode.")
            }

            guard let rawSettings = runtime.settingsAlloc(runtime.settingsClass, runtime.allocSel),
                  let settings = runtime.settingsInit(rawSettings, runtime.initSel)?.takeRetainedValue() else {
                throw StreamFormatError.virtualDisplayCreationFailed("Could not allocate CGVirtualDisplaySettings.")
            }

            runtime.setHiDPI(settings, runtime.setHiDPISel, 0)
            runtime.setModes(settings, runtime.setModesSel, [mode] as NSArray)

            guard let rawDisplay = runtime.displayAlloc(runtime.displayClass, runtime.allocSel),
                  let display = runtime.displayInitWithDescriptor(
                      rawDisplay,
                      runtime.initWithDescriptorSel,
                      descriptor
                  )?.takeRetainedValue() else {
                throw StreamFormatError.virtualDisplayCreationFailed("CGVirtualDisplay initialization returned nil.")
            }

            let applied = runtime.applySettings(display, runtime.applySettingsSel, settings).boolValue
            guard applied else {
                throw StreamFormatError.virtualDisplayCreationFailed("CGVirtualDisplay failed to apply display settings.")
            }

            let displayID = runtime.getDisplayID(display, runtime.displayIDSel)
            guard displayID != 0 else {
                throw StreamFormatError.virtualDisplayCreationFailed("CGVirtualDisplay reported an invalid display ID (0).")
            }

            guard Self.waitForDisplayOnlineWithBounds(displayID, timeout: 0.5) else {
                throw StreamFormatError.virtualDisplayCreationFailed(
                    "Virtual display \(displayID) did not come online with valid bounds."
                )
            }

            return (display, displayID)
        }

        let installed: Bool
        lock.lock()
        if activeGeneration == generation {
            activeDisplay = created.display
            activeDisplayID = created.displayID
            installed = true
        } else {
            installed = false
        }
        lock.unlock()

        guard installed else {
            autoreleasepool { _ = created.display }
            throw StreamFormatError.virtualDisplayCreationFailed("Virtual display creation was superseded.")
        }

        Self.placeVirtualDisplayCorner(displayID: created.displayID)
        if CGDisplayBounds(created.displayID).isEmpty {
            destroyVirtualDisplay(displayID: created.displayID)
            throw StreamFormatError.virtualDisplayCreationFailed(
                "Virtual display \(created.displayID) bounds became empty after placement."
            )
        }

        return StreamDisplayTargetInfo(
            displayID: created.displayID,
            name: name,
            widthPixels: size.width,
            heightPixels: size.height,
            pointPixelScale: 1.0,
            refreshRateHz: Double(frameRate.rawValue),
            isMain: false,
            isVirtual: true
        )
    }

    package func destroyVirtualDisplay(displayID: CGDirectDisplayID) {
        let released: AnyObject?
        lock.lock()
        if activeDisplayID == displayID || displayID == 0 {
            activeGeneration &+= 1
            released = activeDisplay
            activeDisplay = nil
            activeDisplayID = nil
        } else {
            released = nil
        }
        lock.unlock()
        if let released {
            autoreleasepool { _ = released }
        }
        if displayID != 0 {
            StreamVirtualDisplayExclusion.unregister(displayID)
        }
    }

    package func availableRealDisplays(excluding excludedDisplayIDs: Set<CGDirectDisplayID>) -> [StreamDisplayTargetInfo] {
        let excluded = excludedDisplayIDs.union(StreamVirtualDisplayExclusion.activeDisplayIDs)
        let screenNamesByID = snapshotScreenNamesByID()
        let mainDisplayID = CGMainDisplayID()

        var displayCount: UInt32 = 0
        var displayIDs: [CGDirectDisplayID] = []
        if CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 {
            var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            var retrievedCount: UInt32 = 0
            if CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success {
                displayIDs = Array(buffer.prefix(Int(retrievedCount)))
            }
        }

        var results: [StreamDisplayTargetInfo] = []
        results.reserveCapacity(displayIDs.count)
        for displayID in displayIDs {
            if excluded.contains(displayID) { continue }
            if CGDisplayVendorNumber(displayID) == StreamVirtualDisplayProbe.virtualDisplayVendorID {
                continue
            }

            let mode = CGDisplayCopyDisplayMode(displayID)
            let bounds = CGDisplayBounds(displayID)
            let pixelWidth = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(displayID))
            let pixelHeight = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(displayID))
            let pointWidth = mode?.width ?? max(1, Int(bounds.width.rounded()))
            let scale = pointWidth > 0 ? max(1.0, Double(pixelWidth) / Double(pointWidth)) : 1.0
            let refreshRate = mode?.refreshRate ?? 60.0
            let isMain = displayID == mainDisplayID

            let fallbackName: String
            if CGDisplayIsBuiltin(displayID) != 0 {
                fallbackName = "Built-in Display"
            } else if isMain {
                fallbackName = "Main Display"
            } else {
                fallbackName = "Display \(displayID)"
            }

            let name = screenNamesByID[displayID]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (name?.isEmpty == false) ? name! : fallbackName

            results.append(StreamDisplayTargetInfo(
                displayID: displayID,
                name: resolvedName,
                widthPixels: pixelWidth,
                heightPixels: pixelHeight,
                pointPixelScale: scale,
                refreshRateHz: refreshRate > 0 ? refreshRate : 60.0,
                isMain: isMain,
                isVirtual: false
            ))
        }

        return results
    }

    package func openOutputWindow(on target: StreamOutputRoute) throws {
        let controller = windowController
        let hub = surfaceHub
        lock.lock()
        let onUserClosed = onOutputWindowUserClosed
        lock.unlock()

        try runOnMainActorSync {
            switch target {
            case let .virtualDisplay(displayID, _, size, _):
                try controller.presentFullDisplay(
                    displayID: displayID,
                    fallbackSize: size,
                    surfaceHub: hub
                )
            case let .realDisplay(displayID, _, actualSize):
                try controller.presentFullDisplay(
                    displayID: displayID,
                    fallbackSize: actualSize,
                    surfaceHub: hub
                )
            case let .outputWindow(size):
                controller.presentWindowed(
                    size: size,
                    surfaceHub: hub,
                    onUserClosed: {
                        onUserClosed?()
                    }
                )
            }
        }
    }

    package func closeOutputWindow() {
        let controller = windowController
        runOnMainActorSync {
            controller.close()
        }
    }

    /// Returns all currently online display IDs (physical and virtual) that have non-empty bounds.
    package func onlineDisplayIDsWithValidBounds() -> Set<CGDirectDisplayID> {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var retrievedCount: UInt32 = 0
        guard CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success else {
            return []
        }
        var ids: Set<CGDirectDisplayID> = []
        for displayID in buffer.prefix(Int(retrievedCount)) {
            let bounds = CGDisplayBounds(displayID)
            if !bounds.isEmpty, bounds.width > 0, bounds.height > 0 {
                ids.insert(displayID)
            }
        }
        return ids
    }

    // MARK: - Private Helpers

    private func destroyActiveVirtualDisplay() {
        lock.lock()
        activeGeneration &+= 1
        let removedID = activeDisplayID
        let released = activeDisplay
        activeDisplay = nil
        activeDisplayID = nil
        lock.unlock()
        if let released {
            autoreleasepool { _ = released }
        }
        if let removedID, removedID != 0 {
            StreamVirtualDisplayExclusion.unregister(removedID)
        }
    }

    private func handleVirtualDisplayTerminated(generation: UInt64) {
        lock.lock()
        guard activeGeneration == generation else {
            lock.unlock()
            return
        }
        activeGeneration &+= 1
        let terminatedID = activeDisplayID
        let released = activeDisplay
        let callback = onVirtualDisplayTerminated
        activeDisplay = nil
        activeDisplayID = nil
        lock.unlock()
        if let released {
            autoreleasepool { _ = released }
        }
        guard let terminatedID, terminatedID != 0 else { return }
        StreamVirtualDisplayExclusion.unregister(terminatedID)
        guard let callback else { return }
        Task { @MainActor in
            callback(terminatedID)
        }
    }

    private func snapshotScreenNamesByID() -> [CGDirectDisplayID: String] {
        runOnMainActorSync {
            autoreleasepool {
                var names: [CGDirectDisplayID: String] = [:]
                for screen in NSScreen.screens {
                    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                        continue
                    }
                    let id = CGDirectDisplayID(number.uint32Value)
                    names[id] = screen.localizedName
                }
                return names
            }
        }
    }

    private static func isDisplayOnlineWithBounds(_ displayID: CGDirectDisplayID) -> Bool {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return false
        }
        var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var retrievedCount: UInt32 = 0
        guard CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success else {
            return false
        }
        guard buffer.prefix(Int(retrievedCount)).contains(displayID) else {
            return false
        }
        let bounds = CGDisplayBounds(displayID)
        return !bounds.isEmpty && bounds.width > 0 && bounds.height > 0
    }

    private static func waitForDisplayOnlineWithBounds(
        _ displayID: CGDirectDisplayID,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isDisplayOnlineWithBounds(displayID) {
                return true
            }
            if Thread.isMainThread {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            } else {
                usleep(10_000)
            }
        }
        return isDisplayOnlineWithBounds(displayID)
    }

    private static func placeVirtualDisplayCorner(displayID: CGDirectDisplayID) {
        var displayCount: UInt32 = 0
        var realBounds: [CGRect] = []
        let excluded = StreamVirtualDisplayExclusion.activeDisplayIDs.union([displayID])
        if CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 {
            var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            var retrievedCount: UInt32 = 0
            if CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success {
                for id in buffer.prefix(Int(retrievedCount)) {
                    if excluded.contains(id) { continue }
                    if CGDisplayVendorNumber(id) == StreamVirtualDisplayProbe.virtualDisplayVendorID {
                        continue
                    }
                    let bounds = CGDisplayBounds(id)
                    if !bounds.isEmpty, bounds.width > 0, bounds.height > 0 {
                        realBounds.append(bounds)
                    }
                }
            }
        }
        guard !realBounds.isEmpty else { return }

        let corner = StreamDisplayPlacement.offCornerOrigin(forRealDisplayBounds: realBounds)
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return }
        let originX = Int32(corner.x.rounded())
        let originY = Int32(corner.y.rounded())
        if CGConfigureDisplayOrigin(config, displayID, originX, originY) == .success {
            _ = CGCompleteDisplayConfiguration(config, .forAppOnly)
        } else {
            _ = CGCancelDisplayConfiguration(config)
        }
    }

    private func runOnMainActorSync<T: Sendable>(_ work: @MainActor @Sendable () throws -> T) throws -> T {
        if Thread.isMainThread {
            return try MainActor.assumeIsolated { try work() }
        }
        return try DispatchQueue.main.sync {
            try MainActor.assumeIsolated { try work() }
        }
    }

    private func runOnMainActorSync<T: Sendable>(_ work: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { work() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { work() }
        }
    }
}
