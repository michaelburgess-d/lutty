import AppKit
import AVFoundation
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Combine
import LuttyCore
import os
import SwiftUI
import LuttyRecord
import LuttyComposite
import LuttyDesignSystem

/// The setup preview's live camera (plan 82). A plain `AVCaptureSession` shown through
/// `AVCaptureVideoPreviewLayer`; it runs only while setting up with the Capture stage on screen and is closed before
/// a recording opens the camera. It records nothing.
@MainActor
package final class RecordCameraPreview: ObservableObject {
    /// Thread-safe holder for an optional live frame tap (used by Stream's `LiveCompositor`).
    package final class FrameTapBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<(@Sendable (CVPixelBuffer) -> Void)?>(initialState: nil)
        private let snapshotLock = OSAllocatedUnfairLock<(@Sendable (CVPixelBuffer) -> Void)?>(initialState: nil)

        package var isActive: Bool {
            lock.withLock { $0 != nil } || snapshotLock.withLock { $0 != nil }
        }

        package func set(_ tap: (@Sendable (CVPixelBuffer) -> Void)?) {
            lock.withLock { $0 = tap }
        }

        package func setOneShotSnapshot(_ handler: (@Sendable (CVPixelBuffer) -> Void)?) {
            snapshotLock.withLock { $0 = handler }
        }

        package func deliver(_ pixelBuffer: CVPixelBuffer) {
            let tap = lock.withLock { $0 }
            tap?(pixelBuffer)
            let oneShot = snapshotLock.withLock { current -> (@Sendable (CVPixelBuffer) -> Void)? in
                let existing = current
                current = nil
                return existing
            }
            oneShot?(pixelBuffer)
        }
    }

    /// Lightweight `AVCaptureVideoDataOutputSampleBufferDelegate` forwarding frames directly
    /// on the tap queue with zero `@MainActor` hop.
    fileprivate final class VideoTapDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        let tapBox: FrameTapBox

        init(tapBox: FrameTapBox) {
            self.tapBox = tapBox
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard tapBox.isActive, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            tapBox.deliver(pixelBuffer)
        }
    }

    /// The capture session, configured off the main thread on `queue`.
    package final class Box: @unchecked Sendable {
        package let session = AVCaptureSession()
        package let tapBox = FrameTapBox()
        package let tapQueue = DispatchQueue(label: "lutty.record.camera-preview.tap", qos: .userInteractive)
        fileprivate lazy var tapDelegate = VideoTapDelegate(tapBox: tapBox)
        package var videoOutput: AVCaptureVideoDataOutput?

        package func syncVideoOutputOnSessionQueue() {
            let wantsOutput = tapBox.isActive && !session.inputs.isEmpty
            if wantsOutput {
                if videoOutput == nil {
                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(tapDelegate, queue: tapQueue)
                    if session.canAddOutput(output) {
                        session.addOutput(output)
                        videoOutput = output
                    }
                }
            } else if let existing = videoOutput {
                existing.setSampleBufferDelegate(nil, queue: nil)
                session.removeOutput(existing)
                videoOutput = nil
            }
        }
    }

    package let box = Box()
    @Published package private(set) var deviceID: String?
    /// Why the preview could not start, shown in the camera slot instead of a black box.
    @Published package private(set) var failure: String?
    private let queue = DispatchQueue(label: "lutty.record.camera-preview")

    package var session: AVCaptureSession { box.session }
    private var sessionEvents: Set<AnyCancellable> = []
    /// Counts starts and stops, so an earlier start can't report over a later one.
    private var startEpoch = 0
    /// Whether a start has yet to report. It checks the session itself, so events until then say nothing new.
    private var isStarting = false
    private var isInterrupted = false

    package init() {
        let center = NotificationCenter.default
        // A camera that stops while running leaves its last picture behind, so it counts as a failure.
        center.publisher(for: AVCaptureSession.runtimeErrorNotification, object: box.session)
            .merge(with: center.publisher(for: AVCaptureSession.wasInterruptedNotification, object: box.session))
            .map { $0.name == AVCaptureSession.wasInterruptedNotification }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] interrupted in
                MainActor.assumeIsolated {
                    guard let self, self.deviceID != nil, !self.isStarting else { return }
                    self.isInterrupted = interrupted
                    self.failure = "The camera stopped."
                }
            }
            .store(in: &sessionEvents)
        center.publisher(for: AVCaptureSession.interruptionEndedNotification, object: box.session)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let deviceID = self.deviceID, self.isInterrupted else { return }
                    self.isInterrupted = false
                    if self.session.isRunning { self.failure = nil } else { self.start(deviceID: deviceID) }
                }
            }
            .store(in: &sessionEvents)
    }

    /// Installs or removes a zero-MainActor-hop live `CVPixelBuffer` frame tap for Stream.
    /// When `nil`, any `AVCaptureVideoDataOutput` is removed so Capture preview has zero extra overhead.
    package func setFrameTap(_ tap: (@Sendable (CVPixelBuffer) -> Void)?) {
        box.tapBox.set(tap)
        let box = box
        queue.async {
            let session = box.session
            session.beginConfiguration()
            box.syncVideoOutputOnSessionQueue()
            session.commitConfiguration()
        }
    }

    package func start(deviceID: String) {
        let isRestart = self.deviceID == deviceID
        // A camera that failed is tried again, once at a time. An interrupted one comes back by itself.
        guard !isRestart || (failure != nil && !isStarting && !isInterrupted) else { return }
        startEpoch &+= 1
        let epoch = startEpoch
        isStarting = true
        isInterrupted = false
        self.deviceID = deviceID
        // The failure stays until the restart succeeds, so its notice doesn't come and go with each try.
        if !isRestart { failure = nil }
        let box = box
        queue.async {
            let session = box.session
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            // Never set `.medium` (which downgrades `device.activeFormat` to SD); locking the scored
            // native format inside `beginConfiguration()`/`commitConfiguration()` keeps full native quality
            // while `AVCaptureVideoPreviewLayer` scales for display.
            var problem: String?
            if let device = AVCaptureDevice(uniqueID: deviceID) {
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    if session.canAddInput(input) {
                        session.addInput(input)
                        Self.selectBestNativeFormat(for: device)
                    } else {
                        problem = "The camera is in use by another app."
                    }
                } catch {
                    problem = "The camera preview couldn’t start. \(FailureText.plainReason(for: error))"
                }
            } else {
                problem = "The camera isn’t connected."
            }
            box.syncVideoOutputOnSessionQueue()
            session.commitConfiguration()
            if problem == nil, !session.isRunning { session.startRunning() }
            if problem == nil, !session.isRunning { problem = "The camera preview couldn’t start." }
            let failure = problem
            Task { @MainActor in
                // A later start or stop has replaced this one.
                guard self.startEpoch == epoch else { return }
                self.isStarting = false
                if self.failure != failure { self.failure = failure }
            }
        }
    }

    /// Captures the last live camera preview frame as an `NSImage` before teardown so the 3-2-1 countdown
    /// freezes on the exact framing instead of dropping to black (UX-291).
    package func captureLastFrameSnapshot(timeoutMilliseconds: Int = 220) async -> NSImage? {
        guard deviceID != nil, failure == nil else { return nil }
        let box = box
        let capturedCG: CGImage? = await withCheckedContinuation { continuation in
            final class ResumeGuard: @unchecked Sendable {
                private let lock = OSAllocatedUnfairLock(initialState: false)
                func claim() -> Bool {
                    lock.withLock { done in
                        if done { return false }
                        done = true
                        return true
                    }
                }
            }
            let guardBox = ResumeGuard()
            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            box.tapBox.setOneShotSnapshot { pixelBuffer in
                guard guardBox.claim() else { return }
                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent)
                continuation.resume(returning: cgImage)
            }
            queue.async {
                let session = box.session
                guard session.isRunning else {
                    box.tapBox.setOneShotSnapshot(nil)
                    if guardBox.claim() { continuation.resume(returning: nil) }
                    return
                }
                session.beginConfiguration()
                box.syncVideoOutputOnSessionQueue()
                session.commitConfiguration()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + .milliseconds(max(50, timeoutMilliseconds))
            ) {
                box.tapBox.setOneShotSnapshot(nil)
                if guardBox.claim() {
                    continuation.resume(returning: nil)
                }
            }
        }
        queue.async {
            let session = box.session
            session.beginConfiguration()
            box.syncVideoOutputOnSessionQueue()
            session.commitConfiguration()
        }
        guard let capturedCG else { return nil }
        return NSImage(cgImage: capturedCG, size: NSSize(width: capturedCG.width, height: capturedCG.height))
    }

    /// Stops the preview and releases the camera; returns once it is released, including after a stop that was
    /// already under way.
    package func stop() async {
        let wasRunning = deviceID != nil
        startEpoch &+= 1
        isStarting = false
        isInterrupted = false
        deviceID = nil
        failure = nil
        let box = box
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if wasRunning {
                    let session = box.session
                    if session.isRunning { session.stopRunning() }
                    session.beginConfiguration()
                    for input in session.inputs { session.removeInput(input) }
                    if let existing = box.videoOutput {
                        existing.setSampleBufferDelegate(nil, queue: nil)
                        session.removeOutput(existing)
                        box.videoOutput = nil
                    }
                    session.commitConfiguration()
                }
                // Otherwise this only waits for the queue, so earlier starts and stops have finished.
                continuation.resume()
            }
        }
    }

    /// Selects the best native YCbCr format without mutating the device down to a low-resolution preset.
    private nonisolated static func selectBestNativeFormat(for device: AVCaptureDevice) {
        let formats = device.formats
        let candidates = formats.map { format -> RecordCameraFormatCandidate in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let validRanges = format.videoSupportedFrameRateRanges.filter {
                $0.minFrameRate.isFinite && $0.maxFrameRate.isFinite && $0.maxFrameRate > 0
            }
            return RecordCameraFormatCandidate(
                width: Int(dims.width),
                height: Int(dims.height),
                mediaSubType: subType,
                minFrameRate: validRanges.map(\.minFrameRate).min() ?? 0,
                maxFrameRate: validRanges.map(\.maxFrameRate).max() ?? 0
            )
        }
        guard let bestIndex = RecordCameraFormatScorer.selectBestNativeFormat(from: candidates),
              formats.indices.contains(bestIndex) else {
            return
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeFormat = formats[bestIndex]
        } catch {
            // Leave the device's current format if another owner holds the configuration lock.
        }
    }
}

/// Shows a camera preview session using the slot's framing mode (`.fill` or `.fit`).
package struct RecordCameraPreviewView: NSViewRepresentable {
    package let session: AVCaptureSession
    package var fit: CompositeSlotFit = .fill

    package final class PreviewNSView: NSView {
        package override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    package func makeNSView(context: Context) -> NSView {
        let view = PreviewNSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = CALayer()
        view.layer?.addSublayer(layer)
        layer.frame = view.bounds
        return view
    }

    package func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer else { return }
        if layer.session !== session { layer.session = session }
        let desiredGravity: AVLayerVideoGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        if layer.videoGravity != desiredGravity {
            layer.videoGravity = desiredGravity
        }
        layer.frame = view.bounds
    }

    package init(session: AVCaptureSession, fit: CompositeSlotFit = .fill) {
        self.session = session
        self.fit = fit
    }
}
