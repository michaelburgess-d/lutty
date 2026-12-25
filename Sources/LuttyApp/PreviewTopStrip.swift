import AppKit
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
                FinishReturnButton(finish: workspace.finish)
                if workspace.collectionsLoaded {
                    CollectionReturnButton(workspace: workspace, collections: workspace.collections)
                }
                if workspace.clipsLoaded {
                    ClipSequenceReturnButton(workspace: workspace, clips: workspace.clips)
                }
                if showsProjectDivider {
                    PreviewTopStripDivider()
                }
            }
            // On every page, so nobody forgets that they are live.
            LiveIndicators(workspace: workspace, compact: compactProjectPill)
                .layoutPriority(1)
            leading
            Spacer(minLength: 6)
                .layoutPriority(-1)
            trailing
        }
        .padding(.horizontal, PreviewTopStripMetrics.horizontalPadding)
        .frame(height: PreviewTopStripMetrics.height)
        .frame(maxWidth: .infinity)
        .clipped()
        .background(LuttyTheme.chrome)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stage.topStrip")
    }
}

/// Pipe-free spatial gap between logical groups inside `PreviewTopStripBar` (`DESIGN-GUIDE.md §5.4`, DG-12).
struct PreviewTopStripDivider: View {
    var body: some View {
        Color.clear
            .frame(width: 12, height: 1)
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
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(LuttyTheme.iconSmallFont.weight(isSelected ? .medium : .regular))
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isSelected ? activeTint : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
            .padding(.horizontal, title == nil ? 6 : 9)
            .frame(minWidth: 26, minHeight: 26)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(activeTint.opacity(0.16))
                } else if hover.isHovered && isEnabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.elevated)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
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
/// `InfoTray`, avoiding duplicate filename chrome) and direct local-only icon groups on the trailing side:
/// - **Edit / Auto:** `Enhance`, `Revert Edits`
/// - **Frame:** `Save Frame`
/// - **Display / View:** `Single | Multi` (+ Multi paging when active), `Guides`, `Full Screen Preview`, `External Display` (`Show Viewer On…`)
///
/// When the strip is narrow, labels go in order of importance: Guides, Frame, Add Media, the project's name, Revert.
/// Enhance keeps its label at every normal window size. Expand Preview is in the View menu, the palette and its key.
@MainActor
struct StagePreviewTopStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var widthBox = ValueBox<CGFloat>(666)

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    var body: some View {
        let regions = workspace.columnRegions
        let lockReason = workspace.activeCanvasModeLockReason
        let isReferenceTab = workspace.page == .settings || workspace.page == .help || workspace.page == .updates
        let isStreamProject = workspace.activeProject?.kind == .stream
        let showsAddMedia = !isReferenceTab
        let showsVideoActions = workspace.isVideo && workspace.selection != nil
        let showsEnhance = !isStreamProject && Workspace.enhanceTabs.contains(workspace.page)
        let showsResetEdits = !isStreamProject && !isReferenceTab
        let multiActive = workspace.multiPreviewEffective
        let compactGuides = widthBox.value < 850 || multiActive
        let compactFrame = widthBox.value < 805 || multiActive
        let compactAddMedia = widthBox.value < 750 || multiActive
        let compactProjectPill = widthBox.value < 690 || multiActive
        let compactRevert = widthBox.value < 620 || multiActive
        let compactEnhance = widthBox.value < 440
        let compactSpacing = widthBox.value < 700 || multiActive
        let hasGroupA = showsEnhance || showsResetEdits
        let showsStageViewControls = regions.showsPreviewControls
        let showsFullscreen = WorkspaceSurface.stagePages.contains(workspace.page.automationName)

        let canRevertEdits = workspace.selection.map { workspace.isEdited($0) } ?? false
        let resetDetail: String = if let lockReason {
            lockReason
        } else if canRevertEdits, let name = workspace.selection?.itemName, !name.isEmpty {
            "Puts \(name) back to its original look. ⌘Z brings the edits back."
        } else {
            "No edits to revert."
        }

        PreviewTopStripBar(showsProjectDivider: showsAddMedia, compactProjectPill: compactProjectPill) {
            if showsAddMedia {
                StageTopStripAddMediaMenu(workspace: workspace, settings: settings, compact: compactAddMedia)
            }
        } trailing: {
            HStack(spacing: compactSpacing ? 2 : PreviewTopStripMetrics.itemSpacing) {
                // Group A: Edit / Auto
                if showsEnhance {
                    StageEnhanceControl(workspace: workspace, settings: settings, modeLockReason: lockReason,
                                        compact: compactEnhance)
                }

                if showsResetEdits {
                    StageRevertEditsButton(
                        canRevert: canRevertEdits && lockReason == nil,
                        count: canRevertEdits
                            ? max(1, workspace.ignoringSliderTicks { workspace.editsLineSummary() }.segments.count) : 0,
                        compact: compactRevert,
                        detail: resetDetail,
                        action: workspace.resetCurrentEdits
                    )
                }

                // Group B: Frame Capture
                if showsVideoActions {
                    if hasGroupA {
                        PreviewTopStripDivider()
                    }

                    StageTopStripSaveFrameMenu(workspace: workspace, modeLockReason: lockReason, compact: compactFrame)
                }

                // Group C: Display / View
                if hasGroupA || showsVideoActions {
                    PreviewTopStripDivider()
                }

                if showsStageViewControls {
                    StageArrangementControl(workspace: workspace)
                    if multiActive {
                        MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview, compact: true)
                    }
                    StageGuidesHUDControl(workspace: workspace, compact: compactGuides)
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
                            : "Fills the screen with the picture. Esc returns.",
                        action: .fullScreenPreview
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

/// Reads the open file's edits for the Enhance button, so a slider drag redraws this and not the whole strip.
@MainActor
private struct StageEnhanceControl: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    @ObservedObject private var stabilisationSession: StabilisationSession
    let modeLockReason: String?
    let compact: Bool

    init(workspace: Workspace, settings: LuttySettings, modeLockReason: String?, compact: Bool) {
        self.workspace = workspace
        self.settings = settings
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
        self.modeLockReason = modeLockReason
        self.compact = compact
    }

    var body: some View {
        let _ = stabilisationSession.cameraStabilisation
        EnhanceControl(
            model: workspace.enhancePresentation(
                stillSteps: EnhancePreferences.encode(Set(settings.enhanceStillSteps)),
                videoSteps: EnhancePreferences.encode(Set(settings.enhanceVideoSteps)),
                modeLockReason: modeLockReason
            ),
            compact: compact
        )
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

/// Labelled **Frame ▾** capture & Reel Cover menu on `StagePreviewTopStrip` for video clips (`UXP-11`, Plan 117 §2.3).
@MainActor
private struct StageTopStripSaveFrameMenu: View {
    @ObservedObject var workspace: Workspace
    let modeLockReason: String?
    var compact: Bool = false

    var body: some View {
        let disabled = modeLockReason != nil || workspace.duration <= 0
        Menu {
            SaveFrameMenuItems(workspace: workspace)
        } label: {
            PreviewTopStripMenuLabel(
                title: compact ? nil : "Frame",
                systemImage: "camera",
                showsChevron: !compact
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabled)
        .opacity(disabled ? LuttyTheme.disabledOpacity : 1)
        .accessibilityLabel("Frame")
        .accessibilityIdentifier("lutty.stage.topStrip.saveFrame")
        .optionTooltip(
            "Frame",
            detail: modeLockReason
                ?? (workspace.duration > 0
                    ? "Save or copy the graded video frame at full resolution, or set the playhead as the Reel Cover."
                    : "Select a video first."),
            action: .grabFrame
        )
    }
}

/// Clearly legible labelled **Revert** control beside Enhance (`DESIGN-GUIDE.md §5.4`, DG-10).
/// Stays discoverable even when clean. With edits it shows how many kinds of edit the file has, in an amber badge.
@MainActor
private struct StageRevertEditsButton: View {
    let canRevert: Bool
    let count: Int
    var compact: Bool = false
    let detail: String
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.counterclockwise")
                    .font(LuttyTheme.iconSmallFont.weight(.medium))
                    .foregroundStyle(canRevert ? LuttyTheme.warning : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                if !compact {
                    Text("Revert")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(canRevert ? LuttyTheme.primary : LuttyTheme.secondary)
                        .lineLimit(1)
                }
                if canRevert {
                    Text("\(count)")
                        .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.warning)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background { Capsule().fill(LuttyTheme.warning.opacity(0.18)) }
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, compact ? 7 : 9)
            .frame(minWidth: 26, minHeight: 26)
            .background {
                if canRevert {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .disabled(!canRevert)
        .opacity(canRevert ? 1 : 0.62)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Revert Edits")
        .accessibilityValue(count == 0 ? "No edits" : count == 1 ? "1 edit" : "\(count) edits")
        .accessibilityIdentifier("lutty.stage.resetEdits")
        .optionTooltip("Revert Edits", detail: detail, action: .resetEdits)
    }
}
