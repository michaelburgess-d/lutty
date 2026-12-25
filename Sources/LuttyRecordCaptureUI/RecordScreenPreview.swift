import AppKit
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import IOSurface
import LuttyCore
import os
@preconcurrency import ScreenCaptureKit
import SwiftUI
import LuttyRecord
import LuttyComposite
import LuttyDesignSystem

/// What the Screen picker chose. Saved as text in `RecordPreferences.screen`.
package enum RecordScreenSelection: Hashable, Sendable {
    case none
    /// Ephemeral per-session selection from macOS `SCContentSharingPicker`. Never persisted across launches.
    case picker
    case display(UInt32)
    case window(UInt32)
    case application(String, displayID: UInt32? = nil)

    package init(saved: String?) {
        guard let saved, let colon = saved.firstIndex(of: ":") else {
            self = .none
            return
        }
        let kind = saved[..<colon]
        let value = String(saved[saved.index(after: colon)...])
        switch kind {
        case "display": self = UInt32(value).map(Self.display) ?? .none
        case "window": self = UInt32(value).map(Self.window) ?? .none
        case "app":
            if value.isEmpty {
                self = .none
            } else if let at = value.lastIndex(of: "@"),
                      let parsedDisplay = UInt32(value[value.index(after: at)...]) {
                let bundle = String(value[..<at])
                self = bundle.isEmpty ? .none : .application(bundle, displayID: parsedDisplay)
            } else {
                self = .application(value, displayID: nil)
            }
        default: self = .none
        }
    }

    package var saved: String {
        switch self {
        case .none, .picker: "none"
        case .display(let id): "display:\(id)"
        case .window(let id): "window:\(id)"
        case .application(let bundle, let displayID):
            if let displayID { "app:\(bundle)@\(displayID)" } else { "app:\(bundle)" }
        }
    }

    package var choice: RecordScreenChoice? {
        switch self {
        case .none, .picker: nil
        case .display(let id): .display(id: id)
        case .window(let id): .window(id: id)
        case .application(let bundle, let displayID):
            .application(bundleIdentifier: bundle, displayID: displayID)
        }
    }
}

/// Lightweight `@unchecked Sendable` wrapper for bridging non-Sendable ScreenCaptureKit / IOSurface
/// handles across structured concurrency boundaries under Swift 6 strict concurrency.
private struct PreviewUncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private struct PreviewFrame: Sendable {
    let surface: PreviewUncheckedBox<IOSurfaceRef>
    let width: Int
    let height: Int
}

