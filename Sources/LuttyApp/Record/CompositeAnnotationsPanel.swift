import LuttyComposite
import LuttyCore
import SwiftUI

/// Inspector section content (`record.composite.annotations`) for creating, selecting, and editing
/// timed teaching annotations (Highlight, Arrow, Step) in time order with full keyboard and VoiceOver support.
struct CompositeAnnotationsPanelContent: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        let ordered = composite.annotationsOrderedByTime
        let pausedReason = composite.isPlaying ? "Pause playback to place a callout at the playhead." : nil

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                LuttyIconButton(
                    title: "Highlight",
                    systemImage: "rectangle.dashed",
                    detail: "Place a highlighted rectangle at the playhead.",
                    showsTitle: true
                ) {
                    composite.addAnnotation(kind: .highlight)
                }
                .luttyDisabled(reason: pausedReason, title: "Highlight")
                .accessibilityIdentifier("lutty.composite.annotations.addHighlight")

                LuttyIconButton(
                    title: "Arrow",
                    systemImage: "arrow.up.right",
                    detail: "Place a directional arrow at the playhead.",
                    showsTitle: true
                ) {
                    composite.addAnnotation(kind: .arrow)
                }
                .luttyDisabled(reason: pausedReason, title: "Arrow")
                .accessibilityIdentifier("lutty.composite.annotations.addArrow")

                LuttyIconButton(
                    title: "Step",
                    systemImage: "1.circle",
                    detail: "Place a numbered step circle at the playhead. Steps renumber automatically in time order.",
                    showsTitle: true
                ) {
                    composite.addAnnotation(kind: .step)
                }
                .luttyDisabled(reason: pausedReason, title: "Step")
                .accessibilityIdentifier("lutty.composite.annotations.addStep")
            }

            if ordered.isEmpty {
                LuttyRowNote("Pause on a moment and add a Highlight, Arrow, or Step to explain what’s on screen.")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ordered) { annotation in
                        CompositeAnnotationListRow(
                            composite: composite,
                            annotation: annotation,
                            isSelected: composite.selectedAnnotationID == annotation.id
                        )
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Annotations ordered by time")
                .accessibilityIdentifier("lutty.composite.annotations.list")
            }

            if let selected = composite.selectedAnnotation {
                LuttyDivider()
                CompositeAnnotationInspectorEditor(composite: composite, annotation: selected)
            }
        }
    }
}

/// One keyboard- and VoiceOver-accessible row in the time-ordered annotations list.
private struct CompositeAnnotationListRow: View {
    @ObservedObject var composite: CompositeWorkspace
    let annotation: CompositeAnnotation
    let isSelected: Bool

    @FocusState private var isFocused: Bool

