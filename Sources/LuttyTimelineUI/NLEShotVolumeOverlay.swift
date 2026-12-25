import AppKit
import Combine
import LuttyCore
import LuttyDesignSystem
import LuttyTimeline
import SwiftUI

// MARK: - Audio Lane Shot Volume State

/// Owns pointer hover, press routing, live drag, cursor, status hint, keyboard focus and typed entry state
/// for per-shot volume lines inside `NLEAudioLaneView`.
@MainActor
final class NLEAudioLaneVolumeState: ObservableObject {
    enum PressMode {
        case idle
        case scrubbing
        case undecided(span: NLEShotVolumeSpan, startPoint: CGPoint)
        case draggingVolume(span: NLEShotVolumeSpan, originalDB: Double, session: NLEShotVolumeDragSession)
        case doubleClickReset
        case cancelled
    }

    @Published var hoveredSpanID: UUID?
    @Published var hoveredInGrabZone = false
    /// Non-nil while a grab-zone press or volume drag is active (shows the readout immediately on press).
    @Published var activeSpanID: UUID?
    /// True only once vertical travel has committed to a volume drag (shows the 0 dB guide).
    @Published var isDraggingVolume = false
    @Published var liveGainDB: Double?
    @Published var isCaughtAtZero = false
    @Published var pointerX: CGFloat?
    @Published var focusedSpanID: UUID?
    @Published var typingSpanID: UUID?

    var mode: PressMode = .idle
    /// Counts gesture starts and ends, so a late interruption can tell that the gesture ended by itself.
    var gestureStep = 0
    var dragToken: Int?
    var pressTracker = ValuePressTracker()
    var lastPressShotID: UUID?
    /// The latest value written during a burst of keys, for a key that arrives before the view has redrawn.
    var lastCommittedDB: [UUID: Double] = [:]

    private var controllers: [UUID: LuttyVerticalValueController] = [:]
    private var cursorPushed = false
    let hintID = "nle.audio.shotVolume." + UUID().uuidString

    func controller(for shotID: UUID) -> LuttyVerticalValueController {
        if let existing = controllers[shotID] {
            return existing
        }
        let created = LuttyVerticalValueController()
        created.onEnteringChanged = { [weak self] entering in
            guard let self else { return }
            if entering {
                if self.typingSpanID != shotID { self.typingSpanID = shotID }
            } else if self.typingSpanID == shotID {
                self.typingSpanID = nil
            }
        }
        controllers[shotID] = created
        return created
    }

    func existingController(for shotID: UUID) -> LuttyVerticalValueController? {
        controllers[shotID]
    }

    func pruneControllers(keeping validIDs: Set<UUID>) {
        for id in Array(controllers.keys) where !validIDs.contains(id) {
            controllers[id]?.close()
            controllers.removeValue(forKey: id)
            lastCommittedDB.removeValue(forKey: id)
            if focusedSpanID == id { focusedSpanID = nil }
            if typingSpanID == id { typingSpanID = nil }
        }
    }

    /// Ends a burst of keys or an open number field, so a drag is an undo step of its own.
    func closeKeyboardEdits() {
        for controller in controllers.values { controller.close() }
    }

    func clearHover() {
        if hoveredSpanID != nil { hoveredSpanID = nil }
        if hoveredInGrabZone { hoveredInGrabZone = false }
        updateHint(for: nil)
        switch mode {
        case .undecided, .draggingVolume: break // The cursor goes when the press ends.
        case .idle, .scrubbing, .doubleClickReset, .cancelled: setCursorPushed(false)
        }
    }

    func setCursorPushed(_ pushed: Bool) {
        guard pushed != cursorPushed else { return }
        if pushed {
            NSCursor.resizeUpDown.push()
        } else {
            NSCursor.pop()
        }
        cursorPushed = pushed
    }

    func updateHint(for span: NLEShotVolumeSpan?) {
        if let span {
            let text = "Drag up or down to change \(span.shotTitle)’s volume · ⌥ drag for small steps · Double-click resets"
            LuttyHintStore.shared.hover(hintID, text)
        } else {
            LuttyHintStore.shared.hover(hintID, nil)
        }
    }

