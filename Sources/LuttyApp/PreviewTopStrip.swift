import LuttyCore
import SwiftUI

/// Metrics and shared flat chrome for the global Preview Top Strip mounted consistently across every preview surface
/// (Standard Stage, Capture, Composite, Stream, Unify Storyboard, and Workflow Graph).
///
/// Design rules:
/// - Flat, borderless toolbar buttons inside a single `LuttyTheme.rail` strip with a 1 pt bottom divider.
/// - Never wraps buttons in an outer rounded card border ("borders within borders").
/// - Never scrolls horizontally; controls fit cleanly inside the column width.
enum PreviewTopStripMetrics {
    static let height: CGFloat = 34
    static let horizontalPadding: CGFloat = 10
    static let itemSpacing: CGFloat = 4
}

@MainActor
struct PreviewTopStripBar<Leading: View, Trailing: View>: View {
    private let leading: Leading
    private let trailing: Trailing

    init(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
            leading
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, PreviewTopStripMetrics.horizontalPadding)
        .frame(height: PreviewTopStripMetrics.height)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stage.topStrip")
    }
}

/// Subtle vertical separator between logical groups inside `PreviewTopStripBar`.
struct PreviewTopStripDivider: View {
    var body: some View {
        Rectangle()
            .fill(LuttyTheme.divider)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}

/// Flat, borderless toolbar button for `PreviewTopStripBar` — uses hover tint and accent active fill with zero border.
@MainActor
struct PreviewTopStripButton: View {
    let title: String?
    let systemImage: String?
    var isSelected: Bool = false
    var isDestructive: Bool = false
    var tint: Color? = nil
    var accessibilityLabel: String? = nil
    let action: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.isEnabled) private var isEnabled

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    init(
        _ title: String? = nil,
        systemImage: String? = nil,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        tint: Color? = nil,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isDestructive = isDestructive
        self.tint = tint
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    private var activeTint: Color {
        if let tint { return tint }
        if isDestructive { return .red }
        return LuttyTheme.accent
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isSelected ? activeTint : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
            .padding(.horizontal, title == nil ? 6 : 8)
            .frame(minWidth: 24, minHeight: 24)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(activeTint.opacity(0.16))
                } else if hover.isHovered && isEnabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.raised.opacity(0.85))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.42)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(accessibilityLabel ?? title ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Flat, borderless menu label styled identically to `PreviewTopStripButton` (for template pickers, actions menus, etc.).
@MainActor
struct PreviewTopStripMenuLabel: View {
    let title: String
    let systemImage: String?
    var isSelected: Bool = false
    var showsChevron: Bool = true

    @StateObject private var hover = HoverState()
    @Environment(\.isEnabled) private var isEnabled

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    init(
        title: String,
        systemImage: String? = nil,
        isSelected: Bool = false,
        showsChevron: Bool = true
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.showsChevron = showsChevron
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
            }
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? LuttyTheme.accent : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 24)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(LuttyTheme.accent.opacity(0.16))
            } else if hover.isHovered && isEnabled {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(LuttyTheme.raised.opacity(0.85))
            }
        }
        .opacity(isEnabled ? 1 : 0.42)
        .contentShape(Rectangle())
        .onHover { hover.isHovered = $0 }
    }
}

