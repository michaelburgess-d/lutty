import Foundation
import LuttyCore
import SwiftUI
import LuttyWorkflow
import LuttyDesignSystem

/// Local-draft text field that preserves raw in-progress user typing (such as trailing commas,
/// leading dots, or temporary empty values) while focused and commits normalized values on submit
/// or focus loss. Uses `@StateObject` rather than `@State` for CLT compatibility (no `SwiftUIMacros`).
package struct CommitTextField: View {
    @MainActor private final class DraftState: ObservableObject {
        @Published var text: String
        init(text: String) { self.text = text }
    }

    package let placeholder: String
    package let value: String
    package var disabled: Bool = false
    package var font: Font = LuttyTheme.secondaryFont
    package var externalFocus: FocusState<Bool>.Binding? = nil
    package let onCommit: (String) -> Void

    @StateObject private var draft: DraftState
    @FocusState private var localFocused: Bool

    package init(
        _ placeholder: String,
        value: String,
        disabled: Bool = false,
        font: Font = LuttyTheme.secondaryFont,
        externalFocus: FocusState<Bool>.Binding? = nil,
        onCommit: @escaping (String) -> Void
    ) {
        self.placeholder = placeholder
        self.value = value
        self.disabled = disabled
        self.font = font
        self.externalFocus = externalFocus
        self.onCommit = onCommit
        _draft = StateObject(wrappedValue: DraftState(text: value))
    }

    private var isFocused: Bool {
        externalFocus?.wrappedValue ?? localFocused
    }

    package var body: some View {
        Group {
            if let externalFocus {
                TextField(placeholder, text: $draft.text)
                    .focused(externalFocus)
            } else {
                TextField(placeholder, text: $draft.text)
                    .focused($localFocused)
            }
        }
        .textFieldStyle(.roundedBorder)
        .font(font)
        .disabled(disabled)
        .onSubmit {
            commit()
        }
        .onChange(of: isFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                commit()
            }
        }
        .onChange(of: value) { _, newValue in
            if !isFocused && draft.text != newValue {
                draft.text = newValue
            }
        }
    }

    private func commit() {
        onCommit(draft.text)
        Task { @MainActor in
            if !isFocused && draft.text != value {
                draft.text = value
            }
        }
    }
}

/// Visual recursive sentence builder for `WorkflowCondition` sized for the 378 pt right inspector (`UX-241`).
/// Covers all 5 Plan 63 predicate categories (36 predicates), renders plain-English sentence rows under
/// "Match all/any/none of these", shows per-row `✓`/`✕` indicators with explicit VoiceOver labels,
/// flags analysis-dependent fields ("Needs analysis"), and displays a live current-file evaluation readout.
package struct WorkflowConditionBuilder: View {
    @Binding package var condition: WorkflowCondition
    package let sampleContext: WorkflowMediaContext?
    package var currentLibraryFilter: LibraryFilter? = nil
    package var editable: Bool = true
    package var trueOutcome: String = "True (goes to the True branch)"
    package var falseOutcome: String = "False (goes to the False branch)"
    package var scanProgressNotice: String? = nil
    package var showsLiveEvaluation: Bool = true

    package var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            WorkflowConditionNodeEditor(
                condition: $condition,
                depth: 1,
                totalPredicates: condition.leafPredicateCount,
                sampleContext: sampleContext,
                currentLibraryFilter: currentLibraryFilter,
                editable: editable,
                onDelete: nil
            )
            if showsLiveEvaluation, let sampleContext {
                livePreviewRow(for: sampleContext)
            }
            if let scanProgressNotice {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(scanProgressNotice)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .accessibilityIdentifier("lutty.workflows.conditionScanProgress")
            }
        }
    }

    private func livePreviewRow(for context: WorkflowMediaContext) -> some View {
        let evaluation = condition.evaluate(against: context)
        let summaryLine = condition.liveEvaluationSummary(
            for: context,
            trueOutcome: trueOutcome,
            falseOutcome: falseOutcome
        )
        let statusIcon: String
        let statusColor: Color
        let statusSymbolText: String
        let accessibilityResult: String
        if evaluation.matched {
            statusIcon = "checkmark.circle.fill"
            statusColor = LuttyTheme.success
            statusSymbolText = "✓"
            accessibilityResult = "True"
        } else if evaluation.missingValue {
            statusIcon = "circle.dashed"
            statusColor = LuttyTheme.warning
            statusSymbolText = "✕"
            accessibilityResult = "Unavailable, evaluates to False"
        } else {
            statusIcon = "xmark.circle.fill"
            statusColor = LuttyTheme.warning
            statusSymbolText = "✕"
            accessibilityResult = "False"
        }

        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: statusIcon)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(statusColor)
                .accessibilityHidden(true)
            Text(summaryLine)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(statusColor.opacity(0.08))
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .strokeBorder(statusColor.opacity(0.28), lineWidth: 1)
                }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Current file evaluation (\(statusSymbolText), \(accessibilityResult))")
        .accessibilityValue(summaryLine)
        .accessibilityIdentifier("lutty.workflows.conditionLiveEval")
    }

    package init(
        condition: Binding<WorkflowCondition>,
        sampleContext: WorkflowMediaContext?,
        currentLibraryFilter: LibraryFilter? = nil,
        editable: Bool = true,
        trueOutcome: String = "True (goes to the True branch)",
        falseOutcome: String = "False (goes to the False branch)",
        scanProgressNotice: String? = nil,
        showsLiveEvaluation: Bool = true
    ) {
        self._condition = condition
        self.sampleContext = sampleContext
        self.currentLibraryFilter = currentLibraryFilter
        self.editable = editable
        self.trueOutcome = trueOutcome
        self.falseOutcome = falseOutcome
        self.scanProgressNotice = scanProgressNotice
        self.showsLiveEvaluation = showsLiveEvaluation
    }
}

// MARK: - Recursive Condition Node Editor

