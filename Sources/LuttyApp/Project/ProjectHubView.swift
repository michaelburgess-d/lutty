import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyProject

/// Opening Project Hub presented on the main stage canvas when no project is open (Plan 102 §2).
///
/// Offers zero-friction project creation across the four `ProjectKind` modes (`Photo & Video`, `Reel`,
/// `Talk & Composite`, `Live Stream`), live tab/deliverable preview, direct launch actions (`Start`,
/// `Create & Save…`, `Open Folder…`, `Load Examples`, `Open Project…`, `Add Media Files…`), recent
/// `.luttyproj` packages, crash-recovered scratch projects, legacy Composite imports, collapsible
/// legacy recent folders, and drag-and-drop.
@MainActor
struct ProjectHubView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var state = HubState()

    @MainActor
    private final class HubState: ObservableObject {
        @Published var legacyFoldersExpanded = false
        @Published var isDropTargeted = false
        @Published var availableWidth: CGFloat = 860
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
        let isCompactWidth = state.availableWidth < 700
        let isHubUtility = workspace.page == .settings || workspace.page == .help || workspace.page == .updates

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

            ScrollView(.vertical) {
                VStack(alignment: .center, spacing: LuttyTheme.sectionSpacing) {
                    ProjectHubHeaderView(wordmark: Self.wordmark)
                    ProjectHubBannersSection(workspace: workspace, settings: settings, session: session)
                    kindCardsSection(selectedKind: selectedKind, isCompactWidth: isCompactWidth)
                    selectionPreviewStrip(for: selectedKind)
                    ProjectHubPrimaryActionsRow(
                        workspace: workspace,
                        settings: settings,
                        selectedKind: selectedKind,
                        isBusy: session.isTransitioning,
                        allowsDefaultActionShortcut: !isHubUtility,
                        onCreateAndSave: { createAndSaveProject(kind: $0, consolidateMedia: $1) },
                        onChooseMediaFiles: { chooseMediaFilesForNewProject(kind: $0) }
                    )
                    ProjectHubRecentProjectsSection(
                        workspace: workspace,
                        recents: session.recentProjects,
                        isBusy: session.isTransitioning
                    )
                    .padding(.top, 8)
                    if !workspace.recentFolders.isEmpty {
                        ProjectHubLegacyRecentFoldersSection(
                            workspace: workspace,
                            folders: workspace.recentFolders,
                            selectedKind: selectedKind,
                            isBusy: session.isTransitioning,
                            isExpanded: $state.legacyFoldersExpanded
                        )
                    }
                    Text("Drop a .luttyproj package, folder, or media files anywhere here to begin.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                        .accessibilityIdentifier("lutty.project.hub.dropHint")
                }
                .frame(maxWidth: 860)
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            updateAvailableWidth(proxy.size.width)
                        }
                        .onChange(of: proxy.size.width) { _, next in
                            updateAvailableWidth(next)
                        }
                }
            }
        }
        .overlay {
            if state.isDropTargeted {
                RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                    .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress { press in
            handleKeyPress(press)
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

    private func updateAvailableWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, abs(state.availableWidth - width) > 2 else { return }
        state.availableWidth = width
    }

    // MARK: - Project Type Cards

    private func kindCardsSection(selectedKind: ProjectKind, isCompactWidth: Bool) -> some View {
        let columnCount = isCompactWidth ? 2 : 4
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 160), spacing: LuttyTheme.controlSpacing, alignment: .top),
            count: columnCount
        )
        return LazyVGrid(columns: columns, spacing: LuttyTheme.controlSpacing) {
            ForEach(Array(ProjectKind.allCases.enumerated()), id: \.element.id) { index, kind in
                ProjectHubKindCard(
                    kind: kind,
                    shortcutNumber: index + 1,
                    isSelected: kind == selectedKind,
                    isDisabled: workspace.projectSession.isTransitioning,
                    onSelect: {
                        workspace.projectSession.selectedHubKind = kind
                    },
                    onStartImmediately: {
                        guard !workspace.projectSession.isTransitioning else { return }
                        workspace.projectSession.selectedHubKind = kind
                        Task { await workspace.createProject(kind: kind) }
                    }
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project Types")
        .accessibilityIdentifier("lutty.project.hub.kindGrid")
    }

    // MARK: - Live Selection Preview Strip

    private func selectionPreviewStrip(for kind: ProjectKind) -> some View {
        let tabsSummary = ProjectTabPolicy(kind: kind).visibleTabsSummary
        let outputHeading = kind == .stream ? "Outputs:" : "Export produces:"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(outputHeading)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Text(kind.deliverableSummary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Tools:")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Text(tabsSummary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(outputHeading) \(kind.deliverableSummary). Tools: \(tabsSummary).")
        .accessibilityIdentifier("lutty.project.hub.selectionPreview")
    }

    // MARK: - Actions & Keyboard

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !workspace.projectSession.isTransitioning, press.modifiers.isEmpty else { return .ignored }
        let kinds = ProjectKind.allCases
        switch press.key {
        case .leftArrow:
            if let current = kinds.firstIndex(of: workspace.projectSession.selectedHubKind) {
                let previous = (current - 1 + kinds.count) % kinds.count
                workspace.projectSession.selectedHubKind = kinds[previous]
                return .handled
            }
        case .rightArrow:
            if let current = kinds.firstIndex(of: workspace.projectSession.selectedHubKind) {
                let next = (current + 1) % kinds.count
                workspace.projectSession.selectedHubKind = kinds[next]
                return .handled
            }
        case .return:
            let kind = workspace.projectSession.selectedHubKind
            Task { await workspace.createProject(kind: kind) }
            return .handled
        default:
            switch press.characters {
            case "1":
                workspace.projectSession.selectedHubKind = .mediaEdit
                return .handled
            case "2":
                workspace.projectSession.selectedHubKind = .reel
                return .handled
            case "3":
                workspace.projectSession.selectedHubKind = .composite
                return .handled
            case "4":
                workspace.projectSession.selectedHubKind = .stream
                return .handled
            default:
                break
            }
        }
        return .ignored
    }

    private func createAndSaveProject(kind: ProjectKind, consolidateMedia: Bool) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appending(path: "Documents", directoryHint: .isDirectory)
        let defaultDir = documents.appending(path: "Lutty Projects", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)

        let projectType = UTType(filenameExtension: ProjectPackageLayout.fileExtension) ?? .package
        guard let url = FileDialogService.chooseSaveURL(
            title: "Create & Save \(kind.displayName) Project",
            message: "Choose where to save your new .luttyproj package.",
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

    private func chooseMediaFilesForNewProject(kind: ProjectKind) {
        let types = MediaFormats.stillExtensions.union(MediaFormats.videoExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        guard let urls = FileDialogService.chooseFiles(
            allowedContentTypes: types,
            allowsMultipleSelection: true,
            title: "Add Media Files",
            message: "Choose photos or videos to start a new \(kind.displayName) project.",
            prompt: "Add"
        ) else { return }
        let files = urls.filter(MediaFiles.isMedia)
        guard !files.isEmpty else { return }
        Task {
            await workspace.createProject(kind: kind, mediaURLs: files)
        }
    }

    fileprivate static func relativeDateString(_ date: Date) -> String {
        relativeDateFormatter.localizedString(for: date, relativeTo: Date())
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

            Text("Start a Project")
                .font(LuttyTheme.titleFont)
                .foregroundStyle(LuttyTheme.primary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.project.hub.heading")

            Text("Choose what you’re making, or open a saved project.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 560)
    }
}

// MARK: - Recovery & Migration Banners

@MainActor
private struct ProjectHubBannersSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    let session: ProjectSessionStore

    var body: some View {
        let hasError = session.errorMessage?.isEmpty == false
        let hasRecoverable = !session.recoverableScratchProjects.isEmpty
        let visibleLegacyComposites = session.legacyCompositeProjects.filter {
            !settings.isTipDismissed("hub.legacyComposite.\($0.id)")
        }
        let hasLegacyComposites = !visibleLegacyComposites.isEmpty

        if hasError || hasRecoverable || hasLegacyComposites {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if let errorMessage = session.errorMessage, !errorMessage.isEmpty {
                    LuttyBanner(
                        severity: .error,
                        title: "Project Notice",
                        message: errorMessage,
                        dismissAction: { workspace.projectSession.errorMessage = nil }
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
                        onDiscard: { summary in
                            Task { await workspace.discardScratchProject(summary) }
                        }
                    )
                }

                ForEach(visibleLegacyComposites) { composite in
                    let sourceCount = composite.sources.count
                    let sourceWord = sourceCount == 1 ? "source" : "sources"
                    LuttyBanner(
                        severity: .info,
                        title: "Legacy Composite",
                        message: "‘\(composite.name)’ (\(sourceCount) \(sourceWord)) from your earlier library can be imported into Talk & Composite.",
                        systemImage: "rectangle.split.2x1",
                        actionTitle: "Import…",
                        action: {
                            Task { await workspace.importLegacyCompositeProject(composite) }
                        },
                        dismissAction: {
                            settings.dismissTip("hub.legacyComposite.\(composite.id)")
                        }
                    )
                    .disabled(session.isTransitioning)
                    .accessibilityIdentifier("lutty.project.hub.legacyComposite.\(composite.id)")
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
    let onDiscard: (ScratchProjectSummary) -> Void

    var body: some View {
        let tint = LuttyTheme.warning
        let heading = summaries.count == 1
            ? "Recover Unsaved Scratch Project"
            : "Recover \(summaries.count) Unsaved Scratch Projects"
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                    Text("These unsaved projects were left open in an earlier session.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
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
                        .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                        .disabled(isBusy)
                        .accessibilityLabel("Restore \(summary.name)")
                        .accessibilityIdentifier("lutty.project.hub.scratch.restore.\(summary.id.uuidString)")
                        .optionTooltip(
                            "Restore Scratch Project",
                            detail: "Reopen ‘\(summary.name)’ so you can continue editing or save it as a .luttyproj package."
                        )

                        Button(role: .destructive) {
                            onDiscard(summary)
                        } label: {
                            Text("Discard")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(isBusy)
                        .accessibilityLabel("Discard \(summary.name)")
                        .accessibilityIdentifier("lutty.project.hub.scratch.discard.\(summary.id.uuidString)")
                        .optionTooltip(
                            "Discard Scratch Project",
                            detail: "Permanently delete the temporary scratch package for ‘\(summary.name)’."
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
                .fill(tint.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                )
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
    let allowsDefaultActionShortcut: Bool
    let onCreateAndSave: (ProjectKind, Bool) -> Void
    let onChooseMediaFiles: (ProjectKind) -> Void

    var body: some View {
        LuttyFlowLayout(spacing: 10, rowSpacing: LuttyTheme.rowSpacing, alignment: .center) {
            HStack(spacing: 0) {
                Button {
                    Task { await workspace.createProject(kind: selectedKind) }
                } label: {
                    Label("Start \(selectedKind.displayName)", systemImage: selectedKind.symbolName)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accentInk)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 14)
                        .padding(.trailing, 11)
                        .frame(minHeight: 36)
                }
                .buttonStyle(SplitActionHalfButtonStyle())
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .disabled(isBusy)
                .accessibilityLabel("Start \(selectedKind.displayName)")
                .accessibilityIdentifier("lutty.project.hub.start")
                .tutorialTarget(.newProject)
                .optionTooltip(
                    "Start \(selectedKind.displayName)",
                    detail: "Start a new \(selectedKind.displayName) scratch project immediately. Press Return to launch."
                )
                .keyboardShortcut(allowsDefaultActionShortcut ? KeyboardShortcut.defaultAction : nil)

                Rectangle()
                    .fill(LuttyTheme.accentInk.opacity(0.22))
                    .frame(width: 1, height: 16)
                    .accessibilityHidden(true)

                Menu {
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
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("Create & Save Options")
                .accessibilityIdentifier("lutty.project.hub.createAndSave")
                .optionTooltip(
                    "Create & Save Options",
                    detail: "Choose a .luttyproj package location on disk before opening your new \(selectedKind.displayName) project."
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

            if selectedKind != .stream {
                Menu {
                    Button("Open Folder…", systemImage: "folder") {
                        workspace.openFolderAsProject(kind: selectedKind)
                    }
                    .menuShortcut(.openFolder, in: settings.shortcuts)

                    Button("Add Media Files…", systemImage: "plus") {
                        onChooseMediaFiles(selectedKind)
                    }
                    .menuShortcut(.importMedia, in: settings.shortcuts)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(LuttyTheme.iconSmallFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text("Add Media")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.muted)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(LuttyTheme.primary)
                    .padding(.horizontal, 13)
                    .frame(minHeight: 36)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.surface)
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("Add Media")
                .accessibilityIdentifier("lutty.project.hub.addMedia")
                .optionTooltip(
                    "Add Media",
                    detail: "Open a folder or choose individual photos and videos to start a new \(selectedKind.displayName) project.",
                    action: .openFolder
                )

                if workspace.hasBundledExamples {
                    LuttyIconButton(
                        title: "Load Examples",
                        systemImage: "sparkles.rectangle.stack",
                        detail: "Start a new \(selectedKind.displayName) project pre-loaded with Lutty’s bundled sample photos and videos.",
                        showsTitle: true
                    ) {
                        Task { await workspace.createProject(kind: selectedKind, loadExamples: true) }
                    }
                    .disabled(isBusy)
                    .accessibilityIdentifier("lutty.project.hub.loadExamples")
                }

                LuttyIconButton(title: "Camera", systemImage: "camera",
                                detail: "Pick, finish and copy pictures from a connected Sony camera, or shoot from here.",
                                shortcut: .openCamera, showsTitle: true) { workspace.perform(.openCamera) }
                    .disabled(isBusy)
                    .accessibilityIdentifier("lutty.project.hub.camera")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.actions")
    }
}

// MARK: - Recent Projects

@MainActor
private struct ProjectHubRecentProjectsSection: View {
    @ObservedObject var workspace: Workspace
    let recents: [ResolvedRecentProject]
    let isBusy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyGroupLabel(
                    "Recent Projects",
                    detail: recents.isEmpty ? nil : "\(recents.count)"
                )
                if !recents.isEmpty {
                    Button("Clear") {
                        workspace.clearRecentProjects()
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .disabled(isBusy)
                    .accessibilityLabel("Clear Recent Projects")
                    .accessibilityIdentifier("lutty.project.hub.clearRecents")
                    .optionTooltip(
                        "Clear Recent Projects",
                        detail: "Remove all items from the Recent Projects list. Project packages on disk are not deleted."
                    )
                }
                Button {
                    workspace.openProjectPanel()
                } label: {
                    Label("Open Project…", systemImage: "doc.badge.arrow.up")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("Open Project…")
                .accessibilityIdentifier("lutty.project.hub.openProject")
                .optionTooltip(
                    "Open Project… (⇧⌘O)",
                    detail: "Open an existing .luttyproj package, legacy Composite JSON, or Reel recipe folder."
                )
            }

            if recents.isEmpty {
                Text("Saved .luttyproj projects you open or create appear here.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("lutty.project.hub.recentEmpty")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recents) { recent in
                        RecentProjectHubRow(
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
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                .fill(LuttyTheme.chrome)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.project.hub.recentProjects")
        .tutorialTarget(.openProject)
    }
}

// MARK: - Collapsible Legacy Recent Folders

@MainActor
private struct ProjectHubLegacyRecentFoldersSection: View {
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
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.8))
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
                detail: "Show or hide media folders opened in earlier versions of Lutty. Clicking a folder opens it as a new \(selectedKind.displayName) project."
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
                            detail: "Open \(abbreviated) in a new \(selectedKind.displayName) project and import any earlier Lutty edits."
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

// MARK: - Project Type Card

@MainActor
private struct ProjectHubKindCard: View {
    let kind: ProjectKind
    let shortcutNumber: Int
    let isSelected: Bool
    let isDisabled: Bool
    let onSelect: () -> Void
    let onStartImmediately: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @FocusState private var isFocused: Bool

    var body: some View {
        let accent = kind.accentColor
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(Color.white.opacity(0.04))
                            .frame(width: 32, height: 32)
                        Image(systemName: kind.symbolName)
                            .font(LuttyTheme.iconMediumFont)
                            .foregroundStyle(accent)
                    }
                    .accessibilityHidden(true)

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        Text(kind.shortDeliverableBadge.uppercased())
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .tracking(0.6)
                            .foregroundStyle(isSelected ? accent : LuttyTheme.muted)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(LuttyTheme.iconSmallFont)
                                .foregroundStyle(accent)
                                .accessibilityHidden(true)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.displayName)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)

                    Text(kind.subtitle)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
            .background {
                ZStack(alignment: .top) {
                    shape.fill(isSelected ? LuttyTheme.elevated : (hover.isHovered ? LuttyTheme.surface : LuttyTheme.panel))
                    if isSelected {
                        Capsule()
                            .fill(accent)
                            .frame(height: 2)
                            .padding(.horizontal, 16)
                            .shadow(color: LuttyTheme.isNeon ? accent.opacity(0.55) : .clear, radius: 4, y: 0)
                    }
                }
            }
            .overlay {
                if isFocused && fullKeyboardAccess {
                    shape.strokeBorder(LuttyTheme.primary.opacity(0.65), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled(!fullKeyboardAccess)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onStartImmediately()
            }
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? LuttyTheme.disabledOpacity : 1)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("\(kind.displayName), \(kind.shortDeliverableBadge). \(kind.subtitle)")
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("lutty.project.hub.card.\(kind.cliName)")
        .optionTooltip(
            "\(kind.displayName) (\(shortcutNumber))",
            detail: "\(kind.subtitle) Double-click to start immediately."
        )
    }
}

// MARK: - Recent Project Row

@MainActor
private struct RecentProjectHubRow: View {
    let recent: ResolvedRecentProject
    let relativeModified: String
    let parentFolderPath: String
    let isBusy: Bool
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @FocusState private var isFocused: Bool

    var body: some View {
        let entry = recent.entry
        let kind = entry.kind
        let available = recent.isAvailable
        let fileWord = entry.mediaCount == 1 ? "file" : "files"
        let statusNote = recent.isUnmountedVolume ? "On an unmounted drive" : "Moved or missing"

        HStack(spacing: LuttyTheme.rowSpacing) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    thumbnailView(kind: kind)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.name)
                                .font(LuttyTheme.bodyFont.weight(.medium))
                                .foregroundStyle(available ? LuttyTheme.primary : LuttyTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            LuttyStatusPill(kind.displayName, tint: kind.accentColor, style: .badge)
                        }

                        HStack(spacing: 5) {
                            Text("\(entry.mediaCount) \(fileWord)")
                            LuttyMiddleDot()
                            Text(relativeModified)
                            LuttyMiddleDot()
                            Text(parentFolderPath)
                                .truncationMode(.middle)
                        }
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)

                        if !available {
                            Text(statusNote)
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.warning)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .onKeyPress(.return) {
                guard available && !isBusy else { return .ignored }
                onOpen()
                return .handled
            }
            .disabled(!available || isBusy)
            .opacity(available ? 1 : LuttyTheme.disabledOpacity)
            .accessibilityLabel(
                available
                    ? "\(entry.name), \(kind.displayName), \(entry.mediaCount) \(fileWord), modified \(relativeModified)"
                    : "\(entry.name), \(kind.displayName), \(statusNote)"
            )
            .accessibilityIdentifier("lutty.project.hub.recent.\(recent.id.uuidString)")
            .optionTooltip(
                entry.name,
                detail: available
                    ? "Open \(entry.name) (\(kind.displayName)) from \(parentFolderPath)."
                    : "\(statusNote). Reconnect the drive or remove this entry from Recent Projects."
            )

            LuttyIconMenu(
                title: "Actions for \(entry.name)",
                systemImage: "ellipsis",
                detail: "Open, reveal in Finder, or remove ‘\(entry.name)’ from Recent Projects."
            ) {
                Button("Open", systemImage: "arrow.up.forward.square", action: onOpen)
                    .disabled(!available || isBusy)
                Button("Reveal in Finder", systemImage: "folder", action: onReveal)
                    .disabled(!available)
                Divider()
                Button("Remove from Recent", systemImage: "trash", role: .destructive, action: onRemove)
                    .disabled(isBusy)
            }
            .padding(.trailing, 8)
            .accessibilityIdentifier("lutty.project.hub.recent.menu.\(recent.id.uuidString)")
        }
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(hover.isHovered && available ? LuttyTheme.elevated : LuttyTheme.surface)
        }
        .overlay {
            if isFocused && NSApp.isFullKeyboardAccessEnabled {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .strokeBorder(LuttyTheme.primary.opacity(0.65), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .onHover { hover.isHovered = $0 }
    }

    @ViewBuilder
    private func thumbnailView(kind: ProjectKind) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
        if let thumbURL = recent.thumbnailURL, let image = NSImage(contentsOf: thumbURL) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 48, height: 32)
                .clipShape(shape)
                .overlay(shape.strokeBorder(LuttyTheme.divider, lineWidth: 1))
                .accessibilityHidden(true)
        } else {
            ZStack {
                shape
                    .fill(kind.accentColor.opacity(0.14))
                    .overlay(shape.strokeBorder(kind.accentColor.opacity(0.35), lineWidth: 1))
                Image(systemName: kind.symbolName)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(kind.accentColor)
            }
            .frame(width: 48, height: 32)
            .accessibilityHidden(true)
        }
    }
}
