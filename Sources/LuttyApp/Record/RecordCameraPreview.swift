import AppKit
import AVFoundation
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
    private let queue = DispatchQueue(label: "lutty.record.camera-preview")

    var session: AVCaptureSession { box.session }

    func start(deviceID: String) {
        guard self.deviceID != deviceID else { return }
        self.deviceID = deviceID
        let box = box
        queue.async {
            let session = box.session
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
            if let device = AVCaptureDevice(uniqueID: deviceID),
               let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }

    /// Stops the preview and releases the camera; returns once it is released.
    func stop() async {
        guard deviceID != nil else { return }
        deviceID = nil
        let box = box
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                let session = box.session
                if session.isRunning { session.stopRunning() }
                session.beginConfiguration()
                for input in session.inputs { session.removeInput(input) }
                session.commitConfiguration()
                continuation.resume()
            }
        }
    }
}

/// Shows a camera preview session, filling its frame.
struct RecordCameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = CALayer()
        view.layer?.addSublayer(layer)
        layer.frame = view.bounds
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer else { return }
        if layer.session !== session { layer.session = session }
        layer.frame = view.bounds
    }
}
