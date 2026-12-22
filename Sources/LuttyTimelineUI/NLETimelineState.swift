import CoreGraphics
import Foundation
import LuttyCore
import Observation
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

/// Observable UI state for an `NLETimelineView` instance (zoom, scroll, snapping, hover, snap guide, transition selection).
///
/// Each property is tracked on its own, so hovering or scrolling redraws only the views that read `hoveredTime` or
/// `scrollOffset`. Read those two in leaf views. `ObservableObject` never publishes here. It lets views that still
/// declare `@ObservedObject` hold the state.
@MainActor
@Observable
package final class NLETimelineViewState: ObservableObject {
    /// Horizontal scale in points per second; `nil` means Fit to View.
    package var pixelsPerSecond: Double? = nil
    /// Whether magnetic snapping to cuts, moments, overlays, and beats is active.
    package var snappingEnabled: Bool = true
    /// Edited timeline time currently under the pointer on the ruler, if any.
    package var hoveredTime: Double? = nil
    /// Active snap guide rendered across mounted lanes while dragging/scrubbing.
    package var activeSnapGuide: NLESnapResult? = nil
    /// Currently selected transition join ID (for interactive transition editing).
    package var selectedTransitionID: String? = nil
    /// The cut the Transitions controls act on while none is selected, marked so it's clear which one that is.
    package var highlightedTransitionID: String? = nil
    /// Edited time under the pointer on the video lane, for menus that act where you click. Not tracked: nothing
    /// redraws when it changes.
    @ObservationIgnored package var pointerTime: Double? = nil
    /// Item ID temporarily highlighted while hovering a targeted action button (`UX-082`).
    package var highlightedItemID: String? = nil
    /// The drag in progress. Only the small views that draw it observe it, so the lanes stay still while it moves.
    package let drag = NLELiveDrag()
    /// The cutting tool, shown while its key is held.
    package let cutTool = NLECutTool()
    /// Active shot-detection sensitivity for re-thresholding pending suggestions (`UX-283`).
    package var shotSensitivity: NLEShotSensitivity = .balanced
    /// Per-size-class user override for timeline lane height (`UX-243`: `nil` = automatic).
    package var smallWindowHeightOverride: NLELane.HeightClass?
    package var largeWindowHeightOverride: NLELane.HeightClass?
    /// Most recently measured horizontal viewport width of the scrollable track area.
    package var lastViewportWidth: CGFloat = 0
    /// Current horizontal scroll offset reported by `NLEHorizontalScrollBridge`.
    package var scrollOffset: CGFloat = 0
    /// Programmatic scroll offset waiting to be applied by `NLEHorizontalScrollBridge`.
    package var pendingScrollOffset: CGFloat? = nil
    /// True while the user is actively scrolling the horizontal track area.
    package var isUserScrolling: Bool = false

    private static let smallHeightDefaultsKey = "lutty.timeline.heightClass.small"
    private static let largeHeightDefaultsKey = "lutty.timeline.heightClass.large"
    package static let compactWindowHeightThreshold: CGFloat = 800

    package init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.smallHeightDefaultsKey) {
            smallWindowHeightOverride = NLELane.HeightClass(rawValue: raw)
        }
        if let raw = defaults.string(forKey: Self.largeHeightDefaultsKey) {
            largeWindowHeightOverride = NLELane.HeightClass(rawValue: raw)
        }
    }

    package var isFitted: Bool { pixelsPerSecond == nil }
    package var canZoomOut: Bool { !isFitted }

    /// Always resolves to `.standard` timeline height (Compact Timeline mode has been retired).
    package func effectiveHeightClass(windowHeight: CGFloat) -> NLELane.HeightClass {
        .standard
    }

    /// Retained for source compatibility; Compact Timeline mode has been retired.
    package func toggleHeightClass(windowHeight: CGFloat) {
        smallWindowHeightOverride = nil
        largeWindowHeightOverride = nil
    }

    /// Clears any legacy persisted height overrides.
    package func resetHeightClassOverrides() {
        smallWindowHeightOverride = nil
        largeWindowHeightOverride = nil
        UserDefaults.standard.removeObject(forKey: Self.smallHeightDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.largeHeightDefaultsKey)
    }

    package func effectivePixelsPerSecond(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) -> Double {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        if let pixelsPerSecond {
            return NLETimelineGeometry.clampPixelsPerSecond(
                pixelsPerSecond,
                duration: duration,
                viewportWidth: resolvedWidth,
                frameRate: frameRate
            )
        }
        return NLETimelineGeometry.fitPixelsPerSecond(
            duration: duration,
            viewportWidth: resolvedWidth
        )
    }

    package func contentWidth(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) -> CGFloat {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let pps = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        return CGFloat(NLETimelineGeometry.contentWidth(
            duration: duration,
            pixelsPerSecond: pps,
            viewportWidth: resolvedWidth
        ))
    }

    package func canZoomIn(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) -> Bool {
        guard duration.isFinite, duration > 0 else { return false }
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let current = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        let maximum = NLETimelineGeometry.maxPixelsPerSecond(
            duration: duration,
            viewportWidth: resolvedWidth,
            frameRate: frameRate
        )
        return current < maximum - 0.05
    }

    package func visibleTimeRange(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0,
        overscanPoints: CGFloat = 256
    ) -> NLETimeRange {
        guard duration.isFinite, duration > 0 else { return .zero }
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let pps = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        guard pps > 0 else { return NLETimeRange(start: 0, end: duration) }
        let overscan = Double(max(0, overscanPoints))
        let startX = max(0, Double(scrollOffset) - overscan)
        let endX = max(startX, Double(scrollOffset) + resolvedWidth + overscan)
        let startTime = NLETimelineGeometry.time(forX: startX, pixelsPerSecond: pps, duration: duration)
        let endTime = NLETimelineGeometry.time(forX: endX, pixelsPerSecond: pps, duration: duration)
        return NLETimeRange(start: startTime, end: endTime)
    }

    /// Computes a safe bounded horizontal canvas window well below Metal's 16,384 px @ 2× texture limit.
    package func visibleXWindow(
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        overscanPoints: CGFloat = 256,
        maxWindowWidth: CGFloat = 3584
    ) -> (startX: CGFloat, width: CGFloat) {
        let safeContent = max(0, contentWidth)
        guard safeContent > 0 else { return (0, 0) }
        if safeContent <= maxWindowWidth {
            return (0, safeContent)
        }
        let resolvedW = CGFloat(resolvedViewportWidth(viewportWidth))
        let desiredStart = max(0, scrollOffset - overscanPoints)
        let desiredEnd = min(safeContent, scrollOffset + resolvedW + overscanPoints)
        var startX = desiredStart
        var width = max(1, desiredEnd - startX)
        if width > maxWindowWidth {
            let center = scrollOffset + resolvedW * 0.5
            startX = min(max(0, center - maxWindowWidth * 0.5), max(0, safeContent - maxWindowWidth))
            width = maxWindowWidth
        }
        return (startX, min(width, max(0, safeContent - startX)))
    }

    package func zoomIn(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0,
        anchorTime: Double? = nil
    ) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0 else { return }
        let current = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        let next = NLETimelineGeometry.zoomIn(
            current,
            duration: duration,
            viewportWidth: resolvedWidth,
            frameRate: frameRate
        )
        applyZoom(
            newPPS: next,
            previousPPS: current,
            duration: duration,
            resolvedWidth: resolvedWidth,
            anchorTime: anchorTime
        )
    }

    package func zoomOut(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0,
        anchorTime: Double? = nil
    ) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0 else {
            fitToView()
            return
        }
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let current = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        let next = NLETimelineGeometry.zoomOut(
            current,
            duration: duration,
            viewportWidth: resolvedWidth,
            frameRate: frameRate
        )
        if next <= fit + 0.05 {
            fitToView()
        } else {
            applyZoom(
                newPPS: next,
                previousPPS: current,
                duration: duration,
                resolvedWidth: resolvedWidth,
                anchorTime: anchorTime
            )
        }
    }

    package func setZoom(
        scaleFactor: Double,
        basePPS: Double,
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0,
        anchorTime: Double? = nil
    ) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0,
              scaleFactor.isFinite, scaleFactor > 0,
              basePPS.isFinite, basePPS > 0 else { return }
        let previous = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let clamped = NLETimelineGeometry.clampPixelsPerSecond(
            basePPS * scaleFactor,
            duration: duration,
            viewportWidth: resolvedWidth,
            frameRate: frameRate
        )
        if clamped <= fit + 0.05 {
            fitToView()
        } else {
            applyZoom(
                newPPS: clamped,
                previousPPS: previous,
                duration: duration,
                resolvedWidth: resolvedWidth,
                anchorTime: anchorTime
            )
        }
    }

    package func fitToView() {
        pixelsPerSecond = nil
        pendingScrollOffset = 0
    }

    /// Zooms the timeline to comfortably frame `range` (for double-clicking a shot, `UX-081`).
    package func zoomToRange(
        _ range: NLETimeRange,
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) {
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        guard duration.isFinite, duration > 0, range.duration > 0.05 else { return }
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let targetPPS = (resolvedWidth * 0.80) / range.duration
        let clamped = NLETimelineGeometry.clampPixelsPerSecond(
            targetPPS,
            duration: duration,
            viewportWidth: resolvedWidth,
            frameRate: frameRate
        )
        if clamped <= fit + 0.05 {
            fitToView()
            return
        }
        let midpoint = range.start + range.duration * 0.5
        let newContentWidth = NLETimelineGeometry.contentWidth(
            duration: duration,
            pixelsPerSecond: clamped,
            viewportWidth: resolvedWidth
        )
        pixelsPerSecond = clamped
        let targetScroll = NLETimelineGeometry.scrollOffsetPreservingAnchor(
            anchorTime: midpoint,
            viewportAnchorX: resolvedWidth * 0.5,
            newPixelsPerSecond: clamped,
            contentWidth: newContentWidth,
            viewportWidth: resolvedWidth
        )
        pendingScrollOffset = CGFloat(targetScroll)
    }

    package func followPlayheadIfNeeded(
        playhead: Double,
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) {
        guard !isFitted, !isUserScrolling, !drag.isActive, duration.isFinite, duration > 0, playhead.isFinite else { return }
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let pps = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        let totalWidth = NLETimelineGeometry.contentWidth(
            duration: duration,
            pixelsPerSecond: pps,
            viewportWidth: resolvedWidth
        )
        let target = NLETimelineGeometry.scrollOffsetToKeepPlayheadVisible(
            playheadTime: playhead,
            currentScrollOffset: Double(scrollOffset),
            pixelsPerSecond: pps,
            contentWidth: totalWidth,
            viewportWidth: resolvedWidth
        )
        if abs(target - Double(scrollOffset)) > 1.0 {
            pendingScrollOffset = CGFloat(target)
        }
    }

    package func toggleSnapping() {
        snappingEnabled.toggle()
        if !snappingEnabled {
            activeSnapGuide = nil
        }
    }

    /// Static zoom magnification percentage shown beside the `Fit` button when zoomed (`UX-090`).
    /// Returns `nil` when fitted so `Fit` always keeps its literal `"Fit"` label.
    package func zoomPercentageLabel(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) -> String? {
        guard !isFitted, duration.isFinite, duration > 0 else { return nil }
        let resolvedWidth = resolvedViewportWidth(viewportWidth)
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: duration, viewportWidth: resolvedWidth)
        let current = effectivePixelsPerSecond(
            duration: duration,
            viewportWidth: CGFloat(resolvedWidth),
            frameRate: frameRate
        )
        guard fit > 0 else { return nil }
        let ratio = current / fit
        guard ratio > 1.02 else { return nil }
        let percent = Int((ratio * 100.0).rounded())
        return "\(percent)%"
    }

    package func zoomLabel(
        duration: Double,
        viewportWidth: CGFloat,
        frameRate: Double = 30.0
    ) -> String {
        zoomPercentageLabel(duration: duration, viewportWidth: viewportWidth, frameRate: frameRate) ?? "Fit"
    }

    private func applyZoom(
        newPPS: Double,
        previousPPS: Double,
        duration: Double,
        resolvedWidth: Double,
        anchorTime: Double?
    ) {
        let currentScroll = Double(scrollOffset)
        let resolvedAnchor: Double
        let viewportAnchorX: Double
        if let anchor = anchorTime, anchor.isFinite {
            let clampedAnchor = min(duration, max(0, anchor))
            resolvedAnchor = clampedAnchor
            let anchorX = clampedAnchor * previousPPS
            if anchorX >= currentScroll && anchorX <= currentScroll + resolvedWidth {
                viewportAnchorX = anchorX - currentScroll
            } else {
                viewportAnchorX = resolvedWidth * 0.5
            }
        } else {
            resolvedAnchor = NLETimelineGeometry.time(
                forX: currentScroll + resolvedWidth * 0.5,
                pixelsPerSecond: previousPPS,
                duration: duration
            )
            viewportAnchorX = resolvedWidth * 0.5
        }
        let newContentWidth = NLETimelineGeometry.contentWidth(
            duration: duration,
            pixelsPerSecond: newPPS,
            viewportWidth: resolvedWidth
        )
        pixelsPerSecond = newPPS
        let targetScroll = NLETimelineGeometry.scrollOffsetPreservingAnchor(
            anchorTime: resolvedAnchor,
            viewportAnchorX: viewportAnchorX,
            newPixelsPerSecond: newPPS,
            contentWidth: newContentWidth,
            viewportWidth: resolvedWidth
        )
        pendingScrollOffset = CGFloat(targetScroll)
    }

    private func resolvedViewportWidth(_ viewportWidth: CGFloat) -> Double {
        let candidate = viewportWidth > 0 ? viewportWidth : lastViewportWidth
        return max(1, Double(candidate > 0 ? candidate : 400))
    }
}