    func clearPressUI() {
        if activeSpanID != nil { activeSpanID = nil }
        if isDraggingVolume { isDraggingVolume = false }
        if liveGainDB != nil { liveGainDB = nil }
        if isCaughtAtZero { isCaughtAtZero = false }
        if pointerX != nil { pointerX = nil }
    }

    func finishVolumeDrag() {
        dragToken = nil
        mode = .idle
        clearPressUI()
        if !hoveredInGrabZone { setCursorPushed(false) }
    }

    func cancelVolumeDrag() {
        dragToken = nil
        mode = .cancelled
        clearPressUI()
        if !hoveredInGrabZone { setCursorPushed(false) }
    }

    func cleanupOnDisappear() {
        setCursorPushed(false)
        updateHint(for: nil)
        if hoveredSpanID != nil { hoveredSpanID = nil }
        if hoveredInGrabZone { hoveredInGrabZone = false }
        clearPressUI()
        mode = .idle
        dragToken = nil
        lastPressShotID = nil
        for controller in controllers.values { controller.close() }
        lastCommittedDB.removeAll()
    }
}

// MARK: - Volume Line & 0 dB Guide Canvas

/// Draws per-shot volume segments, casing, selected drag capsules, and the drag-only 0 dB guide.
/// Never intercepts pointer events.
struct NLEShotVolumeCanvas: View {
    let spans: [NLEShotVolumeSpan]
    let isMuted: Bool
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let scrollOffset: CGFloat
    let windowStartX: CGFloat
    let windowWidth: CGFloat
    let drawHeight: CGFloat
    let displayScale: Double
    let emphasise: Bool
    @ObservedObject var volumeState: NLEAudioLaneVolumeState