/// Live `SCStream` preview controller for Record › Capture (Plan 89 Stage 1).
///
/// Streams zero-copy `IOSurface` frames from the selected Display, Window, Application, or
/// `SCContentSharingPicker` filter into attached `CALayer` views without recording anything.
/// Uses a dedicated serial capture queue and generational tokens so stale async starts can never
/// revive a stopped stream, and `stop()` cleanly awaits `SCStream.stopCapture()` before recording starts.
@MainActor
package final class RecordScreenPreview: ObservableObject {
    package enum State: Equatable {
        case idle
        case starting
        case running
        case paused
        case occluded
        case stopped
        case failed(String)

        package var isActive: Bool {
            self == .starting || self == .running
        }
    }

    package enum FeedEvent: Equatable, Sendable {
        case started(generation: UInt64)
        case running(generation: UInt64)
        case stopped
        case failed(generation: UInt64, reason: String)
    }

    private struct TargetKey: Equatable {
        let selection: RecordScreenSelection
        let prebuiltFilterID: ObjectIdentifier?
        let showsCursor: Bool
        let maxWidth: Int
        let maxHeight: Int
        let frameRate: Double
    }

    /// Main-thread layer registry pushing incoming `IOSurface` frames directly into `CALayer.contents`
    /// without invalidating SwiftUI view bodies on every frame.
    @MainActor
    package final class SurfaceHub {
        private var layers: [WeakLayer] = []
        private var latestSurface: IOSurfaceRef?

        private final class WeakLayer {
            weak var layer: CALayer?
            init(_ layer: CALayer) { self.layer = layer }
        }

        package func attach(_ layer: CALayer) {
            prune()
            if !layers.contains(where: { $0.layer === layer }) {
                layers.append(WeakLayer(layer))
            }
            if let latestSurface {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.contents = latestSurface
                CATransaction.commit()
            }
        }

        package func detach(_ layer: CALayer) {
            layers.removeAll { $0.layer == nil || $0.layer === layer }
        }

        package func publish(_ surface: IOSurfaceRef) {
            latestSurface = surface
            prune()
            guard !layers.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for entry in layers {
                entry.layer?.contents = surface
            }
            CATransaction.commit()
        }

        private static let snapshotContext = CIContext(options: [.useSoftwareRenderer: false])

        package func snapshotImage() -> NSImage? {
            guard let surface = latestSurface else { return nil }
            let ciImage = CIImage(ioSurface: surface)
            let extent = ciImage.extent
            guard extent.width > 1, extent.height > 1,
                  let cgImage = Self.snapshotContext.createCGImage(ciImage, from: extent) else {
                return nil
            }
            return NSImage(cgImage: cgImage, size: extent.size)
        }

        package func clear() {
            latestSurface = nil
            prune()
            guard !layers.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for entry in layers {
                entry.layer?.contents = nil
            }
            CATransaction.commit()
        }

        private func prune() {
            layers.removeAll { $0.layer == nil }
        }
    }

    /// Thread-safe teardown storage so `nonisolated deinit` can cleanly stop an active `SCStream`
    /// with zero actor-isolation violations.
    private final class StreamBox: @unchecked Sendable {
        private struct Storage {
            var generation: UInt64 = 0
            var stream: SCStream?
            var bridge: ScreenPreviewStreamBridge?
            var isStarted = false
            var startTask: Task<Void, Never>?
            var frameTap: (@Sendable (CVPixelBuffer) -> Void)?
        }

        private let state = OSAllocatedUnfairLock(initialState: Storage())

        func setFrameTap(_ tap: (@Sendable (CVPixelBuffer) -> Void)?) {
            state.withLock { $0.frameTap = tap }
        }

        func currentFrameTap() -> (@Sendable (CVPixelBuffer) -> Void)? {
            state.withLock { $0.frameTap }
        }

        func advanceGeneration() -> UInt64 {
            state.withLock { storage in
                storage.generation &+= 1
                return storage.generation
            }
        }

        func currentGeneration() -> UInt64 {
            state.withLock { $0.generation }
        }

        func setStartTask(_ task: Task<Void, Never>?) {
            let previous = state.withLock { storage -> Task<Void, Never>? in
                let old = storage.startTask
                storage.startTask = task
                return old
            }
            previous?.cancel()
        }

        func takeStartTask() -> Task<Void, Never>? {
            state.withLock { storage in
                let existing = storage.startTask
                storage.startTask = nil
                return existing
            }
        }

        func installIfCurrent(
            generation: UInt64,
            stream: SCStream,
            bridge: ScreenPreviewStreamBridge
        ) -> Bool {
            state.withLock { storage in
                guard storage.generation == generation else { return false }
                storage.stream = stream
                storage.bridge = bridge
                storage.isStarted = false
                return true
            }
        }

        func markStartedIfCurrent(generation: UInt64, stream: SCStream) -> Bool {
            state.withLock { storage in
                guard storage.generation == generation, storage.stream === stream else { return false }
                storage.isStarted = true
                return true
            }
        }

        func takeStream() -> (stream: SCStream?, bridge: ScreenPreviewStreamBridge?, wasStarted: Bool) {
            state.withLock { storage in
                let result = (storage.stream, storage.bridge, storage.isStarted)
                storage.stream = nil
                storage.bridge = nil
                storage.isStarted = false
                return result
            }
        }

        func clearIfMatching(generation: UInt64, stream: SCStream) -> ScreenPreviewStreamBridge? {
            state.withLock { storage in
                guard storage.generation == generation, storage.stream === stream else { return nil }
                let bridge = storage.bridge
                storage.stream = nil
                storage.bridge = nil
                storage.isStarted = false
                return bridge
            }
        }

        func tearDownFromDeinit() {
            let (stream, bridge, wasStarted, startTask) = state.withLock { storage -> (SCStream?, ScreenPreviewStreamBridge?, Bool, Task<Void, Never>?) in
                storage.generation &+= 1
                let existing = (storage.stream, storage.bridge, storage.isStarted, storage.startTask)
                storage.stream = nil
                storage.bridge = nil
                storage.isStarted = false
                storage.startTask = nil
                return existing
            }
            startTask?.cancel()
            bridge?.deactivate()
            guard let stream else { return }
            if wasStarted {
                let streamBox = PreviewUncheckedBox(stream)
                let bridgeBox = bridge.map { PreviewUncheckedBox($0) }
                stream.stopCapture { _ in
                    if let bridgeBox {
                        try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .screen)
                    }
                }
            } else if let bridge {
                try? stream.removeStreamOutput(bridge, type: .screen)
            }
        }
    }

    @Published package private(set) var state: State = .idle
    @Published package private(set) var activeDisplayName: String?
    @Published package private(set) var contentAspectRatio: CGFloat?
    @Published package private(set) var contentPixelSize: CGSize?
    package private(set) var feedGeneration: UInt64 = 0
    package var onFeedEvent: (@MainActor (FeedEvent) -> Void)?

    package let surfaceHub = SurfaceHub()

    private let captureQueue = DispatchQueue(label: "lutty.record.screen-preview.capture", qos: .userInitiated)
    private let streamBox = StreamBox()
    private var activeTargetKey: TargetKey?
    private var stopTask: Task<Void, Never>?

    deinit {
        streamBox.tearDownFromDeinit()
    }

    /// Installs or clears a synchronous capture-queue `CVPixelBuffer` tap (used by Stream's `LiveCompositor`).
    package func setFrameTap(_ tap: (@Sendable (CVPixelBuffer) -> Void)?) {
        streamBox.setFrameTap(tap)
    }

    /// Starts (or switches) the live screen preview stream for `selection` or `prebuiltFilter`.
    package func start(
        selection: RecordScreenSelection,
        prebuiltFilter: RecordPrebuiltScreenFilter? = nil,
        showsCursor: Bool = true,
        maxSize: CGSize = CGSize(
            width: RecordScreenPreviewSupport.maxPreviewWidth,
            height: RecordScreenPreviewSupport.maxPreviewHeight
        ),
        frameRate: Double = RecordScreenPreviewSupport.defaultPreviewFrameRate
    ) {
        let capW = max(2, min(3840, Int(maxSize.width.rounded())))
        let capH = max(2, min(2160, Int(maxSize.height.rounded())))
        let effectiveFPS = (frameRate.isFinite && frameRate > 0)
            ? min(60.0, frameRate)
            : RecordScreenPreviewSupport.defaultPreviewFrameRate
        let key = TargetKey(
            selection: selection,
            prebuiltFilterID: prebuiltFilter.map { ObjectIdentifier($0) },
            showsCursor: showsCursor,
            maxWidth: capW,
            maxHeight: capH,
            frameRate: effectiveFPS
        )

        if activeTargetKey == key, state.isActive {
            return
        }

        let generation = streamBox.advanceGeneration()
        feedGeneration = generation
        let previousStart = streamBox.takeStartTask()
        previousStart?.cancel()
        activeTargetKey = key
        state = .starting
        surfaceHub.clear()
        onFeedEvent?(.started(generation: generation))

        let prebuiltBox = prebuiltFilter.map { PreviewUncheckedBox($0) }
        let newTask = Task { [weak self] in
            if let previousStart {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await previousStart.value }
                    group.addTask { try? await Task.sleep(for: .seconds(4)) }
                    _ = await group.next()
                    group.cancelAll()
                }
            }
            guard let self else { return }
            await self.stopCurrentStreamOnly()
            guard !Task.isCancelled, self.streamBox.currentGeneration() == generation else { return }

            do {
                let resolved = try await RecordScreenPreviewSupport.buildPreviewFilter(
                    choice: selection.choice,
                    prebuiltFilter: prebuiltBox?.value,
                    operationTimeout: .seconds(10)
                )
                guard !Task.isCancelled, self.streamBox.currentGeneration() == generation else { return }

                let pixelSize = RecordScreenPreviewSupport.cappedPreviewPixelSize(
                    widthPoints: Double(resolved.contentRect.width),
                    heightPoints: Double(resolved.contentRect.height),
                    pointPixelScale: resolved.pointPixelScale,
                    maxWidth: capW,
                    maxHeight: capH
                )
                let config = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
                    pixelSize: pixelSize,
                    showsCursor: showsCursor,
                    frameRate: effectiveFPS,
                    maxWidth: capW,
                    maxHeight: capH
                )

                let streamBoxRef = self.streamBox
                // The newest frame the main thread hasn't shown. A busy main thread shows only that one afterwards,
                // instead of catching up on every frame it missed.
                let latestFrame = OSAllocatedUnfairLock<PreviewFrame?>(initialState: nil)
                let bridge = ScreenPreviewStreamBridge(
                    onPixelBuffer: { pixelBuffer in
                        streamBoxRef.currentFrameTap()?(pixelBuffer)
                    },
                    onSurface: { [weak self] surfaceBox, pixelWidth, pixelHeight in
                        let isScheduled = latestFrame.withLock { latest in
                            defer { latest = PreviewFrame(surface: surfaceBox, width: pixelWidth, height: pixelHeight) }
                            return latest != nil
                        }
                        guard !isScheduled else { return }
                        DispatchQueue.main.async { [weak self] in
                            MainActor.assumeIsolated {
                                let frame = latestFrame.withLock { latest in
                                    defer { latest = nil }
                                    return latest
                                }
                                guard let frame, let self,
                                      self.streamBox.currentGeneration() == generation else { return }
                                let (pixelWidth, pixelHeight) = (frame.width, frame.height)
                                self.surfaceHub.publish(frame.surface.value)
                                if pixelWidth > 0, pixelHeight > 0 {
                                    let aspect = CGFloat(pixelWidth) / CGFloat(pixelHeight)
                                    if self.contentAspectRatio == nil || abs((self.contentAspectRatio ?? 0) - aspect) > 0.01 {
                                        self.contentAspectRatio = aspect
                                    }
                                    let nextSize = CGSize(width: pixelWidth, height: pixelHeight)
                                    if self.contentPixelSize != nextSize {
                                        self.contentPixelSize = nextSize
                                    }
                                }
                                if self.state == .starting {
                                    self.state = .running
                                    self.onFeedEvent?(.running(generation: generation))
                                }
                            }
                        }
                    },
                    onStopWithError: { [weak self] error in
                        DispatchQueue.main.async { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.streamBox.currentGeneration() == generation else { return }
                                let (_, existingBridge, _) = self.streamBox.takeStream()
                                existingBridge?.deactivate()
                                self.activeTargetKey = nil
                                self.surfaceHub.clear()
                                let message = Self.describe(error)
                                self.state = .failed(message)
                                self.onFeedEvent?(.failed(generation: generation, reason: message))
                            }
                        }
                    }
                )

                let stream = SCStream(filter: resolved.filter, configuration: config, delegate: bridge)
                try stream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: self.captureQueue)

                guard self.streamBox.installIfCurrent(generation: generation, stream: stream, bridge: bridge) else {
                    bridge.deactivate()
                    try? stream.removeStreamOutput(bridge, type: .screen)
                    return
                }

                let streamRef = PreviewUncheckedBox(stream)
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    streamRef.value.startCapture { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    }
                }

                // If stop() or a newer start() arrived while startCapture was in flight, tear down immediately.
                guard !Task.isCancelled,
                      self.streamBox.markStartedIfCurrent(generation: generation, stream: stream) else {
                    bridge.deactivate()
                    await Self.stopSCStreamBounded(stream, bridge: bridge)
                    return
                }

                self.activeDisplayName = resolved.metadata.displayName
                if pixelSize.height > 0 {
                    self.contentAspectRatio = CGFloat(pixelSize.width) / CGFloat(pixelSize.height)
                    self.contentPixelSize = CGSize(width: pixelSize.width, height: pixelSize.height)
                }
                self.onFeedEvent?(.running(generation: generation))
            } catch {
                guard !Task.isCancelled, self.streamBox.currentGeneration() == generation else { return }
                let (staleStream, staleBridge, wasStarted) = self.streamBox.takeStream()
                staleBridge?.deactivate()
                if let staleStream {
                    if wasStarted {
                        await Self.stopSCStreamBounded(staleStream, bridge: staleBridge)
                    } else if let staleBridge {
                        try? staleStream.removeStreamOutput(staleBridge, type: .screen)
                    }
                }
                self.activeTargetKey = nil
                self.surfaceHub.clear()
                let message = Self.describe(error)
                self.state = .failed(message)
                self.onFeedEvent?(.failed(generation: generation, reason: message))
            }
        }
        streamBox.setStartTask(newTask)
    }

    /// Stops the live screen preview and awaits any in-flight `startCapture()` + `SCStream.stopCapture()`
    /// before returning so recording can cleanly acquire the same target (including `SCContentSharingPicker` filters).
    package func stop(reason: State = .stopped) async {
        feedGeneration = streamBox.advanceGeneration()
        let inFlightStart = streamBox.takeStartTask()
        inFlightStart?.cancel()
        activeTargetKey = nil
        surfaceHub.clear()
        state = reason
        onFeedEvent?(.stopped)
        if let inFlightStart {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await inFlightStart.value }
                group.addTask { try? await Task.sleep(for: .seconds(4)) }
                _ = await group.next()
                group.cancelAll()
            }
        }
        await stopCurrentStreamOnly()
    }

    private func stopCurrentStreamOnly() async {
        if let activeStop = stopTask {
            await activeStop.value
        }
        let (stream, bridge, wasStarted) = streamBox.takeStream()
        bridge?.deactivate()
        guard let stream else { return }

        let task = Task {
            if wasStarted {
                await Self.stopSCStreamBounded(stream, bridge: bridge)
            } else if let bridge {
                try? stream.removeStreamOutput(bridge, type: .screen)
            }
        }
        stopTask = task
        await task.value
        if stopTask == task {
            stopTask = nil
        }
    }

    private nonisolated static func stopSCStreamBounded(
        _ stream: SCStream,
        bridge: ScreenPreviewStreamBridge?
    ) async {
        let streamBox = PreviewUncheckedBox(stream)
        let bridgeBox = bridge.map { PreviewUncheckedBox($0) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    streamBox.value.stopCapture { _ in
                        continuation.resume()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
            }
            _ = await group.next()
            group.cancelAll()
        }
        if let bridgeBox {
            try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .screen)
        }
    }

    private static func describe(_ error: Error) -> String {
        if case RecordCaptureAdapterError.permissionDenied(.screen, _) = error {
            return "Screen Recording permission required."
        }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain {
            switch nsError.code {
            case -3801, -3803:
                return "Screen Recording permission required."
            case -3804, -3805, -3806, -3813, -3814, -3815:
                return "The selected window or display is no longer available."
            case -3817:
                return "Screen sharing was stopped."
            default:
                break
            }
        }
        return FailureText.plainReason(for: error)
    }

    package init() {}
}

