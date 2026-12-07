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
    @EnvironmentObject private var workspace: Workspace
    private let showsProjectChrome: Bool
    private let showsProjectDivider: Bool
    private let compactProjectPill: Bool
    private let leading: Leading
    private let trailing: Trailing

    init(
        showsProjectChrome: Bool = true,
        showsProjectDivider: Bool = true,
        compactProjectPill: Bool = false,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.showsProjectChrome = showsProjectChrome
        self.showsProjectDivider = showsProjectDivider
        self.compactProjectPill = compactProjectPill
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
            if showsProjectChrome && workspace.projectSession.hasActiveProject {
                ProjectTopStripPill(workspace: workspace, compact: compactProjectPill)
                if ProjectReturnBreadcrumbPill.isVisible(for: workspace) {
                    ProjectReturnBreadcrumbPill(workspace: workspace)
                }
                if showsProjectDivider {
                    PreviewTopStripDivider()
                }
            }
            leading
            Spacer(minLength: 6)
                .layoutPriority(-1)
            trailing
        }
        .padding(.horizontal, PreviewTopStripMetrics.horizontalPadding)
        .frame(height: PreviewTopStripMetrics.height)
        .frame(maxWidth: .infinity)
        .clipped()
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

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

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
    let title: String?
    let systemImage: String?
    var isSelected: Bool = false
    var showsChevron: Bool = true

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    init(
        title: String?,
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
                    .accessibilityHidden(true)
            }
            if let title {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, title == nil ? 6 : 8)
        .frame(minWidth: 24, minHeight: 24)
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
        .accessibilityElement(children: .ignore)
        .onHover { hover.isHovered = $0 }
    }
}