    var body: some View {
        let viewportEndX = min(contentWidth, scrollOffset + viewportWidth)
        let windowEndX = windowStartX + windowWidth
        let mutedFactor: Double = isMuted ? 0.5 : 1.0

        Canvas { context, size in
            let height = Double(size.height)
            let zeroY = CGFloat(NLEShotVolumeGeometry.y(forGainDB: 0, drawHeight: height))

            // One changed shot shows every shot's line, so its level can be compared with its neighbours at 0 dB.
            let showsAllLines = spans.contains { $0.isEditable && abs($0.gainDB) > 1e-6 }
            for span in spans where span.isEditable {
                let isDraggingThis = volumeState.isDraggingVolume && volumeState.activeSpanID == span.shotID
                let isPressedThis = volumeState.activeSpanID == span.shotID
                let isFocusedThis = volumeState.focusedSpanID == span.shotID
                let isTypingThis = volumeState.typingSpanID == span.shotID
                let isHoveredThis = volumeState.hoveredSpanID == span.shotID
                let dB = isPressedThis ? (volumeState.liveGainDB ?? span.gainDB) : span.gainDB

                let shouldShow = span.isSelected
                    || showsAllLines
                    || abs(dB) > 1e-6
                    || isHoveredThis
                    || isFocusedThis
                    || isPressedThis
                    || isTypingThis
                guard shouldShow else { continue }

                let rawStartX = CGFloat(NLETimelineGeometry.x(
                    forTime: span.timeRange.start,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: displayScale
                ))
                let rawEndX = CGFloat(NLETimelineGeometry.x(
                    forTime: span.timeRange.end,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: displayScale
                ))
                guard rawEndX >= windowStartX - 2, rawStartX <= windowEndX + 2 else { continue }

                let spanWidth = rawEndX - rawStartX
                let inset = CGFloat(NLEShotVolumeGeometry.segmentEndInset)
                let segStartX = spanWidth > inset * 2 ? rawStartX + inset : rawStartX
                let segEndX = spanWidth > inset * 2 ? rawEndX - inset : rawEndX
                guard segEndX > segStartX else { continue }

                let localStartX = segStartX - windowStartX
                let localEndX = segEndX - windowStartX

                // 0 dB guide appears only during a volume drag, across that shot.
                if isDraggingThis {
                    var guidePath = Path()
                    guidePath.move(to: CGPoint(x: localStartX, y: zeroY))
                    guidePath.addLine(to: CGPoint(x: localEndX, y: zeroY))
                    if volumeState.isCaughtAtZero {
                        context.stroke(
                            guidePath,
                            with: .color(LuttyTheme.primary),
                            style: StrokeStyle(lineWidth: 1)
                        )
                    } else {
                        context.stroke(
                            guidePath,
                            with: .color(LuttyTheme.secondary),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                        )
                    }
                }

                let lineY = CGFloat(NLEShotVolumeGeometry.y(forGainDB: dB, drawHeight: height))
                let isSelectedLook = span.isSelected || isFocusedThis || isTypingThis
                let inInteractiveGrab = isHoveredThis
                    && volumeState.hoveredInGrabZone
                    && spanWidth >= CGFloat(NLEShotVolumeGeometry.minimumInteractiveSpanWidth)

                let baseWidth: CGFloat
                let baseOpacity: Double
                if emphasise {
                    baseWidth = 2.5
                    baseOpacity = 1.0
                } else if isDraggingThis {
                    baseWidth = 2.5
                    baseOpacity = 1.0
                } else if isSelectedLook {
                    baseWidth = 2.0
                    baseOpacity = 1.0
                } else if inInteractiveGrab {
                    baseWidth = 2.0
                    baseOpacity = 1.0
                } else if abs(dB) > 1e-6 {
                    baseWidth = 1.5
                    baseOpacity = 0.85
                } else {
                    baseWidth = 1.5
                    baseOpacity = 0.6
                }

                var linePath = Path()
                linePath.move(to: CGPoint(x: localStartX, y: lineY))
                linePath.addLine(to: CGPoint(x: localEndX, y: lineY))

                let casingColor = emphasise ? LuttyTheme.canvas : LuttyTheme.canvas.opacity(0.7)
                context.stroke(
                    linePath,
                    with: .color(casingColor),
                    style: StrokeStyle(lineWidth: baseWidth + 2.0, lineCap: .butt)
                )
                context.stroke(
                    linePath,
                    with: .color(LuttyTheme.marker.opacity(baseOpacity * mutedFactor)),
                    style: StrokeStyle(lineWidth: baseWidth, lineCap: .butt)
                )

                // Selected / focused / dragging capsule centred on the visible portion (hidden under 40 pt).
                if (isSelectedLook || isDraggingThis) && spanWidth >= 40 {
                    let visStart = max(segStartX, scrollOffset)
                    let visEnd = min(segEndX, viewportEndX)
                    let rawCenter = visEnd > visStart
                        ? (visStart + visEnd) * 0.5
                        : (segStartX + segEndX) * 0.5
                    let capsuleWidth: CGFloat = 16
                    let capsuleHeight: CGFloat = 4
                    let clampedCenter = min(
                        max(segStartX + capsuleWidth * 0.5, rawCenter),
                        max(segStartX + capsuleWidth * 0.5, segEndX - capsuleWidth * 0.5)
                    )
                    let capsuleRect = CGRect(
                        x: clampedCenter - capsuleWidth * 0.5 - windowStartX,
                        y: lineY - capsuleHeight * 0.5,
                        width: capsuleWidth,
                        height: capsuleHeight
                    )
                    let capsulePath = Capsule().path(in: capsuleRect)
                    if emphasise {
                        let casingRect = capsuleRect.insetBy(dx: -1, dy: -1)
                        context.fill(
                            Capsule().path(in: casingRect),
                            with: .color(LuttyTheme.canvas)
                        )
                    }
                    context.fill(capsulePath, with: .color(LuttyTheme.primary.opacity(mutedFactor)))
                }
            }
        }
        .frame(width: windowWidth, height: drawHeight)
        .offset(x: windowStartX)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Keyboard Focus & VoiceOver Handles

/// Exposes one VoiceOver element per clip shot (adjustable for audible shots, static "Silent" for Silent shots)
/// and puts Tab focus on the selected shot (or the only shot). Never intercepts pointer clicks.
struct NLEShotVolumeAccessibleHandlesOverlay: View {
    let spans: [NLEShotVolumeSpan]
    let compact: Bool
    let pixelsPerSecond: Double
    let drawHeight: CGFloat
    let verticalInset: CGFloat
    let displayScale: Double
    @ObservedObject var volumeState: NLEAudioLaneVolumeState
    let interaction: NLETimelineActionHandler
    let onReturnFocusToTimeline: (() -> Void)?

    private var focusableShotID: UUID? {
        guard !compact else { return nil }
        if let selected = spans.first(where: { $0.isSelected && $0.isEditable }) {
            return selected.shotID
        }
        if spans.count == 1, let only = spans.first, only.isEditable {
            return only.shotID
        }
        return nil
    }

    var body: some View {
        let focusID = focusableShotID
        ZStack(alignment: .topLeading) {
            ForEach(spans) { span in
                let rawStartX = CGFloat(NLETimelineGeometry.x(
                    forTime: span.timeRange.start,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: displayScale
                ))
                let rawEndX = CGFloat(NLETimelineGeometry.x(
                    forTime: span.timeRange.end,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: displayScale
                ))
                let spanW = max(1, rawEndX - rawStartX)

                if span.isEditable {
                    let displayedDB = volumeState.activeSpanID == span.shotID
                        ? (volumeState.liveGainDB ?? span.gainDB)
                        : span.gainDB
                    let zone = NLEShotVolumeGeometry.grabZoneYRange(
                        forGainDB: displayedDB,
                        drawHeight: Double(drawHeight)
                    )
                    let zoneHeight = max(1, CGFloat(zone.upperBound - zone.lowerBound))
                    let controller = volumeState.controller(for: span.shotID)

                    Color.clear
                        .frame(width: spanW, height: zoneHeight)
                        .allowsHitTesting(false)
                        .luttyVerticalValueHandle(
                            controller: controller,
                            name: span.spokenName,
                            value: Binding(
                                get: { [weak volumeState] in volumeState?.lastCommittedDB[span.shotID] ?? displayedDB },
                                set: { [weak volumeState] next in
                                    let rounded = NLEShotVolumeGeometry.roundedGainDB(next)
                                    volumeState?.lastCommittedDB[span.shotID] = rounded
                                    interaction.setShotVolume(shotID: span.shotID, gainDB: rounded, phase: .changed)
                                }
                            ),
                            range: NLEShotVolumeGeometry.range,
                            step: 0.5,
                            optionKeyStep: 0.1,
                            unit: .decibels,
                            readout: SingleClipShotNaming.formatVolume(displayedDB),
                            spokenValue: SingleClipShotNaming.spokenVolume(displayedDB),
                            accessibilityHint: "Adjusts by half a decibel.",
                            resetTo: 0,
                            focusable: span.shotID == focusID,
                            canEnterValue: !compact,
                            focusCornerRadius: LuttyTheme.badgeCornerRadius,
                            onEditingChanged: { [weak volumeState] editing in
                                if editing {
                                    volumeState?.lastCommittedDB[span.shotID] = displayedDB
                                    interaction.setShotVolume(shotID: span.shotID, gainDB: displayedDB, phase: .began)
                                } else {
                                    let finalDB = volumeState?.lastCommittedDB.removeValue(forKey: span.shotID) ?? displayedDB
                                    interaction.setShotVolume(shotID: span.shotID, gainDB: finalDB, phase: .ended)
                                }
                            },
                            onFocusChanged: { focused in
                                if focused {
                                    if volumeState.focusedSpanID != span.shotID {
                                        volumeState.focusedSpanID = span.shotID
                                    }
                                } else if volumeState.focusedSpanID == span.shotID {
                                    volumeState.focusedSpanID = nil
                                }
                            },
                            onEscape: onReturnFocusToTimeline.map { returnFocus in
                                {
                                    returnFocus()
                                    return true
                                }
                            }
                        )
                        .onChange(of: span.gainDB) {
                            // Undo, Reset and the inspector change it too.
                            volumeState.lastCommittedDB[span.shotID] = nil
                        }
                        .offset(x: rawStartX, y: verticalInset + CGFloat(zone.lowerBound))
                } else {
                    Color.clear
                        .frame(width: spanW, height: drawHeight)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(span.spokenName)
                        .accessibilityValue("Silent")
                        .offset(x: rawStartX, y: verticalInset)
                }
            }
        }
    }
}

// MARK: - Floating Readout & Typed Entry Overlay

/// Floating readout capsule (`Shot 2 · +4.0 dB`) or inline `LuttyValueField` drawn outside the clipped track surface.
/// Bottom edge sits 8 pt above the shot's volume line and may extend over the video lane.
struct NLEShotVolumeReadoutOverlay: View {
    let spans: [NLEShotVolumeSpan]
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let scrollOffset: CGFloat
    let drawHeight: CGFloat
    let verticalInset: CGFloat
    let displayScale: Double
    @ObservedObject var volumeState: NLEAudioLaneVolumeState

    var body: some View {
        let targetID = volumeState.typingSpanID ?? volumeState.activeSpanID ?? volumeState.focusedSpanID
        if let targetID, let span = spans.first(where: { $0.shotID == targetID && $0.isEditable }) {
            let isTyping = volumeState.typingSpanID == span.shotID
            let dB = volumeState.activeSpanID == span.shotID
                ? (volumeState.liveGainDB ?? span.gainDB)
                : span.gainDB
            let lineYInLane = verticalInset + CGFloat(
                NLEShotVolumeGeometry.y(forGainDB: dB, drawHeight: Double(drawHeight))
            )
            let visibleStart = scrollOffset + 2
            let visibleEnd = min(contentWidth, scrollOffset + viewportWidth) - 2
            let rawStartX = CGFloat(NLETimelineGeometry.x(
                forTime: span.timeRange.start,
                pixelsPerSecond: pixelsPerSecond,
                displayScale: displayScale
            ))
            let rawEndX = CGFloat(NLETimelineGeometry.x(
                forTime: span.timeRange.end,
                pixelsPerSecond: pixelsPerSecond,
                displayScale: displayScale
            ))
            let visStart = max(rawStartX, scrollOffset)
            let visEnd = min(rawEndX, min(contentWidth, scrollOffset + viewportWidth))
            let shotCenter = visEnd > visStart ? (visStart + visEnd) * 0.5 : (rawStartX + rawEndX) * 0.5
            let centerX = volumeState.activeSpanID == span.shotID ? volumeState.pointerX ?? shotCenter : shotCenter

            NLEBottomAlignedTooltipPlacement(
                center: centerX,
                bottomY: lineYInLane - 8,
                visibleStart: visibleStart,
                visibleEnd: max(visibleStart, visibleEnd)
            ) {
                if isTyping, let controller = volumeState.existingController(for: span.shotID) {
                    NLEShotVolumeTypingCapsule(span: span, controller: controller)
                } else {
                    Text("\(span.shotTitle) · \(SingleClipShotNaming.formatVolume(dB))")
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
                        .overlay { Capsule().strokeBorder(LuttyTheme.marker.opacity(0.85), lineWidth: 1) }
                }
            }
            .frame(width: contentWidth, height: drawHeight + verticalInset * 2, alignment: .topLeading)
            .allowsHitTesting(isTyping)
            .accessibilityHidden(!isTyping)
        }
    }
}

private struct NLEShotVolumeTypingCapsule: View {
    let span: NLEShotVolumeSpan
    @ObservedObject var controller: LuttyVerticalValueController

    var body: some View {
        VStack(alignment: .center, spacing: 4) {
            if let message = controller.entryMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
                    .overlay { Capsule().strokeBorder(LuttyTheme.warning.opacity(0.85), lineWidth: 1) }
            }
            HStack(spacing: 4) {
                Text("\(span.shotTitle) ·")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                LuttyVerticalValueField(controller: controller, name: span.spokenName, fontSize: 11)
                    .frame(width: 58)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
            .overlay { Capsule().strokeBorder(LuttyTheme.marker.opacity(0.85), lineWidth: 1) }
        }
        .fixedSize()
    }
}

/// Centres a floating readout on `center` inside `[visibleStart, visibleEnd]` with its bottom edge at `bottomY`.
private struct NLEBottomAlignedTooltipPlacement: Layout {
    let center: CGFloat
    let bottomY: CGFloat
    let visibleStart: CGFloat
    let visibleEnd: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let size = content.sizeThatFits(.unspecified)
        let x = NLETimelineGeometry.tooltipOrigin(
            center: Double(center),
            width: Double(size.width),
            visibleStart: Double(visibleStart),
            visibleEnd: Double(visibleEnd)
        )
        content.place(
            at: CGPoint(x: bounds.minX + CGFloat(x), y: bounds.minY + bottomY - size.height),
            proposal: .unspecified
        )
    }
}