/// Flat, borderless external display / AirPlay menu button for `PreviewTopStripBar` (`UX-252`).
@MainActor
struct ExternalDisplayTransportMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var controller: ExternalViewerController
    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _controller = ObservedObject(wrappedValue: workspace.externalViewer)
    }

    var body: some View {
        let displays = controller.availableSecondaryDisplays
        let active = controller.isActive
        Menu {
            if displays.isEmpty {
                Text(ExternalViewerController.noDisplayDisabledReason)
            } else {
                Button {
                    workspace.setExternalViewerDisplay(nil)
                } label: {
                    if !active { Label("Main Window Only", systemImage: "checkmark") }
                    else { Text("Main Window Only") }
                }
                Divider()
                ForEach(displays) { display in
                    Button {
                        workspace.setExternalViewerDisplay(display.id)
                    } label: {
                        if controller.activeDisplayID == display.id {
                            Label(display.name, systemImage: "checkmark")
                        } else {
                            Text(display.name)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: active ? "display.2" : "airplayvideo")
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(
                    active ? LuttyTheme.accent
                    : (hover.isHovered && !displays.isEmpty ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88))
                )
                .padding(.horizontal, 6)
                .frame(minWidth: 24, minHeight: 24)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.16))
                    } else if hover.isHovered && !displays.isEmpty {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hover.isHovered = $0 }
        .disabled(displays.isEmpty)
        .opacity(displays.isEmpty ? 0.42 : 1)
        .accessibilityLabel("Show Viewer On")
        .accessibilityValue(controller.activeDisplayName ?? "Main Window Only")
        .accessibilityIdentifier("lutty.stage.externalDisplay")
        .optionTooltip(
            "Show Viewer On… (External Display / AirPlay)",
            detail: displays.isEmpty
                ? ExternalViewerController.noDisplayDisabledReason
                : (controller.activeDisplayName.map { "Showing clean Zoom-to-Fit viewer on \($0)." }
                   ?? "Show a clean Zoom-to-Fit picture on an external display or AirPlay TV.")
        )
    }
}

/// Standard editing-stage top strip populated with compact file identity on the leading side and
/// Moments, Save Frame, Enhance, AI Clean Up, and External Display ("Show Viewer On…") on the trailing side.
@MainActor
struct StagePreviewTopStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    var body: some View {
        let regions = workspace.columnRegions
        let lockReason = workspace.activeCanvasModeLockReason
        let showsVideoActions = workspace.isVideo && workspace.selection != nil
        let showsEnhance = Workspace.enhanceTabs.contains(workspace.page)
        let showsCleanup = regions.showsRail && workspace.page != .settings
        let hasFileActions = showsVideoActions || showsEnhance || showsCleanup
        let hasSecondaryActions = showsVideoActions || showsCleanup

