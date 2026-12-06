import AppKit
import LuttyCore
import SwiftUI

/// Tonal-range RGB controls (All / Shadows / Midtones / Highlights × Red / Green / Blue) for Whole Image
/// and adjustment layers (Plan 33). All 12 values are stored in `TonalRGBAdjustments` and retained across
/// range switches, target switches, and collapsing the RGB group.
struct TonalRGBControls: View {
    @Binding var rgb: TonalRGBAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onResetRGB: ((_ range: TonalRGBRange?, _ channel: TonalRGBChannel?) -> Void)? = nil

    @StateObject private var state = RangeState()
    @FocusState private var focusedChannel: TonalRGBChannel?
    @Environment(\.isEnabled) private var isEnabled

    @MainActor
    private final class RangeState: ObservableObject {
        @Published var selectedRange: TonalRGBRange = .all
    }

    var body: some View {
        let range = state.selectedRange
        let rangeResetAvailability = ActionAvailability.when(
            rgb.hasAdjustments(in: range),
            item: "Reset This Range",
            requirement: "nothing to reset in \(range.title)"
        )
        VStack(alignment: .leading, spacing: 8) {
            rangeSwitcher
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Reset This Range",
                    systemImage: "arrow.counterclockwise",
                    detail: rangeResetAvailability.tooltip(
                        whenEnabled: "Resets Red, Green and Blue for \(range.title) to 0%. ⌘Z restores it."
                    ),
                    showsTitle: true
                ) {
                    resetRGB(range: range, channel: nil)
                }
                .disabled(rangeResetAvailability.isDisabled)
                Spacer(minLength: 4)
            }
            ForEach(TonalRGBChannel.allCases) { channel in
                channelSlider(channel, in: range)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.rgb.controls")
    }

    /// Labelled icon group for All / Shadows / Midtones / Highlights fitting inside 332–360 pt inspector width.
    private var rangeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(TonalRGBRange.allCases) { range in
                let selected = state.selectedRange == range
                let adjusted = rgb.hasAdjustments(in: range)
                let spokenState = "\(selected ? "selected" : "not selected")\(adjusted ? ", has adjustments" : "")"
                Button {
                    state.selectedRange = range
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 3) {
                            Image(systemName: range.symbol)
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                            if adjusted {
                                Circle()
                                    .fill(LuttyTheme.accent)
                                    .frame(width: 5, height: 5)
                                    .accessibilityHidden(true)
                            }
                        }
                        Text(range.title)
                            .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .padding(.horizontal, 2)
                    .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("RGB tonal range")
    }

    private func channelSlider(_ channel: TonalRGBChannel, in range: TonalRGBRange) -> some View {
        let scale = StyleControlScale.bipolar
        let step = 0.01
        let title = "\(channel.title), \(range.title)"
        let value = Binding<Double>(
            get: { rgb[range, channel] },
            set: { newValue in
                if rgb[range, channel] != newValue {
                    rgb[range, channel] = newValue
                }
            }
        )
        let current = value.wrappedValue
        let readout = current.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
        let position = Binding<Double>(
            get: { scale.position(forValue: value.wrappedValue) },
            set: { proposed in
                let next = scale.snapped(scale.value(forPosition: proposed), step: step)
                if next != value.wrappedValue { value.wrappedValue = next }
            }
        )
        let move: (Int) -> Void = { steps in
            let next = scale.nudged(value.wrappedValue, by: steps, step: step)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        let reset = {
            resetRGB(range: range, channel: channel)
        }
        let resetBinding = Binding(get: { value.wrappedValue }, set: { _ in reset() })
        let focused = focusedChannel == channel
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Circle()
                    .fill(channelColor(channel))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(title)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(focused && !fullKeyboardAccess ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                Spacer()
                Text(readout)
                    .font(LuttyTheme.secondaryFont.monospacedDigit().weight(current != 0 ? .semibold : .regular))
                    .foregroundStyle(current != 0 ? LuttyTheme.primary : LuttyTheme.secondary)
            }
            .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .overlay {
                StyleTilePointer(single: { _ in focusedChannel = channel }, double: { reset() })
                    .accessibilityHidden(true)
            }
            Slider(value: position, in: scale.range, label: { Text(title) }, onEditingChanged: { editing in
                if editing { focusedChannel = channel }
                onEditingChanged(editing)
            })
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(1)
                case .decrement: move(-1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Reset \(title)", reset)
            .focusable(false)
            .sliderReset(title, value: resetBinding, to: scale.neutral, defaultLabel: "0%", undoable: true)
        }
        .contentShape(Rectangle())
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
            detail: "Adjusts \(channel.title.lowercased()) balance in \(range.title.lowercased()).\nArrow keys: 1% · Shift-arrow: 10% · Double-click label resets."
        )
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
        case .red: Color(red: 0.92, green: 0.34, blue: 0.34)
        case .green: Color(red: 0.35, green: 0.80, blue: 0.45)
        case .blue: Color(red: 0.38, green: 0.62, blue: 0.96)
        }
    }
}
