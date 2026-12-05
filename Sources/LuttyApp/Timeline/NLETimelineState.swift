import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI

/// Observable UI state for an `NLETimelineView` instance (zoom, snapping, hover, snap guide, transition selection).
@MainActor
final class NLETimelineViewState: ObservableObject {
    /// Horizontal scale in points per second; `nil` means Fit to View.
    @Published var pixelsPerSecond: Double? = nil
    /// Whether magnetic snapping to cuts, moments, overlays, and beats is active.
    @Published var snappingEnabled: Bool = true
    /// Edited timeline time currently under the pointer on the ruler, if any.
    @Published var hoveredTime: Double? = nil
    /// Active snap guide rendered across mounted lanes while dragging/scrubbing.
    @Published var activeSnapGuide: NLESnapResult? = nil
    /// Currently selected transition join ID (for interactive transition editing).
    @Published var selectedTransitionID: String? = nil
    /// Most recently measured horizontal viewport width of the scrollable track area.
    @Published var lastViewportWidth: CGFloat = 0

    var isFitted: Bool { pixelsPerSecond == nil }

    func effectivePixelsPerSecond(duration: Double, viewportWidth: CGFloat) -> Double {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        if let pixelsPerSecond {
            return NLETimelineGeometry.clampPixelsPerSecond(
                pixelsPerSecond,
                duration: duration,
                viewportWidth: resolvedWidth
            )
        }
        return NLETimelineGeometry.fitPixelsPerSecond(
            duration: duration,
            viewportWidth: resolvedWidth
        )
    }

    func contentWidth(duration: Double, viewportWidth: CGFloat) -> CGFloat {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let pps = effectivePixelsPerSecond(duration: duration, viewportWidth: CGFloat(resolvedWidth))
        return CGFloat(NLETimelineGeometry.contentWidth(
            duration: duration,
            pixelsPerSecond: pps,
            viewportWidth: resolvedWidth
        ))
    }

    func zoomIn(duration: Double, viewportWidth: CGFloat) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0 else { return }
        let current = effectivePixelsPerSecond(duration: duration, viewportWidth: CGFloat(resolvedWidth))
        let next = NLETimelineGeometry.zoomIn(current, duration: duration, viewportWidth: resolvedWidth)
        pixelsPerSecond = next
    }

    func zoomOut(duration: Double, viewportWidth: CGFloat) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0 else {
            pixelsPerSecond = nil
            return
        }
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let current = effectivePixelsPerSecond(duration: duration, viewportWidth: CGFloat(resolvedWidth))
        let next = NLETimelineGeometry.zoomOut(current, duration: duration, viewportWidth: resolvedWidth)
        if next <= fit + 0.05 {
            pixelsPerSecond = nil
        } else {
            pixelsPerSecond = next
        }
    }

    func setZoom(scaleFactor: Double, basePPS: Double, duration: Double, viewportWidth: CGFloat) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0,
              scaleFactor.isFinite, scaleFactor > 0,
              basePPS.isFinite, basePPS > 0 else { return }
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let clamped = NLETimelineGeometry.clampPixelsPerSecond(
            basePPS * scaleFactor,
            duration: duration,
            viewportWidth: resolvedWidth
        )
        if clamped <= fit + 0.05 {
            pixelsPerSecond = nil
        } else {
            pixelsPerSecond = clamped
        }
    }

    func fitToView() {
        pixelsPerSecond = nil
    }

    func toggleSnapping() {
        snappingEnabled.toggle()
        if !snappingEnabled {
            activeSnapGuide = nil
        }
    }

    func zoomLabel(duration: Double, viewportWidth: CGFloat) -> String {
        if isFitted { return "Fit" }
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let current = effectivePixelsPerSecond(duration: duration, viewportWidth: CGFloat(resolvedWidth))
        guard fit > 0 else { return "Fit" }
        let ratio = current / fit
        if ratio <= 1.02 { return "Fit" }
        let posix = Locale(identifier: "en_US_POSIX")
        if ratio >= 10 {
            return String(format: "%.0f×", locale: posix, ratio.rounded())
        }
        return String(format: "%.1f×", locale: posix, ratio)
    }

    private func resolvedViewportWidth(_ viewportWidth: CGFloat) -> Double {
        let candidate = viewportWidth > 0 ? viewportWidth : lastViewportWidth
        return max(1, Double(candidate > 0 ? candidate : 400))
    }
}
