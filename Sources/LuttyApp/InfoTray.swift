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

/// The state tray under the inspector + rail column (`UX-132`, `UX-209`).
///
/// Renders five fixed slots (`Identity`, `Scope`, `Applied`, `Mode`, `Progress`), plus the `Recovery` override
/// (replacing `Applied` while active), optional dismissible `Tip`, and lowest-precedence trailing `Version`.
///
/// When horizontal width tightens, slots drop in strict reverse precedence via `ViewThatFits(in: .horizontal)`
/// (no layout loops), middle-truncating the filename before dropping Scope counts:
///
///     Mode > Recovery > Progress > Applied > Identity / Scope > Tip > Version
///
/// VoiceOver traversal follows the same precedence order via `.accessibilitySortPriority`.
struct InfoTray: View {
    let model: InfoAreaModel
    var onTapIdentity: (() -> Void)? = nil
    var onClearFilters: (() -> Void)? = nil
    var onOpenSection: ((String) -> Void)? = nil
    var onTapMode: (() -> Void)? = nil
    var onTapRecording: (() -> Void)? = nil
    var onTapProgress: (() -> Void)? = nil
    var onRecoveryAction: (() -> Void)? = nil
    var onTapVersion: (() -> Void)? = nil
    var onTapTip: ((InfoTip) -> Void)? = nil
    var onDismissTip: (() -> Void)? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Group {
                // 1. Full: all populated slots, full identity metadata, trailing Version.
                trayRow(excluding: [], compactIdentity: false, truncateIdentity: false)

                // 2. Drop Version first (UX-209 lowest precedence).
                if model.hasContent(.version) {
                    trayRow(excluding: [.version], compactIdentity: false, truncateIdentity: false)
                }

                // 3. Keep Tip visible while compacting Identity detail (`UX-129`, `UX-130`).
                if model.hasContent(.tip), model.identity?.detail != nil {
                    trayRow(excluding: [.version], compactIdentity: true, truncateIdentity: false)
                }

                // 4. Keep Tip visible while middle-truncating Identity filename.
                if model.hasContent(.tip), model.hasContent(.identity) {
                    trayRow(excluding: [.version], compactIdentity: true, truncateIdentity: true)
                }

                // 5. Keep Tip visible with flexible tail-truncation alongside compact/truncated Identity.
                if model.hasContent(.tip) {
                    trayRow(excluding: [.version], compactIdentity: true, truncateIdentity: true, compactTip: true)
                }
            }

