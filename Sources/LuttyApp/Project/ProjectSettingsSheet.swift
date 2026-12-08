import AppKit
import LuttyCore
import SwiftUI
import LuttyProject

/// Per-project configuration sheet (Plan 102 §4.2): rename, change project type with explicit inline
/// confirmation, customise optional visible tabs, inspect package storage/disk usage, and consolidate
/// referenced media into the `.luttyproj` package.
@MainActor
struct ProjectSettingsSheet: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var model = SettingsModel()

    @MainActor
    private final class SettingsModel: ObservableObject {
        @Published var draftName: String = ""
        @Published var renameOnDisk: Bool = false
        @Published var showingKindPicker: Bool = false
        @Published var pendingKindChange: ProjectKind? = nil
        @Published var diskUsageBytes: Int64? = nil
        var syncedProjectID: UUID?
        var syncedPackagePath: String?
        var usageTask: Task<Void, Never>?
    }

    private static let sheetWidth: CGFloat = 520

    var body: some View {
        let project = workspace.projectSession.activeProject
        let isBusy = workspace.projectSession.isTransitioning

        VStack(alignment: .leading, spacing: 0) {
            headerView(project: project)
            LuttyDivider()

            if let project {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                        if let errorMessage = workspace.projectSession.errorMessage, !errorMessage.isEmpty {
                            LuttyBanner(
                                severity: .error,
                                title: "Project Notice",
                                message: errorMessage,
                                dismissAction: { workspace.projectSession.errorMessage = nil }
                            )
                            .accessibilityIdentifier("lutty.project.settings.errorBanner")
                        }
                        identitySection(project: project, isBusy: isBusy)
                        LuttyDivider()
                        projectTypeSection(project: project, isBusy: isBusy)
                        LuttyDivider()
                        visibleTabsSection(project: project, isBusy: isBusy)
                        LuttyDivider()
                        storageSection(project: project, isBusy: isBusy)
                    }
                    .padding(LuttyTheme.paneInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 380, maxHeight: 560)
            } else {
                LuttyEmptyState(
                    "Open or create a project to configure its settings.",
                    title: "No Active Project",
                    systemImage: "folder"
                )
                .padding(LuttyTheme.paneInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            LuttyDivider()
            footerView(project: project, isBusy: isBusy)
        }
        .frame(width: Self.sheetWidth)
        .background(LuttyTheme.canvas)
        .luttyFormControls()
        .onAppear {
            syncModel(with: workspace.projectSession.activeProject)
        }
        .onDisappear {
            model.usageTask?.cancel()
            model.usageTask = nil
        }
        .onChange(of: workspace.projectSession.activeProject?.id) { _, _ in
            syncModel(with: workspace.projectSession.activeProject)
        }
        .onChange(of: workspace.projectSession.activeProject?.packageURL) { _, _ in
            syncModel(with: workspace.projectSession.activeProject)
        }
        .onChange(of: workspace.projectSession.activeProject?.manifest.modifiedAt) { _, _ in
            refreshDiskUsage(for: workspace.projectSession.activeProject)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project Settings")
        .accessibilityIdentifier("lutty.project.settings.sheet")
    }

    // MARK: - Header & Footer

    private func headerView(project: ActiveProject?) -> some View {
        HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Project Settings")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                if let project {
                    let repeatsKind = project.displayName == project.kind.untitledName
                        || project.displayName.localizedCaseInsensitiveContains(project.kind.displayName)
                    Text(repeatsKind ? project.displayName : "\(project.displayName) · \(project.kind.displayName)")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text("Applies to this project only. App-wide preferences are in Lutty Settings (⌘,).")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.project.settings.scopeSubtitle")
            }
            Spacer(minLength: 8)
            if let project {
                LuttyStatusPill(project.kind.shortDeliverableBadge, tint: project.kind.accentColor, style: .badge)
            }
        }
        .padding(.horizontal, LuttyTheme.paneInset)
        .padding(.vertical, 14)
        .background(LuttyTheme.inspector)
    }

    private func footerView(project: ActiveProject?, isBusy: Bool) -> some View {
        let hasPendingName = project.map { hasPendingValidRename(for: $0) } ?? false
        return HStack(spacing: LuttyTheme.rowSpacing) {
            Spacer(minLength: 0)
            Button("Cancel") {
                model.pendingKindChange = nil
                if let project {
                    model.draftName = project.displayName
                }
                workspace.projectSession.showingProjectSettings = false
            }
            .buttonStyle(LuttyButtonStyle())
            .keyboardShortcut(.cancelAction)
            .disabled(isBusy)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("lutty.project.settings.cancel")
            .optionTooltip(
                "Cancel",
                detail: hasPendingName
                    ? "Close Project Settings without applying the unapplied name change."
                    : "Close Project Settings."
            )

            Button("Done") {
                commitPendingNameAndClose(project: project)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy)
            .accessibilityLabel("Done")
            .accessibilityIdentifier("lutty.project.settings.done")
            .optionTooltip(
                "Done",
                detail: hasPendingName
                    ? "Apply the new project name and close Project Settings."
                    : "Close Project Settings."
            )
        }
        .padding(.horizontal, LuttyTheme.paneInset)
        .padding(.vertical, 12)
        .background(LuttyTheme.inspector)
    }

    private func hasPendingValidRename(for project: ActiveProject) -> Bool {
        let trimmed = model.draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let nameChanged = trimmed != project.manifest.name
        let diskFileStem = project.packageURL.deletingPathExtension().lastPathComponent
        let wouldRenameOnDisk = !project.isScratch && model.renameOnDisk && trimmed != diskFileStem
        return nameChanged || wouldRenameOnDisk
    }

    private func commitPendingNameAndClose(project: ActiveProject?) {
        guard let project, hasPendingValidRename(for: project) else {
            workspace.projectSession.showingProjectSettings = false
            return
        }
        let nextName = model.draftName
        let renameDisk = !project.isScratch && model.renameOnDisk
        workspace.projectSession.errorMessage = nil
        Task {
            await workspace.renameProject(to: nextName, renameOnDisk: renameDisk)
            if workspace.projectSession.errorMessage == nil {
                workspace.projectSession.showingProjectSettings = false
            } else if let updated = workspace.projectSession.activeProject {
                model.draftName = updated.displayName
            }
        }
    }

    // MARK: - Identity

    private func identitySection(project: ActiveProject, isBusy: Bool) -> some View {
        let trimmed = model.draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let canApply = !isBusy && hasPendingValidRename(for: project)
        let applyDetail: String = if isBusy {
            "Wait for the current project action to finish."
        } else if trimmed.isEmpty {
            "Enter a project name before applying."
        } else if !canApply {
            project.isScratch
                ? "Edit the project name to apply a change."
                : "Edit the project name or tick ‘Also rename .luttyproj package on disk’ to apply a change."
        } else {
            "Save the new project name to project.json\(model.renameOnDisk && !project.isScratch ? " and rename the .luttyproj package on disk." : ".")"
        }

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("Identity")

            HStack(spacing: LuttyTheme.rowSpacing) {
                TextField("Project name", text: $model.draftName)
                    .onSubmit {
                        guard canApply else { return }
                        applyRename(project: project)
                    }
                    .accessibilityLabel("Project Name")
                    .accessibilityIdentifier("lutty.project.settings.nameField")

                Button("Apply Name") {
                    applyRename(project: project)
                }
                .buttonStyle(LuttyButtonStyle(prominent: canApply))
                .disabled(!canApply)
                .accessibilityLabel("Apply Name")
                .accessibilityIdentifier("lutty.project.settings.applyName")
                .optionTooltip("Apply Name", detail: applyDetail)
            }

            if !project.isScratch {
                Toggle("Also rename .luttyproj package on disk", isOn: $model.renameOnDisk)
                    .font(LuttyTheme.secondaryFont)
                    .disabled(isBusy)
                    .accessibilityLabel("Also rename .luttyproj package on disk")
                    .accessibilityIdentifier("lutty.project.settings.renameOnDisk")
                    .optionTooltip(
                        "Rename Package on Disk",
                        detail: "When ticked, Apply Name also renames the .luttyproj package folder beside its current location."
                    )
            }
        }
    }

    private func applyRename(project: ActiveProject) {
        let nextName = model.draftName
        let renameDisk = !project.isScratch && model.renameOnDisk
        Task {
            await workspace.renameProject(to: nextName, renameOnDisk: renameDisk)
            if let updated = workspace.projectSession.activeProject {
                model.draftName = updated.displayName
            }
        }
    }

    // MARK: - Project Type

    private func projectTypeSection(project: ActiveProject, isBusy: Bool) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("Project Type")

            HStack(alignment: .top, spacing: LuttyTheme.controlSpacing) {
                Image(systemName: project.kind.symbolName)
                    .font(LuttyTheme.largeIconCompactFont)
                    .foregroundStyle(project.kind.accentColor)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(project.kind.displayName)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                    Text("\(project.kind == .stream ? "Outputs:" : "Export produces:") \(project.kind.deliverableSummary)")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(model.showingKindPicker ? "Hide Types" : "Change Project Type…") {
                    model.showingKindPicker.toggle()
                    if !model.showingKindPicker {
                        model.pendingKindChange = nil
                    }
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(isBusy)
                .accessibilityLabel("Change Project Type")
                .accessibilityIdentifier("lutty.project.settings.changeKindToggle")
                .optionTooltip(
                    "Change Project Type…",
                    detail: "Switch this project to another deliverable type without deleting any existing sidecar files."
                )
            }

            if model.showingKindPicker {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    ForEach(ProjectKind.allCases) { candidate in
                        let isCurrent = candidate == project.kind
                        let isPending = candidate == model.pendingKindChange
                        LuttyListRow(
                            isSelected: isPending || (model.pendingKindChange == nil && isCurrent),
                            action: {
                                if isCurrent {
                                    model.pendingKindChange = nil
                                } else {
                                    model.pendingKindChange = candidate
                                }
                            }
                        ) {
                            HStack(spacing: LuttyTheme.rowSpacing) {
                                Image(systemName: candidate.symbolName)
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .foregroundStyle(candidate.accentColor)
                                    .frame(width: 20)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(candidate.displayName)
                                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                                            .foregroundStyle(LuttyTheme.primary)
                                        if isCurrent {
                                            LuttyStatusPill("Current", tint: candidate.accentColor, style: .badge)
                                        }
                                    }
                                    Text(candidate.deliverableSummary)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 4)

                                LuttyStatusPill(candidate.shortDeliverableBadge, tint: candidate.accentColor, style: .badge)
                            }
                        }
                        .disabled(isBusy)
                        .accessibilityLabel("\(candidate.displayName)\(isCurrent ? ", current type" : ""). \(candidate.deliverableSummary)")
                        .accessibilityIdentifier("lutty.project.settings.kindOption.\(candidate.cliName)")
                        .optionTooltip(
                            candidate.displayName,
                            detail: isCurrent
                                ? "This project is already a \(candidate.displayName) project."
                                : "Preview how tabs and Export will change when switching to \(candidate.displayName)."
                        )
                    }

                    if let targetKind = model.pendingKindChange, targetKind != project.kind {
                        kindChangeConfirmationBox(from: project, to: targetKind, isBusy: isBusy)
                    }
                }
            }
        }
    }

    private func kindChangeConfirmationBox(from project: ActiveProject, to targetKind: ProjectKind, isBusy: Bool) -> some View {
        let currentVisible = Set(project.tabPolicy.visibleTabs)
        let nextPolicy = ProjectTabPolicy(kind: targetKind)
        let nextVisible = Set(nextPolicy.visibleTabs)
        let appearing = ProjectTab.allCases.filter { nextVisible.contains($0) && !currentVisible.contains($0) }
        let hiding = ProjectTab.allCases.filter { currentVisible.contains($0) && !nextVisible.contains($0) }
        let tint = LuttyTheme.warning

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text("Switch to \(targetKind.displayName)?")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
            }

            if !appearing.isEmpty {
                Text("Tabs that will appear: \(appearing.map(tabChangeLabel(for:)).joined(separator: ", ")).")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !hiding.isEmpty {
                Text("Tabs that will hide: \(hiding.map(tabChangeLabel(for:)).joined(separator: ", ")).")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("\(targetKind == .stream ? "Outputs adapt to:" : "Export adapts to:") \(targetKind.deliverableSummary). Existing sidecar files and saved edits stay intact on disk.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: LuttyTheme.rowSpacing) {
                Button("Switch to \(targetKind.displayName)") {
                    Task {
                        await workspace.changeProjectKind(to: targetKind)
                        model.pendingKindChange = nil
                        model.showingKindPicker = false
                    }
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .disabled(isBusy)
                .accessibilityLabel("Confirm switch to \(targetKind.displayName)")
                .accessibilityIdentifier("lutty.project.settings.confirmKindChange")
                .optionTooltip(
                    "Confirm Project Type Change",
                    detail: "Convert this project to \(targetKind.displayName) now. Sidecar JSON files are preserved."
                )

                Button("Cancel") {
                    model.pendingKindChange = nil
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(isBusy)
                .accessibilityLabel("Cancel type change")
                .accessibilityIdentifier("lutty.project.settings.cancelKindChange")
                .optionTooltip("Cancel", detail: "Keep the current \(project.kind.displayName) project type.")

                Spacer(minLength: 0)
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
        .accessibilityIdentifier("lutty.project.settings.kindConfirmation")
    }

    // MARK: - Visible Tabs

    private func tabChangeLabel(for tab: ProjectTab) -> String {
        tab == .unify ? "Reel" : tab.displayTitle
    }

    private func visibleTabsSection(project: ActiveProject, isBusy: Bool) -> some View {
        let optionalTabs = ProjectTabPolicy.toggleableOptionalTabs(for: project.kind)
        let defaultTabs = ProjectTabPolicy.defaultTabs(for: project.kind)
        let policy = project.tabPolicy
        let restoreTabsDisabled = isBusy || project.manifest.tabOverrides.isEmpty
        let restoreTabsDetail: String = if isBusy {
            "Wait for the current project action to finish."
        } else if project.manifest.tabOverrides.isEmpty {
            "All optional tabs are already using the default set for \(project.kind.displayName) projects."
        } else {
            "Reset visible tabs back to the default set for \(project.kind.displayName) projects."
        }

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyGroupLabel("Visible Tabs", detail: project.kind.displayName)
                Button("Restore Default Tabs") {
                    Task { await workspace.updateProjectTabOverrides(ProjectTabOverrides()) }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(restoreTabsDisabled)
                .accessibilityLabel("Restore Default Tabs")
                .accessibilityIdentifier("lutty.project.settings.restoreTabs")
                .optionTooltip("Restore Default Tabs", detail: restoreTabsDetail)
            }

            LuttyRowNote("Customise optional tools for this project. Required tabs stay visible.")

            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                ForEach(optionalTabs) { tab in
                    let isOnBinding = Binding<Bool>(
                        get: { policy.isVisible(tab) },
                        set: { nextVisible in
                            var updated = project.manifest.tabOverrides
                            updated.enabled.remove(tab)
                            updated.disabled.remove(tab)
                            let defaultVisible = defaultTabs.contains(tab)
                            if nextVisible != defaultVisible {
                                if nextVisible {
                                    updated.enabled.insert(tab)
                                } else {
                                    updated.disabled.insert(tab)
                                }
                            }
                            Task { await workspace.updateProjectTabOverrides(updated) }
                        }
                    )
                    Toggle(tab.displayTitle, isOn: isOnBinding)
                        .font(LuttyTheme.secondaryFont)
                        .disabled(isBusy)
                        .accessibilityLabel("Show \(tab.displayTitle) tab")
                        .accessibilityIdentifier("lutty.project.settings.tab.\(tab.rawValue)")
                        .optionTooltip(
                            "Show \(tab.displayTitle)",
                            detail: optionalTabTooltipDetail(for: tab)
                        )
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Visible tabs:")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Text(policy.visibleTabsSummary)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.inspector)
                    .overlay(
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                    )
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Visible tabs: \(policy.visibleTabsSummary)")
            .accessibilityIdentifier("lutty.project.settings.visibleTabsSummary")
        }
    }

    private func optionalTabTooltipDetail(for tab: ProjectTab) -> String {
        switch tab {
        case .video: "Show Video tab (Edit, Effects & Audio) for video clips."
        case .audio: "Show the Audio tab for stereo equaliser, loudness normalisation, and voice clean-up."
        case .text: "Show the Text tab for per-file titles, captions, and watermarks."
        case .cull: "Show the Cull subtab under Media for rating, burst grouping, and picking shots."
        case .generation: "Show Cloud AI for cloud image and video generation and Cloud Edit via OpenRouter."
        case .batch: "Show the Batch tab to apply edits and export multiple selected files together."
        case .workflows: "Show Workflows to record, edit, and run multi-step pipelines."
        default: "Show or hide \(tab.displayTitle) in this project’s navigation."
        }
    }

    // MARK: - Storage & Media

    private func storageSection(project: ActiveProject, isBusy: Bool) -> some View {
        let storageDescription: String = switch project.manifest.mediaStorageMode {
        case .referenced: "Referenced — keeps original files in place"
        case .managed: "Managed — copies media inside the project package"
        }
        let formattedUsage: String = model.diskUsageBytes.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "Calculating…"
        let consolidateDisabledReason = workspace.consolidateProjectMediaDisabledReason

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("Storage & Media")

            if project.isScratch {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unsaved scratch project")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.warning)
                        Text("Save as a .luttyproj package to keep this project permanently.")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Save Project…") {
                        workspace.saveProjectAsPanel(promotingScratch: true)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .disabled(isBusy)
                    .accessibilityLabel("Save Project")
                    .accessibilityIdentifier("lutty.project.settings.saveScratch")
                    .optionTooltip(
                        "Save Project…",
                        detail: "Promote this temporary scratch project to a saved .luttyproj package."
                    )
                }
            } else {
                HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Package location")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(project.packageURL.path)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([project.packageURL])
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .accessibilityLabel("Reveal Project in Finder")
                    .accessibilityIdentifier("lutty.project.settings.revealInFinder")
                    .optionTooltip(
                        "Reveal in Finder",
                        detail: "Select this .luttyproj package in Finder."
                    )
                }
            }

            LuttyValueRow("Media storage", value: storageDescription)
                .accessibilityIdentifier("lutty.project.settings.storageMode")

            LuttyValueRow("Package disk usage", value: formattedUsage)
                .accessibilityIdentifier("lutty.project.settings.diskUsage")

            if let linkedFolder = workspace.currentFolder {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    LuttyGroupLabel("Linked Folder")
                    Text(linkedFolder.path)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("lutty.project.settings.linkedFolderPath")
                    Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
                        .font(LuttyTheme.secondaryFont)
                        .disabled(isBusy)
                        .onChange(of: workspace.includeSubfolders) { _, _ in
                            workspace.rescanFolder()
                        }
                        .accessibilityIdentifier("lutty.project.settings.includeSubfolders")
                        .optionTooltip(
                            "Include Subfolders",
                            detail: "Scan subfolders inside the linked folder when loading media."
                        )
                    if project.kind != .stream {
                        FolderEnhanceToggle(workspace: workspace)
                            .font(LuttyTheme.secondaryFont)
                            .disabled(isBusy)
                            .accessibilityIdentifier("lutty.project.settings.enhanceOnOpen")
                    }
                    FolderAnalyzeToggle(workspace: workspace)
                        .font(LuttyTheme.secondaryFont)
                        .disabled(isBusy)
                        .accessibilityIdentifier("lutty.project.settings.analyseOnOpen")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.project.settings.linkedFolder")
            }

            if project.tabPolicy.isVisible(.export) {
                let destinationLabel = ProjectExportPlan.resolveDestinationLabel(
                    configuration: project.exportConfiguration,
                    projectName: project.displayName,
                    packageURL: project.packageURL,
                    isScratch: project.isScratch,
                    isBundledExample: workspace.isBundledExampleMedia(workspace.selection)
                )
                HStack(alignment: .firstTextBaseline, spacing: LuttyTheme.rowSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Export Destination")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(destinationLabel)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button("Export →") {
                        workspace.projectSession.showingProjectSettings = false
                        workspace.page = .export
                        workspace.showLayoutRegion(.inspector)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .accessibilityLabel("Open Export settings")
                    .accessibilityIdentifier("lutty.project.settings.openExport")
                    .optionTooltip(
                        "Open Export",
                        detail: "Close Project Settings and open the Export tab to change this project’s default export destination."
                    )
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.project.settings.defaultExportDestination")
            }

            HStack(spacing: LuttyTheme.rowSpacing) {
                Button("Consolidate Media into Project…") {
                    workspace.consolidateProjectMediaPanel()
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(isBusy || consolidateDisabledReason != nil)
                .accessibilityLabel("Consolidate Media into Project")
                .accessibilityIdentifier("lutty.project.settings.consolidateMedia")
                .optionTooltip(
                    "Consolidate Media into Project…",
                    detail: consolidateDisabledReason
                        ?? (isBusy
                            ? "Wait for the current project action to finish."
                            : "Copy referenced photos, clips, and imported styles into this .luttyproj package so it can be moved on its own.")
                )
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Sync & Disk Usage

    private func syncModel(with project: ActiveProject?) {
        guard let project else {
            model.draftName = ""
            model.renameOnDisk = false
            model.showingKindPicker = false
            model.pendingKindChange = nil
            model.diskUsageBytes = nil
            model.syncedProjectID = nil
            model.syncedPackagePath = nil
            model.usageTask?.cancel()
            model.usageTask = nil
            return
        }
        if model.syncedProjectID != project.id || model.syncedPackagePath != project.packageURL.path {
            model.draftName = project.displayName
            model.renameOnDisk = false
            model.pendingKindChange = nil
            model.syncedProjectID = project.id
            model.syncedPackagePath = project.packageURL.path
        }
        refreshDiskUsage(for: project)
    }

    private func refreshDiskUsage(for project: ActiveProject?) {
        model.usageTask?.cancel()
        guard let packageURL = project?.packageURL else {
            model.diskUsageBytes = nil
            return
        }
        model.usageTask = Task {
            let bytes = await Task.detached(priority: .utility) {
                ProjectPackageStore.diskUsageBytes(at: packageURL)
            }.value
            guard !Task.isCancelled else { return }
            model.diskUsageBytes = bytes
        }
    }
}
