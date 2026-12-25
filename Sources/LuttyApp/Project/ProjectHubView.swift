import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyProject

/// Opening Project Hub presented on the main stage canvas when no project is open.
///
/// Starts with the picture: a drop area with one main button that opens the file panel and makes the project,
/// examples to try, and a quiet choice of what to make. People with saved projects see those first. Unsaved
/// projects from last time, older projects to import and earlier folders appear only when there are some.
@MainActor
struct ProjectHubView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var state = HubState()

    @MainActor
    private final class HubState: ObservableObject {
        @Published var recentFoldersExpanded = false
        @Published var isDropTargeted = false
        @Published var showsAllRecents = false
        @Published var showsAllShared = false
    }

    private static let backdrop = Bundle.main.url(forResource: "ViewerBackdrop", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))
    private static let wordmark = Bundle.main.url(forResource: "LuttyWordmark", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        let session = workspace.projectSession
        let selectedKind = session.selectedHubKind

        ZStack {
            LuttyTheme.canvas
                .overlay {
                    if settings.showArt, let artwork = Self.backdrop {
                        Image(nsImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .accessibilityHidden(true)
                        LuttyTheme.canvas.opacity(0.68)
                            .accessibilityHidden(true)
                    }
                }
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            GeometryReader { hub in ScrollViewReader { scrollProxy in ScrollView(.vertical) {
                VStack(alignment: .center, spacing: LuttyTheme.sectionSpacing) {
                    ProjectHubHeaderView(wordmark: Self.wordmark)
                    ProjectHubBannersSection(workspace: workspace, settings: settings, session: session)
                    if !session.drafts.isEmpty {
                        ProjectHubDraftsSection(
                            workspace: workspace,
                            drafts: session.drafts,
                            isBusy: session.isTransitioning
                        )
                    }
                    if !session.recentProjects.isEmpty {
                        continueSection(session: session)
                    }
                    if !session.sharedItems.isEmpty {
                        sharedSection(session: session)
                            .id("lutty.project.hub.sharedAnchor")
                    }
                    startArea(
                        selectedKind: selectedKind,
                        isBusy: session.isTransitioning)
                    kindChooser(selectedKind: selectedKind)
                    if session.recentProjects.isEmpty {
                        continueSection(session: session)
                    }
                    if session.sharedItems.isEmpty {
                        sharedSection(session: session)
                            .id("lutty.project.hub.sharedAnchor")
                    }
                    if !workspace.recentFolders.isEmpty {
                        ProjectHubRecentFoldersSection(
                            workspace: workspace,
                            folders: workspace.recentFolders,
                            selectedKind: selectedKind,
                            isBusy: session.isTransitioning,
                            isExpanded: $state.recentFoldersExpanded
                        )
                    }
                    if TimelyTipEngine.offersFirstRunTour(TimelyTipEngine.context(for: workspace, settings: settings)) {
                        ProjectHubTourOffer(
                            onStart: {
                                TimelyTipEngine.performAction(for: TimelyTipEngine.firstRunTourTip, in: workspace)
                            },
                            onDismiss: { settings.firstRunTourPromptDismissed = true }
                        )
                    }
                }
                .frame(maxWidth: 860)
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.vertical, 28)
                // Centred when there's little to show; drafts, recent projects or shared items start at the top.
                .frame(
                    maxWidth: .infinity, minHeight: hub.size.height,
                    alignment: (session.recentProjects.isEmpty && session.drafts.isEmpty
                        && session.sharedItems.isEmpty) ? .center : .top)
            }
            .onChange(of: session.sharedScrollToken) { _, token in
                guard token != nil else { return }
                scrollProxy.scrollTo("lutty.project.hub.sharedAnchor", anchor: .top)
            } } }
        }
        .undoNoticeBanner(ProjectUndoNotices.shared)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await workspace.refreshProjectHubState() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            workspace.dropFiles(urls)
        } isTargeted: { targeted in
            state.isDropTargeted = targeted
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project Hub")
        .accessibilityIdentifier("lutty.project.hub")
    }

    // MARK: - Continue

    private func continueSection(session: ProjectSessionStore) -> some View {
        ProjectHubContinueSection(
            workspace: workspace,
            recents: session.recentProjects,
            isBusy: session.isTransitioning,
            showsAll: $state.showsAllRecents)
    }

    // MARK: - Shared

    private func sharedSection(session: ProjectSessionStore) -> some View {
        ProjectHubSharedSection(
            workspace: workspace,
            items: session.sharedItems,
            copyBytes: session.sharedCopiesBytes,
            isBusy: session.isTransitioning,
            showsAll: $state.showsAllShared)
    }

    // MARK: - Start

    /// The drop area. Files can be dropped anywhere on the Hub; this is where it says so.
    private func startArea(
        selectedKind: ProjectKind, isBusy: Bool
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
        return VStack(spacing: 14) {
            Text(selectedKind == .stream
                ? selectedKind.subtitle
                : "Drop photos, videos, a folder or a Lutty project here.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(state.isDropTargeted ? LuttyTheme.primary : LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.project.hub.dropHint")
            ProjectHubPrimaryActionsRow(
                workspace: workspace,
                settings: settings,
                selectedKind: selectedKind,
                isBusy: isBusy,
                onStart: { workspace.startProject(kind: selectedKind) },
                onCreateAndSave: { createAndSaveProject(kind: $0, consolidateMedia: $1) }
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .background {
            shape.fill(state.isDropTargeted ? LuttyTheme.elevated : LuttyTheme.panel)
        }
        .overlay {
            shape.strokeBorder(
                state.isDropTargeted ? LuttyTheme.accent : LuttyTheme.divider,
                style: StrokeStyle(lineWidth: state.isDropTargeted ? 2 : 1, dash: [6, 5]))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - What to Make

    private func kindChooser(selectedKind: ProjectKind) -> some View {
        VStack(spacing: LuttyTheme.rowSpacing) {
            LuttyFlowLayout(spacing: 6, rowSpacing: 6, alignment: .center) {
                Text("Make")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(minHeight: 30)
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
                ForEach(Array(ProjectKind.allCases.enumerated()), id: \.element.id) { index, kind in
                    ProjectHubKindChoice(
                        kind: kind,
                        shortcutNumber: index + 1,
                        isSelected: kind == selectedKind,
                        isDisabled: workspace.projectSession.isTransitioning,
                        onSelect: { workspace.projectSession.selectedHubKind = kind },
                        onStartEmpty: {
                            guard !workspace.projectSession.isTransitioning else { return }
                            workspace.projectSession.selectedHubKind = kind
                            Task { await workspace.createProject(kind: kind) }
                        }
                    )
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What to make")
            .accessibilityIdentifier("lutty.project.hub.kindGrid")

            // Live Stream already says this in the drop area above.
            Text(selectedKind == .stream ? "\(selectedKind.deliverableSummary)." : selectedKind.subtitle)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.project.hub.selectionPreview")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private func createAndSaveProject(kind: ProjectKind, consolidateMedia: Bool) {
        let defaultDir = ProjectDraftStore.defaultProjectsDirectory()
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)

        let projectType = UTType(filenameExtension: ProjectPackageLayout.fileExtension) ?? .package
        guard let url = FileDialogService.chooseSaveURL(
            title: "New \(kind.displayName) Project",
            message: "Choose where to save the project. Your photos and videos stay where they are.",
            prompt: "Create",
            defaultFileName: "\(kind.untitledName).\(ProjectPackageLayout.fileExtension)",
            allowedContentTypes: [projectType],
            directoryURL: defaultDir
        ) else { return }

        Task {
            await workspace.createProject(
                kind: kind,
                at: url,
                consolidateMedia: consolidateMedia
            )
        }
    }

    fileprivate static func relativeDateString(_ date: Date) -> String {
        // A date a moment ahead of the clock would otherwise read “in 0 sec”.
        abs(date.timeIntervalSinceNow) < 60 ? "just now" : relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    fileprivate static func abbreviatedParentPath(for packagePath: String) -> String {
        let parent = URL(fileURLWithPath: packagePath).deletingLastPathComponent().path
        return abbreviatedPath(parent)
    }

    fileprivate static func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Header

@MainActor
private struct ProjectHubHeaderView: View {
    let wordmark: NSImage?

    var body: some View {
        VStack(spacing: LuttyTheme.rowSpacing) {
            Group {
                if let wordmark {
                    Image(nsImage: wordmark)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 28)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "film.stack")
                            .font(LuttyTheme.largeIconRegularFont)
                            .foregroundStyle(LuttyTheme.accent)
                        Text("Lutty")
                            .font(LuttyTheme.titleFont)
                            .foregroundStyle(LuttyTheme.primary)
                    }
                }
            }
            .accessibilityHidden(true)

            Text("What would you like to work on?")
                .font(LuttyTheme.titleFont)
                .foregroundStyle(LuttyTheme.primary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.project.hub.heading")
        }
        .frame(maxWidth: 560)
    }
}

// MARK: - Recovery Banners

@MainActor
private struct ProjectHubBannersSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    let session: ProjectSessionStore

    var body: some View {
        let hasError = session.errorMessage?.isEmpty == false
        let hasRecoverable = !session.recoverableScratchProjects.isEmpty && !session.recoveryBannerDismissed

        if hasError || hasRecoverable {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if let errorMessage = session.errorMessage, !errorMessage.isEmpty {
                    LuttyBanner(
                        severity: .error,
                        message: errorMessage,
                        dismissal: .dismiss(workspace.dismissProjectError)
                    )
                    .accessibilityIdentifier("lutty.project.hub.errorBanner")
                }

                if hasRecoverable {
                    RecoverableScratchBannerView(
                        summaries: session.recoverableScratchProjects,
                        isBusy: session.isTransitioning,
                        onRestore: { summary in
                            Task { await workspace.restoreScratchProject(summary) }
                        },
                        onTrash: { summary in
                            Task { await workspace.trashScratchProject(summary) }
                        },
                        onDismiss: { session.recoveryBannerDismissed = true }
                    )
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

@MainActor
private struct RecoverableScratchBannerView: View {
    let summaries: [ScratchProjectSummary]
    let isBusy: Bool
    let onRestore: (ScratchProjectSummary) -> Void
    let onTrash: (ScratchProjectSummary) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let message = summaries.count == 1
            ? "1 project wasn’t saved last time."
            : "\(summaries.count) projects weren’t saved last time."
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick up where you left off")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                    Text(message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                LuttyCloseButton(
                    label: "Hide Unsaved Projects",
                    detail: "Hide this until Lutty next opens. The projects are kept.",
                    accessibilityIdentifier: "lutty.project.hub.recoveryBanner.dismiss",
                    action: onDismiss)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(summaries) { summary in
                    HStack(spacing: LuttyTheme.rowSpacing) {
                        Image(systemName: summary.kind.symbolName)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(summary.kind.accentColor)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(summary.name)
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack(spacing: 5) {
                                Text(summary.kind.displayName)
                                LuttyMiddleDot()
                                Text(fileCountLabel(summary.mediaCount))
                                LuttyMiddleDot()
                                Text(ProjectHubView.relativeDateString(summary.modifiedAt))
                            }
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Button {
                            onRestore(summary)
                        } label: {
                            Text("Restore")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(isBusy)
                        .accessibilityLabel("Restore \(summary.name)")
                        .accessibilityIdentifier("lutty.project.hub.scratch.restore.\(summary.id.uuidString)")
                        .optionTooltip(
                            "Restore",
                            detail: "Reopen ‘\(summary.name)’ and keep editing."
                        )

                        Button {
                            onTrash(summary)
                        } label: {
                            Text("Move to Trash")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(isBusy)
                        .accessibilityLabel("Move \(summary.name) to the Trash")
                        .accessibilityIdentifier("lutty.project.hub.scratch.discard.\(summary.id.uuidString)")
                        .optionTooltip(
                            "Move to Trash",
                            detail: "You can undo this, or put the project back from the Trash. Your original photos and videos aren’t affected."
                        )
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .fill(LuttyTheme.canvas.opacity(0.65))
                    )
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.recoveryBanner")
    }

    private func fileCountLabel(_ count: Int) -> String {
        "\(count) \(count == 1 ? "file" : "files")"
    }
}

// MARK: - Primary Action Row

@MainActor
private struct ProjectHubPrimaryActionsRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    let selectedKind: ProjectKind
    let isBusy: Bool
    let onStart: () -> Void
    let onCreateAndSave: (ProjectKind, Bool) -> Void

    private static let buttonHeight: CGFloat = 36

    var body: some View {
        LuttyFlowLayout(spacing: 10, rowSpacing: LuttyTheme.rowSpacing, alignment: .center) {
            HStack(spacing: 0) {
                Button(action: onStart) {
                    Label(selectedKind.startTitle, systemImage: selectedKind.symbolName)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accentInk)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 14)
                        .padding(.trailing, 11)
                        .frame(minHeight: Self.buttonHeight)
                }
                .buttonStyle(SplitActionHalfButtonStyle())
                .luttyPressFocus()
                .disabled(isBusy)
                .accessibilityLabel(selectedKind.startTitle)
                .accessibilityIdentifier("lutty.project.hub.start")
                .optionTooltip(
                    selectedKind.startTitle,
                    detail: selectedKind == .stream
                        ? "Opens a new project with your camera and screen ready to set up."
                        : "Pick files or a folder, and Lutty makes a new project from them. The originals are never changed.",
                    key: .fixed(.hubStart)
                )

                Rectangle()
                    .fill(LuttyTheme.accentInk.opacity(0.22))
                    .frame(width: 1, height: 16)
                    .accessibilityHidden(true)

                Menu {
                    if selectedKind != .stream {
                        Button("Start Empty", systemImage: "plus") {
                            Task { await workspace.createProject(kind: selectedKind) }
                        }
                        Button("Open Folder…", systemImage: "folder") {
                            workspace.openFolderAsProject(kind: selectedKind)
                        }
                        .menuShortcut(.openFolder, in: settings.shortcuts)
                        Divider()
                    }
                    Button("Create & Save Project…", systemImage: "square.and.arrow.down") {
                        onCreateAndSave(selectedKind, false)
                    }
                    Button("Create & Save with Copied Media…", systemImage: "folder.badge.plus") {
                        onCreateAndSave(selectedKind, true)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accentInk)
                        .frame(width: 30, height: Self.buttonHeight)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .luttyPressFocus()
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("More Ways to Start")
                .accessibilityIdentifier("lutty.project.hub.createAndSave")
                .optionTooltip(
                    "More Ways to Start",
                    detail: selectedKind == .stream
                        ? "Choose where to save the project first."
                        : "Start empty, open a folder, or choose where to save the project first."
                )
            }
            .background {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(LuttyTheme.accent)
            }
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            .shadow(
                color: (LuttyTheme.isNeon && !isBusy) ? LuttyTheme.accent.opacity(0.22) : .clear,
                radius: 10,
                y: 0
            )
            .opacity(isBusy ? LuttyTheme.disabledOpacity : 1)
            .tutorialTarget(.newProject)

            if selectedKind != .stream, workspace.hasBundledExamples {
                Button {
                    Task { await workspace.createProject(kind: selectedKind, loadExamples: true) }
                } label: {
                    Label("Try with Examples", systemImage: "sparkles.rectangle.stack")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                        .frame(minHeight: Self.buttonHeight)
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(isBusy)
                .accessibilityIdentifier("lutty.project.hub.loadExamples")
                .optionTooltip(
                    "Try with Examples",
                    detail: "Opens a new project with sample photos and videos, so you can try Lutty before adding your own."
                )
            }

            Button { workspace.perform(.openCamera) } label: {
                Label("Camera", systemImage: "camera")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                    .frame(minHeight: Self.buttonHeight)
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(isBusy)
            .accessibilityIdentifier("lutty.project.hub.camera")
            .optionTooltip(
                "Camera",
                detail: "Pick, finish and copy pictures from a connected Sony camera, or shoot from here.",
                action: .openCamera
            )
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.actions")
    }
}

// MARK: - Drafts

@MainActor
private struct ProjectHubDraftsSection: View {
    @ObservedObject var workspace: Workspace
    let drafts: [ProjectDraftSummary]
    let isBusy: Bool

    var body: some View {
        let readyCount = drafts.count(where: { $0.ready && !$0.isDamaged })
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Text("Drafts")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(readyCount == 0 ? "\(drafts.count) waiting" : "\(readyCount) of \(drafts.count) ready")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 8)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(drafts) { draft in
                    DraftProjectRow(
                        draft: draft,
                        relativeModified: ProjectHubView.relativeDateString(draft.modifiedAt),
                        isBusy: isBusy,
                        onOpen: { Task { await workspace.openProject(at: draft.packageURL) } },
                        onKeep: { Task { await workspace.keepDraft(draft) } },
                        onDiscard: { Task { await workspace.discardDraft(draft) } }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drafts")
        .accessibilityIdentifier("lutty.project.hub.drafts")
    }
}

@MainActor
private struct DraftProjectRow: View {
    let draft: ProjectDraftSummary
    let relativeModified: String
    let isBusy: Bool
    let onOpen: () -> Void
    let onKeep: () -> Void
    let onDiscard: () -> Void

    @StateObject private var picture = RecentProjectPicture()

    var body: some View {
        let disabledReason = draft.problem
        let kind = draft.kind ?? .mediaEdit
        LuttyListRow(horizontalPadding: 10, verticalPadding: 8) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    if let image = picture.image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        kind.accentColor.opacity(0.14)
                        Image(systemName: draft.isDamaged ? "exclamationmark.triangle" : kind.symbolName)
                            .font(LuttyTheme.sectionFont)
                            .foregroundStyle(draft.isDamaged ? LuttyTheme.warning : kind.accentColor)
                    }
                }
                .frame(width: 84, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(draft.name)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        statusPill
                    }
                    HStack(spacing: 5) {
                        if let kind = draft.kind {
                            Text(kind.displayName)
                            LuttyMiddleDot()
                        }
                        Text(relativeModified)
                    }
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)

                    if let problem = draft.problem {
                        Text(problem).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.warning).lineLimit(2)
                    } else {
                        if !draft.asked.isEmpty {
                            Text("Asked: \(draft.asked)").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(2)
                        }
                        if !draft.decided.isEmpty {
                            Text("Decided: \(draft.decided)").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted).lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    draftButton("Open", id: "open", detail: "Open ‘\(draft.name)’ to review or adjust its edits.",
                                disabledReason: disabledReason, action: onOpen)
                    draftButton("Keep", id: "keep", detail: "Move ‘\(draft.name)’ into your projects folder and add it to Continue.",
                                disabledReason: disabledReason, action: onKeep)
                    draftButton("Discard", id: "discard",
                                detail: "Move ‘\(draft.name)’ to the Trash. Original photos and videos outside the package aren’t affected.",
                                disabledReason: nil, action: onDiscard)
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.draft.\(draft.name)")
        .task(id: draft.pictureURL) { await picture.load(draft.pictureURL) }
    }

    private func draftButton(
        _ title: String, id: String, detail: String, disabledReason: String?, action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(isBusy)
            .accessibilityLabel("\(title) draft \(draft.name)")
            .accessibilityIdentifier("lutty.project.hub.draft.\(id).\(draft.name)")
            .optionTooltip(title, detail: detail)
            .luttyDisabled(reason: disabledReason, title: title)
    }

    private var statusPill: some View {
        let label = draft.isDamaged ? "Needs attention" : (draft.isBusy ? "Busy" : (draft.ready ? "Ready" : "Not ready"))
        let symbol = draft.isDamaged ? "exclamationmark.triangle" : (draft.isBusy ? "clock" : (draft.ready ? "checkmark.circle.fill" : "clock"))
        let tint: Color = draft.isDamaged ? LuttyTheme.warning : (!draft.isBusy && draft.ready ? LuttyTheme.success : LuttyTheme.secondary)
        let fill: Color = draft.isDamaged ? LuttyTheme.warning.opacity(0.16)
            : (!draft.isBusy && draft.ready ? LuttyTheme.success.opacity(0.16) : LuttyTheme.elevated)
        return HStack(spacing: 4) {
            Image(systemName: symbol).font(LuttyTheme.microFont.weight(.medium)).foregroundStyle(tint).accessibilityHidden(true)
            Text(label).font(LuttyTheme.microFont.weight(.medium)).foregroundStyle(LuttyTheme.primary)
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill(fill))
        .fixedSize()
    }
}

// MARK: - Continue

@MainActor
private struct ProjectHubContinueSection: View {
    @ObservedObject var workspace: Workspace
    let recents: [ResolvedRecentProject]
    let isBusy: Bool
    @Binding var showsAll: Bool

    /// Two rows at the Hub's full width.
    private static let collapsedCount = 8

    var body: some View {
        let visible = showsAll ? recents : Array(recents.prefix(Self.collapsedCount))
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Text("Continue")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if !recents.isEmpty {
                    Button("Clear List") {
                        workspace.clearRecentProjects()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .disabled(isBusy)
                    .accessibilityLabel("Clear Recent Projects")
                    .accessibilityIdentifier("lutty.project.hub.clearRecents")
                    .optionTooltip(
                        "Clear List",
                        detail: "Empties this list. The projects stay where you saved them."
                    )
                }
                Button {
                    workspace.openProjectPanel()
                } label: {
                    Label("Open Project…", systemImage: "folder")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .fixedSize()
                .disabled(isBusy)
                .accessibilityIdentifier("lutty.project.hub.openProject")
                .optionTooltip(
                    "Open Project…",
                    detail: "Find a project you saved, or one from an earlier version of Lutty.",
                    action: .openProject
                )
            }

            if recents.isEmpty {
                Text("Projects you save appear here.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("lutty.project.hub.recentEmpty")
            } else {
                LazyVGrid(
                    columns: [GridItem(
                        .adaptive(minimum: 180, maximum: 280), spacing: LuttyTheme.controlSpacing, alignment: .top)],
                    alignment: .leading,
                    spacing: LuttyTheme.controlSpacing
                ) {
                    ForEach(visible) { recent in
                        RecentProjectTile(
                            recent: recent,
                            relativeModified: ProjectHubView.relativeDateString(recent.entry.modifiedAt),
                            parentFolderPath: ProjectHubView.abbreviatedParentPath(for: recent.entry.packagePath),
                            isBusy: isBusy,
                            onOpen: {
                                guard let url = recent.resolvedURL else { return }
                                Task { await workspace.openProject(at: url) }
                            },
                            onReveal: {
                                guard let url = recent.resolvedURL else { return }
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            },
                            onRemove: {
                                Task {
                                    _ = try? await RecentProjectsStore.shared.remove(id: recent.id)
                                    await workspace.refreshProjectHubState()
                                }
                            }
                        )
                    }
                }
                if recents.count > Self.collapsedCount {
                    Button(showsAll ? "Show Fewer" : "Show All \(recents.count)") {
                        showsAll.toggle()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .accessibilityIdentifier("lutty.project.hub.showAllRecents")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.recentProjects")
        .tutorialTarget(.openProject)
    }
}

// MARK: - Shared

@MainActor
private struct ProjectHubSharedSection: View {
    @ObservedObject var workspace: Workspace
    let items: [ResolvedSharedItem]
    let copyBytes: Int64
    let isBusy: Bool
    @Binding var showsAll: Bool

    /// One row at the Hub's full width.
    private static let collapsedCount = 4

    var body: some View {
        let visible = showsAll ? items : Array(items.prefix(Self.collapsedCount))
        let totalCopyBytes = max(copyBytes, SharedHistoryStore.totalCopiesBytes(in: items))
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Text("Shared")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                if totalCopyBytes > 0 {
                    Text("Copies use up to \(ByteCountFormatter.string(fromByteCount: totalCopyBytes, countStyle: .file))")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("lutty.project.hub.sharedCopiesSize")
                }
                Spacer(minLength: 8)
                if totalCopyBytes > 0 {
                    Button("Remove All Copies…") {
                        workspace.confirmRemoveAllSharedCopies()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .disabled(isBusy)
                    .accessibilityLabel("Remove All Kept Copies")
                    .accessibilityIdentifier("lutty.project.hub.removeAllSharedCopies")
                    .optionTooltip(
                        "Remove All Copies…",
                        detail: "Removes kept copies to free space after asking. Items stay in Shared."
                    )
                }
                if !items.isEmpty {
                    Button("Clear List") {
                        workspace.confirmClearSharedHistory()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .disabled(isBusy)
                    .accessibilityLabel("Clear Shared List")
                    .accessibilityIdentifier("lutty.project.hub.clearShared")
                    .optionTooltip(
                        "Clear List",
                        detail: totalCopyBytes > 0
                            ? "Empties this list and deletes kept copies after asking. Projects and exported files stay where they are."
                            : "Empties this list after asking. Your originals and exported files stay where they are."
                    )
                }
            }

            if items.isEmpty {
                Text("Photos and clips you export or copy appear here.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("lutty.project.hub.sharedEmpty")
            } else {
                LazyVGrid(
                    columns: [GridItem(
                        .adaptive(minimum: 180, maximum: 280), spacing: LuttyTheme.controlSpacing, alignment: .top)],
                    alignment: .leading,
                    spacing: LuttyTheme.controlSpacing
                ) {
                    ForEach(visible) { resolved in
                        SharedItemTile(
                            resolved: resolved,
                            relativeDate: ProjectHubView.relativeDateString(resolved.item.date),
                            isBusy: isBusy,
                            onOpen: {
                                Task { await workspace.openSharedItem(resolved) }
                            },
                            onReveal: {
                                guard !resolved.resolvedOutputURLs.isEmpty else { return }
                                NSWorkspace.shared.activateFileViewerSelecting(resolved.resolvedOutputURLs)
                            },
                            onRemoveCopy: {
                                workspace.confirmRemoveSharedCopy(resolved)
                            },
                            onRemove: {
                                workspace.removeSharedItem(resolved.id)
                            }
                        )
                    }
                }
                if items.count > Self.collapsedCount {
                    Button(showsAll ? "Show Fewer" : "Show All \(items.count)") {
                        showsAll.toggle()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .accessibilityLabel(showsAll ? "Show fewer shared items" : "Show all \(items.count) shared items")
                    .accessibilityIdentifier("lutty.project.hub.showAllShared")
                    .optionTooltip(
                        showsAll ? "Show Fewer" : "Show All \(items.count)",
                        detail: showsAll ? "Shows only the newest row of shared items." : "Shows all \(items.count) shared items."
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shared")
        .accessibilityIdentifier("lutty.project.hub.shared")
    }
}

@MainActor
private struct SharedItemTile: View {
    let resolved: ResolvedSharedItem
    let relativeDate: String
    let isBusy: Bool
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onRemoveCopy: () -> Void
    let onRemove: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @StateObject private var picture = RecentProjectPicture()
    @FocusState private var isFocused: Bool

    var body: some View {
        let item = resolved.item
        let available = resolved.canOpen
        let hasOutputs = !resolved.resolvedOutputURLs.isEmpty
        let destination = item.displayDestination
        let detailText: String = if available {
            relativeDate
        } else if !resolved.hasOriginalOnThisMac {
            "Not on this Mac"
        } else if resolved.isOriginalUnmountedVolume {
            "Drive not connected"
        } else {
            "Original missing"
        }
        let statusLine = destination.map { "\($0) · \(detailText)" } ?? detailText
        let accessibilityText = destination.map { "\(item.displayName), \($0), shared \(relativeDate)" }
            ?? "\(item.displayName), shared \(relativeDate)"
        let availableTooltip: String = if resolved.isOriginalAvailable {
            destination.map {
                "Shared for \($0) \(relativeDate). Click to reopen with the edit it was shared with."
            } ?? "Shared \(relativeDate). Click to reopen with the edit it was shared with."
        } else if resolved.isOriginalUnmountedVolume {
            "The original’s drive or card isn’t connected. Click to reopen from its kept copy."
        } else {
            "The original is gone. Click to reopen from its kept copy."
        }

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    pictureView(isVideo: item.isVideo, available: available)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(available ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.trailing, 28)
                        Text(statusLine)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(available ? LuttyTheme.secondary : LuttyTheme.warning)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .luttyOwnsKeys([.space, .returnKey], focused: isFocused)
            .onKeyPress(.return) {
                guard !isBusy else { return .ignored }
                onOpen()
                return .handled
            }
            .disabled(isBusy)
            .accessibilityLabel(accessibilityText)
            .accessibilityIdentifier("lutty.project.hub.shared.\(resolved.id.uuidString)")
            .optionTooltip(
                item.displayName,
                detail: available
                    ? availableTooltip
                    : !resolved.hasOriginalOnThisMac
                        ? "This original isn’t on this Mac."
                        : resolved.isOriginalUnmountedVolume
                            ? "Connect the drive or card holding the original, or click to relink it."
                            : "The original moved or was removed. Click to relink it."
            )
        }
        .overlay(alignment: .bottomTrailing) {
            LuttyIconMenu(
                title: "Actions for \(item.displayName)",
                systemImage: "ellipsis",
                detail: resolved.hasKeptCopy
                    ? "Open with its shared edit, show the finished file in Finder, remove its copy, or take it off this list."
                    : "Open with its shared edit, show the finished file in Finder, or take it off this list."
            ) {
                Button("Open", systemImage: "arrow.up.forward.square", action: onOpen)
                    .disabled(isBusy)
                Button("Show in Finder", systemImage: "folder", action: onReveal)
                    .disabled(!hasOutputs)
                Divider()
                if resolved.hasKeptCopy {
                    Button("Remove Copy", systemImage: "trash", action: onRemoveCopy)
                        .disabled(isBusy)
                }
                Button("Remove from List", systemImage: "minus.circle", action: onRemove)
                    .disabled(isBusy)
            }
            .padding(6)
            .accessibilityIdentifier("lutty.project.hub.shared.menu.\(resolved.id.uuidString)")
        }
        .background(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .focusEffectDisabled()
        .luttyFocusRing(
            isFocused && NSApp.isFullKeyboardAccessEnabled, cornerRadius: LuttyTheme.controlCornerRadius)
        .onHover { hover.isHovered = $0 }
        .task(id: PictureKey(url: resolved.thumbnailURL, date: item.date)) {
            await picture.load(resolved.thumbnailURL)
        }
    }

    private struct PictureKey: Equatable {
        let url: URL?
        let date: Date
    }

    private func pictureView(isVideo: Bool, available: Bool) -> some View {
        Color.clear
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay {
                if let image = picture.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        LuttyTheme.accent.opacity(0.14)
                        Image(systemName: isVideo ? "film" : "photo")
                            .font(LuttyTheme.titleFont)
                            .foregroundStyle(LuttyTheme.accent)
                    }
                }
            }
            .clipped()
            .opacity(available ? 1 : LuttyTheme.disabledOpacity)
            .accessibilityHidden(true)
    }
}

// MARK: - Tour Offer

@MainActor
private struct ProjectHubTourOffer: View {
    let onStart: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("New to Lutty?")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            Button("Take the 2-minute tour", action: onStart)
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityIdentifier("lutty.project.hub.tour")
                .optionTooltip(
                    "Take the 2-minute tour",
                    detail: "Opens Help with a short checklist and starter tutorials. They use practice projects, not yours."
                )
            LuttyCloseButton(
                label: "Hide Tour Offer",
                detail: "You can start the tour from Help at any time.",
                accessibilityIdentifier: "lutty.project.hub.tour.dismiss",
                action: onDismiss)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.tourOffer")
    }
}

// MARK: - Recent Folders

@MainActor
private struct ProjectHubRecentFoldersSection: View {
    @ObservedObject var workspace: Workspace
    let folders: [URL]
    let selectedKind: ProjectKind
    let isBusy: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text("Recent Folders")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    Text("(\(folders.count))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recent Folders, \(folders.count)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("lutty.project.hub.recentFoldersToggle")
            .optionTooltip(
                "Recent Folders",
                detail: "Folders you opened before. Click one to open it as a new \(selectedKind.displayName) project."
            )

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(folders, id: \.self) { folderURL in
                        let folderName = folderURL.lastPathComponent.isEmpty ? folderURL.path : folderURL.lastPathComponent
                        let abbreviated = ProjectHubView.abbreviatedPath(folderURL.path)
                        LuttyListRow(action: {
                            guard !isBusy else { return }
                            Task { await workspace.openFolderAsProject(folderURL, kind: selectedKind) }
                        }) {
                            HStack(spacing: LuttyTheme.rowSpacing) {
                                Image(systemName: "folder")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folderName)
                                        .font(LuttyTheme.secondaryFont.weight(.medium))
                                        .foregroundStyle(LuttyTheme.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(abbreviated)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                Text("Open as \(selectedKind.displayName)")
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .lineLimit(1)
                            }
                            .frame(minHeight: 24)
                        }
                        .disabled(isBusy)
                        .accessibilityLabel("Open folder \(folderName) as \(selectedKind.displayName)")
                        .accessibilityIdentifier("lutty.project.hub.recentFolder.\(folderName)")
                        .optionTooltip(
                            folderName,
                            detail: "Open \(abbreviated) in a new \(selectedKind.displayName) project with any edits you made to it before."
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.recentFolders")
    }
}

// MARK: - Split Action Button Style

private struct SplitActionHalfButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? LuttyTheme.primary.opacity(0.1) : Color.clear)
            .contentShape(Rectangle())
    }
}

// MARK: - Project Type Choice

@MainActor
private struct ProjectHubKindChoice: View {
    let kind: ProjectKind
    let shortcutNumber: Int
    let isSelected: Bool
    let isDisabled: Bool
    let onSelect: () -> Void
    let onStartEmpty: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        Button(action: onSelect) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : kind.symbolName)
                    .font(LuttyTheme.iconSmallFont)
                    .foregroundStyle(isSelected ? kind.accentColor : LuttyTheme.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(kind.displayName)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                Text(kind.shortDeliverableBadge.uppercased())
                    .font(LuttyTheme.eyebrowFont)
                    .tracking(0.6)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background {
                shape.fill(isSelected ? LuttyTheme.elevated : (hover.isHovered ? LuttyTheme.surface : Color.clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus()
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onStartEmpty()
            }
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? LuttyTheme.disabledOpacity : 1)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("\(kind.displayName). \(kind.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("lutty.project.hub.card.\(kind.cliName)")
        .optionTooltip(
            kind.displayName,
            detail: "\(kind.subtitle) Double-click to start with an empty project.",
            key: .fixed(.hubKind, ShortcutChord("\(shortcutNumber)"))
        )
    }
}

// MARK: - Recent Project Tile

private struct RecentCompositeHideCheck: Decodable, Sendable {
    let hideIgnoredRegions: Bool?
}

/// A recent project's picture, read off the main thread once per file.
@MainActor
private final class RecentProjectPicture: ObservableObject {
    @Published private(set) var image: NSImage?

    func load(_ url: URL?, packageURL: URL? = nil, kind: ProjectKind? = nil) async {
        guard let url else {
            image = nil
            return
        }
        let data: Data? = await Task.detached(priority: .userInitiated) {
            if let packageURL {
                let compURL = packageURL.appending(path: ProjectPackageLayout.compositeProjectFileName)
                if FileManager.default.fileExists(atPath: compURL.path) {
                    guard let compData = try? Data(contentsOf: compURL),
                          let check = try? JSONDecoder().decode(RecentCompositeHideCheck.self, from: compData),
                          check.hideIgnoredRegions != true else { return nil }
                }
            }
            return try? Data(contentsOf: url)
        }.value
        guard !Task.isCancelled else { return }
        image = data.flatMap(NSImage.init(data:))
    }
}

@MainActor
private struct RecentProjectTile: View {
    let recent: ResolvedRecentProject
    let relativeModified: String
    let parentFolderPath: String
    let isBusy: Bool
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @StateObject private var picture = RecentProjectPicture()
    @FocusState private var isFocused: Bool

    var body: some View {
        let entry = recent.entry
        let kind = entry.kind
        let available = recent.isAvailable
        let fileWord = entry.mediaCount == 1 ? "file" : "files"
        let problem = recent.isUnmountedVolume ? "Its disk isn’t connected" : "Moved or deleted"

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    pictureView(kind: kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(available ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            // Leaves room for the actions menu beside the name.
                            .padding(.trailing, 28)
                        Text(available ? "\(kind.displayName) · \(relativeModified)" : problem)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(available ? LuttyTheme.secondary : LuttyTheme.warning)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .luttyOwnsKeys([.space, .returnKey], focused: isFocused)
            .onKeyPress(.return) {
                guard available && !isBusy else { return .ignored }
                onOpen()
                return .handled
            }
            .disabled(!available || isBusy)
            .accessibilityLabel(
                available
                    ? "\(entry.name), \(kind.displayName), \(entry.mediaCount) \(fileWord), changed \(relativeModified)"
                    : "\(entry.name), \(kind.displayName), \(problem)"
            )
            .accessibilityIdentifier("lutty.project.hub.recent.\(recent.id.uuidString)")
            .optionTooltip(
                entry.name,
                detail: available
                    ? "\(entry.mediaCount) \(fileWord), saved in \(parentFolderPath)."
                    : recent.isUnmountedVolume
                        ? "Connect the disk it was saved on to open it."
                        : "It was last saved in \(parentFolderPath). Use Open Project… if you know where it is now."
            )
        }
        .overlay(alignment: .bottomTrailing) {
            LuttyIconMenu(
                title: "Actions for \(entry.name)",
                systemImage: "ellipsis",
                detail: "Open it, show it in Finder or take it off this list."
            ) {
                Button("Open", systemImage: "arrow.up.forward.square", action: onOpen)
                    .disabled(!available || isBusy)
                Button("Show in Finder", systemImage: "folder", action: onReveal)
                    .disabled(!available)
                Divider()
                Button("Remove from List", systemImage: "minus.circle", action: onRemove)
                    .disabled(isBusy)
            }
            .padding(6)
            .accessibilityIdentifier("lutty.project.hub.recent.menu.\(recent.id.uuidString)")
        }
        .background(hover.isHovered && available ? LuttyTheme.elevated : LuttyTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .focusEffectDisabled()
        .luttyFocusRing(
            isFocused && NSApp.isFullKeyboardAccessEnabled, cornerRadius: LuttyTheme.controlCornerRadius)
        .onHover { hover.isHovered = $0 }
        .task(id: PictureKey(url: recent.thumbnailURL, modified: entry.modifiedAt)) {
            await picture.load(recent.thumbnailURL, packageURL: recent.resolvedURL, kind: entry.kind)
        }
    }

    private struct PictureKey: Equatable {
        let url: URL?
        let modified: Date
    }

    private func pictureView(kind: ProjectKind) -> some View {
        Color.clear
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay {
                if let image = picture.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        kind.accentColor.opacity(0.14)
                        Image(systemName: kind.symbolName)
                            .font(LuttyTheme.titleFont)
                            .foregroundStyle(kind.accentColor)
                    }
                }
            }
            .clipped()
            .opacity(recent.isAvailable ? 1 : LuttyTheme.disabledOpacity)
            .accessibilityHidden(true)
    }
}

@MainActor
extension Workspace {
    /// The main button: chooses media, then makes the project from it. Live Stream starts straight away.
    func startProject(kind: ProjectKind) {
        guard !projectSession.isTransitioning else { return }
        guard kind != .stream else {
            Task { await createProject(kind: kind) }
            return
        }
        let types = MediaFormats.stillExtensions.union(MediaFormats.videoExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        guard let urls = FileDialogService.chooseFiles(
            allowedContentTypes: types,
            allowsMultipleSelection: true,
            canChooseDirectories: true,
            title: kind.startTitle.replacingOccurrences(of: "…", with: ""),
            message: "Choose photos, videos or folders. The originals are never changed.",
            prompt: "Choose"
        ) else { return }
        // The first folder is the project's linked folder. The media in any others is added too.
        let folder = urls.first(where: NewProjectMedia.isFolder)
        let others = urls.filter { $0 != folder && (NewProjectMedia.isFolder($0) || MediaFiles.isMedia($0)) }
        guard folder != nil || !others.isEmpty else { return }
        Task {
            await createProject(kind: kind, folder: folder, mediaURLs: others)
        }
    }
}
