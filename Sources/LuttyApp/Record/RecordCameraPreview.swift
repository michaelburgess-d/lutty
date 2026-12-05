import AppKit
import AVFoundation
import CoreMedia
import LuttyCore
import SwiftUI

/// The setup preview's live camera (plan 82). A plain `AVCaptureSession` shown through
/// `AVCaptureVideoPreviewLayer`; it runs only while setting up with the Capture stage on screen and is closed before
/// a recording opens the camera. It records nothing.
@MainActor
final class RecordCameraPreview: ObservableObject {
    /// The capture session, configured off the main thread on `queue`.
    final class Box: @unchecked Sendable {
        let session = AVCaptureSession()
    }

    let box = Box()
    @Published private(set) var deviceID: String?
    /// Why the preview could not start, shown in the camera slot instead of a black box.
    @Published private(set) var failure: String?
    private let queue = DispatchQueue(label: "lutty.record.camera-preview")

    var session: AVCaptureSession { box.session }

    func start(deviceID: String) {
        guard self.deviceID != deviceID else { return }
        self.deviceID = deviceID
        failure = nil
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
                    problem = "The camera preview couldn’t start: \(error.localizedDescription)"
                }
            } else {
                problem = "The camera isn’t connected."
            }
            session.commitConfiguration()
            if problem == nil, !session.isRunning { session.startRunning() }
            if problem == nil, !session.isRunning { problem = "The camera preview couldn’t start." }
            let failure = problem
            Task { @MainActor in
                // A later start or stop has replaced this one.
                guard self.deviceID == deviceID else { return }
                self.failure = failure
            }
        }
    }

    /// Stops the preview and releases the camera; returns once it is released, including after a stop that was
    /// already under way.
    func stop() async {
        let wasRunning = deviceID != nil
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
struct RecordCameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    var fit: CompositeSlotFit = .fill

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = CALayer()
        view.layer?.addSublayer(layer)
        layer.frame = view.bounds
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer else { return }
        if layer.session !== session { layer.session = session }
        let desiredGravity: AVLayerVideoGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        if layer.videoGravity != desiredGravity {
            layer.videoGravity = desiredGravity
        }
        layer.frame = view.bounds
    }
}
