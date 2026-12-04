import LuttyCore
import SwiftUI

/// Picture › Retouch. Expanding the section enters Retouch in the viewer, as opening Picture enters crop
/// editing; collapsing it, Done or Return leaves Retouch and keeps the spots.
struct RetouchControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: RetouchSession
    /// For media that cannot be retouched, the section opens to say why instead of entering Retouch.
    @StateObject private var disclosure = DisclosureState()

    private final class DisclosureState: ObservableObject {
        @Published var showsUnavailable = false
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.retouchSession)
    }

    var body: some View {
        InspectorSection(title: "Retouch", symbol: "bandage", expanded: Binding(
            get: { workspace.retouchEditing || disclosure.showsUnavailable },
            set: { open in
                if open {
                    if workspace.canRetouch { workspace.beginRetouch() } else { disclosure.showsUnavailable = true }
                } else {
                    disclosure.showsUnavailable = false
                    workspace.endRetouch(resumeCrop: true)
                }
            }
        )) {
            if workspace.retouchEditing {
                editor
            } else {
                Text(workspace.retouchUnavailableReason ?? "Open Retouch to remove spots.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: workspace.selection) { _, _ in disclosure.showsUnavailable = false }
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        HStack(spacing: 6) {
            Text(session.searching ? "Finding a source…" : "Click a spot on the picture to remove it.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if session.searching {
                ProgressView().controlSize(.small).accessibilityLabel("Finding a source")
            }
        }

        modePicker
        retouchSlider("Size", value: diameter, range: RetouchBrush.diameterRange, step: 0.001,
                      readout: workspace.retouchBrush.diameter.formatted(.percent.precision(.fractionLength(1))),
                      resetTo: RetouchBrush.defaultDiameter, label: "Resize Retouch Spot",
                      detail: "Diameter as a share of the picture's long edge. Scroll over the picture to change the brush size.")
        retouchSlider("Feather", value: setting(\.feather), range: 0...1, step: 0.01,
                      readout: workspace.retouchBrush.feather.formatted(.percent.precision(.fractionLength(0))),
                      resetTo: 0.4, label: "Change Retouch Feather", detail: "Softness of the spot's edge.")
        retouchSlider("Opacity", value: setting(\.opacity), range: 0...1, step: 0.01,
                      readout: workspace.retouchBrush.opacity.formatted(.percent.precision(.fractionLength(0))),
                      resetTo: 1, label: "Change Retouch Opacity", detail: "How strongly the fill replaces the spot.")

        Toggle("Show Spots", isOn: $workspace.showRetouchSpots)
            .font(LuttyTheme.secondaryFont)
            .optionTooltip("Show Spots", detail: "Hide the circles to judge the result.")

        selectionActions
        spotList

        HStack(spacing: 6) {
            Spacer(minLength: 0)
            LuttyIconButton(title: "Done", systemImage: "checkmark",
                            detail: "Leave Retouch and keep the spots. Return also finishes when the viewer has focus.",
                            prominent: true, showsTitle: true) {
                workspace.endRetouch(resumeCrop: true)
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 6) {
            ForEach([RetouchSpot.Mode.heal, .clone], id: \.self) { mode in
                let selected = workspace.retouchBrush.mode == mode
                Button {
                    guard workspace.retouchBrush.mode != mode else { return }
                    workspace.retouchBrush.mode = mode
                    workspace.commitRetouchBrushToSelection("Change Retouch Mode")
                } label: {
                    Label(mode == .heal ? "Heal" : "Clone", systemImage: mode == .heal ? "bandage" : "square.on.square")
                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(mode == .heal ? "Heal" : "Clone", detail: mode == .heal
                    ? "Copy texture from the source and match tone and colour to the spot's surroundings."
                    : "Copy the source exactly.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Retouch mode")
    }

    @ViewBuilder
    private var selectionActions: some View {
        let selected = workspace.selectedRetouchSpotValue
        HStack(spacing: 6) {
            LuttyIconButton(title: "Next Source", systemImage: "arrow.triangle.2.circlepath",
                            detail: "Try the next-best source for the selected spot.",
                            shortcut: .nextRetouchSource, showsTitle: true) {
                workspace.nextRetouchSource()
            }
            .disabled(selected == nil || session.searching)
            LuttyIconButton(title: "Delete Spot", systemImage: "trash",
                            detail: "Remove the selected spot. Press Delete on the picture.", role: .destructive) {
                if let id = selected?.id { workspace.deleteRetouchSpot(id) }
            }
            .disabled(selected == nil)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var spotList: some View {
        let spots = workspace.grade.retouch
        if !spots.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Spots")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear All") { workspace.clearRetouchSpots() }
                        .font(LuttyTheme.secondaryFont)
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityLabel("Clear all spots")
                }
                ForEach(Array(spots.enumerated()), id: \.element.id) { index, spot in
                    spotRow(spot, number: index + 1, selected: spot.id == workspace.selectedRetouchSpot)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Retouch spots")
        }
    }

    private func spotRow(_ spot: RetouchSpot, number: Int, selected: Bool) -> some View {
        let summary = "\(spot.mode == .heal ? "Heal" : "Clone") · " +
            (spot.radius * 2).formatted(.percent.precision(.fractionLength(1)))
        return HStack(spacing: 6) {
            Button {
                workspace.selectRetouchSpot(selected ? nil : spot.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    Text("Spot \(number)").font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                    Text(summary).font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 26)
                .background { LuttyTheme.optionSurface(selected: selected) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Spot \(number), \(summary)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            LuttyIconButton(title: "Delete Spot \(number)", systemImage: "xmark", role: .destructive) {
                workspace.deleteRetouchSpot(spot.id)
            }
        }
    }

    // MARK: Settings

    private var diameter: Binding<Double> {
        Binding(get: { workspace.retouchBrush.diameter }, set: { workspace.retouchBrush.diameter = $0 })
    }

    private func setting(_ keyPath: WritableKeyPath<RetouchBrush, Double>) -> Binding<Double> {
        Binding(get: { workspace.retouchBrush[keyPath: keyPath] },
                set: { workspace.retouchBrush[keyPath: keyPath] = $0 })
    }

    /// A brush slider. With a spot selected, a drag commits to the spot once on release, and a key step or reset
    /// commits at once, so each change is one Undo and one Automation step.
    private func retouchSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                               readout: String, resetTo defaultValue: Double, label: String,
                               detail: String) -> some View {
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let next = min(range.upperBound, max(range.lowerBound, proposed))
            guard next != value.wrappedValue else { return }
            value.wrappedValue = next
            if !session.sliderActive { workspace.commitRetouchBrushToSelection(label) }
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                Spacer()
                Text(readout).font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: position, in: range, label: { Text("Retouch \(title)") }, onEditingChanged: { editing in
                session.sliderActive = editing
                if !editing { workspace.commitRetouchBrushToSelection(label) }
            })
            .labelsHidden()
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: position.wrappedValue += step * 10
                case .decrement: position.wrappedValue -= step * 10
                @unknown default: break
                }
            }
            .sliderReset("Retouch \(title)", value: position, to: defaultValue)
        }
        .optionTooltip(title, detail: detail)
    }
}