/// Flat, borderless external display / AirPlay menu button for `PreviewTopStripBar` (`UX-252`).
@MainActor
struct ExternalDisplayTransportMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var controller: ExternalViewerController
    @StateObject private var hover = LuttyHoverBox()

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
/// `InfoTray`, avoiding duplicate filename chrome) and direct icon groups on the trailing side:
/// - **Edit / Auto:** `Enhance`, `AI Clean Up`, `Reset Edits`
/// - **Video Analysis & Frame:** `Detect Shots`, `Find Moments`, `Save Frame`
/// - **Display / View:** `Expand Preview`, `Full Screen Preview`, `External Display` (`Show Viewer On…`)
@MainActor
struct StagePreviewTopStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var widthBox = ValueBox<CGFloat>(666)

    init(workspace: Workspace) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
    }

    var body: some View {
        let regions = workspace.columnRegions
        let lockReason = workspace.activeCanvasModeLockReason
        let isReferenceTab = workspace.page == .settings || workspace.page == .help || workspace.page == .updates
        let isStreamProject = workspace.activeProject?.kind == .stream
        let showsAddMedia = !isReferenceTab
        let showsVideoActions = workspace.isVideo && workspace.selection != nil
        let showsEnhance = !isStreamProject && Workspace.enhanceTabs.contains(workspace.page)
        let showsCleanup = !isStreamProject && regions.showsRail && !isReferenceTab
        let showsResetEdits = !isStreamProject && !isReferenceTab
        let compactProjectPill = widthBox.value < 840
        let compactAddMedia = widthBox.value < 720
        let compactEnhance = widthBox.value < 640
        let compactSpacing = widthBox.value < 640
        let hasGroupA = showsEnhance || showsCleanup || showsResetEdits
        let showsExpand = regions.showsRail
        let showsFullscreen = WorkspaceSurface.stagePages.contains(workspace.page.automationName)

        let canRevertEdits = workspace.selection.map { workspace.isEdited($0) } ?? false
        let resetDetail: String = if let lockReason {
            lockReason
        } else if canRevertEdits, let name = workspace.selection?.lastPathComponent, !name.isEmpty {
            "Revert edits on \(name) to its original look. Undo (⌘Z) restores them."
        } else {
            "No edits to reset."
        }

        let detectingShots = workspace.shots.phase == .detecting
        let hasShotSuggestions = !workspace.visibleShotSuggestions.isEmpty
        let detectShotsTitle = detectingShots ? "Cancel Shot Detection" : "Detect Shots"
        let detectShotsDetail = lockReason
            ?? (detectingShots
                ? "Detecting shot changes… Click to cancel."
                : (workspace.shotDetectionUnavailableReason
                   ?? "Find shot changes in this video and suggest cuts. Nothing changes until you accept."))

        let selectedVideoCount = workspace.batchSelection.count { GradeEngine.isVideo($0) }
        let useMultiMomentsScope = selectedVideoCount > 1
        let findMomentsAvailability = useMultiMomentsScope
            ? workspace.findMomentsInFolderAvailability
            : workspace.findMomentsAvailability
        let findMomentsTitle = useMultiMomentsScope
            ? "Find Moments in \(selectedVideoCount) Selected Videos"
            : "Find Moments"
        let findMomentsDetail = lockReason
            ?? findMomentsAvailability.menuHelpTag
            ?? "Analyse sound and motion to suggest standout moments. Right-click for Moments options."

        let expanded = !regions.showsInspector

        PreviewTopStripBar(showsProjectDivider: showsAddMedia, compactProjectPill: compactProjectPill) {
            if showsAddMedia {
                StageTopStripAddMediaMenu(workspace: workspace, settings: settings, compact: compactAddMedia)
            }
        } trailing: {
            HStack(spacing: compactSpacing ? 2 : PreviewTopStripMetrics.itemSpacing) {
                // Group A: Edit / Auto
                if showsEnhance {
                    EnhanceControl(
                        model: workspace.enhancePresentation(
                            stillSteps: EnhancePreferences.encode(Set(settings.enhanceStillSteps)),
                            videoSteps: EnhancePreferences.encode(Set(settings.enhanceVideoSteps)),
                            modeLockReason: lockReason
                        ),
                        compact: compactEnhance
                    )
                }

                if showsCleanup {
                    PreviewTopStripButton(
                        systemImage: "sparkles",
                        accessibilityLabel: "AI Clean Up",
                        action: workspace.openCleanup
                    )
                    .disabled(lockReason != nil || workspace.selection == nil)
                    .accessibilityIdentifier("lutty.stage.topStrip.cleanup")
                    .optionTooltip(
                        "AI Clean Up",
                        detail: lockReason ?? (workspace.selection == nil
                            ? "Select a photo or video to clean up."
                            : "Open AI Clean Up for the current file.")
                    )
                }

                if showsResetEdits {
                    PreviewTopStripButton(
                        systemImage: "arrow.counterclockwise",
                        accessibilityLabel: "Revert Edits",
                        action: workspace.resetCurrentEdits
                    )
                    .disabled(lockReason != nil || !canRevertEdits)
                    .accessibilityIdentifier("lutty.stage.resetEdits")
                    .optionTooltip("Revert Edits", detail: resetDetail, action: .resetEdits)
                }

                // Group B: Video Analysis & Frame
                if showsVideoActions {
                    if hasGroupA {
                        PreviewTopStripDivider()
                    }

                    PreviewTopStripButton(
                        systemImage: "scissors.badge.ellipsis",
                        isSelected: detectingShots || hasShotSuggestions,
                        accessibilityLabel: detectShotsTitle
                    ) {
                        if detectingShots {
                            workspace.cancelShotDetection()
                        } else {
                            workspace.detectShots()
                        }
                    }
                    .disabled(lockReason != nil || (!detectingShots && !workspace.canDetectShots))
                    .accessibilityIdentifier("lutty.stage.topStrip.detectShots")
                    .optionTooltip(detectShotsTitle, detail: detectShotsDetail, action: .detectShots)

                    PreviewTopStripButton(
                        systemImage: moments.playMomentsOnly ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack",
                        isSelected: moments.running || moments.playMomentsOnly,
                        accessibilityLabel: findMomentsTitle
                    ) {
                        if useMultiMomentsScope {
                            workspace.findMomentsInFolder()
                        } else {
                            workspace.findMomentsForCurrent()
                        }
                    }
                    .disabled(lockReason != nil || findMomentsAvailability.isDisabled)
                    .contextMenu {
                        TransportMomentsMenuItems(workspace: workspace, moments: moments)
                    }
                    .accessibilityIdentifier("lutty.stage.topStrip.findMoments")
                    .optionTooltip(findMomentsTitle, detail: findMomentsDetail, action: .findMoments)

                    StageTopStripSaveFrameMenu(workspace: workspace, modeLockReason: lockReason)
                }

                // Group C: Display / View
                if hasGroupA || showsVideoActions {
                    PreviewTopStripDivider()
                }

                if showsExpand {
                    PreviewTopStripButton(
                        systemImage: "arrow.left.and.right",
                        isSelected: expanded,
                        accessibilityLabel: "Expand Preview"
                    ) {
                        workspace.toggleLayoutRegion(.inspector)
                    }
                    .accessibilityValue(expanded ? "Expanded" : "Not expanded")
                    .accessibilityIdentifier("lutty.stage.expandPreview")
                    .optionTooltip(
                        "Expand Preview",
                        detail: expanded
                            ? "Hides the Inspector. The Inspector is hidden; click to show it beside the preview again."
                            : "Hides the Inspector so the preview takes the width. Click again to show it.",
                        action: .toggleInspector
                    )
                }

                if showsFullscreen {
                    PreviewTopStripButton(
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        accessibilityLabel: "Full Screen Preview",
                        action: workspace.togglePreviewFullscreen
                    )
                    .disabled(workspace.selection == nil)
                    .accessibilityIdentifier("lutty.stage.fullscreen")
                    .optionTooltip(
                        "Full Screen Preview",
                        detail: workspace.selection == nil
                            ? "Select media before opening full-screen preview."
                            : "Fills the screen with the picture. Esc returns."
                    )
                }

                ExternalDisplayTransportMenu(workspace: workspace)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if abs(widthBox.value - proxy.size.width) > 1 {
                            widthBox.value = proxy.size.width
                        }
                    }
                    .onChange(of: proxy.size.width) { _, next in
                        if abs(widthBox.value - next) > 1 {
                            widthBox.value = next
                        }
                    }
            }
        }
    }
}

