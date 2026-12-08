import AppKit
import LuttyCore
import SwiftUI

// MARK: - Deliberate Scroll-Wheel Nudge Helper

/// Captures deliberate scroll-wheel adjustments over a hovered spatial control without hijacking vertical
/// inspector `ScrollView` inertia (`DESIGN-GUIDE.md §5.5`).
///
/// Consumes scroll events only when:
/// - Horizontal two-finger scroll dominates (`abs(dx) > abs(dy)`), OR
/// - Option (`⌥`) is held during vertical scroll, OR
/// - The input is a discrete mouse scroll wheel (`!hasPreciseScrollingDeltas`).
/// All normal vertical trackpad scrolling passes straight through to the enclosing `ScrollView`.
private struct SpatialScrollWheelOverlay: NSViewRepresentable {
    let isEnabled: Bool
    let onScrollDelta: (Double, Bool) -> Void

    func makeNSView(context: Context) -> ScrollWheelCaptureNSView {
        let view = ScrollWheelCaptureNSView()
        view.isCaptureEnabled = isEnabled
        view.onScrollDelta = onScrollDelta
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCaptureNSView, context: Context) {
        nsView.isCaptureEnabled = isEnabled
        nsView.onScrollDelta = onScrollDelta
    }
}

private final class ScrollWheelCaptureNSView: NSView {
    var isCaptureEnabled: Bool = true
    var onScrollDelta: ((Double, Bool) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let clicks, drags, context menus and hover fall through to SwiftUI; only intercept scrollWheel when hovered.
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    nonisolated(unsafe) private var monitor: Any?

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  self.isCaptureEnabled,
                  let window = self.window,
                  event.window === window,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let local = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(local) else { return event }

            let dx = Double(event.scrollingDeltaX)
            let dy = Double(event.scrollingDeltaY)
            let fine = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift)
            let horizontalIntent = abs(dx) > abs(dy) && abs(dx) > 0.25
            let discreteWheel = !event.hasPreciseScrollingDeltas && abs(dy) > 0.01
            let optionVertical = event.modifierFlags.contains(.option) && abs(dy) > 0.25

            guard horizontalIntent || discreteWheel || optionVertical else {
                return event
            }

            let rawDelta: Double
            if horizontalIntent {
                rawDelta = event.isDirectionInvertedFromDevice ? -dx : dx
            } else {
                rawDelta = dy
            }
            let normalized = event.hasPreciseScrollingDeltas ? (rawDelta / 120.0) : (rawDelta * 0.04)
            self.onScrollDelta?(normalized, fine)
            return nil
        }
    }
}

// MARK: - 2-Column Tactile Scrubber Pill (`DESIGN-GUIDE.md §5.5`, Concept C)

@MainActor
private final class ScrubberPillInteraction: ObservableObject {
    @Published var isHovered = false
    @Published var isDragging = false
    var dragStartPosition: Double?
    var scrollEndTask: Task<Void, Never>?
    var isScrollEditing = false
}