        PreviewTopStripBar {
            StageTopStripFileIdentity(workspace: workspace)
        } trailing: {
            ViewThatFits(in: .horizontal) {
                trailingContent(
                    folded: false,
                    showsVideoActions: showsVideoActions,
                    showsEnhance: showsEnhance,
                    showsCleanup: showsCleanup,
                    hasFileActions: hasFileActions,
                    lockReason: lockReason
                )
                .fixedSize(horizontal: true, vertical: false)

                if hasSecondaryActions {
                    trailingContent(
                        folded: true,
                        showsVideoActions: showsVideoActions,
                        showsEnhance: showsEnhance,
                        showsCleanup: showsCleanup,
                        hasFileActions: hasFileActions,
                        lockReason: lockReason
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    private func trailingContent(
        folded: Bool,
        showsVideoActions: Bool,
        showsEnhance: Bool,
        showsCleanup: Bool,
        hasFileActions: Bool,
        lockReason: String?
    ) -> some View {
        HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
            if folded {
                StageTopStripFoldedActionsMenu(
                    workspace: workspace,
                    showsVideoActions: showsVideoActions,
                    showsCleanup: showsCleanup,
                    modeLockReason: lockReason
                )
            } else if showsVideoActions {
                StageTopStripMomentsMenu(workspace: workspace, modeLockReason: lockReason)
                StageTopStripSaveFrameMenu(workspace: workspace, modeLockReason: lockReason)
            }

            if showsEnhance {
                EnhanceControl(
                    model: workspace.enhancePresentation(
                        stillSteps: EnhancePreferences.encode(Set(settings.enhanceStillSteps)),
                        videoSteps: EnhancePreferences.encode(Set(settings.enhanceVideoSteps)),
                        modeLockReason: lockReason
                    ),
                    compact: false
                )
            }

            if !folded && showsCleanup {
                aiCleanupButton(lockReason: lockReason)
            }

            if hasFileActions {
                PreviewTopStripDivider()
            }

            ExternalDisplayTransportMenu(workspace: workspace)
        }
    }

    private func aiCleanupButton(lockReason: String?) -> some View {
        let reason = lockReason ?? (workspace.selection == nil ? "Select a photo or video first." : nil)
        return PreviewTopStripButton(
            "AI Clean Up",
            systemImage: "sparkles",
            accessibilityLabel: "AI Clean Up",
            action: workspace.openCleanup
        )
        .disabled(reason != nil)
        .optionTooltip(
            "AI Clean Up",
            detail: reason ?? "Remove or replace objects with generative AI. Opens in AI with the selected media."
        )
    }
}

/// Compact file identity on the leading side of `StagePreviewTopStrip`.
@MainActor
private struct StageTopStripFileIdentity: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if let file = workspace.selection {
            let summary = contextSummary
            HStack(spacing: 5) {
                Text(file.lastPathComponent)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let summary, !summary.isEmpty {
                    Text("· \(summary)")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
            }
            .frame(minWidth: 80, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lutty.stage.topStrip.identity")
        }
    }

    private var contextSummary: String? {
        var parts: [String] = []
        if workspace.isVideo, workspace.duration > 0 {
            parts.append(SingleClipShotNaming.durationSeconds(workspace.duration))
        } else if !workspace.isVideo {
            let size = workspace.sourceSize
            if size.width > 0, size.height > 0 {
                parts.append("\(Int(size.width.rounded())) × \(Int(size.height.rounded()))")
            }
        }
        if let style = workspace.previewIdentityStyleText {
            parts.append(style)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Flat top-strip **Moments** menu observing `workspace.moments` cleanly.
@MainActor
private struct StageTopStripMomentsMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController
    let modeLockReason: String?

    init(workspace: Workspace, modeLockReason: String?) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
        self.modeLockReason = modeLockReason
    }

    var body: some View {
        let active = moments.playMomentsOnly
        Menu {
            TransportMomentsMenuItems(workspace: workspace, moments: moments)
        } label: {
            PreviewTopStripMenuLabel(
                title: "Moments",
                systemImage: active ? "sparkles.rectangle.stack.fill" : "sparkles",
                isSelected: active,
                showsChevron: true
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(modeLockReason != nil)
        .accessibilityLabel("Moments")
        .accessibilityValue(active ? "Playing moments only" : "")
        .optionTooltip(
            "Moments",
            detail: modeLockReason
                ?? "Find the lively parts of this clip. Press M during playback, or Find Moments to analyse sound and motion.",
            action: .findMoments
        )
    }
}

/// Flat top-strip **Save Frame** menu.
@MainActor
private struct StageTopStripSaveFrameMenu: View {
    @ObservedObject var workspace: Workspace
    let modeLockReason: String?

    var body: some View {
        let disabledReason = modeLockReason ?? (workspace.duration <= 0 ? "Select a video first." : nil)
        Menu {
            SaveFrameMenuItems(workspace: workspace)
        } label: {
            PreviewTopStripMenuLabel(
                title: "Save Frame",
                systemImage: "camera",
                isSelected: false,
                showsChevron: true
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabledReason != nil)
        .accessibilityLabel("Save Frame")
        .optionTooltip(
            "Save Frame",
            detail: disabledReason ?? "Save or copy this frame as an image at full resolution."
        )
    }
}

/// Narrow-width `Actions ▾` menu folding secondary file actions while keeping `Enhance` and External Viewer visible.
@MainActor
private struct StageTopStripFoldedActionsMenu: View {
    @ObservedObject var workspace: Workspace
    let showsVideoActions: Bool
    let showsCleanup: Bool
    let modeLockReason: String?

    var body: some View {
        let disabled = modeLockReason != nil
        Menu {
            if showsVideoActions {
                Menu("Moments") {
                    TransportMomentsMenuItems(workspace: workspace, moments: workspace.moments)
                }
                .disabled(modeLockReason != nil)
                Menu("Save Frame") {
                    SaveFrameMenuItems(workspace: workspace)
                }
                .disabled(modeLockReason != nil || workspace.duration <= 0)
            }
            if showsCleanup {
                if showsVideoActions { Divider() }
                Button("AI Clean Up", systemImage: "sparkles", action: workspace.openCleanup)
                    .disabled(modeLockReason != nil || workspace.selection == nil)
            }
        } label: {
            PreviewTopStripMenuLabel(
                title: "Actions",
                systemImage: nil,
                isSelected: false,
                showsChevron: true
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabled)
        .accessibilityLabel("Actions")
        .optionTooltip(
            "Actions",
            detail: modeLockReason ?? "Moments, Save Frame, and AI Clean Up for the current file."
        )
    }
}
