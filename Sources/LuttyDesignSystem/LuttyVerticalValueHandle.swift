import AppKit
import Combine
import LuttyCore
import SwiftUI

/// Owns a `LuttyValueInteraction` for a vertical timeline handle (such as the shot volume line) so the focusable
/// grab zone and a separately positioned floating readout field can share one keyboard/typing/VoiceOver session.
@MainActor
package final class LuttyVerticalValueController: ObservableObject {
    let interaction = LuttyValueInteraction()
    package var onEnteringChanged: ((Bool) -> Void)?

    private var cancellables: Set<AnyCancellable> = []

    package init() {
        interaction.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        interaction.$isEntering
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] entering in self?.onEnteringChanged?(entering) }
            .store(in: &cancellables)
    }

    package var isEntering: Bool { interaction.isEntering }
    package var entryMessage: String? { interaction.entryMessage }
    package var readout: String { interaction.readout }

    package func beginEntry(typing: String = "") {
        interaction.beginEntry(typing: typing)
    }

    package func cancelEntry(keepingFocus: Bool) {
        interaction.cancelEntry(keepingFocus: keepingFocus)
    }

    package func close() {
        interaction.close()
    }
}

/// Shared inline value text field backed by `LuttyValueField` for a `LuttyVerticalValueController`.
@MainActor
package struct LuttyVerticalValueField: View {
    @ObservedObject package var controller: LuttyVerticalValueController
    package let name: String
    package var fontSize: CGFloat = 11

    package init(controller: LuttyVerticalValueController, name: String, fontSize: CGFloat = 11) {
        self.controller = controller
        self.name = name
        self.fontSize = fontSize
    }

    package var body: some View {
        LuttyValueField(interaction: controller.interaction, name: name, fontSize: fontSize)
    }
}

extension View {
    /// Keyboard, typed entry, focus ring, and VoiceOver adjustable support built on `LuttyValueInteraction`
    /// without `LuttyValueScrollArea`, so horizontal timeline scrolling is never intercepted.
    package func luttyVerticalValueHandle(
        controller: LuttyVerticalValueController,
        name: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        optionKeyStep: Double? = nil,
        unit: SliderValueUnit,
        readout: String,
        spokenValue: String,
        accessibilityHint: String,
        resetTo: Double? = nil,
        focusable: Bool = true,
        canEnterValue: Bool = true,
        focusCornerRadius: CGFloat = LuttyTheme.badgeCornerRadius,
        onEditingChanged: @escaping (Bool) -> Void,
        onFocusChanged: @escaping (Bool) -> Void = { _ in },
        onEscape: (() -> Bool)? = nil
    ) -> some View {
        modifier(LuttyVerticalValueHandle(
            controller: controller,
            name: name,
            value: value,
            range: range,
            step: step,
            optionKeyStep: optionKeyStep,
            unit: unit,
            readout: readout,
            spokenValue: spokenValue,
            accessibilityHint: accessibilityHint,
            resetTo: resetTo,
            focusable: focusable,
            canEnterValue: canEnterValue,
            focusCornerRadius: focusCornerRadius,
            onEditingChanged: onEditingChanged,
            onFocusChanged: onFocusChanged,
            onEscape: onEscape
        ))
    }
}

private struct LuttyVerticalValueHandle: ViewModifier {
    @ObservedObject var controller: LuttyVerticalValueController
    let name: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let optionKeyStep: Double?
    let unit: SliderValueUnit
    let readout: String
    let spokenValue: String
    let accessibilityHint: String
    let resetTo: Double?
    let focusable: Bool
    /// False where there is no room to show the field.
    let canEnterValue: Bool
    let focusCornerRadius: CGFloat
    let onEditingChanged: (Bool) -> Void
    let onFocusChanged: (Bool) -> Void
    let onEscape: (() -> Bool)?

    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var ownedKeys: LuttyOwnedKeys {
        optionKeyStep == nil
            ? [.arrows, .returnKey, .digits]
            : [.arrows, .modifiedArrows, .returnKey, .digits]
    }

    func body(content: Content) -> some View {
        let isAtDefault = resetTo.map { abs(value.wrappedValue - $0) < 1e-9 } ?? true
        let spec = LuttyValueSpec(
            name: name,
            value: value,
            track: ValueTrack(range: range, neutral: resetTo),
            step: step,
            keyStep: step,
            optionKeyStep: optionKeyStep,
            readout: readout,
            unit: unit,
            resetTo: resetTo,
            isAtDefault: isAtDefault,
            onEditingChanged: onEditingChanged
        )
        let _ = controller.interaction.configure(spec, isEnabled: isEnabled) { isFocused = true }

        content
            .overlay {
                Color.clear
                    .luttyFocusRing(isFocused, cornerRadius: focusCornerRadius)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .focusable(focusable && isEnabled, interactions: .edit)
            .focused($isFocused)
            .focusEffectDisabled()
            .luttyOwnsKeys(ownedKeys, focused: isFocused)
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard isEnabled else { return .ignored }
                if press.key == .escape {
                    if controller.interaction.isEntering {
                        controller.interaction.cancelEntry(keepingFocus: true)
                        return .handled
                    }
                    if let onEscape, onEscape() {
                        return .handled
                    }
                    if isFocused {
                        isFocused = false
                        return .handled
                    }
                    return .ignored
                }
                return controller.interaction.handle(press)
            }
            .onChange(of: isFocused) { _, focused in
                controller.interaction.focusChanged(focused)
                onFocusChanged(focused)
            }
            .onChange(of: focusable) { _, canFocus in
                if !canFocus, controller.interaction.isEntering {
                    controller.interaction.entryLostFocus()
                }
            }
            .onChange(of: canEnterValue) { _, canEnter in
                if !canEnter { controller.interaction.cancelEntry(keepingFocus: false) }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { controller.interaction.close() }
            }
            .onDisappear {
                controller.interaction.close()
                onFocusChanged(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(spokenValue)
            .accessibilityHint(accessibilityHint)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: controller.interaction.step(by: 1, from: .assistive)
                case .decrement: controller.interaction.step(by: -1, from: .assistive)
                @unknown default: break
                }
            }
            .accessibilityActions {
                if canEnterValue {
                    Button("Enter Value for \(name)") { controller.interaction.beginEntry() }
                }
                if spec.canReset {
                    Button("Reset \(name)") { controller.interaction.reset() }
                }
            }
    }
}
