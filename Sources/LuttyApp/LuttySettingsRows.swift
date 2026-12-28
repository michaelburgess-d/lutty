import LuttyCore
import SwiftUI

// MARK: - Settings Registry Row Chrome (Plan 96 UX-121, UX-122, UX-255)

/// Maps setting keys to their inline owning control for `Show Control` jumps (`UX-121`, `UX-255`).
enum LuttySettingControlMap {
    struct ControlHome {
        let tabName: String
        let destination: PaletteDestination?
        let sectionID: String?
        let scope: String
    }

    static func home(for key: String) -> ControlHome? {
        if key.hasPrefix("editing.brush.") {
            return ControlHome(tabName: "Styles", destination: .styleLayers, sectionID: nil, scope: "App")
        }
        if key.hasPrefix("editing.retouch.") {
            return ControlHome(tabName: "Picture", destination: .retouch, sectionID: nil, scope: "App")
        }
        if key.hasPrefix("editing.shotMatch.") {
            return ControlHome(tabName: "Styles", destination: .shotMatch, sectionID: nil, scope: "App")
        }
        switch key {
        case "editing.enhance.stillSteps", "editing.enhance.videoSteps":
            return ControlHome(tabName: "Enhance", destination: .folderEnhance, sectionID: nil, scope: "App")
        case "editing.styleAuto.method":
            return ControlHome(tabName: "Styles", destination: .sourceAuto, sectionID: nil, scope: "App")
        case "editing.crop.guide":
            return ControlHome(tabName: "Picture", destination: .cropPresets, sectionID: nil, scope: "App")
        case "editing.timeline.rippleDelete", "timeline.freezeFrame.defaultSeconds":
            return ControlHome(tabName: "Timeline", destination: nil, sectionID: "timeline", scope: "App")
        case "text.title.defaultDurationSeconds":
            return ControlHome(tabName: "Text", destination: .textLayers, sectionID: nil, scope: "App")
        case "media.placeNames.enabled":
            return ControlHome(tabName: "Settings › Privacy", destination: nil, sectionID: "settings.privacy.network", scope: "App")
        case "ai.cloud.enabled", "ai.openRouter.credentialSource":
            return ControlHome(tabName: "Settings › Cloud AI", destination: nil, sectionID: "settings.ai.account", scope: "App")
        case "ai.generation.defaultMode", "ai.generation.stripReferenceMetadata":
            return ControlHome(tabName: "Settings › Cloud AI", destination: nil, sectionID: "settings.ai.search", scope: "App")
        case "appearance.viewer.sdrViewingTransform":
            return ControlHome(tabName: "View menu", destination: nil, sectionID: nil, scope: "App")
        case "appearance.layout.showInspector":
            return ControlHome(tabName: "View menu", destination: nil, sectionID: nil, scope: "App")
        default:
            return nil
        }
    }

    @MainActor
    static func canJump(for key: String) -> Bool {
        guard let home = home(for: key) else { return false }
        return home.destination != nil || home.sectionID != nil
    }

    @MainActor
    static func jump(for key: String, workspace: Workspace) {
        guard let home = home(for: key) else { return }
        if let destination = home.destination, let page = destination.page {
            workspace.beginPaletteJump(destination, page: page)
        } else if let sectionID = home.sectionID {
            if sectionID.hasPrefix("settings.ai.") {
                workspace.requestedSettingsSection = .ai
                workspace.page = .settings
                workspace.showLayoutRegion(.inspector)
                LuttySectionRegistry.open(sectionID)
            } else if sectionID.hasPrefix("settings.privacy.") {
                workspace.requestedSettingsSection = .privacy
                workspace.page = .settings
                workspace.showLayoutRegion(.inspector)
                LuttySectionRegistry.open(sectionID)
            } else {
                workspace.openInspectorSection(sectionID)
            }
        }
    }
}

/// Retained as a quiet no-op compatibility view (Plan 100): the active `↺` reset button is the single signal
/// that a setting differs from default, eliminating redundant 6 pt dots on every overridden row.
struct LuttySettingOverriddenDot: View {
    let isOverridden: Bool