/// Leading **Add Media** menu on `StagePreviewTopStrip` (`Open Folder…`, `Add Media Files…`, and bundled examples).
@MainActor
private struct StageTopStripAddMediaMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    var compact = false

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
                title: compact ? nil : "Add Media",
                systemImage: "folder.badge.plus",
                isSelected: workspace.media.isEmpty,
                showsChevron: !compact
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

/// Direct icon-only **Save Frame** menu (`camera`) on `StagePreviewTopStrip` for video clips.
@MainActor
private struct StageTopStripSaveFrameMenu: View {
    @ObservedObject var workspace: Workspace
    let modeLockReason: String?
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let disabled = modeLockReason != nil || workspace.duration <= 0
        Menu {
            SaveFrameMenuItems(workspace: workspace)
        } label: {
            Image(systemName: "camera")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(
                    hover.isHovered && !disabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)
                )
                .padding(.horizontal, 6)
                .frame(minWidth: 24, minHeight: 24)
                .background {
                    if hover.isHovered && !disabled {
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
        .disabled(disabled)
        .opacity(disabled ? LuttyTheme.disabledOpacity : 1)
        .accessibilityLabel("Save Frame")
        .accessibilityIdentifier("lutty.stage.topStrip.saveFrame")
        .optionTooltip(
            "Save Frame",
            detail: modeLockReason
                ?? (workspace.duration > 0
                    ? "Save or copy the current frame at full resolution, or set it as the reel cover."
                    : "Select a video first."),
            action: .grabFrame
        )
    }
}
