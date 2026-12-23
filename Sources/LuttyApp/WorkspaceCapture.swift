import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

enum CaptureState {
    case pending, inFlight, succeeded, failed

    var isTerminal: Bool { self == .succeeded || self == .failed }
}

/// Automation UI capture: deciding when the window is ready and writing the receipt.
@MainActor
extension Workspace {
    var isCaptureSession: Bool { captureReceipt != nil }

    var awaitingCapture: Bool {
        guard isCaptureSession, captureState == .pending else { return false }
        // Visible style tiles show their previews in the capture, or the capture fails (`styleTileRendered`).
        if StyleThumbnailReadiness.shared.isRendering { return false }
        if page == .export && exportPreviewPlan == nil { return false }
        // The camera's own picture is only a stand-in.
        if provisionalStill != nil { return false }
        // Settings, Help, Batch, AI Generation and Workflows show the shared canvas beside their inspector. Without
        // a live Viewer (nothing selected, or AI Generation previewing a job), they are ready at once (Batch still
        // waits for the media selector's first posters); with media shown in Viewer, they wait for `captureTargetTime`
        // like the editing tabs.
        if [.settings, .help, .batch, .generation, .automation].contains(page),
           selection == nil || showingGenerationJobPreview {
            return page != .batch || media.isEmpty || posters.images.count >= min(3, pictures.count)
        }
        if page == .unify {
            // A populated tab waits for the first picker posters and, once the tab exists, a settled preview
            // and storyboard (or the errors that replace them).
            let postersReady = media.isEmpty || posters.images.count >= min(3, pictures.count)
            return postersReady && (UnifyWorkspace.loaded?.isSettledForCapture ?? true)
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
            // A canvas showing media needs its rendered frame: AppKit's view capture reads the Metal layer as black.
            // Tabs that can show an empty stage (Batch, Settings, Help, AI Generation, Workflows) only need a Viewer
            // frame when `Viewer` is showing media; their probes report the rest.
            let showingViewer = selection != nil && !showingGenerationJobPreview
            let optionalViewerPages: [Page] = [.batch, .settings, .help, .generation, .automation]
            let needsFrame = if optionalViewerPages.contains(page) {
                showingViewer
            } else {
                ![.unify, .record].contains(page)
            }
            guard image != nil || !needsFrame else {
                // A probe noticed the window is ready; render again so the Viewer delivers the frame.
                if optionalViewerPages.contains(page) { requestViewerRedraw() }
                return
            }
            captureState = .inFlight
            if let image {
                // Replace the Metal surface before AppKit captures the hosting view.
                captureImage = NSImage(cgImage: image, size: .zero)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self, weak window] in
                guard let self, self.captureState == .inFlight else { return }
                guard let window, window.windowNumber > 0, let content = window.contentView else {
                    self.failCapture("The capture window lost its content view.")
                    return
                }
                content.layoutSubtreeIfNeeded()
                let bounds = content.bounds
                guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else {
                    self.failCapture("Could not create a bitmap for the capture view.")
                    return
                }
                content.cacheDisplay(in: bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else {
                    self.failCapture("Could not encode the captured view as PNG.")
                    return
                }
                do {
                    try Self.writeCaptureOutput(data, to: captureContent)
                } catch {
                    self.failCapture("Could not write the capture PNG. \(error.localizedDescription)")
                    return
                }
                self.finishCapture(windowNumber: window.windowNumber, receipt: captureReceipt)
            }
        } else {
            finishCapture(windowNumber: window.windowNumber, receipt: captureReceipt)
        }
    }

    private func finishCapture(windowNumber: Int, receipt: URL) {
        do {
            try Self.writeCaptureOutput(Data(String(windowNumber).utf8), to: receipt)
            captureState = .succeeded
        } catch {
            failCapture("Could not write the capture receipt. \(error.localizedDescription)")
        }
    }

    /// Ends a capture session that cannot produce a faithful picture. The receipt carries the reason instead of a
    /// window number, and the app quits, so `lutty screenshot` stops early instead of saving a misleading PNG.
    func failCapture(_ reason: String) {
        guard let captureReceipt, !captureState.isTerminal else { return }
        captureState = .failed
        status = reason
        do {
            try Self.writeCaptureOutput(Data("error: \(reason)".utf8), to: captureReceipt)
        } catch {
            status = "\(reason) Could not save the error receipt. \(error.localizedDescription)"
        }
        NSApp.terminate(nil)
    }

    /// A style tile in view started rendering its preview. Capture waits until every one has finished.
    func styleTileRendering(_ tile: UUID) {
        guard isCaptureSession, !captureState.isTerminal else { return }
        let readiness = StyleThumbnailReadiness.shared
        readiness.rendering.insert(tile)
        guard readiness.deadline == nil else { return }
        readiness.deadline = Task { [weak self] in
            try? await Task.sleep(for: StyleThumbnailReadiness.limit)
            guard !Task.isCancelled, let self, !self.captureState.isTerminal else { return }
            let late = StyleThumbnailReadiness.shared.rendering.count
            if late > 0 {
                self.failCapture("\(late) style preview\(late == 1 ? "" : "s") did not render within "
                                 + "\(StyleThumbnailReadiness.limit.components.seconds) seconds.")
            }
        }
    }

    /// A style tile finished rendering. A tile without a preview fails the capture rather than showing a blank card.
    func styleTileRendered(_ tile: UUID, title: String, succeeded: Bool) {
        guard isCaptureSession, !captureState.isTerminal else { return }
        let readiness = StyleThumbnailReadiness.shared
        readiness.rendering.remove(tile)
        guard succeeded else {
            failCapture("The \(title) style preview could not be rendered.")
            return
        }
        // The Viewer's capture skipped frames while previews were missing; draw once more to deliver one.
        if !readiness.isRendering { requestViewerRedraw() }
    }

    /// A style tile left the screen; it no longer holds up the capture.
    func styleTileDisappeared(_ tile: UUID) {
        guard isCaptureSession else { return }
        let readiness = StyleThumbnailReadiness.shared
        guard readiness.rendering.remove(tile) != nil, !readiness.isRendering, !captureState.isTerminal else { return }
        requestViewerRedraw()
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

/// Style tiles on screen whose preview is still rendering during a content capture. Only capture sessions, which
/// have one workspace, record anything here.
@MainActor
final class StyleThumbnailReadiness {
    static let shared = StyleThumbnailReadiness()
    /// How long capture waits for style previews after the first tile starts rendering.
    static let limit: Duration = .seconds(8)

    var rendering: Set<UUID> = []
    var deadline: Task<Void, Never>?
    var isRendering: Bool { !rendering.isEmpty }
}
