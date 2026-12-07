import LuttyCore
import SwiftUI

extension ProjectKind {
    /// Tab-harmonised accent tint for Project Hub cards, badges, and top-strip chrome.
    @MainActor
    var accentColor: Color {
        switch self {
        case .mediaEdit: LuttyTheme.railAccent(for: .media)
        case .reel: LuttyTheme.railAccent(for: .unify)
        case .composite: LuttyTheme.railAccent(for: .export)
        case .stream: LuttyTheme.railAccent(for: .record)
        }
    }
}

/// Flat, borderless project switcher menu pill mounted at the leading edge of `PreviewTopStripBar`
/// (Plan 102 §4.1, Decision D-8). Shows `<kind-symbol> <displayName> · <kind.displayName>`, a subtle
/// warning-tinted dot when an unsaved scratch project has mutations, and a transient `"Saved"` capsule
/// after saving.
@MainActor
struct ProjectTopStripPill: View {
    @ObservedObject var workspace: Workspace
    var compact: Bool = false

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let session = workspace.projectSession
        if let project = session.activeProject {
            let isUnsavedScratch = session.hasUnsavedScratchProject
            let isBusy = session.isTransitioning
            let availableRecents = session.recentProjects.filter { $0.isAvailable && $0.resolvedURL != nil }
            let selectedCount = selectedMediaCountForSpawn
            let streamTake = project.kind == .stream ? workspace.loadedRecord?.review : nil
            let canSpawnFromSelection = project.kind == .mediaEdit && selectedCount > 0
            let canSpawnFromTake = streamTake?.takeDirectory != nil

            HStack(spacing: 6) {
                Menu {
                    Button("Save Project", systemImage: "square.and.arrow.down") {
                        Task { await workspace.saveProject() }
                    }
                    .disabled(isBusy)

                    Button("Save Project As…", systemImage: "square.and.arrow.down.on.square") {
                        workspace.saveProjectAsPanel(promotingScratch: project.isScratch)
                    }
                    .disabled(isBusy)

                    Button("Project Settings…", systemImage: "slider.horizontal.3") {
                        workspace.presentProjectSettings()
                    }
                    .disabled(isBusy)

                    Button("Consolidate Media into Project…", systemImage: "folder.badge.plus") {
                        workspace.consolidateProjectMediaPanel()
                    }
                    .disabled(isBusy)

                    Divider()

                    Button("New Project…", systemImage: "plus.rectangle.on.folder") {
                        workspace.presentNewProjectHub()
                    }
                    .disabled(isBusy)

                    Button("Open Project…", systemImage: "folder") {
                        workspace.openProjectPanel()
                    }
                    .disabled(isBusy)

                    if !availableRecents.isEmpty {
                        Menu("Open Recent") {
                            ForEach(availableRecents) { recent in
                                let isCurrent = recent.resolvedURL == project.packageURL
                                Button {
                                    guard let url = recent.resolvedURL else { return }
                                    Task { await workspace.openProject(at: url) }
                                } label: {
                                    let label = "\(recent.entry.name) · \(recent.entry.kind.displayName)"
                                    if isCurrent {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Text(label)
                                    }
                                }
                                .disabled(isCurrent || isBusy)
                            }
                            Divider()
                            Button("Clear Recent Projects", role: .destructive) {
                                workspace.clearRecentProjects()
                            }
                            .disabled(isBusy)
                        }
                    }

                    Button("Close Project", systemImage: "xmark.rectangle") {
                        Task { _ = await workspace.closeCurrentProject(confirmUnsaved: true) }
                    }
                    .disabled(isBusy)

                    if canSpawnFromSelection || canSpawnFromTake {
                        Divider()
                    }

                    if canSpawnFromSelection {
                        let reelTitle = selectedCount > 1
                            ? "Create Reel Project from \(selectedCount) Selected…"
                            : "Create Reel Project from Selected…"
                        let compositeTitle = selectedCount > 1
                            ? "Create Composite Project from \(selectedCount) Selected…"
                            : "Create Composite Project from Selected…"

                        Button(reelTitle, systemImage: ProjectKind.reel.symbolName) {
                            Task { await workspace.spawnProjectFromSelection(kind: .reel) }
                        }
                        .disabled(isBusy)

                        Button(compositeTitle, systemImage: ProjectKind.composite.symbolName) {
                            Task { await workspace.spawnProjectFromSelection(kind: .composite) }
                        }
                        .disabled(isBusy)
                    }

                    if let take = streamTake, take.takeDirectory != nil {
                        Button("Open Take in New Composite Project…", systemImage: ProjectKind.composite.symbolName) {
                            Task { await workspace.spawnCompositeProjectFromTake(take) }
                        }
                        .disabled(isBusy)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: project.kind.symbolName)
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(project.kind.accentColor)
                            .accessibilityHidden(true)

                        Text(project.displayName)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: compact ? 130 : 180, alignment: .leading)

                        if !compact {
                            LuttyMiddleDot(font: LuttyTheme.captionFont)
                            Text(project.kind.displayName)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }

                        if isUnsavedScratch {
                            Circle()
                                .fill(LuttyTheme.warning)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }

                        Image(systemName: "chevron.down")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 8)
                    .frame(minWidth: 24, minHeight: 24)
                    .background {
                        if hover.isHovered {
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
                .accessibilityLabel(
                    "\(project.displayName), \(project.kind.displayName) project\(isUnsavedScratch ? ", unsaved changes" : "")"
                )
                .accessibilityIdentifier("lutty.project.topStrip.menu")
                .optionTooltip(
                    "\(project.displayName) · \(project.kind.displayName)",
                    detail: isUnsavedScratch
                        ? "Unsaved scratch project. Open to save, configure Project Settings, switch, or close."
                        : "Open to save, configure Project Settings, consolidate media, switch, or close."
                )

                if let banner = session.saveBanner, !banner.isEmpty {
                    LuttyStatusPill(banner, icon: "checkmark", tint: LuttyTheme.success, style: .capsule)
                        .fixedSize()
                        .accessibilityLabel(banner)
                        .accessibilityIdentifier("lutty.project.topStrip.savedBadge")
                }
            }
            .fixedSize()
        }
    }

