import Foundation
import LuttyCore
import SwiftUI

/// Shared running-version formatter (`UX-209`) so `InfoTray`, About / What’s New, and Debug Info always agree.
///
/// Packaged builds read `CFBundleShortVersionString` (displaying e.g. `v0.10.0`) and `CFBundleVersion`; unpackaged
/// development builds fall back to `dev` plus any non-zero build number or commit SHA.
struct AppVersion: Equatable, Sendable {
    let shortVersion: String?
    let buildNumber: String?
    let channel: String

    /// Current running app version from `Bundle.main`.
    static var current: AppVersion { AppVersion(bundle: .main) }

    init(bundle: Bundle = .main) {
        let short = ReleaseChangelog.bundleShortVersion(bundle: bundle)
        let rawBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSHA = (bundle.object(forInfoDictionaryKey: "LuttyGitSHA") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBuild: String? = if let rawBuild, !rawBuild.isEmpty, rawBuild != "0" {
            rawBuild
        } else if let rawSHA, !rawSHA.isEmpty {
            rawSHA
        } else {
            nil
        }
        self.init(shortVersion: short, buildNumber: resolvedBuild)
    }

    init(shortVersion: String?, buildNumber: String?, channel: String? = nil) {
        let trimmedShort = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedShort = (trimmedShort?.isEmpty == false) ? trimmedShort : nil
        let trimmedBuild = buildNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedBuild = (trimmedBuild?.isEmpty == false && trimmedBuild != "0") ? trimmedBuild : nil

        self.shortVersion = cleanedShort
        self.buildNumber = cleanedBuild

        if let channel, !channel.isEmpty {
            self.channel = channel
        } else if let cleanedShort, cleanedShort.lowercased() != "dev" {
            self.channel = cleanedShort.contains("-") ? "Pre-release" : "Release"
        } else {
            self.channel = "Development"
        }
    }

    /// True when the running build carries a release/pre-release `CFBundleShortVersionString` rather than `dev`.
    var isPackagedRelease: Bool {
        guard let shortVersion else { return false }
        return shortVersion.lowercased() != "dev"
    }

    /// Bare version without a leading `v` (e.g. `"0.10.0"` or `"dev"`).
    var rawVersion: String {
        guard let shortVersion, shortVersion.lowercased() != "dev" else { return "dev" }
        if shortVersion.count >= 2,
           shortVersion.first == "v" || shortVersion.first == "V",
           let second = shortVersion.dropFirst().first, second.isNumber {
            return String(shortVersion.dropFirst())
        }
        return shortVersion
    }

    /// Compact label for the trailing `InfoTray` slot: `"v0.10.0"` for packaged builds, or `"dev (228)"` / `"dev"`
    /// for unpackaged development builds.
    var displayLabel: String {
        if isPackagedRelease {
            return "v\(rawVersion)"
        }
        if let buildNumber {
            return "dev (\(buildNumber))"
        }
        return "dev"
    }

    /// Full hover tooltip for `UX-209`: `"Lutty 0.10.0 (228) · Release — Click for What’s New & About"`.
    var detailTooltip: String {
        let buildPart = buildNumber.map { " (\($0))" } ?? ""
        return "Lutty \(rawVersion)\(buildPart) · \(channel) — Click for What’s New & About"
    }
}

/// CLT-safe state holder for `InfoTray`'s details popover (no `@State`).
@MainActor
private final class InfoTrayPopoverState: ObservableObject {
    @Published var isShowingDetails = false
}

/// The hint for the region under the pointer, at the end of the bar. It takes only spare room, and only this view
/// watches the store.
private struct InfoHintView: View {
    @ObservedObject private var store = LuttyHintStore.shared

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(store.hint ?? "")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .fixedSize()
            Color.clear.frame(width: 0, height: 0)
        }
        // The controls' own names and hints already say this to VoiceOver.
        .accessibilityHidden(true)
    }
}

