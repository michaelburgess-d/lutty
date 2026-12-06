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
            LuttyDivider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stage.topStrip")
    }
}

/// Subtle vertical separator between logical groups inside `PreviewTopStripBar`.
struct PreviewTopStripDivider: View {
    var body: some View {
        LuttyDivider(vertical: true)
            .frame(height: 14)
            .padding(.horizontal, 3)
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
        if isDestructive { return LuttyTheme.error }
        return LuttyTheme.accent
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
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
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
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
                    .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
            }
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? LuttyTheme.accent : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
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
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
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
                .font(LuttyTheme.captionFont.weight(active ? .semibold : .medium))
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
        .opacity(displays.isEmpty ? LuttyTheme.disabledOpacity : 1)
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

/// Standard editing-stage top strip populated with **Add Media** on the leading side (file identity lives in
/// `InfoTray`, avoiding duplicate filename chrome) and stable **Enhance**, **Actions ▾** (`Moments`, `Save Frame`,
/// `AI Clean Up`), and **External Display** (`Show Viewer On…`) on the trailing side (`A1-06`, `A1-11`).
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
        let showsAddMedia = workspace.page != .settings && workspace.page != .help && workspace.page != .updates
        let showsVideoActions = workspace.isVideo && workspace.selection != nil
        let showsEnhance = Workspace.enhanceTabs.contains(workspace.page)
        let showsCleanup = regions.showsRail && workspace.page != .settings
        let hasSecondaryActions = showsVideoActions || showsCleanup
        let hasFileActions = showsEnhance || hasSecondaryActions

        PreviewTopStripBar {
            if showsAddMedia {
                StageTopStripAddMediaMenu(workspace: workspace, settings: settings)
            }
        } trailing: {
            HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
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

                if hasSecondaryActions {
                    StageTopStripActionsMenu(
                        workspace: workspace,
                        showsVideoActions: showsVideoActions,
                        showsCleanup: showsCleanup,
                        modeLockReason: lockReason
                    )
                }

                if hasFileActions {
                    PreviewTopStripDivider()
                }

                ExternalDisplayTransportMenu(workspace: workspace)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
    }
}

/// Leading **Add Media** menu on `StagePreviewTopStrip` (`Open Folder…`, `Add Media Files…`, and bundled examples).
@MainActor
private struct StageTopStripAddMediaMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings

    var body: some View {
        Menu {
            Button("Open Folder…", systemImage: "folder", action: workspace.openFolder)
                .menuShortcut(.openFolder, in: settings.shortcuts)
            Button("Add Media Files…", systemImage: "plus", action: workspace.importMedia)
                .menuShortcut(.importMedia, in: settings.shortcuts)
            if workspace.hasBundledExamples && workspace.examples.isEmpty {
                Divider()
                Button("Load Examples", systemImage: "sparkles.rectangle.stack") {
                    Task { await workspace.loadExamples() }
                }
            }
        } label: {
            PreviewTopStripMenuLabel(
                title: "Add Media",
                systemImage: "folder.badge.plus",
                isSelected: workspace.media.isEmpty,
                showsChevron: true
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Add Media")
        .accessibilityIdentifier("lutty.stage.topStrip.addMedia")
        .optionTooltip(
            "Add Media",
            detail: "Open a folder or add photos and videos to your library.",
            action: .openFolder
        )
    }
}

/// Stable `Actions ▾` menu holding secondary file actions (`Moments`, `Save Frame`, `AI Clean Up`) at all widths
/// so top-strip controls never vanish unexpectedly when resizing (`A1-11`).
@MainActor
private struct StageTopStripActionsMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController
    let showsVideoActions: Bool
    let showsCleanup: Bool
    let modeLockReason: String?

    init(workspace: Workspace, showsVideoActions: Bool, showsCleanup: Bool, modeLockReason: String?) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
        self.showsVideoActions = showsVideoActions
        self.showsCleanup = showsCleanup
        self.modeLockReason = modeLockReason
    }

    var body: some View {
        let disabled = modeLockReason != nil
        let momentsActive = showsVideoActions && moments.playMomentsOnly
        Menu {
            if showsVideoActions {
                Menu("Moments") {
                    TransportMomentsMenuItems(workspace: workspace, moments: moments)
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
                systemImage: momentsActive ? "sparkles.rectangle.stack.fill" : nil,
                isSelected: momentsActive,
                showsChevron: true
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabled)
        .accessibilityLabel("Actions")
        .accessibilityIdentifier("lutty.stage.topStrip.actions")
        .optionTooltip(
            "Actions",
            detail: modeLockReason ?? "Moments, Save Frame, and AI Clean Up for the current file."
        )
    }
}