/// Borderless horizontal-drag & scroll-wheel fill pill replacing clunky vertical stacks of circular macOS sliders.
///
/// - **Bipolar ranges** (e.g. `-1...1`, `-4...4 EV`): subtle centre hairline with bidirectional fill + `2 pt` edge.
/// - **Unipolar ranges** (e.g. `0...1`): fills smoothly from the leading edge + `2 pt` edge.
/// - **Interactions:** horizontal drag (`⌥`/`⇧` = 0.25× fine), deliberate scroll-wheel, double-click resets to
///   neutral, click focuses for arrow keys, right-click context menu, full VoiceOver adjustable action.
package struct LuttyScrubberPill: View {
    package let title: String
    @Binding package var value: Double
    package let scale: StyleControlScale
    package let step: Double
    package let keyStep: Double
    package let displayValue: String
    package var accent: Color = LuttyTheme.accent
    package var isBipolar: Bool = true
    package var height: CGFloat = 34
    package var compact: Bool = false
    package var isFocused: Bool = false
    package var onFocus: () -> Void = {}
    package var onEditingChanged: (Bool) -> Void = { _ in }
    package var onReset: () -> Void

    @StateObject private var interaction = ScrubberPillInteraction()
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    private var isAdjusted: Bool {
        abs(value - scale.neutral) > 0.0005
    }

    private var normalizedPosition: Double {
        let lo = scale.range.lowerBound
        let hi = scale.range.upperBound
        guard hi > lo else { return 0.5 }
        let pos = scale.position(forValue: value)
        return min(1, max(0, (pos - lo) / (hi - lo)))
    }

    private var neutralFraction: Double {
        let lo = scale.range.lowerBound
        let hi = scale.range.upperBound
        guard hi > lo else { return 0.5 }
        let pos = scale.position(forValue: scale.neutral)
        return min(1, max(0, (pos - lo) / (hi - lo)))
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        let emphasise = differentiateWithoutColor || contrast == .increased
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled

        GeometryReader { proxy in
            let w = max(1, proxy.size.width)
            let frac = normalizedPosition
            let origin = isBipolar ? neutralFraction : 0.0
            let startX = min(origin, frac) * w
            let barW = abs(frac - origin) * w
            let positiveDirection = frac >= origin

            ZStack(alignment: .leading) {
                shape.fill(interaction.isHovered || interaction.isDragging ? LuttyTheme.elevated : LuttyTheme.surface)

                if isBipolar {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 1, height: height)
                        .offset(x: origin * w)
                        .accessibilityHidden(true)
                }

                if isAdjusted, barW > 0.5 {
                    ZStack(alignment: positiveDirection ? .trailing : .leading) {
                        Rectangle()
                            .fill(accent.opacity(LuttyTheme.isNeon ? 0.22 : 0.18))
                        Rectangle()
                            .fill(accent)
                            .frame(width: 2)
                            .shadow(color: LuttyTheme.isNeon ? accent.opacity(0.55) : .clear, radius: 4, y: 0)
                    }
                    .frame(width: barW, height: height)
                    .offset(x: startX)
                    .accessibilityHidden(true)
                }

                HStack(spacing: 4) {
                    Text(title)
                        .font(compact ? LuttyTheme.captionFont.weight(.medium) : LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(isAdjusted || interaction.isDragging ? LuttyTheme.primary : LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 3)
                    Text(displayValue)
                        .font((compact ? LuttyTheme.captionFont : LuttyTheme.captionFont).monospaced().weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isAdjusted || interaction.isDragging ? LuttyTheme.primary : LuttyTheme.muted)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, compact ? 8 : 10)
            }
            .clipShape(shape)
            .overlay {
                if isFocused && fullKeyboardAccess {
                    shape.strokeBorder(LuttyTheme.primary.opacity(0.65), lineWidth: 1.5)
                        .allowsHitTesting(false)
                } else if emphasise {
                    shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                SpatialScrollWheelOverlay(isEnabled: isEnabled) { delta, fine in
                    applyScrollDelta(delta, fine: fine)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        guard isEnabled else { return }
                        if !interaction.isDragging {
                            interaction.isDragging = true
                            interaction.dragStartPosition = scale.position(forValue: value)
                            onFocus()
                            onEditingChanged(true)
                        }
                        guard let startPos = interaction.dragStartPosition else { return }
                        let span = scale.range.upperBound - scale.range.lowerBound
                        let fine = NSEvent.modifierFlags.contains(.option) || NSEvent.modifierFlags.contains(.shift)
                        let sensitivity: Double = fine ? 0.25 : 1.0
                        let deltaPos = (Double(drag.translation.width) / Double(max(80, w))) * span * sensitivity
                        let clampedPos = min(scale.range.upperBound, max(scale.range.lowerBound, startPos + deltaPos))
                        let next = scale.snapped(scale.value(forPosition: clampedPos), step: step)
                        if next != value { value = next }
                    }
                    .onEnded { _ in
                        guard interaction.isDragging else { return }
                        interaction.isDragging = false
                        interaction.dragStartPosition = nil
                        onEditingChanged(false)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard isEnabled else { return }
                    onFocus()
                    onReset()
                }
            )
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    guard isEnabled else { return }
                    onFocus()
                }
            )
        }
        .frame(height: height)
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .onHover { hovering in
            interaction.isHovered = hovering
            if hovering && isEnabled {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            interaction.scrollEndTask?.cancel()
            if interaction.isHovered {
                interaction.isHovered = false
                NSCursor.pop()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(displayValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(by: 1)
            case .decrement: nudge(by: -1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Reset \(title)", onReset)
    }

    private func nudge(by steps: Int) {
        let next = scale.nudged(value, by: steps, step: keyStep)
        if next != value { value = next }
    }

    private func applyScrollDelta(_ normalizedDelta: Double, fine: Bool) {
        guard isEnabled else { return }
        if !interaction.isScrollEditing {
            interaction.isScrollEditing = true
            onEditingChanged(true)
        }
        let span = scale.range.upperBound - scale.range.lowerBound
        let factor = fine ? 0.25 : 0.85
        let currentPos = scale.position(forValue: value)
        let nextPos = min(scale.range.upperBound, max(scale.range.lowerBound, currentPos + normalizedDelta * span * factor))
        let next = scale.snapped(scale.value(forPosition: nextPos), step: step)
        if next != value { value = next }

        interaction.scrollEndTask?.cancel()
        interaction.scrollEndTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            if interaction.isScrollEditing {
                interaction.isScrollEditing = false
                onEditingChanged(false)
            }
        }
    }

    package init(
        title: String,
        value: Binding<Double>,
        scale: StyleControlScale,
        step: Double,
        keyStep: Double,
        displayValue: String,
        accent: Color = LuttyTheme.accent,
        isBipolar: Bool = true,
        height: CGFloat = 34,
        compact: Bool = false,
        isFocused: Bool = false,
        onFocus: @escaping () -> Void = {},
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onReset: @escaping () -> Void
    ) {
        self.title = title
        self._value = value
        self.scale = scale
        self.step = step
        self.keyStep = keyStep
        self.displayValue = displayValue
        self.accent = accent
        self.isBipolar = isBipolar
        self.height = height
        self.compact = compact
        self.isFocused = isFocused
        self.onFocus = onFocus
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }
}

// MARK: - Interactive 2D RGB Colour Balance Wheel (`DESIGN-GUIDE.md §5.5`, Concept C)

@MainActor
private final class ColourWheelDragState: ObservableObject {
    @Published var isDragging = false
    var dragStartXY: CGPoint?
}

/// Compact dark-room 2D RGB colour balance wheel mapping a draggable puck bijectively onto balanced
/// `(red, green, blue)` offsets in `TonalRGBAdjustments`.
package struct LuttyColourWheel: View {
    @Binding package var red: Double
    @Binding package var green: Double
    @Binding package var blue: Double
    package var diameter: CGFloat = 104
    package var rangeTitle: String = "All"
    package var onEditingChanged: (Bool) -> Void = { _ in }
    package var onReset: () -> Void

    @StateObject private var dragState = ColourWheelDragState()
    @Environment(\.isEnabled) private var isEnabled

    /// Maps `(red, green, blue)` in `-1...1` to normalized unit-circle `(x, y)` (screen y-down).
    private var puckNormalized: CGPoint {
        let x = (2.0 / 3.0) * (red - 0.5 * green - 0.5 * blue)
        let yUp = (2.0 / 3.0) * (0.8660254037844386 * (green - blue))
        let mag = hypot(x, yUp)
        let scale = mag > 1.0 ? (1.0 / mag) : 1.0
        return CGPoint(x: x * scale, y: -yUp * scale)
    }

    private func applyUnitPoint(_ point: CGPoint) {
        let mag = hypot(point.x, point.y)
        let clamped: CGPoint = mag > 1.0
            ? CGPoint(x: point.x / mag, y: point.y / mag)
            : point
        let x = clamped.x
        let yUp = -clamped.y
        let snap: (Double) -> Double = { v in
            let c = min(1.0, max(-1.0, v))
            return (c * 100.0).rounded() / 100.0
        }
        let nextR = snap(x)
        let nextG = snap(-0.5 * x + 0.8660254037844386 * yUp)
        let nextB = snap(-0.5 * x - 0.8660254037844386 * yUp)
        if red != nextR { red = nextR }
        if green != nextG { green = nextG }
        if blue != nextB { blue = nextB }
    }

    package var body: some View {
        let radius = diameter / 2
        let usableRadius = radius - 8
        let puck = puckNormalized
        let puckOffset = CGSize(width: puck.x * usableRadius, height: puck.y * usableRadius)
        let hasTint = abs(red) > 0.001 || abs(green) > 0.001 || abs(blue) > 0.001

        ZStack {
            // Desaturated dark-room chromatic sweep (0 deg = Red right, 120 deg = Green top-left, 240 deg = Blue bottom-left)
            Circle()
                .fill(
                    AngularGradient(
                        gradient: Gradient(colors: LuttyTheme.colourWheelSpectrum),
                        center: .center
                    )
                )
                .overlay {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [LuttyTheme.panel.opacity(0.92), LuttyTheme.panel.opacity(0.55), Color.clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: radius
                            )
                        )
                }

            // Subtle neutral crosshairs
            Rectangle()
                .fill(Color.white.opacity(0.13))
                .frame(width: diameter - 22, height: 1)
                .accessibilityHidden(true)
            Rectangle()
                .fill(Color.white.opacity(0.13))
                .frame(width: 1, height: diameter - 22)
                .accessibilityHidden(true)

            // Vector line from centre to puck
            if hasTint {
                Path { path in
                    path.move(to: CGPoint(x: radius, y: radius))
                    path.addLine(to: CGPoint(x: radius + puckOffset.width, y: radius + puckOffset.height))
                }
                .stroke(LuttyTheme.primary.opacity(0.6), lineWidth: 1.25)
                .accessibilityHidden(true)
            }

            // Draggable puck
            Circle()
                .fill(LuttyTheme.primary)
                .frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(LuttyTheme.panel, lineWidth: 2))
                .shadow(color: Color.black.opacity(0.55), radius: 3, y: 1)
                .offset(puckOffset)
                .accessibilityHidden(true)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard isEnabled else { return }
                    if !dragState.isDragging {
                        dragState.isDragging = true
                        dragState.dragStartXY = puckNormalized
                        onEditingChanged(true)
                    }
                    let fine = NSEvent.modifierFlags.contains(.option) || NSEvent.modifierFlags.contains(.shift)
                    if fine, let start = dragState.dragStartXY {
                        let dx = (drag.translation.width / usableRadius) * 0.3
                        let dy = (drag.translation.height / usableRadius) * 0.3
                        applyUnitPoint(CGPoint(x: start.x + dx, y: start.y + dy))
                    } else {
                        let nx = (drag.location.x - radius) / usableRadius
                        let ny = (drag.location.y - radius) / usableRadius
                        applyUnitPoint(CGPoint(x: nx, y: ny))
                    }
                }
                .onEnded { _ in
                    guard dragState.isDragging else { return }
                    dragState.isDragging = false
                    dragState.dragStartXY = nil
                    onEditingChanged(false)
                }
        )
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                guard isEnabled else { return }
                onReset()
            }
        )
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rangeTitle) colour balance wheel")
        .accessibilityValue("Red \(Int((red * 100).rounded()))%, Green \(Int((green * 100).rounded()))%, Blue \(Int((blue * 100).rounded()))%")
        .accessibilityAction(named: "Reset \(rangeTitle) Colour Balance", onReset)
        .optionTooltip(
            "\(rangeTitle) Colour Balance Wheel",
            detail: "Drag puck to shift \(rangeTitle.lowercased()) colour tint. Hold ⌥ for fine movement; double-click resets."
        )
    }

    package init(
        red: Binding<Double>,
        green: Binding<Double>,
        blue: Binding<Double>,
        diameter: CGFloat = 104,
        rangeTitle: String = "All",
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onReset: @escaping () -> Void
    ) {
        self._red = red
        self._green = green
        self._blue = blue
        self.diameter = diameter
        self.rangeTitle = rangeTitle
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }
}