/// Bridges `SCStreamOutput` & `SCStreamDelegate` callbacks onto `RecordScreenPreview` off the main thread.
private final class ScreenPreviewStreamBridge: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Callbacks {
        var active = true
        var onPixelBuffer: (@Sendable (CVPixelBuffer) -> Void)?
        var onSurface: (@Sendable (PreviewUncheckedBox<IOSurfaceRef>, Int, Int) -> Void)?
        var onStopWithError: (@Sendable (Error) -> Void)?
    }

    private let state: OSAllocatedUnfairLock<Callbacks>

    init(
        onPixelBuffer: (@Sendable (CVPixelBuffer) -> Void)? = nil,
        onSurface: @escaping @Sendable (PreviewUncheckedBox<IOSurfaceRef>, Int, Int) -> Void,
        onStopWithError: @escaping @Sendable (Error) -> Void
    ) {
        self.state = OSAllocatedUnfairLock(initialState: Callbacks(
            active: true,
            onPixelBuffer: onPixelBuffer,
            onSurface: onSurface,
            onStopWithError: onStopWithError
        ))
    }

    func deactivate() {
        state.withLock { callbacks in
            callbacks.active = false
            callbacks.onPixelBuffer = nil
            callbacks.onSurface = nil
            callbacks.onStopWithError = nil
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen else { return }
        let (pixelBufferHandler, handler) = state.withLock { callbacks -> ((@Sendable (CVPixelBuffer) -> Void)?, (@Sendable (PreviewUncheckedBox<IOSurfaceRef>, Int, Int) -> Void)?) in
            guard callbacks.active else { return (nil, nil) }
            return (callbacks.onPixelBuffer, callbacks.onSurface)
        }
        guard handler != nil || pixelBufferHandler != nil else { return }

        guard Self.isRenderableFrame(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        pixelBufferHandler?(pixelBuffer)

        guard let handler,
              let rawSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        handler(PreviewUncheckedBox(rawSurface), width, height)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let handler = state.withLock { $0.active ? $0.onStopWithError : nil }
        handler?(error)
    }

    private static func isRenderableFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let rawStatus = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return CMSampleBufferGetImageBuffer(sampleBuffer) != nil
        }
        return status == .complete || status == .started
    }
}