/// What a command just did, with a button for its results. The text shortens before the button does.
struct InfoNoticeRow: View {
    let text: String
    var fixedWidth = false
    var onDetails: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .optionTooltip("Last Result", detail: text)
                .accessibilityIdentifier("lutty.status.notice")
            if let onDetails {
                Button("Details", action: onDetails)
                    .buttonStyle(LuttyLinkButtonStyle())
                    .fixedSize()
                    .optionTooltip("Enhance Results", detail: "Shows what Enhance changed on this file, step by step.")
                    .accessibilityIdentifier("lutty.status.notice.details")
            }
        }
        .frame(minHeight: 24)
        .fixedSize(horizontal: fixedWidth, vertical: false)
    }
}

/// Project identity attached to `InfoTray` while editing a source clip inside a Reel or
/// Talk & Composite project (Plan 102 §3.3).
struct InfoTrayProjectContext: Equatable, Sendable {
    let projectName: String
    let kindDisplayName: String
}

/// The state tray under the inspector + rail column (`UX-132`, `UX-209`, `A1-06`, `A1-12`).
///
/// Shows at most **Identity + one highest-precedence status slot** inline, keeping the rest accessible through
/// a single quiet `ⓘ` details popover reusing `fullTooltipLines` verbatim. Canvas tool mode lives in
/// `CanvasModeBar`; the `mode` slot here is recording-only.
struct InfoTray: View {
    let model: InfoAreaModel
    var isProjectHub: Bool = false
    var projectContext: InfoTrayProjectContext? = nil
    var onTapIdentity: (() -> Void)? = nil
    var onClearFilters: (() -> Void)? = nil
    var onOpenSection: ((String) -> Void)? = nil
    var onTapMode: (() -> Void)? = nil
    var onTapRecording: (() -> Void)? = nil
    var onTapProgress: (() -> Void)? = nil
    var onRecoveryAction: (() -> Void)? = nil
    var onNoticeDetails: (() -> Void)? = nil
    /// A failure takes the place of every other slot until it is dealt with.
    var problem: FailureLine? = nil
    var onTapVersion: (() -> Void)? = nil
    var onTapTip: ((InfoTip) -> Void)? = nil
    var onDismissTip: (() -> Void)? = nil
    /// Show short hints for whatever the pointer rests on. They stay away while something more important shows.
    var showsHints = false
    /// No failure shows, whose next step can change with the same words, and no result with a Details button. Then an equal
    /// tray is not drawn again.
    var isSettled = false
    /// `LuttyTheme` colours read it.
    private let appearance = LuttyDesignPreferences.shared.appearance

    @StateObject private var popoverState = InfoTrayPopoverState()

    /// Model projected for the Project Hub (`"No project open"` + version only) or enriched with the active
    /// composition project identity when editing a source clip in a Reel or Talk & Composite project.
    private var effectiveModel: InfoAreaModel {
        if isProjectHub {
            var hub = InfoAreaModel()
            hub.identity = InfoIdentity(
                fileName: "No project open",
                detail: nil,
                isEdited: false,
                muted: true,
                tooltipPrefix: nil
            )
            hub.recordingMode = model.effectiveRecordingMode
            hub.progress = model.progress
            hub.notice = model.notice
            hub.versionLabel = model.versionLabel ?? AppVersion.current.displayLabel
            hub.versionTooltip = model.versionTooltip ?? AppVersion.current.detailTooltip
            return hub
        }
        guard let projectContext else { return model }
        var adjusted = model
        if let identity = adjusted.identity {
            let sourceLine = "\(projectContext.projectName) (\(projectContext.kindDisplayName)) · Editing source clip: \(identity.fileName)"
            adjusted.identity = InfoIdentity(
                fileName: sourceLine,
                detail: identity.detail,
                isEdited: identity.isEdited,
                muted: identity.muted,
                tooltipPrefix: identity.tooltipPrefix
            )
        }
        return adjusted
    }