private enum ConditionCombinator: String, CaseIterable, Identifiable {
    case all, any, not
    var id: Self { self }
    var title: String {
        switch self {
        case .all: WorkflowCondition.allGroupHeader
        case .any: WorkflowCondition.anyGroupHeader
        case .not: WorkflowCondition.noneGroupHeader
        }
    }
}

private struct WorkflowConditionNodeEditor: View {
    @Binding var condition: WorkflowCondition
    let depth: Int
    let totalPredicates: Int
    let sampleContext: WorkflowMediaContext?
    let currentLibraryFilter: LibraryFilter?
    let editable: Bool
    let onDelete: (() -> Void)?

    private var canAddPredicate: Bool {
        editable && totalPredicates < WorkflowCondition.maxPredicates
    }

    private var canAddGroup: Bool {
        editable && depth + 1 < WorkflowCondition.maxDepth && totalPredicates < WorkflowCondition.maxPredicates
    }

    private var canSwitchToNot: Bool {
        switch condition {
        case .all(let list), .any(let list):
            return list.count <= 1 || condition.canWrapInNot(atDepth: depth)
        case .not:
            return true
        case .predicate:
            return condition.canWrapInNot(atDepth: depth)
        }
    }

    private var liveGroupChildren: [WorkflowCondition] {
        switch condition {
        case .all(let list), .any(let list): return list
        default: return []
        }
    }

    var body: some View {
        switch condition {
        case .predicate:
            VStack(alignment: .leading, spacing: 6) {
                if depth == 1 && editable {
                    HStack(spacing: 6) {
                        Text(WorkflowCondition.allGroupHeader)
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer(minLength: 0)
                        Button {
                            condition = .all([condition, .predicate(.orientation(.equals, .portrait))])
                        } label: {
                            Label("Add Rule", systemImage: "plus")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .disabled(!canAddPredicate)

                        Button {
                            guard condition.canWrapInNot(atDepth: depth) else { return }
                            condition = .not(condition)
                        } label: {
                            Text("Match none")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.secondary)
                        .disabled(!condition.canWrapInNot(atDepth: depth))
                    }
                }
                WorkflowPredicateRow(
                    predicate: Binding(
                        get: {
                            if case .predicate(let p) = condition { return p }
                            return .mediaKind(.equals, .video)
                        },
                        set: { condition = .predicate($0) }
                    ),
                    sampleContext: sampleContext,
                    currentLibraryFilter: currentLibraryFilter,
                    editable: editable,
                    onDelete: onDelete
                )
            }

        case .all(let children):
            groupView(combinator: .all, children: children)

        case .any(let children):
            groupView(combinator: .any, children: children)

        case .not(let inner):
            conditionGroupContainer {
                HStack(spacing: 6) {
                    combinatorMenu(current: .not)
                    Spacer(minLength: 0)
                    if editable {
                        Button {
                            condition = inner
                        } label: {
                            Text("Unwrap")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if let onDelete, editable {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(minWidth: 24, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete condition group")
                        .optionTooltip("Delete Condition Group", detail: "Remove this negated condition group from the workflow.")
                    }
                }
                WorkflowConditionNodeEditor(
                    condition: Binding(
                        get: {
                            if case .not(let c) = condition { return c }
                            return inner
                        },
                        set: { condition = .not($0) }
                    ),
                    depth: depth + 1,
                    totalPredicates: totalPredicates,
                    sampleContext: sampleContext,
                    currentLibraryFilter: currentLibraryFilter,
                    editable: editable,
                    onDelete: nil
                )
            }
        }
    }

    @ViewBuilder
    private func conditionGroupContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let stack = VStack(alignment: .leading, spacing: 6, content: content)
        if depth == 1 {
            stack
                .padding(LuttyTheme.rowSpacing)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        } else {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(width: 2)
                    .accessibilityHidden(true)
                stack
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 4)
            .padding(.vertical, 2)
        }
    }

    private func groupView(combinator: ConditionCombinator, children: [WorkflowCondition]) -> some View {
        conditionGroupContainer {
            HStack(spacing: 6) {
                combinatorMenu(current: combinator)
                Spacer(minLength: 0)
                if editable {
                    Button {
                        var updated = liveGroupChildren
                        updated.append(.predicate(.mediaKind(.equals, .video)))
                        condition = combinator == .all ? .all(updated) : .any(updated)
                    } label: {
                        Label("Rule", systemImage: "plus")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAddPredicate)

                    Button {
                        var updated = liveGroupChildren
                        updated.append(.any([.predicate(.orientation(.equals, .portrait))]))
                        condition = combinator == .all ? .all(updated) : .any(updated)
                    } label: {
                        Label("Group", systemImage: "square.stack")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAddGroup)

                    if let onDelete {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(minWidth: 24, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete group")
                        .optionTooltip("Delete Group", detail: "Remove this condition group and its rules.")
                    }
                }
            }

            ForEach(Array(children.indices), id: \.self) { idx in
                if idx > 0 {
                    LuttyDivider().opacity(0.6)
                }
                WorkflowConditionNodeEditor(
                    condition: Binding(
                        get: {
                            let list = liveGroupChildren
                            return list.indices.contains(idx) ? list[idx] : .predicate(.mediaKind(.equals, .video))
                        },
                        set: { newValue in
                            var list = liveGroupChildren
                            guard list.indices.contains(idx) else { return }
                            list[idx] = newValue
                            condition = combinator == .all ? .all(list) : .any(list)
                        }
                    ),
                    depth: depth + 1,
                    totalPredicates: totalPredicates,
                    sampleContext: sampleContext,
                    currentLibraryFilter: currentLibraryFilter,
                    editable: editable,
                    onDelete: children.count > 1 ? {
                        var list = liveGroupChildren
                        guard list.indices.contains(idx), list.count > 1 else { return }
                        list.remove(at: idx)
                        if list.count == 1 && depth > 1 {
                            condition = list[0]
                        } else {
                            condition = combinator == .all ? .all(list) : .any(list)
                        }
                    } : nil
                )
            }
        }
    }

    private func combinatorMenu(current: ConditionCombinator) -> some View {
        Menu {
            ForEach(ConditionCombinator.allCases) { target in
                Button {
                    switchCombinator(to: target)
                } label: {
                    if target == current {
                        Label(target.title, systemImage: "checkmark")
                    } else {
                        Text(target.title)
                    }
                }
                .disabled(target == .not && !canSwitchToNot)
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.title)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.badgeCornerRadius) }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!editable)
    }

    private func switchCombinator(to target: ConditionCombinator) {
        switch (condition, target) {
        case (.all(let list), .any):
            condition = .any(list)
        case (.any(let list), .all):
            condition = .all(list)
        case (.all(let list), .not):
            if list.count == 1 {
                condition = .not(list[0])
            } else if condition.canWrapInNot(atDepth: depth) {
                condition = .not(.all(list))
            }
        case (.any(let list), .not):
            if list.count == 1 {
                condition = .not(list[0])
            } else if condition.canWrapInNot(atDepth: depth) {
                condition = .not(.any(list))
            }
        case (.not(let inner), .all):
            if case .all = inner { condition = inner } else { condition = .all([inner]) }
        case (.not(let inner), .any):
            if case .any = inner { condition = inner } else { condition = .any([inner]) }
        default:
            break
        }
    }
}

// MARK: - Predicate Field Catalog (All 5 Categories / 36 Predicates)

private enum PredicateCategory: String, CaseIterable, Identifiable {
    case mediaKindAndFormat = "Media Kind & Format"
    case geometryAndTiming = "Geometry & Timing"
    case metadataAndFilters = "Metadata"
    case audioAndAnalysis = "Audio & Analysis"
    case editState = "Edit State"

