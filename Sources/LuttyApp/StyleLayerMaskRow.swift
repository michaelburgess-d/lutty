import LuttyCore
import SwiftUI

/// Mask controls for a single style layer: Mask picker (`Whole`, `Subject`, `Person`, `Click`, `Brush`),
/// on-device analysis status, `Invert` toggle, preview `Overlay` menu, person instance chips, and `Refine Mask`.
struct StyleLayerMaskRow: View {
    let layer: StyleLayerDecision
    let context: SmartMaskRowContext
    var onEditingChanged: (Bool) -> Void = { _ in }
    @ObservedObject private var session: SmartMaskSession

    init(layer: StyleLayerDecision, context: SmartMaskRowContext, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.layer = layer
        self.context = context
        self.onEditingChanged = onEditingChanged
        _session = ObservedObject(wrappedValue: context.session)
    }

    private var pendingChoice: StyleMaskChoice? {
        context.pending(layer.id)
    }

    private var activeChoice: StyleMaskChoice {
        pendingChoice ?? layer.maskChoice
    }

    private var status: SmartMaskStatus? {
        context.status(layer.id)
    }

    private var detectedPersonCount: Int {
        guard layer.mask == .smart, layer.smartMask?.kind == .person,
              case .ready(let count, _, _, _, _) = status else { return 0 }
        return min(count, SmartMaskConfig.maximumInstances)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyFormRow("Mask", field: true) { maskMenu }
                .optionTooltip("Mask", detail: "Choose what this style layer affects. Smart masks run on this Mac.")

            if let status, status != .idle {
                statusRow(status)
            }

            if layer.mask != .whole {
                actionRow
            }

            if detectedPersonCount >= 2 {
                personChips(count: detectedPersonCount)
            }

            if layer.mask == .smart {
                refineDisclosure
            }
        }
    }

    private var maskMenu: some View {
        let current = activeChoice
        return Menu {
            ForEach(StyleMaskChoice.allCases) { choice in
                if let reason = choice.unavailableReason {
                    Button {} label: {
                        Text(choice.title)
                        Text(reason)
                    }
                    .disabled(true)
                    .help(reason)
                    .accessibilityLabel(choice.title)
                    .accessibilityHint(reason)
                } else {
                    Button {
                        context.choose(layer.id, choice)
                    } label: {
                        if current == choice {
                            Label(choice.title, systemImage: "checkmark")
                        } else {
                            Text(choice.title)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(current.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Mask source")
        .accessibilityValue(current.title)
    }

    @ViewBuilder
    private func statusRow(_ status: SmartMaskStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()

        case .analysing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text(status.message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                OnDeviceBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Mask status")
            .accessibilityValue(status.message)

        case .ready(_, _, _, _, let frameRemoved):
            HStack(alignment: .center, spacing: 6) {
                Text(status.message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(frameRemoved ? .orange : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                OnDeviceBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Mask status")
            .accessibilityValue(status.message)

        case .empty:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(status.message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    OnDeviceBadge()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Mask status")
                .accessibilityValue(status.message)

                Button {
                    context.choose(layer.id, .brush)
                } label: {
                    Text("Switch to Brush")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Switch to Brush", detail: "Paint the mask by hand instead.")
                .accessibilityLabel("Switch to Brush")
            }

        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(reason)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Mask error")
                .accessibilityValue(reason)

                Button {
                    context.retry(layer.id)
                } label: {
                    Text("Retry")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Retry Mask", detail: "Run on-device mask analysis again.")
                .accessibilityLabel("Retry mask")
            }
        }
    }

    private var actionRow: some View {
        let invertBinding = Binding(
            get: { layer.maskInverted },
            set: { context.setInverted(layer.id, $0) }
        )
        let currentOverlay = context.overlay.wrappedValue
        return HStack(spacing: 8) {
            Toggle("Invert", isOn: invertBinding)
                .accessibilityLabel("Invert mask")
                .accessibilityValue(layer.maskInverted ? "On" : "Off")
                .optionTooltip("Invert Mask", detail: "Apply this layer outside the selected area.")

            Spacer(minLength: 4)

            Menu {
                ForEach(MaskOverlayMode.allCases) { mode in
                    Button {
                        context.overlay.wrappedValue = mode
                    } label: {
                        if currentOverlay == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: currentOverlay == .off ? "square.dashed" : "square.on.square.dashed")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(currentOverlay == .off ? LuttyTheme.secondary : LuttyTheme.accent)
                    Text(currentOverlay == .off ? "Overlay" : "Overlay: \(currentOverlay.title)")
                        .font(LuttyTheme.secondaryFont.weight(currentOverlay == .off ? .regular : .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .foregroundStyle(currentOverlay == .off ? LuttyTheme.primary : LuttyTheme.accent)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background { LuttyTheme.optionSurface(selected: currentOverlay != .off, cornerRadius: 6) }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Mask overlay mode")
            .accessibilityValue(currentOverlay.title)
            .optionTooltip("Mask Overlay", detail: "Show the mask area over the preview.")
        }
    }

    private func personChips(count: Int) -> some View {
        let selected = Set(layer.smartMask?.instances ?? [])
        let allSelected = selected.isEmpty
        let busy = pendingChoice != nil
        return MaskChipWrapLayout(horizontalSpacing: 5, verticalSpacing: 5) {
            chipButton(title: "All", selected: allSelected, accessibilityLabel: "Mask all people") {
                context.setInstances(layer.id, nil)
            }
            ForEach(1...count, id: \.self) { index in
                chipButton(
                    title: "Person \(index)",
                    selected: selected.contains(index),
                    accessibilityLabel: "Mask person \(index)"
                ) {
                    togglePerson(index, count: count)
                }
            }
        }
        .disabled(busy)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detected people")
    }

    private func chipButton(
        title: String,
        selected: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(title, detail: "Include or exclude individual people detected in this frame.")
    }

    private func togglePerson(_ index: Int, count: Int) {
        let current = layer.smartMask?.instances
        var next: Set<Int>
        if let current, !current.isEmpty {
            next = Set(current)
            if next.contains(index) {
                next.remove(index)
            } else {
                next.insert(index)
            }
        } else {
            next = [index]
        }
        if next.isEmpty || next.count >= count {
            context.setInstances(layer.id, nil)
        } else {
            context.setInstances(layer.id, next.sorted())
        }
    }

    private var refineDisclosure: some View {
        let feather = context.refinement(layer.id, \.feather)
        let expand = context.refinement(layer.id, \.expand)
        let featherReadout = feather.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        let expandReadout = expand.wrappedValue.formatted(
            .percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0))
        )
        return LuttyDisclosure("Refine Mask", id: "styles.layer.maskRefine", level: .group, defaultExpanded: false) {
            LuttySlider(
                title: "Feather",
                value: feather,
                range: SmartMaskRefinement.featherRange,
                readout: featherReadout,
                resetTo: 0,
                accessibilityTitle: "Mask feather",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Feather", detail: "Soften the transition at the mask edge.")

            LuttySlider(
                title: "Expand",
                value: expand,
                range: SmartMaskRefinement.expandRange,
                readout: expandReadout,
                resetTo: 0,
                accessibilityTitle: "Expand or contract mask",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Expand", detail: "Grow or shrink the mask boundary.")
        }
    }
}

/// Compact wrapping row for person-instance chips so up to 5 chips never clip in the 378 pt inspector.
private struct MaskChipWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + horizontalSpacing + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > 0 { x += horizontalSpacing }
            x += size.width
            rowHeight = max(rowHeight, size.height)
            totalWidth = max(totalWidth, x)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : totalWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + horizontalSpacing + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > bounds.minX { x += horizontalSpacing }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}
