import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Automation UI capture: deciding when the window is ready and writing the receipt.
@MainActor
extension Workspace {
    var isCaptureSession: Bool { captureReceipt != nil }

    var awaitingCapture: Bool {
        guard captureReceipt != nil, !captureComplete else { return false }
        if page == .export && exportPreviewPlan == nil { return false }
        if page == .settings || page == .generation { return true }
        if page == .unify {
            // A populated tab waits for the first picker posters and, once the tab exists, a settled preview
            // and storyboard (or the errors that replace them).
            let postersReady = media.isEmpty || posters.images.count >= min(3, media.count)
            return postersReady && (UnifyWorkspace.loaded?.isSettledForCapture ?? true)
        }
        if page == .batch {
            return media.isEmpty || posters.images.count >= min(3, media.count)
        }
        if let target = captureTargetTime {
            return lastFrameTime.map { abs($0 - target) < 0.12 } ?? false
        }
        return true
    }

    func recordCaptureWindow(_ window: NSWindow?, image: CGImage?) {
        guard let captureReceipt, awaitingCapture, let window, window.windowNumber > 0 else { return }
        if page == .audio, isVideo, audioChannelCount == 0, audioLaneStatus == "Reading audio…" { return }
        if let captureContent {
            guard image != nil || [.unify, .batch, .settings, .generation, .automation, .workflows, .help].contains(page) else { return }
            captureComplete = true
            if let image {
                // Replace the Metal surface before AppKit captures the hosting view.
                captureImage = NSImage(cgImage: image, size: .zero)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self, weak window] in
                guard let self, let window, let content = window.contentView else { return }
                content.layoutSubtreeIfNeeded()
                let bounds = content.bounds
                guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                content.cacheDisplay(in: bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
                do {
                    try Self.writeCaptureOutput(data, to: captureContent)
                    try Self.writeCaptureOutput(Data(String(window.windowNumber).utf8), to: captureReceipt)
                } catch {
                    self.status = error.localizedDescription
                }
            }
        } else {
            do {
                try Self.writeCaptureOutput(Data(String(window.windowNumber).utf8), to: captureReceipt)
                captureComplete = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private static func writeCaptureOutput(_ data: Data, to destination: URL) throws {
        let staging = destination.deletingLastPathComponent()
            .appending(path: ".lutty-capture-\(UUID().uuidString)")
        try data.write(to: staging, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: staging) }
        let code: Int32 = try staging.withUnsafeFileSystemRepresentation { stagedPath in
            try destination.withUnsafeFileSystemRepresentation { outputPath in
                guard let stagedPath, let outputPath else {
                    throw LuttyError.message("Invalid capture output path.")
                }
                return renamex_np(stagedPath, outputPath, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
        if code != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }
}
