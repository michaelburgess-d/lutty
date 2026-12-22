import AppKit
import LuttyCore
import SwiftUI

// MARK: - 2-Column Tactile Scrubber Pill (`DESIGN-GUIDE.md §5.5`, Concept C)

/// A compact value control for two-column grids: the whole pill drags sideways, and its fill shows the change.
///
/// - **Bipolar ranges** (`-1...1`, `-4...4 EV`) fill from a short tick on the bottom edge that marks neutral.
/// - **Unipolar ranges** (`0...1`) fill from the leading edge.
/// - ↺ shows whenever the value is changed, and Auto while the pill has the pointer or focus.
///
/// See `LuttyValueInteraction` for the drag, key, scroll and VoiceOver behaviour every value control shares.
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
    package var accessibilityTitle: String? = nil
    package var onAuto: (() -> Void)? = nil
    package var onEditingChanged: (Bool) -> Void = { _ in }
    package var onReset: () -> Void

    @StateObject private var interaction = LuttyValueInteraction()
    @GestureState private var pressing = false
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    private static let space = "lutty.scrubberPill"

    private var isAdjusted: Bool {
        abs(value - scale.neutral) > 0.0005
    }

    private var spec: LuttyValueSpec {
        LuttyValueSpec(
            name: accessibilityTitle ?? title,
            value: $value,
            track: ValueTrack(scale),
            step: step,
            keyStep: keyStep,
            readout: displayValue,
            resetTo: scale.neutral,
            isAtDefault: value == scale.neutral,
            onReset: onReset,
            onEditingChanged: onEditingChanged
        )
    }

    package var body: some View {
        let spec = self.spec
        let _ = interaction.configure(spec, isEnabled: isEnabled) { isFocused = true }
        let shown = interaction.readout
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)

        VStack(alignment: .leading, spacing: 3) {
            surface(track: spec.track, shape: shape)
                .overlay { labels(spec: spec, shown: shown) }
                .overlay {
                    if differentiateWithoutColor || contrast == .increased {
                        shape.strokeBorder(LuttyTheme.divider, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .frame(height: height)
                .coordinateSpace(name: Self.space)
                .modifier(LuttyResizeCursor(active: interaction.isHovered && !interaction.isEntering))
                .luttyValueInput(interaction, focused: $isFocused)
            LuttyValueEntryMessage(interaction: interaction)
        }
        .luttyDisabledLook(enabled: isEnabled)
        .luttyValueAccessibility(interaction, name: spec.name, readout: shown, canReset: spec.canReset)
        .accessibilityActions {
            if let onAuto { Button("Auto \(spec.name)", action: onAuto) }
        }
    }

    /// The fill, the neutral tick, and the drag.
    private func surface(track: ValueTrack, shape: RoundedRectangle) -> some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let fraction = track.fraction(for: value)
            let origin = isBipolar ? track.fraction(for: scale.neutral) : 0
            let barWidth = CGFloat(abs(fraction - origin)) * width
            let active = interaction.isHovered || interaction.isDragging

            ZStack(alignment: .leading) {
                shape.fill(active ? LuttyTheme.elevated : LuttyTheme.surface)

                if isAdjusted, barWidth > 0.5 {
                    ZStack(alignment: fraction >= origin ? .trailing : .leading) {
                        Rectangle()
                            .fill(accent.opacity(LuttyTheme.isNeon ? 0.22 : 0.18))
                        // At the bottom edge, so it doesn't run through the name or the value.
                        Rectangle()
                            .fill(accent)
                            .frame(width: 2, height: 9)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .shadow(color: LuttyTheme.isNeon ? accent.opacity(0.55) : .clear, radius: 4, y: 0)
                    }
                    .frame(width: barWidth)
                    .offset(x: CGFloat(min(origin, fraction)) * width)
                }

                if isBipolar {
                    // Short, so a column of pills doesn't look split down the middle.
                    Rectangle()
                        .fill(LuttyTheme.muted)
                        .frame(width: 1, height: 6)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .offset(x: CGFloat(origin) * width - 0.5)
                }
            }
            .clipShape(shape)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, pressing, _ in pressing = true }
                    .onChanged { gesture in
                        interaction.pointerMoved(gesture, width: max(80, width))
                    }
                    .onEnded { _ in interaction.pointerReleased() }
            )
            // Also ends a drag the system cancelled.
            .onChange(of: pressing) { _, pressing in if !pressing { interaction.pointerReleased() } }
        }
    }

    // MARK: Labels

    private var sidePadding: CGFloat { compact ? 8 : 10 }

    /// Everything drawn over the drag surface. Only the buttons and the field take clicks.
    @ViewBuilder
    private func labels(spec: LuttyValueSpec, shown: String) -> some View {
        if interaction.isEntering {
            HStack(spacing: 4) {
                titleText.minimumScaleFactor(titleScaleFloor)
                Spacer(minLength: 0)
                LuttyValueField(interaction: interaction, name: spec.name, fontSize: 11)
                    .frame(width: 60)
            }
            .padding(.leading, sidePadding)
            .padding(.trailing, 4)
        } else {
            ViewThatFits(in: .horizontal) {
                row(spec: spec, shown: shown, title: titleText.fixedSize())
                row(spec: spec, shown: Self.withoutUnit(shown), title: titleText.fixedSize())
                row(spec: spec, shown: Self.withoutUnit(shown), title: titleText.minimumScaleFactor(titleScaleFloor))
            }
        }
    }

    /// Keeps the title at 11 pt or larger. The compact title already is 11.
    private var titleScaleFloor: CGFloat { compact ? 1 : 0.88 }

    private var titleText: some View {
        Text(title)
            .font((compact ? LuttyTheme.captionFont : LuttyTheme.secondaryFont).weight(.medium))
            .foregroundStyle(isAdjusted || interaction.isDragging ? LuttyTheme.primary : LuttyTheme.secondary)
            .lineLimit(1)
            .allowsHitTesting(false)
    }

    private func row(spec: LuttyValueSpec, shown: String, title: some View) -> some View {
        HStack(spacing: 0) {
            title
            Spacer(minLength: 4)
            if let onAuto, isEnabled, !interaction.isDragging, interaction.isHovered || isFocused {
                LuttyPillButton(symbol: "wand.and.stars", title: "Auto \(spec.name)",
                                detail: "Sets \(spec.name) from the picture. ⌘Z restores it.", action: onAuto)
            }
            if spec.canReset {
                LuttyResetButton(title: spec.name, target: "neutral", undoable: true) { interaction.reset() }
            }
            Text(shown)
                .font(LuttyTheme.captionFont.monospaced().weight(.semibold))
                .foregroundStyle(isAdjusted || interaction.isDragging ? LuttyTheme.primary : LuttyTheme.secondary)
                .lineLimit(1)
                .fixedSize()
                .allowsHitTesting(false)
                // The surface underneath takes the click, so a drag can also start on the number.
                .background {
                    GeometryReader { proxy in
                        let frame = proxy.frame(in: .named(Self.space))
                        Color.clear
                            .onAppear { interaction.readoutFrame = frame }
                            .onChange(of: frame) { _, frame in interaction.readoutFrame = frame }
                    }
                    .allowsHitTesting(false)
                }
        }
        .padding(.horizontal, sidePadding)
    }

    /// The number alone, for when a pill is too narrow for its unit as well.
    private static func withoutUnit(_ readout: String) -> String {
        guard let last = readout.lastIndex(where: \.isNumber) else { return readout }
        return String(readout[...last])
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
        accessibilityTitle: String? = nil,
        onAuto: (() -> Void)? = nil,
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
        self.accessibilityTitle = accessibilityTitle
        self.onAuto = onAuto
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }
}