    var body: some View {
        let masterStart = composite.project.masterStartSeconds(for: annotation)
        let masterEnd = composite.project.masterEndSeconds(for: annotation)
        let rangeText = "\(LuttyTimeFormat.tenths(max(0, masterStart))) – \(LuttyTimeFormat.tenths(max(0, masterEnd)))"
        let anchorText = anchorSummary
        let title = annotation.displayTitle()

        HStack(spacing: 6) {
            Button {
                composite.selectAnnotation(annotation.id, seekToVisible: true)
            } label: {
                HStack(spacing: 6) {
                    leadingBadge
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("\(rangeText) · \(anchorText)")
                            .font(LuttyTheme.microFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .luttyFocusRing(isFocused, cornerRadius: LuttyTheme.fieldCornerRadius)
            .onKeyPress(.return) {
                composite.selectAnnotation(annotation.id, seekToVisible: true)
                return .handled
            }
            .onKeyPress(.space) {
                composite.selectAnnotation(annotation.id, seekToVisible: true)
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                composite.deleteAnnotation(id: annotation.id)
                return .handled
            }
            .accessibilityLabel(title)
            .accessibilityValue("\(rangeText), anchored to \(anchorText)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: Text("Delete")) {
                composite.deleteAnnotation(id: annotation.id)
            }
            .optionTooltip(
                title,
                detail: "Select this callout and jump the playhead to \(LuttyTimeFormat.tenths(max(0, masterStart)))."
            )

            LuttyIconButton(
                title: "Delete \(annotation.kind.title)",
                systemImage: "trash",
                detail: "Remove this callout. Remaining steps renumber automatically.",
                role: .destructive
            ) {
                composite.deleteAnnotation(id: annotation.id)
            }
            .accessibilityIdentifier("lutty.composite.annotations.delete.\(annotation.id)")
        }
        .background {
            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if annotation.kind == .step, let number = annotation.stepNumber {
            Text("\(number)")
                .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 18, height: 18)
                .background(LuttyTheme.elevated, in: Circle())
                .accessibilityHidden(true)
        } else {
            Image(systemName: annotation.kind == .highlight ? "rectangle.dashed" : "arrow.up.right")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
        }
    }

    private var anchorSummary: String {
        switch annotation.anchor {
        case .canvas:
            return "Canvas"
        case let .source(sourceID):
            if let source = composite.project.source(forID: sourceID) {
                return CompositeWorkspace.displayLabel(for: source)
            }
            return sourceID
        }
    }
}

/// Detail controls for the currently selected teaching annotation.
private struct CompositeAnnotationInspectorEditor: View {
    @ObservedObject var composite: CompositeWorkspace
    let annotation: CompositeAnnotation

    @Environment(\.self) private var environment

    private var anchorSelectionKey: String {
        switch annotation.anchor {
        case .canvas: "__canvas__"
        case let .source(sourceID): sourceID
        }
    }

    var body: some View {
        let visualSources = composite.project.sources.filter { $0.role.isVisual }
        let anchorChoices: [LuttyChoice<String>] = visualSources.map {
            LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0))
        } + [LuttyChoice("__canvas__", "Canvas (Fixed)")]

        let maxStart = max(10.0, composite.duration)
        let maxDuration = max(10.0, min(60.0, max(composite.duration, annotation.durationSeconds + 5.0)))

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if annotation.kind == .step, let number = annotation.stepNumber {
                LuttyValueRow("Step", value: "#\(number)")
                LuttyRowNote("Step numbers follow time order automatically.")
            }

            LuttyFormRow("Label", field: true) {
                TextField("Short label", text: Binding(
                    get: { annotation.label ?? "" },
                    set: { next in
                        composite.updateAnnotation(
                            id: annotation.id,
                            label: "Edit Annotation Label",
                            joining: "annotationLabel.\(annotation.id)"
                        ) { item in
                            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                            item.label = trimmed.isEmpty ? nil : next
                        }
                    }
                ))
                .accessibilityLabel("Callout label")
                .accessibilityIdentifier("lutty.composite.annotations.labelField")
            }

            LuttyPicker("Anchor", selection: Binding(
                get: { anchorSelectionKey },
                set: { nextKey in
                    let target: CompositeAnnotationAnchor = nextKey == "__canvas__"
                        ? .canvas
                        : .source(sourceID: nextKey)
                    composite.setAnnotationAnchor(id: annotation.id, to: target)
                }
            ), choices: anchorChoices)
            .optionTooltip(
                "Anchor",
                detail: "Pin to a source’s own picture and time, or fix to the output frame."
            )
            .accessibilityIdentifier("lutty.composite.annotations.anchorPicker")

            LuttyRowNote(
                annotation.anchor.isCanvas
                    ? "Fixed on the output canvas in master timeline time."
                    : "Stays on the same spot of this source through crop, zoom, layout, and trim. Moving targets aren’t tracked."
            )

            LuttySlider(
                title: "Start",
                value: Binding(
                    get: { annotation.startSeconds },
                    set: { nextStart in
                        let clamped = max(0, nextStart)
                        let currentDuration = max(CompositeAnnotation.minimumDurationSeconds, annotation.durationSeconds)
                        composite.previewAnnotation(id: annotation.id) { item in
                            item.startSeconds = clamped
                            item.endSeconds = clamped + currentDuration
                        }
                    }
                ),
                range: 0...maxStart,
                step: 0.1,
                readout: LuttyTimeFormat.tenths(annotation.startSeconds),
                onEditingChanged: { editing in
                    if !editing {
                        composite.commitPreviewedAnnotation(label: "Move \(annotation.kind.title) Timing")
                    }
                }
            )

            LuttySlider(
                title: "Duration",
                value: Binding(
                    get: { annotation.durationSeconds },
                    set: { nextDuration in
                        let clamped = max(CompositeAnnotation.minimumDurationSeconds, nextDuration)
                        composite.previewAnnotation(id: annotation.id) { item in
                            item.endSeconds = item.startSeconds + clamped
                        }
                    }
                ),
                range: CompositeAnnotation.minimumDurationSeconds...maxDuration,
                step: 0.1,
                readout: String(format: "%.1f s", annotation.durationSeconds),
                resetTo: CompositeAnnotation.defaultDurationSeconds,
                onEditingChanged: { editing in
                    if !editing {
                        composite.commitPreviewedAnnotation(label: "Resize \(annotation.kind.title) Duration")
                    }
                }
            )

            LuttySlider(
                title: "Fade in",
                value: Binding(
                    get: { annotation.fadeInSeconds },
                    set: { nextFade in
                        composite.previewAnnotation(id: annotation.id) { item in
                            item.fadeInSeconds = max(0, nextFade)
                        }
                    }
                ),
                range: 0...2.0,
                step: 0.05,
                readout: String(format: "%.2f s", annotation.fadeInSeconds),
                resetTo: CompositeAnnotation.defaultFadeSeconds,
                onEditingChanged: { editing in
                    if !editing {
                        composite.commitPreviewedAnnotation(label: "Change \(annotation.kind.title) Fade")
                    }
                }
            )

            LuttySlider(
                title: "Fade out",
                value: Binding(
                    get: { annotation.fadeOutSeconds },
                    set: { nextFade in
                        composite.previewAnnotation(id: annotation.id) { item in
                            item.fadeOutSeconds = max(0, nextFade)
                        }
                    }
                ),
                range: 0...2.0,
                step: 0.05,
                readout: String(format: "%.2f s", annotation.fadeOutSeconds),
                resetTo: CompositeAnnotation.defaultFadeSeconds,
                onEditingChanged: { editing in
                    if !editing {
                        composite.commitPreviewedAnnotation(label: "Change \(annotation.kind.title) Fade")
                    }
                }
            )

            VStack(alignment: .leading, spacing: 4) {
                LuttyFormRow("Colour", field: true) {
                    HStack(spacing: 6) {
                        ColorPicker("Colour", selection: Binding(
                            get: {
                                LuttyColorSwatchRow.color(
                                    fromHex: annotation.style.colorHex,
                                    fallback: LuttyTheme.accent
                                )
                            },
                            set: { picked in
                                let nextHex = hexString(from: picked)
                                composite.updateAnnotation(
                                    id: annotation.id,
                                    label: "Change \(annotation.kind.title) Colour",
                                    joining: "annotationColor.\(annotation.id)"
                                ) { item in
                                    item.style.colorHex = nextHex
                                    item.style.revision += 1
                                }
                            }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        .optionTooltip("Colour", detail: "Opens the Mac’s colour picker.")
                        Text(annotation.style.colorHex.uppercased())
                            .font(LuttyTheme.captionFont.monospaced())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
                LuttyColorSwatchRow(
                    presets: CompositeAnnotationStyle.suggestedHexes,
                    selectedHex: annotation.style.colorHex
                ) { chosen in
                    composite.updateAnnotation(
                        id: annotation.id,
                        label: "Change \(annotation.kind.title) Colour"
                    ) { item in
                        item.style.colorHex = chosen
                        item.style.revision += 1
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                LuttyIconButton(
                    title: "Delete \(annotation.kind.title)",
                    systemImage: "trash",
                    detail: "Remove this callout. Remaining steps renumber automatically.",
                    role: .destructive,
                    showsTitle: true
                ) {
                    composite.deleteAnnotation(id: annotation.id)
                }
                .accessibilityIdentifier("lutty.composite.annotations.deleteSelected")
            }
        }
    }

    private func hexString(from color: Color) -> String {
        let resolved = color.resolve(in: environment)
        let components = [resolved.red, resolved.green, resolved.blue].map {
            String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded()))
        }
        return "#" + components.joined()
    }
}