    var id: Self { self }

    var fields: [PredicateField] {
        PredicateField.allCases.filter { $0.category == self }
    }
}

private enum PredicateField: String, CaseIterable, Identifiable {
    // 1. Media Kind & Format
    case mediaKind, isRAW, fileExtension, videoCodec, hasAlpha, dynamicRange
    // 2. Geometry & Timing
    case orientation, aspectRatio, width, height, longEdge, duration, frameRate
    // 3. Metadata & Filters
    case filename, folderName, cameraMake, cameraModel, lens, iso, captureDate, hasGPS, placeName, libraryFilter
    // 4. Audio & Analysis
    case hasAudio, hasSpeech, integratedLoudnessLUFS, cullMark, isBestInBurst, cullQualityScore, momentsCount
    // 5. Edit State
    case isEdited, hasStyle, hasCrop, hasTimelineEdits, hasRetouch, hasSmartMask

    var id: Self { self }

    var category: PredicateCategory {
        switch self {
        case .mediaKind, .isRAW, .fileExtension, .videoCodec, .hasAlpha, .dynamicRange:
            .mediaKindAndFormat
        case .orientation, .aspectRatio, .width, .height, .longEdge, .duration, .frameRate:
            .geometryAndTiming
        case .filename, .folderName, .cameraMake, .cameraModel, .lens, .iso, .captureDate, .hasGPS, .placeName, .libraryFilter:
            .metadataAndFilters
        case .hasAudio, .hasSpeech, .integratedLoudnessLUFS, .cullMark, .isBestInBurst, .cullQualityScore, .momentsCount:
            .audioAndAnalysis
        case .isEdited, .hasStyle, .hasCrop, .hasTimelineEdits, .hasRetouch, .hasSmartMask:
            .editState
        }
    }

    var title: String {
        switch self {
        case .mediaKind: "Media Kind"
        case .isRAW: "Is RAW"
        case .fileExtension: "File Extension"
        case .videoCodec: "Video Codec"
        case .hasAlpha: "Has Alpha"
        case .dynamicRange: "Input Profile"
        case .orientation: "Orientation"
        case .aspectRatio: "Aspect Ratio"
        case .width: "Width"
        case .height: "Height"
        case .longEdge: "Long Edge"
        case .duration: "Duration"
        case .frameRate: "Frame Rate"
        case .filename: "Filename"
        case .folderName: "Folder Name"
        case .cameraMake: "Camera Make"
        case .cameraModel: "Camera Model"
        case .lens: "Lens"
        case .iso: "ISO"
        case .captureDate: "Capture Date"
        case .hasGPS: "Has GPS"
        case .placeName: "Place Name"
        case .libraryFilter: "Library Filter"
        case .hasAudio: "Has Audio"
        case .hasSpeech: "Has Speech"
        case .integratedLoudnessLUFS: "Audio Loudness"
        case .cullMark: "Cull Mark"
        case .isBestInBurst: "Best in Burst"
        case .cullQualityScore: "Score"
        case .momentsCount: "Moments Count"
        case .isEdited: "Is Edited"
        case .hasStyle: "Has Style"
        case .hasCrop: "Has Crop"
        case .hasTimelineEdits: "Has Timeline Edits"
        case .hasRetouch: "Has Retouch"
        case .hasSmartMask: "Has Smart Mask"
        }
    }

    init(predicate: WorkflowPredicate) {
        switch predicate {
        case .mediaKind: self = .mediaKind
        case .isRAW: self = .isRAW
        case .fileExtension: self = .fileExtension
        case .videoCodec: self = .videoCodec
        case .hasAlpha: self = .hasAlpha
        case .dynamicRange: self = .dynamicRange
        case .orientation: self = .orientation
        case .aspectRatio: self = .aspectRatio
        case .width: self = .width
        case .height: self = .height
        case .longEdge: self = .longEdge
        case .duration: self = .duration
        case .frameRate: self = .frameRate
        case .filename: self = .filename
        case .folderName: self = .folderName
        case .cameraMake: self = .cameraMake
        case .cameraModel: self = .cameraModel
        case .lens: self = .lens
        case .iso: self = .iso
        case .captureDate: self = .captureDate
        case .hasGPS: self = .hasGPS
        case .placeName: self = .placeName
        case .libraryFilter: self = .libraryFilter
        case .hasAudio: self = .hasAudio
        case .hasSpeech: self = .hasSpeech
        case .integratedLoudnessLUFS: self = .integratedLoudnessLUFS
        case .cullMark: self = .cullMark
        case .isBestInBurst: self = .isBestInBurst
        case .cullQualityScore: self = .cullQualityScore
        case .momentsCount: self = .momentsCount
        case .isEdited: self = .isEdited
        case .hasStyle: self = .hasStyle
        case .hasCrop: self = .hasCrop
        case .hasTimelineEdits: self = .hasTimelineEdits
        case .hasRetouch: self = .hasRetouch
        case .hasSmartMask: self = .hasSmartMask
        }
    }