    var body: some View {
        EmptyView()
    }
}

/// Inline per-row `↺` reset button for Settings rows (`UXP-7`, `UX-122`, Plan 100).
/// Renders `LuttyResetButton` only when overridden; reserves a quiet `24 × 24` clear spacer at default so
/// controls stay horizontally aligned with zero dimmed ghost glyphs.
struct LuttySettingRowResetButton: View {
    let title: String
    let isOverridden: Bool
    let defaultLabel: String
    let action: () -> Void

    var body: some View {
        if isOverridden {
            LuttyResetButton(
                title: title,
                target: defaultLabel,
                undoable: false,
                width: 24,
                height: 24,
                action: action
            )
        } else {
            Color.clear
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }
}

/// Tracks one-time `.appliesToNewEdits` confirmation notes (`UX-255`) without `@State`.
@MainActor
final class SettingAppliesToNoteState: ObservableObject {
    private static var shownKeys: Set<String> = []
    @Published var showingConfirmation = false

    func triggerOnce(for descriptor: SettingDescriptor?) {
        guard let descriptor, descriptor.flags.contains(.appliesToNewEdits) else { return }
        guard Self.shownKeys.insert(descriptor.key).inserted else { return }
        showingConfirmation = true
    }
}

/// Post-change `.appliesToNewEdits` confirmation banner (`UX-255`) and shared tooltip-detail builder (Plan 100).
/// Pre-edit flags (`Needs restart`, `Uses network`, `Downloads a model`) and scope/applies-to notes live in the
/// row's `.optionTooltip(...)` detail instead of stacking permanent caption noise under every Settings row.
struct LuttySettingFlagsCaption: View {
    let descriptor: SettingDescriptor?
    var showingAppliesToConfirmation = false
    var onShowControl: (() -> Void)? = nil

    static func tooltipDetail(base: String?, descriptor: SettingDescriptor?, scope: String? = nil) -> String {
        var parts: [String] = []
        let primary = base?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let primary, !primary.isEmpty {
            parts.append(primary)
        } else if let summary = descriptor?.summary.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            parts.append(summary)
        }
        var notes: [String] = []
        if let scope, !scope.isEmpty, scope != "App" {
            notes.append("Scope: \(scope)")
        }
        if let descriptor {
            if descriptor.flags.contains(.needsRestart) { notes.append("Needs restart") }
            if descriptor.flags.contains(.usesNetwork) { notes.append("Uses network") }
            if descriptor.flags.contains(.requiresDownload) { notes.append("Downloads a model") }
            if let note = descriptor.effectiveAppliesToNote, !note.isEmpty {
                notes.append(note)
            } else if descriptor.flags.contains(.appliesToNewEdits) {
                notes.append("Applies to new edits — existing edits stay unchanged.")
            }
        }
        if !notes.isEmpty {
            parts.append(notes.joined(separator: " · "))
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        if showingAppliesToConfirmation, let descriptor {
            let tabName = LuttySettingControlMap.home(for: descriptor.key)?.tabName
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(tabName.map { "Existing edits are unchanged. To update a file, change it in \($0)." }
                     ?? "Existing edits are unchanged.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                if let onShowControl {
                    Button("Show Control", action: onShowControl)
                        .buttonStyle(LuttyLinkButtonStyle())
                }
            }
        }
    }
}