            Group {
                // 6. Drop Tip only after Identity & Tip compaction can no longer fit.
                if model.hasContent(.tip) {
                    trayRow(excluding: [.version, .tip], compactIdentity: false, truncateIdentity: false)
                }

                // 7. Compact Identity (filename + edited dot only, dropping metadata detail).
                if model.identity?.detail != nil {
                    trayRow(excluding: [.version, .tip], compactIdentity: true, truncateIdentity: false)
                }

                // 8. Middle-truncate filename BEFORE dropping Scope counts (and in single-file unfiltered mode).
                if model.hasContent(.identity) {
                    trayRow(excluding: [.version, .tip], compactIdentity: true, truncateIdentity: true)
                }

                // 9. Drop Scope, keeping middle-truncated Identity + higher-precedence slots.
                if model.hasContent(.scope) {
                    trayRow(excluding: [.version, .tip, .scope], compactIdentity: true, truncateIdentity: true)
                }

                // 10. Drop Identity when higher-precedence slots exist.
                if model.hasContent(.identity), hasSlotsAboveIdentity {
                    trayRow(excluding: [.version, .tip, .scope, .identity],
                            compactIdentity: true, truncateIdentity: true)
                }

                // 11. Drop Applied when Progress / Recovery / Mode exist.
                if model.hasContent(.applied), hasSlotsAboveApplied {
                    trayRow(excluding: [.version, .tip, .scope, .identity, .applied],
                            compactIdentity: true, truncateIdentity: true)
                }

                // 12. Drop Progress when Recovery / Mode exist.
                if model.hasContent(.progress), hasSlotsAboveProgress {
                    trayRow(excluding: [.version, .tip, .scope, .identity, .applied, .progress],
                            compactIdentity: true, truncateIdentity: true)
                }

                // 13. Flexible fallback: always fits any pane width without overflow or clipping.
                fallbackRow
            }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .padding(.horizontal, LuttyTheme.controlSpacing)
        .padding(.vertical, 3)
        .help(model.fullTooltip)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspace Info")
        .accessibilityIdentifier("lutty.status.info-area")
    }

    private var hasSlotsAboveIdentity: Bool {
        model.hasContent(.applied) || model.hasContent(.progress)
            || model.hasContent(.recovery) || model.hasContent(.mode)
    }

    private var hasSlotsAboveApplied: Bool {
        model.hasContent(.progress) || model.hasContent(.recovery) || model.hasContent(.mode)
    }

    private var hasSlotsAboveProgress: Bool {
        model.hasContent(.recovery) || model.hasContent(.mode)
    }

    /// Left-to-right display order for the non-trailing slots (`Recovery` replaces `Applied` when active).
    private static let leadingDisplayOrder: [InfoSlotKind] = [
        .identity, .scope, .recovery, .applied, .mode, .progress, .tip,
    ]

    private func trayRow(
        excluding excluded: Set<InfoSlotKind>,
        compactIdentity: Bool,
        truncateIdentity: Bool,
        compactTip: Bool = false
    ) -> some View {
        let leadingKinds = Self.leadingDisplayOrder.filter {
            !excluded.contains($0) && model.hasContent($0)
        }
        let showVersion = !excluded.contains(.version) && model.hasContent(.version)

        return HStack(alignment: .center, spacing: 6) {
            ForEach(Array(leadingKinds.enumerated()), id: \.element) { index, kind in
                if index > 0 {
                    middleDot
                }
                slotView(for: kind, compactIdentity: compactIdentity,
                         truncateIdentity: truncateIdentity, compactTip: compactTip, fixedWidth: true)
            }
            if showVersion {
                Spacer(minLength: LuttyTheme.rowSpacing)
                versionSlot(fixedWidth: true)
            }
        }
    }

    /// Guaranteed-fit final candidate in `ViewThatFits`: shows highest-precedence surviving slot(s) flexibly.
    private var fallbackRow: some View {
        let surviving = model.visibleKinds(limit: model.hasContent(.mode) && model.hasContent(.recovery) ? 2 : 1)
        let ordered = Self.leadingDisplayOrder.filter { surviving.contains($0) }
        let showVersion = surviving == [.version]

        return HStack(alignment: .center, spacing: 6) {
            ForEach(Array(ordered.enumerated()), id: \.element) { index, kind in
                if index > 0 {
                    middleDot
                }
                slotView(for: kind, compactIdentity: true, truncateIdentity: false, compactTip: false, fixedWidth: false)
            }
            if showVersion {
                Spacer(minLength: 0)
                versionSlot(fixedWidth: false)
            }
        }
    }

    private var middleDot: some View {
        Text("·")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            .fixedSize()
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func slotView(
        for kind: InfoSlotKind,
        compactIdentity: Bool,
        truncateIdentity: Bool,
        compactTip: Bool,
        fixedWidth: Bool
    ) -> some View {
        switch kind {
        case .identity:
            if let identity = model.identity {
                identitySlot(identity, compact: compactIdentity,
                             truncateName: truncateIdentity, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.identity.accessibilitySortPriority)
            }
        case .scope:
            if let scope = model.scope, !scope.isEmpty {
                scopeSlot(scope, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.scope.accessibilitySortPriority)
            }
        case .applied:
            if !model.applied.isEmpty, !model.isRecoveryOverridingApplied {
                appliedSlot(model.applied, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.applied.accessibilitySortPriority)
            }
        case .recovery:
            if !model.recoveryMessages.isEmpty {
                recoverySlot(model.recoveryMessages, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.recovery.accessibilitySortPriority)
            }
        case .mode:
            modeSlot(fixedWidth: fixedWidth)
                .accessibilitySortPriority(InfoSlotKind.mode.accessibilitySortPriority)
        case .progress:
            if let progress = model.progress {
                progressSlot(progress, fixedWidth: fixedWidth)
                    .accessibilitySortPriority(InfoSlotKind.progress.accessibilitySortPriority)
            }
        case .tip:
            if model.hasContent(.tip) {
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
        let tooltipDetail: String = {
            var parts: [String] = []
            if let detail = identity.detail, !detail.isEmpty { parts.append(detail) }
            if identity.isEdited { parts.append("Edited") }
            if onTapIdentity != nil { parts.append("Click to inspect in Media.") }
            return parts.isEmpty ? "Current open file." : parts.joined(separator: " · ")
        }()

        let label = HStack(spacing: 5) {
            Text(identity.fileName)
                .font(LuttyTheme.secondaryFont.weight(identity.muted ? .regular : .medium))
                .foregroundStyle(identity.muted ? LuttyTheme.secondary : LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: truncateName ? 104 : nil, alignment: .leading)
            if identity.isEdited, !identity.muted {
                Circle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            if !compact, let detail = identity.detail, !detail.isEmpty {
                middleDot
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
            if let onTapIdentity {
                Button(action: onTapIdentity) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel(axLabel)
            } else {
                label
                    .accessibilityLabel(axLabel)
            }
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .optionTooltip(identity.fileName, detail: tooltipDetail)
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
                    middleDot
                }
                Button {
                    onClearFilters?()
                } label: {
                    HStack(spacing: 4) {
                        Text("Filtered")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "xmark")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 24)
                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.35), lineWidth: 1) }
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
                    middleDot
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
        .accessibilityLabel("Applied edits: \(model.appliedText)")
        .accessibilityIdentifier("lutty.status.applied")
    }

    private func recoverySlot(_ messages: [String], fixedWidth: Bool) -> some View {
        let primaryMessage = messages.first ?? ""
        let detailText = messages.joined(separator: "\n")
        let content = HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
            Text(primaryMessage)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if onRecoveryAction != nil {
                Text("Details…")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(Color.orange)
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

    private func modeSlot(fixedWidth: Bool) -> some View {
        HStack(spacing: 6) {
            if let recording = model.effectiveRecordingMode {
                let recordAction = onTapRecording ?? onTapMode
                let pill = HStack(spacing: 5) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(recording.displayLabel)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(minHeight: 24)
                .background(Color.red.opacity(0.16), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.red.opacity(0.45), lineWidth: 1) }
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

            if let tool = model.effectiveToolMode {
                let chip = Text(tool.displayLabel)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(minHeight: 24)
                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.35), lineWidth: 1) }
                    .contentShape(Capsule())

                let toolAXLabel = "Mode: \(tool.displayLabel)"
                Group {
                    if let onTapMode {
                        Button(action: onTapMode) { chip }
                            .buttonStyle(.plain)
                            .accessibilityLabel(toolAXLabel)
                    } else {
                        chip
                            .accessibilityLabel(toolAXLabel)
                    }
                }
                .fixedSize(horizontal: fixedWidth, vertical: false)
                .optionTooltip(
                    tool.name,
                    detail: tool.tooltipDetail ?? tool.detail ?? "Active canvas mode. Click to focus or leave \(tool.name)."
                )
                .accessibilityIdentifier("lutty.status.mode")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func progressSlot(_ progress: InfoProgress, fixedWidth: Bool) -> some View {
        let tint: Color = progress.isPaused ? Color.orange : LuttyTheme.accent
        let label = HStack(spacing: 6) {
            if progress.isPaused {
                Image(systemName: "pause.circle.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(Color.orange)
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
                .foregroundStyle(progress.isPaused ? Color.orange : LuttyTheme.secondary)
                .lineLimit(1)
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())

        let detail = "\(progress.summary). Click to view Background Jobs."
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
        .optionTooltip("Background Jobs", detail: detail)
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
        let tipModel = model.activeTip
        let text = model.effectiveTipText ?? ""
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
                Button(action: onDismissTip) {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .optionTooltip("Dismiss Tip", detail: "Hide this tip.")
                .accessibilityLabel("Dismiss Tip")
                .accessibilityIdentifier("lutty.status.dismiss-tip")
            }
        }
        .frame(minHeight: 24)
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.status.tip")
    }

    @ViewBuilder
    private func versionSlot(fixedWidth: Bool) -> some View {
        if let label = model.versionLabel, !label.isEmpty {
            let tooltipDetail = model.versionTooltip ?? "Click for What’s New & About."
            let text = Text(label)
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary.opacity(0.85))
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