    /// Highest-precedence non-identity status slot to display alongside Identity (mode is recording-only here).
    private var primaryStatusSlot: InfoSlotKind? {
        let active = effectiveModel
        if active.effectiveRecordingMode != nil { return .mode }
        if !active.recoveryMessages.isEmpty { return .recovery }
        if active.progress != nil { return .progress }
        if active.notice != nil { return .notice }
        if let scope = active.scope, !scope.isEmpty { return .scope }
        if !active.applied.isEmpty, !active.isRecoveryOverridingApplied { return .applied }
        if active.hasContent(.tip) { return .tip }
        if active.hasContent(.version) { return .version }
        return nil
    }

    /// Recording, problems, progress and results come first.
    private var leavesRoomForHints: Bool {
        guard problem == nil else { return false }
        return switch primaryStatusSlot {
        case .mode, .recovery, .progress, .notice, .tip: false
        case .applied, .identity, .scope, .version, nil: true
        }
    }

    private var hasExtraDetails: Bool {
        if isProjectHub { return false }
        let active = effectiveModel
        let lines = active.fullTooltipLines
        if lines.count > 2 { return true }
        if active.identity?.detail != nil { return true }
        if primaryStatusSlot != .version && active.hasContent(.version) { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                // 1. Identity (with detail when no competing status slot) + single status slot.
                trayRow(
                    compactIdentity: problem != nil || (primaryStatusSlot != nil && primaryStatusSlot != .version),
                    truncateIdentity: false,
                    compactTip: false,
                    fixedWidth: true
                )

                // 2. Truncated Identity + single status slot, with the whole tip and then with a short one. Without a tip
                // the two are the same, and every row here is built and measured each time.
                if problem == nil, primaryStatusSlot == .tip {
                    trayRow(
                        compactIdentity: true,
                        truncateIdentity: true,
                        compactTip: false,
                        fixedWidth: true
                    )
                }
                trayRow(
                    compactIdentity: true,
                    truncateIdentity: true,
                    fixedWidth: true
                )

                // 3. Guaranteed-fit flexible fallback.
                trayRow(
                    compactIdentity: true,
                    truncateIdentity: false,
                    fixedWidth: false
                )
            }

            if showsHints, !isProjectHub, leavesRoomForHints {
                InfoHintView()
            }

            if hasExtraDetails {
                Spacer(minLength: 2)
                infoDetailsButton
            }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .padding(.horizontal, LuttyTheme.controlSpacing)
        .padding(.vertical, 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspace Info")
        .accessibilityIdentifier("lutty.status.info-area")
    }

    private func trayRow(
        compactIdentity: Bool,
        truncateIdentity: Bool,
        compactTip: Bool = true,
        fixedWidth: Bool
    ) -> some View {
        let status = primaryStatusSlot
        let showIdentity = effectiveModel.identity != nil
        return HStack(alignment: .center, spacing: 6) {
            if showIdentity {
                slotView(
                    for: .identity,
                    compactIdentity: compactIdentity,
                    truncateIdentity: truncateIdentity,
                    compactTip: compactTip,
                    fixedWidth: fixedWidth
                )
            }
            if let problem {
                if showIdentity {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                FailureNoticeRow(line: problem, fixedWidth: fixedWidth)
                    .layoutPriority(1)
                    .accessibilitySortPriority(InfoSlotKind.mode.accessibilitySortPriority + 1)
            } else if let status {
                if status == .version {
                    Spacer(minLength: LuttyTheme.rowSpacing)
                    versionSlot(fixedWidth: fixedWidth)
                } else {
                    if showIdentity {
                        LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                    }
                    slotView(
                        for: status,
                        compactIdentity: compactIdentity,
                        truncateIdentity: truncateIdentity,
                        compactTip: compactTip,
                        fixedWidth: fixedWidth
                    )
                }
            }
        }
    }

    private var infoDetailsButton: some View {
        Button {
            popoverState.isShowingDetails.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(popoverState.isShowingDetails ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .optionTooltip("Workspace Info", detail: "Show full file, scope, edits, and version details.")
        .accessibilityLabel("Workspace Info Details")
        .accessibilityIdentifier("lutty.status.info-details")
        .popover(isPresented: $popoverState.isShowingDetails, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                ForEach(Array(effectiveModel.fullTooltipLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if effectiveModel.versionLabel != nil, let onTapVersion {
                    LuttyDivider()
                    Button("What’s New & About…") {
                        popoverState.isShowingDetails = false
                        onTapVersion()
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                }
            }
            .padding(LuttyTheme.controlSpacing)
            .frame(minWidth: 220, maxWidth: 320, alignment: .leading)
        }
    }

    @ViewBuilder
    private func slotView(
        for kind: InfoSlotKind,
        compactIdentity: Bool,
        truncateIdentity: Bool,
        compactTip: Bool,
        fixedWidth: Bool
    ) -> some View {
        let active = effectiveModel
        switch kind {
        case .identity:
            if let identity = active.identity {
                identitySlot(identity, compact: compactIdentity,
                             truncateName: truncateIdentity, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.identity.accessibilitySortPriority)
            }
        case .scope:
            if let scope = active.scope, !scope.isEmpty {
                scopeSlot(scope, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.scope.accessibilitySortPriority)
            }
        case .applied:
            if !active.applied.isEmpty, !active.isRecoveryOverridingApplied {
                appliedSlot(active.applied, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.applied.accessibilitySortPriority)
            }
        case .recovery:
            if !active.recoveryMessages.isEmpty {
                recoverySlot(active.recoveryMessages, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.recovery.accessibilitySortPriority)
            }
        case .mode:
            modeSlot(fixedWidth: fixedWidth)
                .accessibilitySortPriority(InfoSlotKind.mode.accessibilitySortPriority)
        case .progress:
            if let progress = active.progress {
                progressSlot(progress, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.progress.accessibilitySortPriority)
            }
        case .notice:
            if let notice = active.notice {
                InfoNoticeRow(text: notice, fixedWidth: fixedWidth, onDetails: onNoticeDetails)
                    .accessibilitySortPriority(InfoSlotKind.notice.accessibilitySortPriority)
            }
        case .tip:
            if active.hasContent(.tip) {
                tipSlot(fixedWidth: fixedWidth && !compactTip, compact: compactTip)
                    .accessibilitySortPriority(InfoSlotKind.tip.accessibilitySortPriority)
            }
        case .version:
            versionSlot(fixedWidth: fixedWidth)
        }
    }

    // MARK: Slots

    private func identitySlot(
        _ identity: InfoIdentity,
        compact: Bool,
        truncateName: Bool,
        fixedWidth: Bool
    ) -> some View {
        let tooltipTitle = isProjectHub ? "Project Hub" : identity.fileName
        let tooltipDetail: String = {
            if isProjectHub {
                return "No project open. Choose a project type or open a saved project to begin."
            }
            var parts: [String] = []
            if let detail = identity.detail, !detail.isEmpty { parts.append(detail) }
            if identity.isEdited { parts.append("Edited") }
            if let projectContext {
                parts.append("Edits to this clip update \(projectContext.projectName) automatically.")
            }
            if onTapIdentity != nil { parts.append("Click to inspect in Media.") }
            return parts.isEmpty ? "Current open file." : parts.joined(separator: " · ")
        }()

        let truncateWidth: CGFloat? = if truncateName {
            projectContext == nil ? 104 : 220
        } else {
            nil
        }
        let label = HStack(spacing: 5) {
            Text(identity.fileName)
                .font(LuttyTheme.secondaryFont.weight(identity.muted ? .regular : .medium))
                .foregroundStyle(identity.muted ? LuttyTheme.secondary : LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: truncateWidth, alignment: .leading)
            if identity.isEdited, !identity.muted {
                Circle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            if !compact, let detail = identity.detail, !detail.isEmpty {
                LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                Text(detail)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())

        let axLabel = identity.isEdited ? "\(identity.fileName), edited" : identity.fileName
        return Group {
            if !isProjectHub, let onTapIdentity {
                Button(action: onTapIdentity) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel(axLabel)
            } else {
                label
                    .accessibilityLabel(axLabel)
            }
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .optionTooltip(tooltipTitle, detail: tooltipDetail)
        .accessibilityValue(identity.detail ?? "")
        .accessibilityIdentifier("lutty.status.identity")
    }

    private func scopeSlot(_ scope: InfoScope, fixedWidth: Bool) -> some View {
        let counts = scope.countSummary
        return HStack(spacing: 6) {
            if !counts.isEmpty {
                Text(counts)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: fixedWidth, vertical: false)
            }
            if scope.filtered {
                if !counts.isEmpty {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                Button {
                    onClearFilters?()
                } label: {
                    LuttyStatusPill(
                        "Filtered",
                        icon: "xmark",
                        tint: LuttyTheme.accent,
                        style: .capsule
                    )
                    .frame(minHeight: 24)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(onClearFilters == nil)
                .fixedSize(horizontal: true, vertical: false)
                .optionTooltip("Clear Filters", detail: "Clear active library filters and show all files.")
                .accessibilityLabel("Filtered. Clear Filters")
                .accessibilityIdentifier("lutty.status.clear-filters")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.status.scope")
    }

    private func appliedSlot(_ segments: [InfoAppliedSegment], fixedWidth: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                if let sectionID = segment.sectionID, let onOpenSection {
                    Button {
                        onOpenSection(sectionID)
                    } label: {
                        Text(segment.title)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(segment.title, detail: "Jump to the section that made this edit.")
                    .accessibilityLabel("Edit: \(segment.title)")
                } else {
                    Text(segment.title)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .frame(minHeight: 24)
                }
            }
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Applied edits: \(effectiveModel.appliedText)")
        .accessibilityIdentifier("lutty.status.applied")
    }

    private func recoverySlot(_ messages: [String], fixedWidth: Bool) -> some View {
        let primaryMessage = messages.first ?? ""
        let detailText = messages.joined(separator: "\n")
        let content = HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text(primaryMessage)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if onRecoveryAction != nil {
                Text("Details…")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())

        let axLabel = "Attention needed: \(primaryMessage)"
        return Group {
            if let onRecoveryAction {
                Button(action: onRecoveryAction) { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel(axLabel)
            } else {
                content
                    .accessibilityLabel(axLabel)
            }
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .optionTooltip("Attention Needed", detail: detailText)
        .accessibilityIdentifier("lutty.status.recovery")
    }

    /// Recording-only mode slot (`A1-06`): canvas tool modes live exclusively in `CanvasModeBar`.
    private func modeSlot(fixedWidth: Bool) -> some View {
        Group {
            if let recording = effectiveModel.effectiveRecordingMode {
                let recordAction = onTapRecording ?? onTapMode
                let pill = LuttyStatusPill(
                    recording.displayLabel,
                    icon: "record.circle.fill",
                    tint: LuttyTheme.live,
                    style: .capsule
                )
                .frame(minHeight: 24)
                .contentShape(Capsule())

                let recordingAXLabel = "Record Steps: \(recording.displayLabel)"
                Group {
                    if let recordAction {
                        Button(action: recordAction) { pill }
                            .buttonStyle(.plain)
                            .accessibilityLabel(recordingAXLabel)
                    } else {
                        pill
                            .accessibilityLabel(recordingAXLabel)
                    }
                }
                .fixedSize(horizontal: fixedWidth, vertical: false)
                .optionTooltip(
                    "Record Steps",
                    detail: recording.tooltipDetail ?? recording.detail ?? "Recording workflow steps. Click to pause recording."
                )
                .accessibilityIdentifier("lutty.status.recording")
                .tutorialTarget(.pause)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func progressSlot(_ progress: InfoProgress, fixedWidth: Bool) -> some View {
        let tint: Color = progress.isPaused ? LuttyTheme.warning : LuttyTheme.accent
        let label = HStack(spacing: 6) {
            if progress.isPaused {
                Image(systemName: "pause.circle.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.warning)
                    .accessibilityHidden(true)
            } else if progress.isReady {
                Image(systemName: "arrow.down.circle.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
            } else if let fraction = progress.fraction {
                miniProgressBar(fraction: fraction, tint: tint)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            }
            Text(progress.summary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(progress.isPaused ? LuttyTheme.warning : (progress.isReady ? LuttyTheme.accent : LuttyTheme.secondary))
                .lineLimit(1)
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())

        let detail = "\(progress.summary). Click to open Activity."
        return Group {
            if let onTapProgress {
                Button(action: onTapProgress) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel(progress.summary)
            } else {
                label
                    .accessibilityLabel(progress.summary)
            }
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .optionTooltip("Open Activity", detail: detail)
        .accessibilityIdentifier("lutty.status.progress")
    }

    private func miniProgressBar(fraction: Double, tint: Color) -> some View {
        let clamped = min(max(fraction, 0), 1)
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(LuttyTheme.divider)
                .frame(width: 36, height: 5)
            Capsule()
                .fill(tint)
                .frame(width: max(4, 36 * clamped), height: 5)
        }
        .accessibilityHidden(true)
    }

    private func tipSlot(fixedWidth: Bool, compact: Bool = false) -> some View {
        let active = effectiveModel
        let tipModel = active.activeTip
        let text = active.effectiveTipText ?? ""
        return HStack(spacing: 4) {
            if let tipModel, let onTapTip {
                Button {
                    onTapTip(tipModel)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tipModel.symbol)
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .fixedSize()
                            .accessibilityHidden(true)
                        Text(text)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: compact ? 132 : nil, alignment: .leading)
                    }
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip(tipModel.actionLabel, detail: tipModel.detail)
                .accessibilityLabel(text)
                .accessibilityHint(tipModel.detail)
                .accessibilityIdentifier("lutty.status.tip.action")
            } else {
                Text(text)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: compact ? 132 : nil, alignment: .leading)
            }
            if let onDismissTip {
                LuttyCloseButton(label: "Dismiss Tip", detail: "Hide this tip.",
                                 accessibilityIdentifier: "lutty.status.dismiss-tip", action: onDismissTip)
                    .fixedSize()
            }
        }
        .frame(minHeight: 24)
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.status.tip")
    }

    @ViewBuilder
    private func versionSlot(fixedWidth: Bool) -> some View {
        let active = effectiveModel
        if let label = active.versionLabel, !label.isEmpty {
            let tooltipDetail = active.versionTooltip ?? "Click for What’s New & About."
            let text = Text(label)
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .frame(minHeight: 24)
                .contentShape(Rectangle())

            let versionAXLabel = "Lutty \(label)"
            Group {
                if let onTapVersion {
                    Button(action: onTapVersion) { text }
                        .buttonStyle(.plain)
                        .accessibilityLabel(versionAXLabel)
                } else {
                    text
                        .accessibilityLabel(versionAXLabel)
                }
            }
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .optionTooltip(label, detail: tooltipDetail)
            .accessibilitySortPriority(InfoSlotKind.version.accessibilitySortPriority)
            .accessibilityIdentifier("lutty.status.version")
        }
    }
}

/// The window redraws on every step to another picture, and measuring this row takes longer than building its model. The
/// actions are not compared, because they do the same as long as the model is the same.
extension InfoTray: Equatable {
    nonisolated static func == (left: InfoTray, right: InfoTray) -> Bool {
        left.isSettled && right.isSettled && left.model == right.model && left.isProjectHub == right.isProjectHub
            && left.projectContext == right.projectContext && left.showsHints == right.showsHints
            && left.appearance == right.appearance
    }
}