/// A quiet 24 pt button inside a pill, matching `LuttyResetButton`.
private struct LuttyPillButton: View {
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail)
    }
}

/// Shows the left-right cursor while `active`. Every push is matched by one pop, including when the view goes away.
private struct LuttyResizeCursor: ViewModifier {
    let active: Bool
    @StateObject private var pushed = BoolBox(false)

    func body(content: Content) -> some View {
        content
            .onChange(of: active) { _, active in update(active) }
            .onDisappear { update(false) }
    }

    private func update(_ active: Bool) {
        guard active != pushed.value else { return }
        pushed.value = active
        if active { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }
}

// MARK: - Interactive 2D RGB Colour Balance Wheel (`DESIGN-GUIDE.md §5.5`, Concept C)

/// Compact dark-room 2D RGB colour balance wheel mapping a draggable puck bijectively onto balanced
/// `(red, green, blue)` offsets in `TonalRGBAdjustments`.
package struct LuttyColourWheel: View {
    @Binding package var balance: ColourBalance
    package var diameter: CGFloat = 104
    package var rangeTitle: String = "All"
    package var onEditingChanged: (Bool) -> Void = { _ in }
    package var onReset: () -> Void

    @StateObject private var interaction = LuttyWheelInteraction()
    @GestureState private var pressing = false
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    package var body: some View {
        let radius = diameter / 2
        let usableRadius = radius - 8
        let puck = balance.point
        let puckOffset = CGSize(width: CGFloat(puck.x) * usableRadius, height: CGFloat(puck.y) * usableRadius)
        let hasTint = !balance.isNeutral
        let name = "\(rangeTitle) colour balance"
        let _ = interaction.configure(balance: $balance, onEditingChanged: onEditingChanged, onReset: onReset,
                                          isEnabled: isEnabled) {
            isFocused = true
        }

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
                .updating($pressing) { _, pressing, _ in pressing = true }
                .onChanged { gesture in
                    interaction.pointerMoved(gesture, centre: radius, radius: usableRadius)
                }
                .onEnded { _ in interaction.pointerReleased() }
        )
        // Also ends a drag the system cancelled.
        .onChange(of: pressing) { _, pressing in if !pressing { interaction.pointerReleased() } }
        .luttyDisabledLook(enabled: isEnabled)
        .luttyValueInput(
            focused: $isFocused, keys: [.arrows, .delete], ringOutset: 3, cornerRadius: radius + 3,
            onKey: { interaction.handle($0) },
            onScroll: { interaction.strengthen(by: $0, from: .scroll) },
            onHover: { _ in },
            onFocus: { interaction.focusChanged($0) },
            onClose: { interaction.close() }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(balance.spoken)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: interaction.strengthen(by: 5, from: .assistive)
            case .decrement: interaction.strengthen(by: -5, from: .assistive)
            @unknown default: break
            }
        }
        .accessibilityActions {
            ForEach(ColourWheelDirection.allCases, id: \.self) { direction in
                Button(direction.title) { interaction.nudge(direction) }
            }
            if hasTint { Button("Reset \(name)") { interaction.reset() } }
        }
        .optionTooltip(
            "\(rangeTitle) Colour Balance",
            detail: "Drag towards a colour to tint \(rangeTitle == "All" ? "the whole picture" : rangeTitle.lowercased()), with ⌥ or ⇧ for fine movement. Arrow keys move it 1%, and Delete or a double-click resets it."
        )
    }

    package init(
        balance: Binding<ColourBalance>,
        diameter: CGFloat = 104,
        rangeTitle: String = "All",
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onReset: @escaping () -> Void
    ) {
        self._balance = balance
        self.diameter = diameter
        self.rangeTitle = rangeTitle
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }
}