    var defaultPredicate: WorkflowPredicate {
        switch self {
        case .mediaKind: .mediaKind(.equals, .video)
        case .isRAW: .isRAW(true)
        case .fileExtension: .fileExtension(.inSet, ["arw", "dng"])
        case .videoCodec: .videoCodec(.inSet, ["hevc", "prores"])
        case .hasAlpha: .hasAlpha(true)
        case .dynamicRange: .dynamicRange(.inSet, [.hdrHLG, .hdrPQ])
        case .orientation: .orientation(.equals, .portrait)
        case .aspectRatio: .aspectRatio(.within(target: 1.78, tolerance: 0.05))
        case .width: .width(.gte(3840))
        case .height: .height(.gte(2160))
        case .longEdge: .longEdge(.gte(3840))
        case .duration: .duration(.lt(60))
        case .frameRate: .frameRate(.gte(50))
        case .filename: .filename(.contains(""))
        case .folderName: .folderName(.contains(""))
        case .cameraMake: .cameraMake(.contains("Sony"))
        case .cameraModel: .cameraModel(.contains(""))
        case .lens: .lens(.contains(""))
        case .iso: .iso(.gte(3200))
        case .captureDate: .captureDate(.withinDays(7))
        case .hasGPS: .hasGPS(true)
        case .placeName: .placeName(.contains(""))
        case .libraryFilter: .libraryFilter(WorkflowLibraryFilterSpec(preset: "picks"))
        case .hasAudio: .hasAudio(true)
        case .hasSpeech: .hasSpeech(true)
        case .integratedLoudnessLUFS: .integratedLoudnessLUFS(.lt(-24))
        case .cullMark: .cullMark(.equals, [.pick])
        case .isBestInBurst: .isBestInBurst(true)
        case .cullQualityScore: .cullQualityScore(.gte(0.7))
        case .momentsCount: .momentsCount(.gt(0))
        case .isEdited: .isEdited(true)
        case .hasStyle: .hasStyle(true)
        case .hasCrop: .hasCrop(true)
        case .hasTimelineEdits: .hasTimelineEdits(true)
        case .hasRetouch: .hasRetouch(true)
        case .hasSmartMask: .hasSmartMask(true)
        }
    }
}

// MARK: - Single Predicate Row

private struct WorkflowPredicateRow: View {
    @Binding var predicate: WorkflowPredicate
    let sampleContext: WorkflowMediaContext?
    let currentLibraryFilter: LibraryFilter?
    let editable: Bool
    let onDelete: (() -> Void)?

    private var currentField: PredicateField { PredicateField(predicate: predicate) }