/// Zero-copy `IOSurface`-backed SwiftUI view displaying live frames from `RecordScreenPreview`.
package struct RecordScreenPreviewView: NSViewRepresentable {
    package let preview: RecordScreenPreview
    package var fit: CompositeSlotFit = .fit

    package final class SurfaceNSView: NSView {
        package let surfaceLayer = CALayer()
        package weak var attachedHub: RecordScreenPreview.SurfaceHub?

        package override func hitTest(_ point: NSPoint) -> NSView? { nil }

        package override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            let root = CALayer()
            root.backgroundColor = NSColor.black.cgColor
            layer = root
            surfaceLayer.contentsGravity = .resizeAspect
            surfaceLayer.backgroundColor = NSColor.clear.cgColor
            surfaceLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            surfaceLayer.frame = bounds
            root.addSublayer(surfaceLayer)
        }

        @available(*, unavailable)
        package required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        package override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surfaceLayer.frame = bounds
            CATransaction.commit()
        }
    }

    package func makeNSView(context: Context) -> SurfaceNSView {
        let view = SurfaceNSView(frame: .zero)
        view.surfaceLayer.contentsGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        view.attachedHub = preview.surfaceHub
        preview.surfaceHub.attach(view.surfaceLayer)
        return view
    }

    package func updateNSView(_ view: SurfaceNSView, context: Context) {
        let gravity: CALayerContentsGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        if view.surfaceLayer.contentsGravity != gravity {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.surfaceLayer.contentsGravity = gravity
            CATransaction.commit()
        }
        if view.attachedHub !== preview.surfaceHub {
            view.attachedHub?.detach(view.surfaceLayer)
            view.attachedHub = preview.surfaceHub
            preview.surfaceHub.attach(view.surfaceLayer)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.surfaceLayer.frame = view.bounds
        CATransaction.commit()
    }

    package static func dismantleNSView(_ view: SurfaceNSView, coordinator: ()) {
        view.attachedHub?.detach(view.surfaceLayer)
        view.attachedHub = nil
    }

    package init(preview: RecordScreenPreview, fit: CompositeSlotFit = .fit) {
        self.preview = preview
        self.fit = fit
    }
}
