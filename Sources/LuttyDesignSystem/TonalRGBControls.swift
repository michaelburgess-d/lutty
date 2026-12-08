import AppKit
import LuttyCore
import SwiftUI

/// Tonal-range RGB colour balance controls (`DESIGN-GUIDE.md §5.5`, Concept C):
/// quiet recessed range track (`All · Shadows · Midtones · Highlights`) above an interactive 2D RGB Colour Balance
/// Wheel paired with compact scrubbable Red / Green / Blue mini-pills. All 12 values are stored in
/// `TonalRGBAdjustments` and retained across range switches, target switches, and collapsing the RGB group.
package struct TonalRGBControls: View {
    @Binding package var rgb: TonalRGBAdjustments
    package var onEditingChanged: (Bool) -> Void = { _ in }
    package var onResetRGB: ((_ range: TonalRGBRange?, _ channel: TonalRGBChannel?) -> Void)? = nil

    @StateObject private var state = RangeState()
    @FocusState private var focusedChannel: TonalRGBChannel?
    @Environment(\.isEnabled) private var isEnabled

    @MainActor
    private final class RangeState: ObservableObject {
        @Published var selectedRange: TonalRGBRange = .all
    }

    package var body: some View {
        let range = state.selectedRange
        let hasRangeEdits = rgb.hasAdjustments(in: range)

        VStack(alignment: .leading, spacing: 10) {
            rangeSwitcher

            HStack(alignment: .center, spacing: 14) {
                LuttyColourWheel(
                    red: channelBinding(.red, in: range),
                    green: channelBinding(.green, in: range),
                    blue: channelBinding(.blue, in: range),
                    diameter: 104,
                    rangeTitle: range.title,
                    onEditingChanged: onEditingChanged,
                    onReset: { resetRGB(range: range, channel: nil) }
                )

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(TonalRGBChannel.allCases) { channel in
                        channelPill(channel, in: range)
                    }

                    HStack {
                        Spacer(minLength: 0)
                        Button("Reset \(range.title)") {
                            resetRGB(range: range, channel: nil)
                        }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                        .font(LuttyTheme.captionFont)
                        .disabled(!hasRangeEdits)
                        .accessibilityLabel("Reset This Range")
                        .optionTooltip(
                            "Reset \(range.title) RGB",
                            detail: hasRangeEdits
                                ? "Resets Red, Green and Blue for \(range.title) to 0%. ⌘Z restores it."
                                : "Nothing to reset in \(range.title)."
                        )
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                    .fill(LuttyTheme.panel)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.rgb.controls")
    }

    /// Quiet recessed segmented track (`DESIGN-GUIDE.md §5.5`) for All / Shadows / Midtones / Highlights.
    private var rangeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(TonalRGBRange.allCases) { range in
                let selected = state.selectedRange == range
                let adjusted = rgb.hasAdjustments(in: range)
                let spokenState = "\(selected ? "selected" : "not selected")\(adjusted ? ", has adjustments" : "")"
                Button {
                    state.selectedRange = range
                } label: {
                    HStack(spacing: 4) {
                        Text(range.title)
                            .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if adjusted {
                            Circle()
                                .fill(LuttyTheme.looksRailAccent)
                                .frame(width: 4.5, height: 4.5)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .padding(.horizontal, 4)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius + 1)
                                .fill(LuttyTheme.elevated)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel(range.title)
                .accessibilityValue(spokenState)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("lutty.rgb.range.\(range.rawValue)")
                .optionTooltip(
                    "\(range.title) RGB",
                    detail: adjusted
                        ? "Adjust Red, Green and Blue in \(range.title.lowercased()). This range has adjustments."
                        : "Adjust Red, Green and Blue in \(range.title.lowercased())."
                )
            }
        }
        .padding(3)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.canvas)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("RGB tonal range")
    }

    private func channelBinding(_ channel: TonalRGBChannel, in range: TonalRGBRange) -> Binding<Double> {
        Binding<Double>(
            get: { rgb[range, channel] },
            set: { newValue in
                if rgb[range, channel] != newValue {
                    rgb[range, channel] = newValue
                }
            }
        )
    }

    private func channelPill(_ channel: TonalRGBChannel, in range: TonalRGBRange) -> some View {
        let scale = StyleControlScale.bipolar
        let step = 0.01
        let title = "\(channel.title), \(range.title)"
        let value = channelBinding(channel, in: range)
        let current = value.wrappedValue
        let readout = current.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
        let move: (Int) -> Void = { steps in
            let next = scale.nudged(value.wrappedValue, by: steps, step: step)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        let reset = { resetRGB(range: range, channel: channel) }
        let focused = focusedChannel == channel
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled

        return LuttyScrubberPill(
            title: channel.title,
            value: value,
            scale: scale,
            step: step,
            keyStep: step,
            displayValue: readout,
            accent: channelColor(channel),
            isBipolar: true,
            height: 28,
            compact: true,
            isFocused: focused,
            onFocus: { focusedChannel = channel },
            onEditingChanged: { editing in
                if editing { focusedChannel = channel }
                onEditingChanged(editing)
            },
            onReset: reset
        )
        .focusable(interactions: .edit)
        .focused($focusedChannel, equals: channel)
        .focusEffectDisabled(!fullKeyboardAccess)
        .onKeyPress(phases: [.down, .repeat]) { press in
            let steps = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .rightArrow, .upArrow: move(steps)
            case .leftArrow, .downArrow: move(-steps)
            case .home: value.wrappedValue = scale.range.lowerBound
            case .end: value.wrappedValue = scale.range.upperBound
            default: return .ignored
            }
            return .handled
        }
        .contextMenu {
            Button("Reset \(title)", action: reset)
                .disabled(current == scale.neutral)
            if range != .all {
                Button("Reset \(range.title) Range") {
                    resetRGB(range: range, channel: nil)
                }
                .disabled(!rgb.hasAdjustments(in: range))
            }
            Button("Reset All Ranges") {
                resetRGB(range: nil, channel: nil)
            }
            .disabled(rgb.isIdentity)
        }
        .optionTooltip(
            title,
            detail: "Adjusts \(channel.title.lowercased()) balance in \(range.title.lowercased()).\nDrag or scroll pill (⌥ fine) · Double-click resets."
        )
        .accessibilityLabel(title)
        .accessibilityIdentifier("lutty.rgb.slider.\(range.rawValue).\(channel.rawValue)")
    }

    private func resetRGB(range: TonalRGBRange?, channel: TonalRGBChannel?) {
        if let onResetRGB {
            onResetRGB(range, channel)
        } else {
            onEditingChanged(false)
            switch (range, channel) {
            case let (range?, channel?): rgb[range, channel] = 0
            case let (range?, nil): rgb.reset(range)
            case (nil, _): rgb.resetAll()
            }
            onEditingChanged(false)
        }
    }

    private func channelColor(_ channel: TonalRGBChannel) -> Color {
        switch channel {
        case .red: LuttyTheme.error
        case .green: LuttyTheme.success
        case .blue: LuttyTheme.accent
        }
    }

    package init(
        rgb: Binding<TonalRGBAdjustments>,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onResetRGB: ((_ range: TonalRGBRange?, _ channel: TonalRGBChannel?) -> Void)? = nil
    ) {
        self._rgb = rgb
        self.onEditingChanged = onEditingChanged
        self.onResetRGB = onResetRGB
    }
}