    var body: some View {
        let rowEval = sampleContext.map { predicate.evaluate(against: $0) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let rowEval {
                    rowMatchIndicator(rowEval)
                }
                fieldPickerMenu
                Spacer(minLength: 0)
                if let onDelete, editable {
                    Button(action: onDelete) {
                        Image(systemName: "xmark")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(minWidth: 24, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove rule")
                    .optionTooltip("Remove Rule", detail: "Delete this condition rule from the group.")
                }
            }
            predicateValueEditor
                .id(currentField)
            if let rowEval, rowEval.missingValue {
                Text(predicate.missingExplanation)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .disabled(!editable)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(predicate.sentence)
        .accessibilityHint(predicate.needsAnalysis ? "Needs analysis" : "")
    }

    private func rowMatchIndicator(_ eval: WorkflowConditionEvaluation) -> some View {
        let symbol: String
        let textMark: String
        let tint: Color
        let voiceOverLabel: String
        if eval.matched {
            symbol = "checkmark.circle.fill"
            textMark = "✓"
            tint = LuttyTheme.success
            voiceOverLabel = "Matches current file"
        } else if eval.missingValue {
            symbol = "circle.dashed"
            textMark = "✕"
            tint = LuttyTheme.warning
            voiceOverLabel = "Unavailable on current file, evaluates to False"
        } else {
            symbol = "xmark.circle.fill"
            textMark = "✕"
            tint = LuttyTheme.warning
            voiceOverLabel = "Does not match current file"
        }
        return Image(systemName: symbol)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(tint)
            .accessibilityLabel("\(textMark) \(predicate.needsAnalysis ? "\(voiceOverLabel) · Needs analysis" : voiceOverLabel)")
            .optionTooltip(voiceOverLabel, detail: predicate.needsAnalysis
                           ? "Checked against the file on screen. This condition needs the file analysed first."
                           : "Checked against the file on screen.")
    }

    private var fieldPickerMenu: some View {
        Menu {
            ForEach(PredicateCategory.allCases) { category in
                Menu(category.rawValue) {
                    ForEach(category.fields) { field in
                        Button {
                            if field != currentField {
                                predicate = field.defaultPredicate
                            }
                        } label: {
                            if field == currentField {
                                Label(field.title, systemImage: "checkmark")
                            } else {
                                Text(field.title)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentField.title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .optionTooltip(currentField.title, detail: predicate.needsAnalysis
                       ? "What this condition checks. The file is analysed first." : "What this condition checks.")
    }

    private enum PredicateEditorModel {
        case enumEquality(
            op: WorkflowEqualityOperator,
            selectedIndex: Int,
            titles: [String],
            updateOp: (WorkflowEqualityOperator) -> WorkflowPredicate,
            updateIndex: (Int) -> WorkflowPredicate
        )
        case boolFlag(Bool, update: (Bool) -> WorkflowPredicate)
        case tokenList(
            op: WorkflowSetOperator,
            values: [String],
            placeholder: String,
            normalizeExtensions: Bool,
            updateOp: (WorkflowSetOperator) -> WorkflowPredicate,
            updateValues: ([String]) -> WorkflowPredicate
        )
        case multiSelect(
            op: WorkflowSetOperator,
            allTitles: [String],
            selectedIndices: [Int],
            updateOp: (WorkflowSetOperator) -> WorkflowPredicate,
            updateIndices: ([Int]) -> WorkflowPredicate
        )
        case numeric(NumericComparison, unit: String?, update: (NumericComparison) -> WorkflowPredicate)
        case string(StringComparison, placeholder: String, update: (StringComparison) -> WorkflowPredicate)
        case captureDate(DateComparison)
        case libraryFilter(WorkflowLibraryFilterSpec)
    }

    private var editorModel: PredicateEditorModel {
        switch predicate {
        case .mediaKind(let op, let value):
            let all = WorkflowMediaKind.allCases
            let titles = all.map { $0 == .photo ? "Photo" : "Video" }
            let selectedIndex = all.firstIndex(of: value) ?? 0
            return .enumEquality(
                op: op,
                selectedIndex: selectedIndex,
                titles: titles,
                updateOp: { .mediaKind($0, value) },
                updateIndex: { .mediaKind(op, all[$0]) }
            )
        case .orientation(let op, let value):
            let all: [MediaMetadata.Orientation] = [.portrait, .landscape, .square]
            let titles = ["Portrait", "Landscape", "Square"]
            let selectedIndex = all.firstIndex(of: value) ?? 0
            return .enumEquality(
                op: op,
                selectedIndex: selectedIndex,
                titles: titles,
                updateOp: { .orientation($0, value) },
                updateIndex: { .orientation(op, all[$0]) }
            )

        case .isRAW(let flag): return .boolFlag(flag) { .isRAW($0) }
        case .hasAlpha(let flag): return .boolFlag(flag) { .hasAlpha($0) }
        case .hasGPS(let flag): return .boolFlag(flag) { .hasGPS($0) }
        case .hasAudio(let flag): return .boolFlag(flag) { .hasAudio($0) }
        case .hasSpeech(let flag): return .boolFlag(flag) { .hasSpeech($0) }
        case .isBestInBurst(let flag): return .boolFlag(flag) { .isBestInBurst($0) }
        case .isEdited(let flag): return .boolFlag(flag) { .isEdited($0) }
        case .hasStyle(let flag): return .boolFlag(flag) { .hasStyle($0) }
        case .hasCrop(let flag): return .boolFlag(flag) { .hasCrop($0) }
        case .hasTimelineEdits(let flag): return .boolFlag(flag) { .hasTimelineEdits($0) }
        case .hasRetouch(let flag): return .boolFlag(flag) { .hasRetouch($0) }
        case .hasSmartMask(let flag): return .boolFlag(flag) { .hasSmartMask($0) }

        case .fileExtension(let op, let values):
            return .tokenList(
                op: op,
                values: values,
                placeholder: "arw, dng, mov",
                normalizeExtensions: true,
                updateOp: { .fileExtension($0, values) },
                updateValues: { .fileExtension(op, $0) }
            )
        case .videoCodec(let op, let values):
            return .tokenList(
                op: op,
                values: values,
                placeholder: "hevc, h264, prores",
                normalizeExtensions: false,
                updateOp: { .videoCodec($0, values) },
                updateValues: { .videoCodec(op, $0) }
            )

        case .dynamicRange(let op, let values):
            let all = WorkflowDynamicRange.allCases
            return .multiSelect(
                op: op,
                allTitles: all.map(\.displayTitle),
                selectedIndices: values.compactMap { all.firstIndex(of: $0) },
                updateOp: { .dynamicRange($0, values) },
                updateIndices: { .dynamicRange(op, $0.map { all[$0] }) }
            )
        case .cullMark(let op, let values):
            let all = MediaMark.allCases
            return .multiSelect(
                op: op,
                allTitles: all.map(\.title),
                selectedIndices: values.compactMap { all.firstIndex(of: $0) },
                updateOp: { .cullMark($0, values) },
                updateIndices: { .cullMark(op, $0.map { all[$0] }) }
            )

        case .aspectRatio(let cmp): return .numeric(cmp, unit: nil) { .aspectRatio($0) }
        case .width(let cmp): return .numeric(cmp, unit: "px") { .width($0) }
        case .height(let cmp): return .numeric(cmp, unit: "px") { .height($0) }
        case .longEdge(let cmp): return .numeric(cmp, unit: "px") { .longEdge($0) }
        case .duration(let cmp): return .numeric(cmp, unit: "s") { .duration($0) }
        case .frameRate(let cmp): return .numeric(cmp, unit: "fps") { .frameRate($0) }
        case .iso(let cmp): return .numeric(cmp, unit: "ISO") { .iso($0) }
        case .integratedLoudnessLUFS(let cmp): return .numeric(cmp, unit: "LUFS") { .integratedLoudnessLUFS($0) }
        case .cullQualityScore(let cmp): return .numeric(cmp, unit: nil) { .cullQualityScore($0) }
        case .momentsCount(let cmp): return .numeric(cmp, unit: nil) { .momentsCount($0) }

        case .filename(let cmp): return .string(cmp, placeholder: "IMG_* or keyword") { .filename($0) }
        case .folderName(let cmp): return .string(cmp, placeholder: "Folder name") { .folderName($0) }
        case .cameraMake(let cmp): return .string(cmp, placeholder: "Sony, Apple, Canon") { .cameraMake($0) }
        case .cameraModel(let cmp): return .string(cmp, placeholder: "ILCE-7M4, iPhone") { .cameraModel($0) }
        case .lens(let cmp): return .string(cmp, placeholder: "FE 35mm F1.4 GM") { .lens($0) }
        case .placeName(let cmp): return .string(cmp, placeholder: "Saved place name") { .placeName($0) }

        case .captureDate(let cmp): return .captureDate(cmp)
        case .libraryFilter(let spec): return .libraryFilter(spec)
        }
    }

    @ViewBuilder
    private var predicateValueEditor: some View {
        switch editorModel {
        case .enumEquality(let op, let selectedIndex, let titles, let updateOp, let updateIndex):
            HStack(spacing: 6) {
                equalityOperatorPicker(op) { predicate = updateOp($0) }
                enumPicker(
                    selection: selectedIndex,
                    choices: titles.enumerated().map { .init($0.offset, $0.element) }
                ) { predicate = updateIndex($0) }
            }

        case .boolFlag(let flag, let update):
            boolEditor(flag) { predicate = update($0) }

        case .tokenList(let op, let values, let placeholder, let normalizeExtensions, let updateOp, let updateValues):
            tokenListEditor(
                op: op,
                values: values,
                placeholder: placeholder,
                normalizeExtensions: normalizeExtensions,
                onOpChange: { predicate = updateOp($0) },
                onValuesChange: { predicate = updateValues($0) }
            )

        case .multiSelect(let op, let allTitles, let selectedIndices, let updateOp, let updateIndices):
            VStack(alignment: .leading, spacing: 5) {
                setOperatorPicker(op) { predicate = updateOp($0) }
                multiSelectPills(
                    all: Array(allTitles.indices),
                    selected: selectedIndices,
                    label: { allTitles[$0] }
                ) { next in
                    if !next.isEmpty { predicate = updateIndices(next) }
                }
            }

        case .numeric(let cmp, let unit, let update):
            NumericComparisonEditor(comparison: cmp, unit: unit) { predicate = update($0) }

        case .string(let cmp, let placeholder, let update):
            StringComparisonEditor(comparison: cmp, placeholder: placeholder, editable: editable) { predicate = update($0) }

        case .captureDate(let cmp):
            DateComparisonEditor(comparison: cmp) { predicate = .captureDate($0) }

        case .libraryFilter(let spec):
            LibraryFilterSpecEditor(
                spec: spec,
                currentLibraryFilter: currentLibraryFilter,
                editable: editable
            ) { predicate = .libraryFilter($0) }
        }
    }

    private func boolEditor(_ value: Bool, onChange: @MainActor @escaping (Bool) -> Void) -> some View {
        LuttySegments(
            title: "Value",
            selection: Binding(get: { value }, set: { onChange($0) }),
            choices: [.init(true, "Yes"), .init(false, "No")],
            showsTitle: true,
            detail: { $0 ? "Match items where this condition is true." : "Match items where this condition is false." }
        )
    }

    private func equalityOperatorPicker(
        _ op: WorkflowEqualityOperator,
        onChange: @MainActor @escaping (WorkflowEqualityOperator) -> Void
    ) -> some View {
        enumPicker(
            selection: op,
            choices: [.init(.equals, "is"), .init(.notEquals, "is not")],
            onChange: onChange
        )
    }

    private func setOperatorPicker(
        _ op: WorkflowSetOperator,
        onChange: @MainActor @escaping (WorkflowSetOperator) -> Void
    ) -> some View {
        enumPicker(
            selection: op,
            choices: [.init(.equals, "is"), .init(.notEquals, "is not"), .init(.inSet, "is one of")],
            onChange: onChange
        )
    }

    private func enumPicker<V: Hashable>(
        selection: V,
        choices: [LuttyChoice<V>],
        onChange: @MainActor @escaping (V) -> Void
    ) -> some View {
        LuttyPicker("Choice", selection: Binding(get: { selection }, set: { onChange($0) }), choices: choices, showsTitle: false)
    }

    private func tokenListEditor(
        op: WorkflowSetOperator,
        values: [String],
        placeholder: String,
        normalizeExtensions: Bool,
        onOpChange: @MainActor @escaping (WorkflowSetOperator) -> Void,
        onValuesChange: @MainActor @escaping ([String]) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            setOperatorPicker(op, onChange: onOpChange)
            CommitTextField(
                placeholder,
                value: values.joined(separator: ", "),
                disabled: !editable
            ) { text in
                let parsed = WorkflowPredicate.parseTokenList(text, normalizeExtensions: normalizeExtensions)
                if !parsed.isEmpty {
                    onValuesChange(parsed)
                }
            }
        }
    }

    private func multiSelectPills<T: Hashable>(
        all: [T],
        selected: [T],
        label: @escaping (T) -> String,
        onChange: @escaping ([T]) -> Void
    ) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 4)], alignment: .leading, spacing: 4) {
            ForEach(all, id: \.self) { item in
                let active = selected.contains(item)
                Button {
                    var next = selected
                    if let idx = next.firstIndex(of: item) {
                        if next.count > 1 { next.remove(at: idx) }
                    } else {
                        next.append(item)
                    }
                    onChange(next)
                } label: {
                    Text(label(item))
                        .font(LuttyTheme.captionFont.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity)
                        .background { LuttyTheme.optionSurface(selected: active, cornerRadius: LuttyTheme.badgeCornerRadius) }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Comparison Editors

private enum NumericOperatorKind: String, CaseIterable, Identifiable {
    case eq, ne, lt, lte, gt, gte, between, within
    var id: Self { self }

    var title: String {
        switch self {
        case .eq: "is"
        case .ne: "is not"
        case .lt: "is under"
        case .lte: "is at most"
        case .gt: "is over"
        case .gte: "is at least"
        case .between: "is between"
        case .within: "is within ±"
        }
    }

    init(_ comparison: NumericComparison) {
        switch comparison {
        case .eq: self = .eq
        case .ne: self = .ne
        case .lt: self = .lt
        case .lte: self = .lte
        case .gt: self = .gt
        case .gte: self = .gte
        case .between: self = .between
        case .within: self = .within
        }
    }
}

private struct NumericComparisonEditor: View {
    let comparison: NumericComparison
    let unit: String?
    let onChange: (NumericComparison) -> Void

    private var kind: NumericOperatorKind { NumericOperatorKind(comparison) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                LuttyPicker(
                    "Operator",
                    selection: Binding(get: { kind }, set: { switchKind(to: $0) }),
                    choices: NumericOperatorKind.allCases.map { .init($0, $0.title) },
                    showsTitle: false
                )
                switch comparison {
                case .eq(let v), .ne(let v), .lt(let v), .lte(let v), .gt(let v), .gte(let v):
                    numberField(value: v) { newVal in
                        switch comparison {
                        case .eq: onChange(.eq(newVal))
                        case .ne: onChange(.ne(newVal))
                        case .lt: onChange(.lt(newVal))
                        case .lte: onChange(.lte(newVal))
                        case .gt: onChange(.gt(newVal))
                        case .gte: onChange(.gte(newVal))
                        default: break
                        }
                    }
                    if let unit {
                        Text(unit)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                case .between(let minV, let maxV):
                    numberField(value: minV) { onChange(.between(min: min($0, maxV), max: max($0, maxV))) }
                    Text("to").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    numberField(value: maxV) { onChange(.between(min: min(minV, $0), max: max(minV, $0))) }
                    if let unit {
                        Text(unit)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                case .within(let target, let tolerance):
                    numberField(value: target) { onChange(.within(target: $0, tolerance: max(0, tolerance))) }
                    Text("±").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    numberField(value: tolerance) { onChange(.within(target: target, tolerance: max(0, $0))) }
                    if let unit {
                        Text(unit)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            }
        }
    }

    private func numberField(value: Double, onCommit: @escaping (Double) -> Void) -> some View {
        TextField(
            "0",
            value: Binding(
                get: { value },
                set: { next in if next.isFinite { onCommit(next) } }
            ),
            format: .number
        )
        .textFieldStyle(.roundedBorder)
        .font(LuttyTheme.secondaryFont.monospacedDigit())
        .frame(minWidth: 54, maxWidth: 96)
    }

    private func switchKind(to next: NumericOperatorKind) {
        let base: Double = switch comparison {
        case .eq(let v), .ne(let v), .lt(let v), .lte(let v), .gt(let v), .gte(let v): v
        case .between(let minV, _): minV
        case .within(let target, _): target
        }
        switch next {
        case .eq: onChange(.eq(base))
        case .ne: onChange(.ne(base))
        case .lt: onChange(.lt(base))
        case .lte: onChange(.lte(base))
        case .gt: onChange(.gt(base))
        case .gte: onChange(.gte(base))
        case .between: onChange(.between(min: base, max: max(base, base + 10)))
        case .within: onChange(.within(target: base, tolerance: 0.05))
        }
    }
}

private struct StringComparisonEditor: View {
    let comparison: StringComparison
    let placeholder: String
    let editable: Bool
    let onChange: (StringComparison) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                LuttyPicker(
                    "Match",
                    selection: Binding(
                        get: { comparison.op },
                        set: { onChange(StringComparison(op: $0, value: comparison.value, caseSensitive: comparison.caseSensitive)) }
                    ),
                    choices: StringComparison.Operator.allCases.map { .init($0, $0.displayTitle) },
                    showsTitle: false
                )
                Spacer(minLength: 0)
                Toggle(
                    "Aa",
                    isOn: Binding(
                        get: { comparison.caseSensitive },
                        set: { onChange(StringComparison(op: comparison.op, value: comparison.value, caseSensitive: $0)) }
                    )
                )
                .toggleStyle(.checkbox)
                .font(LuttyTheme.captionFont)
                .optionTooltip("Match Case", detail: "Capital and small letters must match too.")
                .accessibilityLabel("Match case")
            }
            CommitTextField(
                placeholder,
                value: comparison.value,
                disabled: !editable
            ) { newValue in
                if newValue != comparison.value {
                    onChange(StringComparison(op: comparison.op, value: newValue, caseSensitive: comparison.caseSensitive))
                }
            }
        }
    }
}

private enum DateOperatorKind: String, CaseIterable, Identifiable {
    case withinDays, before, after, between
    var id: Self { self }
    var title: String {
        switch self {
        case .withinDays: "is within"
        case .before: "is before"
        case .after: "is after"
        case .between: "is between"
        }
    }

    init(_ comparison: DateComparison) {
        switch comparison {
        case .withinDays: self = .withinDays
        case .before: self = .before
        case .after: self = .after
        case .between: self = .between
        }
    }
}

private struct DateComparisonEditor: View {
    let comparison: DateComparison
    let onChange: (DateComparison) -> Void

    private var kind: DateOperatorKind { DateOperatorKind(comparison) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Date",
                selection: Binding(get: { kind }, set: { switchKind(to: $0) }),
                choices: DateOperatorKind.allCases.map { .init($0, $0.title) },
                showsTitle: false
            )
            switch comparison {
            case .withinDays(let days):
                HStack(spacing: 6) {
                    TextField(
                        "7",
                        value: Binding(
                            get: { days },
                            set: { next in if next.isFinite { onChange(.withinDays(max(0, next))) } }
                        ),
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .frame(width: 72)
                    Text("days")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            case .before(let date):
                DatePicker(
                    "Before",
                    selection: Binding(get: { date }, set: { onChange(.before($0)) }),
                    displayedComponents: [.date]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
            case .after(let date):
                DatePicker(
                    "After",
                    selection: Binding(get: { date }, set: { onChange(.after($0)) }),
                    displayedComponents: [.date]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
            case .between(let start, let end):
                HStack(spacing: 6) {
                    DatePicker(
                        "Start",
                        selection: Binding(get: { start }, set: { onChange(.between(start: min($0, end), end: max($0, end))) }),
                        displayedComponents: [.date]
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    Text("–").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    DatePicker(
                        "End",
                        selection: Binding(get: { end }, set: { onChange(.between(start: min(start, $0), end: max(start, $0))) }),
                        displayedComponents: [.date]
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                }
            }
        }
    }

    private func switchKind(to next: DateOperatorKind) {
        let now = Date()
        switch next {
        case .withinDays: onChange(.withinDays(7))
        case .before: onChange(.before(now))
        case .after: onChange(.after(now.addingTimeInterval(-7 * 86_400)))
        case .between: onChange(.between(start: now.addingTimeInterval(-30 * 86_400), end: now))
        }
    }
}

private struct LibraryFilterSpecEditor: View {
    let spec: WorkflowLibraryFilterSpec
    let currentLibraryFilter: LibraryFilter?
    let editable: Bool
    let onChange: (WorkflowLibraryFilterSpec) -> Void

    private static let inlineSentinel = ""

    private static let presetChoices: [LuttyChoice<String>] = {
        let builtIns = WorkflowLibraryFilterSpec.builtInPresets.sorted().map {
            LuttyChoice($0, $0.replacingOccurrences(of: "-", with: " ").capitalized)
        }
        return [LuttyChoice(inlineSentinel, "Custom / Inline")] + builtIns
    }()

    private static func hasInlineFields(_ spec: WorkflowLibraryFilterSpec) -> Bool {
        !(spec.search?.isEmpty ?? true)
            || spec.kind != nil
            || spec.mark != nil
            || spec.orientation != nil
            || spec.minSeconds != nil
            || spec.maxSeconds != nil
            || spec.hasAudio != nil
            || spec.hdr != nil
            || spec.hasLocation != nil
            || spec.flag != nil
            || spec.moments != nil
    }

    var body: some View {
        let selectedPreset = spec.preset ?? Self.inlineSentinel
        VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Filter Preset",
                selection: Binding(
                    get: { selectedPreset },
                    set: { next in
                        var updated = spec
                        if next == Self.inlineSentinel {
                            updated.preset = nil
                            if !Self.hasInlineFields(updated) {
                                updated.kind = .all
                            }
                        } else {
                            updated.preset = next
                        }
                        onChange(updated)
                    }
                ),
                choices: Self.presetChoices,
                showsTitle: false
            )

            CommitTextField(
                "Optional search filter",
                value: spec.search ?? "",
                disabled: !editable
            ) { next in
                var updated = spec
                updated.search = next.isEmpty ? nil : next
                if updated.preset == nil && !Self.hasInlineFields(updated) {
                    updated.preset = "picks"
                }
                if updated != spec {
                    onChange(updated)
                }
            }

            HStack(spacing: 6) {
                LuttyPicker(
                    "Kind",
                    selection: Binding<String>(
                        get: { spec.kind?.rawValue ?? "" },
                        set: { raw in
                            var updated = spec
                            updated.kind = raw.isEmpty ? nil : LibraryFilter.Kind(rawValue: raw)
                            if updated.preset == nil && !Self.hasInlineFields(updated) {
                                updated.preset = "picks"
                            }
                            onChange(updated)
                        }
                    ),
                    choices: [
                        .init("", "Any Kind"),
                        .init(LibraryFilter.Kind.still.rawValue, "Photos"),
                        .init(LibraryFilter.Kind.video.rawValue, "Videos"),
                    ],
                    showsTitle: false
                )

                LuttyPicker(
                    "Mark",
                    selection: Binding<String>(
                        get: { spec.mark?.rawValue ?? "" },
                        set: { raw in
                            var updated = spec
                            updated.mark = raw.isEmpty ? nil : MediaMark(rawValue: raw)
                            if updated.preset == nil && !Self.hasInlineFields(updated) {
                                updated.preset = "picks"
                            }
                            onChange(updated)
                        }
                    ),
                    choices: [
                        .init("", "Any Mark"),
                        .init(MediaMark.pick.rawValue, "Pick"),
                        .init(MediaMark.reject.rawValue, "Reject"),
                        .init(MediaMark.unmarked.rawValue, "Unmarked"),
                    ],
                    showsTitle: false
                )
            }

            if let filter = currentLibraryFilter {
                Button {
                    let trimmedSearch = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
                    var snapshot = WorkflowLibraryFilterSpec(
                        preset: nil,
                        search: trimmedSearch.isEmpty ? nil : trimmedSearch,
                        kind: filter.kind == .all ? nil : filter.kind,
                        mark: filter.mark
                    )
                    if !Self.hasInlineFields(snapshot) {
                        snapshot.kind = .all
                    }
                    onChange(snapshot)
                } label: {
                    Label("Use Active Library Filter", systemImage: "line.3.horizontal.decrease.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                }
                .buttonStyle(.plain)
                .disabled(!editable)
                .optionTooltip("Use Active Library Filter",
                               detail: "Copies the search, kind and mark the library is filtered by now.")
            }
        }
    }
}

// MARK: - Helpers

private extension StringComparison.Operator {
    var displayTitle: String {
        switch self {
        case .equals: "is"
        case .notEquals: "is not"
        case .contains: "contains"
        case .notContains: "does not contain"
        case .prefix: "starts with"
        case .suffix: "ends with"
        case .matches: "matches"
        }
    }
}

private extension WorkflowCondition {
    var leafPredicateCount: Int {
        switch self {
        case .predicate: 1
        case .not(let inner): inner.leafPredicateCount
        case .all(let list), .any(let list): list.reduce(0) { $0 + $1.leafPredicateCount }
        }
    }
}

private extension WorkflowConditionEvaluation {
    var missingFieldNames: [String] {
        var found: [String] = []
        if missingValue, let field { found.append(field) }
        for child in children {
            for name in child.missingFieldNames where !found.contains(name) {
                found.append(name)
            }
        }
        return found
    }

    var firstObservedSummary: String? {
        if let field, let observedValue {
            return "\(field)=\(observedValue)"
        }
        for child in children {
            if let summary = child.firstObservedSummary {
                return summary
            }
        }
        return nil
    }
}