    private var selectedMediaCountForSpawn: Int {
        if !workspace.batchSelection.isEmpty {
            return workspace.batchSelection.count
        }
        return workspace.selection != nil ? 1 : 0
    }
}

/// Clickable breadcrumb pill shown in `PreviewTopStripBar` when editing a source clip on an editing tab
/// inside a `Reel` or `Talk & Composite` project (Plan 102 §3.3).
@MainActor
struct ProjectReturnBreadcrumbPill: View {
    @ObservedObject var workspace: Workspace

    private static let editingTabs: Set<Page> = [.looks, .picture, .audio, .text, .media]

    static func isVisible(for workspace: Workspace) -> Bool {
        guard let project = workspace.projectSession.activeProject else { return false }
        guard editingTabs.contains(workspace.page) else { return false }
        switch project.kind {
        case .reel:
            return workspace.page != .unify
        case .composite:
            return !workspace.isCompositeActive
        case .mediaEdit, .stream:
            return false
        }
    }

    var body: some View {
        if let project = workspace.projectSession.activeProject,
           Self.editingTabs.contains(workspace.page) {
            switch project.kind {
            case .reel where workspace.page != .unify:
                PreviewTopStripButton(
                    "Back to Reel",
                    systemImage: "arrow.left",
                    isSelected: true,
                    tint: ProjectKind.reel.accentColor,
                    accessibilityLabel: "Back to Reel"
                ) {
                    workspace.openUnifyTab()
                }
                .fixedSize()
                .accessibilityIdentifier("lutty.project.topStrip.backToReel")
                .optionTooltip(
                    "Back to Reel",
                    detail: "Return to Compose (Unify). Edits to this clip update the Reel automatically."
                )

            case .composite where !workspace.isCompositeActive:
                PreviewTopStripButton(
                    "Back to Composite",
                    systemImage: "arrow.left",
                    isSelected: true,
                    tint: ProjectKind.composite.accentColor,
                    accessibilityLabel: "Back to Composite"
                ) {
                    workspace.openCompositeTab()
                }
                .fixedSize()
                .accessibilityIdentifier("lutty.project.topStrip.backToComposite")
                .optionTooltip(
                    "Back to Composite",
                    detail: "Return to Compose (Composite). Edits to this source update the Composite automatically."
                )

            default:
                EmptyView()
            }
        }
    }
}