/// Toggle row backed by `SettingsRegistry` metadata (`title`, `summary`, inline `↺` reset when overridden,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingToggleRow: View {
    let key: String
    @Binding var isOn: Bool
    var title: String? = nil
    var tooltipTitle: String? = nil
    var detail: String? = nil
    var caption: String? = nil
    var isOverriddenOverride: Bool? = nil
    var onReset: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let watchedBinding = Binding<Bool>(
            get: { isOn },
            set: { next in
                if next != isOn {
                    isOn = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LuttyToggleRow(
                    title: resolvedTitle,
                    isOn: watchedBinding,
                    tooltipTitle: tooltipTitle ?? resolvedTitle,
                    detail: resolvedDetail.isEmpty ? nil : resolvedDetail,
                    caption: nil
                )
                Spacer(minLength: 4)
                LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                    if let onReset {
                        onReset()
                    } else {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            if let caption, !caption.isEmpty {
                LuttyRowNote(caption)
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Picker row backed by `SettingsRegistry` metadata (`title`, `summary`, inline `↺` reset when overridden,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingPickerRow<Value: Hashable>: View {
    let key: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    var title: String? = nil
    var detail: String? = nil
    var showsTitle = true
    var isOverriddenOverride: Bool? = nil
    var onReset: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let watchedBinding = Binding<Value>(
            get: { selection },
            set: { next in
                if next != selection {
                    selection = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices, showsTitle: showsTitle)
                Group {
                    if !resolvedDetail.isEmpty {
                        picker.optionTooltip(resolvedTitle, detail: resolvedDetail)
                    } else {
                        picker
                    }
                }
                LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                    if let onReset {
                        onReset()
                    } else {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Slider row backed by `SettingsRegistry` metadata (`doubleSliderSpec`, `title`, `summary`, inline `↺` reset,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingSliderRow: View {
    let key: String
    @Binding var value: Double
    var fallbackRange: ClosedRange<Double> = 0...1
    var fallbackStep: Double? = nil
    var fallbackResetTo: Double? = nil
    var title: String? = nil
    var detail: String? = nil
    var accessibilityTitle: String? = nil
    var isOverriddenOverride: Bool? = nil
    let readout: (Double) -> String

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let spec = descriptor?.doubleSliderSpec
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let resolvedReset = spec?.defaultValue ?? fallbackResetTo
        let defaultLabel = resolvedReset.map(readout)
        let watchedBinding = Binding<Double>(
            get: { value },
            set: { next in
                if next != value {
                    value = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            let slider = LuttySlider(
                title: resolvedTitle,
                value: watchedBinding,
                range: spec?.range ?? fallbackRange,
                step: spec?.step ?? fallbackStep,
                readout: readout(value),
                resetTo: resolvedReset,
                accessibilityTitle: accessibilityTitle,
                isOverridden: overridden,
                defaultLabel: defaultLabel
            )
            Group {
                if !resolvedDetail.isEmpty {
                    slider.optionTooltip(resolvedTitle, detail: resolvedDetail)
                } else {
                    slider
                }
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Integer stepper/picker row backed by `SettingsRegistry` metadata (`UX-122`).
struct LuttySettingIntRow: View {
    let key: String
    @Binding var value: Int
    var fallbackRange: ClosedRange<Int> = 0...100
    var fallbackStep: Int = 1
    var title: String? = nil
    var detail: String? = nil
    var unit: String? = nil
    var choices: [LuttyChoice<Int>]? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    /// Shared MB/GB picker choice builder for disk-cache settings (`cache.preview.maxMB`, `cache.mkv.maxMB`,
    /// `cache.analysis.maxMB`), ensuring the current value is always represented even when customised via CLI.
    static func cacheSizeChoices(
        current: Int,
        presets: [Int],
        zeroLabel: String? = nil,
        sortInsertedCurrent: Bool = true
    ) -> [LuttyChoice<Int>] {
        var values = presets
        if !values.contains(current) {
            if sortInsertedCurrent {
                values.append(current)
                values.sort()
            } else {
                values.insert(current, at: 0)
            }
        }
        return values.map { mb in
            let label: String
            if let zeroLabel, mb == 0 {
                label = zeroLabel
            } else if mb >= 1024 && mb % 1024 == 0 {
                label = "\(mb / 1024) GB"
            } else {
                label = "\(mb) MB"
            }
            return LuttyChoice(mb, label)
        }
    }

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
        let overridden = settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let bounds: (range: ClosedRange<Int>, unit: String?) = {
            if case .int(let minVal, let maxVal, _, let descUnit) = descriptor?.kind {
                return (minVal...maxVal, unit ?? descUnit)
            }
            return (fallbackRange, unit)
        }()
        let watchedBinding = Binding<Int>(
            get: { value },
            set: { next in
                let clamped = min(bounds.range.upperBound, max(bounds.range.lowerBound, next))
                if clamped != value {
                    value = clamped
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        let readoutText: String = {
            if key == "cache.analysis.maxMB", value == 0 {
                return "No limit"
            }
            if bounds.unit == "MB", value >= 1024, value % 1024 == 0 {
                return "\(value / 1024) GB"
            }
            if let suffix = bounds.unit, !suffix.isEmpty {
                return "\(value) \(suffix)"
            }
            return "\(value)"
        }()

        VStack(alignment: .leading, spacing: 4) {
            if let choices, !choices.isEmpty {
                HStack(spacing: 4) {
                    let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices)
                    Group {
                        if !resolvedDetail.isEmpty {
                            picker.optionTooltip(resolvedTitle, detail: resolvedDetail)
                        } else {
                            picker
                        }
                    }
                    LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Text(resolvedTitle)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(readoutText)
                        .font(LuttyTheme.secondaryFont)
                        .monospacedDigit()
                        .foregroundStyle(LuttyTheme.secondary)
                    Stepper("", value: watchedBinding, in: bounds.range, step: fallbackStep)
                        .labelsHidden()
                        .controlSize(.small)
                        .accessibilityLabel(resolvedTitle)
                        .accessibilityValue(readoutText)
                    LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
                .frame(minHeight: LuttyTheme.formRowHeight)
                .optionTooltip(resolvedTitle, detail: resolvedDetail)
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Read-only preference home link row (`UX-121`, `UX-125`): shows current value, optional inline reset when
/// overridden, and a `Show Control` jump to the inline control that owns it. Scope and registry flags live in
/// the row's `.optionTooltip(...)` detail.
struct LuttySettingLinkRow: View {
    let key: String
    let title: String
    let valueText: String
    var scope: String = "App"
    var caption: String? = nil
    var showControlTitle: String = "Show Control"
    var allowReset = true
    var onShowControl: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let overridden = settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let tooltipDetail = LuttySettingFlagsCaption.tooltipDetail(base: caption, descriptor: descriptor, scope: scope)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(LuttyTheme.bodyFont)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(valueText)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if let onShowControl {
                    Button(showControlTitle, action: onShowControl)
                        .buttonStyle(LuttyLinkButtonStyle())
                }
                if allowReset {
                    LuttySettingRowResetButton(title: title, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            if let caption, !caption.isEmpty {
                LuttyRowNote(caption)
            }
            LuttySettingFlagsCaption(descriptor: descriptor)
        }
        .optionTooltip(title, detail: tooltipDetail)
        .accessibilityElement(children: .contain)
        .paletteSettingTarget(key)
    }
}

/// A setting that chooses between a few ways to behave, with what the current choice does written below it.
struct LuttyChoiceSettingRow: View {
    let key: String

    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        if let descriptor = SettingsRegistry.descriptor(for: key) {
            VStack(alignment: .leading, spacing: 4) {
                LuttyRegistrySettingRow(descriptor: descriptor)
                if let summary = chosenSummary(descriptor) {
                    LuttyRowNote(summary)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.settings.\(key)")
        }
    }

    private func chosenSummary(_ descriptor: SettingDescriptor) -> String? {
        let chosen = settings.value(forKey: key)?.stringValue
        return descriptor.choices?.first { $0.value == chosen }?.summary
    }
}

/// Generic registry-driven row for any `SettingDescriptor` in `SettingsRegistry.all` (`UX-119`, `UX-122`).
/// Used both in cross-section Search / `"Changed only"` results and for dynamically surfaced Advanced descriptors.
struct LuttyRegistrySettingRow: View {
    let descriptor: SettingDescriptor
    var breadcrumb: String? = nil
    var onOpenOwningSection: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var textState = TextDraftState()

    @MainActor
    private final class TextDraftState: ObservableObject {
        @Published var draft = ""
        @Published var loaded = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let breadcrumb, !breadcrumb.isEmpty {
                HStack(spacing: 6) {
                    Text(breadcrumb)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    if let onOpenOwningSection {
                        Button("Open Section", action: onOpenOwningSection)
                            .buttonStyle(LuttyLinkButtonStyle())
                    }
                }
            }
            controlBody
        }
    }

    @ViewBuilder
    private var controlBody: some View {
        let key = descriptor.key
        switch descriptor.kind {
        case .bool:
            boolControl(key: key)
        case .choice(let choices):
            choiceControl(key: key, choices: choices)
        case .int(let minVal, let maxVal, let allowed, let unit):
            intControl(key: key, minVal: minVal, maxVal: maxVal, allowed: allowed, unit: unit)
        case .double(let minVal, let maxVal, let step, _):
            doubleControl(key: key, minVal: minVal, maxVal: maxVal, step: step)
        case .string, .optionalString:
            stringControl(key: key)
        case .stringList:
            stringListControl(key: key)
        }
    }

    @ViewBuilder
    private func boolControl(key: String) -> some View {
        if key == "appearance.layout.showInspector" || key == "editing.timeline.rippleDelete" {
            let current = settings.formattedValue(for: descriptor)
            let hint = key == "appearance.layout.showInspector"
                ? "Hide with View › Hide Inspector (\(settings.shortcuts.bindings(for: .toggleInspector).first?.display ?? "⌥⌘I"))."
                : "Change directly on the Timeline toolbar."
            LuttySettingLinkRow(
                key: key,
                title: descriptor.title,
                valueText: current,
                scope: "App",
                caption: hint,
                allowReset: key != "appearance.layout.showInspector",
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        } else {
            let binding = Binding<Bool>(
                get: { settings.value(forKey: key)?.boolValue ?? descriptor.defaultValue.boolValue ?? false },
                set: { newValue in
                    if key == ArrivalDraftController.SettingKeys.photos {
                        workspace.cameraDesk.arrivalDrafts.setPhotosEnabled(newValue)
                    } else {
                        _ = try? settings.setValue(.bool(newValue), forKey: key)
                    }
                }
            )
            LuttySettingToggleRow(key: key, isOn: binding)
        }
    }

    @ViewBuilder
    private func choiceControl(key: String, choices: [SettingChoice]) -> some View {
        if key == "editing.crop.guide" || key == "appearance.viewer.sdrViewingTransform" || key == "ai.openRouter.credentialSource" {
            let current = settings.formattedValue(for: descriptor)
            let caption: String = switch key {
            case "editing.crop.guide": "Change directly in Picture › Crop & Framing."
            case "appearance.viewer.sdrViewingTransform": "Change from View › SDR Viewing."
            case "ai.openRouter.credentialSource": "Add or change your OpenRouter key in Settings › Cloud AI."
            default: descriptor.summary
            }
            LuttySettingLinkRow(
                key: key,
                title: descriptor.title,
                valueText: current,
                scope: "App",
                caption: caption,
                allowReset: key != "ai.openRouter.credentialSource",
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        } else {
            let binding = Binding<String>(
                get: { settings.value(forKey: key)?.stringValue ?? descriptor.defaultValue.stringValue ?? choices.first?.value ?? "" },
                set: { _ = try? settings.setValue(.string($0), forKey: key) }
            )
            LuttySettingPickerRow(
                key: key,
                selection: binding,
                choices: choices.map { LuttyChoice($0.value, $0.title) }
                    + savedPresetChoices(key: key, current: binding.wrappedValue)
            )
        }
    }

    /// The export presets the person saved, for the settings that also take one of those.
    private func savedPresetChoices(key: String, current: String) -> [LuttyChoice<String>] {
        guard let prefix = descriptor.openChoicePrefix else { return [] }
        let kind: ExportMediaKind = key == FirstExportPreset.videoSettingKey ? .video : .photo
        let saved = workspace.userExportPresets.filter { $0.mediaKind == kind }
        var choices = saved.map { LuttyChoice($0.id, $0.name) }
        if current.hasPrefix(prefix), !saved.contains(where: { $0.id == current }) {
            choices.append(LuttyChoice(current, "Deleted preset (uses Original)"))
        }
        return choices
    }

    private func intControl(key: String, minVal: Int, maxVal: Int, allowed: [Int]?, unit: String?) -> some View {
        let binding = Binding<Int>(
            get: { settings.value(forKey: key)?.intValue ?? descriptor.defaultValue.intValue ?? minVal },
            set: { _ = try? settings.setValue(.int($0), forKey: key) }
        )
        let pickerChoices: [LuttyChoice<Int>]? = {
            if let allowed, !allowed.isEmpty {
                return allowed.map { LuttyChoice($0, "\($0)") }
            }
            if unit == "MB" {
                let presets = (key == "cache.analysis.maxMB"
                    ? [1024, 2048, 4096, 8192, 0]
                    : [512, 1024, 2048, 4096, 8192, 10240, 16384, 32768, 65536])
                    .filter { (minVal...maxVal).contains($0) }
                if !presets.isEmpty {
                    return LuttySettingIntRow.cacheSizeChoices(
                        current: binding.wrappedValue,
                        presets: presets,
                        zeroLabel: key == "cache.analysis.maxMB" ? "No limit" : nil,
                        sortInsertedCurrent: false
                    )
                }
            }
            return nil
        }()
        let step: Int = (maxVal - minVal) >= 500 ? 50 : ((maxVal - minVal) >= 100 ? 10 : 1)
        return LuttySettingIntRow(
            key: key,
            value: binding,
            fallbackRange: minVal...maxVal,
            fallbackStep: step,
            unit: unit,
            choices: pickerChoices
        )
    }

    private func doubleControl(key: String, minVal: Double, maxVal: Double, step: Double?) -> some View {
        let binding = Binding<Double>(
            get: { settings.value(forKey: key)?.doubleValue ?? descriptor.defaultValue.doubleValue ?? minVal },
            set: { _ = try? settings.setValue(.double($0), forKey: key) }
        )
        return LuttySettingSliderRow(
            key: key,
            value: binding,
            fallbackRange: minVal...maxVal,
            fallbackStep: step,
            fallbackResetTo: descriptor.defaultValue.doubleValue
        ) { val in
            LuttySettings.formatSettingValue(.double(val), descriptor: descriptor)
        }
    }

    private func stringControl(key: String) -> some View {
        let overridden = settings.isOverridden(key)
        let defaultText = LuttySettings.formatSettingValue(descriptor.defaultValue, descriptor: descriptor)
        let currentText = settings.value(forKey: key)?.optionalStringValue ?? ""
        let tooltipDetail = LuttySettingFlagsCaption.tooltipDetail(base: nil, descriptor: descriptor)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(descriptor.title)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                TextField(defaultText, text: $textState.draft)
                    .frame(maxWidth: 160)
                    .onSubmit {
                        let trimmed = textState.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if case .optionalString = descriptor.kind {
                            _ = try? settings.setValue(trimmed.isEmpty ? .null : .string(trimmed), forKey: key)
                        } else {
                            _ = try? settings.setValue(.string(textState.draft), forKey: key)
                        }
                    }
                LuttySettingRowResetButton(title: descriptor.title, isOverridden: overridden, defaultLabel: defaultText) {
                    _ = try? settings.reset(key: key)
                    textState.draft = settings.value(forKey: key)?.optionalStringValue ?? ""
                }
            }
            LuttySettingFlagsCaption(descriptor: descriptor)
        }
        .optionTooltip(descriptor.title, detail: tooltipDetail)
        .onAppear {
            if !textState.loaded {
                textState.draft = currentText
                textState.loaded = true
            }
        }
        .onChange(of: currentText) { _, next in
            if textState.draft != next { textState.draft = next }
        }
        .paletteSettingTarget(key)
    }

    private func stringListControl(key: String) -> some View {
        let current = settings.formattedValue(for: descriptor)
        return LuttySettingLinkRow(
            key: key,
            title: descriptor.title,
            valueText: current,
            scope: "App",
            caption: descriptor.summary,
            showControlTitle: "Edit",
            allowReset: true,
            onShowControl: onOpenOwningSection
        )
    }
}
