import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct LuttyApp: App {
    @StateObject private var workspace = Workspace()
    @NSApplicationDelegateAdaptor(ExportAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            Group {
                if workspace.loadedExamples {
                    WorkspaceView(workspace: workspace)
                        .task(id: workspace.autoTaskKey) { await workspace.refreshAuto() }
                        .task(id: workspace.smartMaskTaskKey) { await workspace.refreshSmartMattes() }
                        .task(id: workspace.depthTaskKey) { await workspace.refreshDepthMap() }
                        .task(id: workspace.selection) { await workspace.refreshAvailableCameraMattes() }
                        .task(id: workspace.stabilisationTaskKey) { await workspace.refreshStabilisation() }
                        .task(id: workspace.selection) { await workspace.refreshCameraAuxiliaryDepth() }
                        .task(id: workspace.exportPreviewKey) { await workspace.refreshExportPreview() }
                } else {
                    Color.clear
                }
            }
            .frame(minWidth: 820, minHeight: 570)
            .preferredColorScheme(.dark)
            .task {
                LuttyProfiler.active?.monitorMainThread()
                await workspace.loadExamples()
                appDelegate.workspace = workspace
                await workspace.automation.load()
            }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandMenu("Lutty Tools") {
                Button("Empty Preview Cache", action: workspace.clearPreviewCache)
                Button("Empty Analysis Cache", action: workspace.clearAnalysisCache)
                    .disabled(workspace.clearingAnalysisCache)
                    .help("Deletes saved on-device analysis results. Results already on screen stay; media is re-analysed only when a feature next needs it.")
                Button("Model Licences…") { workspace.openModelSettings(showingLicences: true) }
                Button("Copy Debug Info", action: workspace.copyDebugInfo)
                    .disabled(!workspace.loadedExamples)
                if let profile = LuttyProfiler.active {
                    Button("Reveal Profiling Log") { NSWorkspace.shared.activateFileViewerSelecting([profile.url]) }
                }
                Divider()
                Button("Quick Export", action: workspace.quickExport)
                    .disabled(!workspace.loadedExamples)
                Button("AI Generation") { workspace.page = .generation }
                Button("Workflows") { workspace.page = .automation }
                // Records on the current file, or on the Unify reel when Unify is open, from any tab.
                WorkflowRecordingCommands(workspace: workspace, automation: workspace.automation)
                Button("Settings…") { workspace.page = .settings }
            }
            CommandGroup(after: .toolbar) {
                ViewingTransformMenu()
                Divider()
                // The media selector's size: Hidden, Strip, Rows or Grid, plus the cycle and hide shortcuts' commands.
                MediaSelectorCommands(workspace: workspace)
                Divider()
                SafeZoneGuideCommands(workspace: workspace)
                Divider()
                // Inspector, timeline lanes, Single | Multi, the Info overlay and Reset Layout (PreviewOverlays.swift).
                LayoutCommands(workspace: workspace)
                // Reset Layout, then the section reset that plan 57 Slice C adds (WorkspaceResetUI.swift).
                Button("Reset UI", action: workspace.resetUI)
                    .help(Workspace.resetUIDetail)
            }
            CommandGroup(replacing: .help) {
                Button("Lutty Tutorials") { workspace.page = .help }
            }
            CommandGroup(after: .pasteboard) {
                EditClipboardCommands(workspace: workspace)
            }
            CommandGroup(after: .undoRedo) {
                // On Record › Composite these undo/redo the Composite project; on Unify, the reel (UnifyAutomation.swift).
                CompositeAwareHistoryMenuCommands(workspace: workspace)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…", action: workspace.openFolder)
                    .disabled(!workspace.loadedExamples)
                Button("Add Media Files…", action: workspace.importMedia)
                    .disabled(!workspace.loadedExamples)
                Button("Import Styles…", action: workspace.importLooks)
                    .disabled(!workspace.loadedExamples)
            }
        }
    }
}

private struct SafeZoneGuideCommands: View {
    let workspace: Workspace

    var body: some View {
        let layout = workspace.layout
        Menu("Safe-Zone Guides") {
            Picker("Safe-Zone Guide", selection: Binding(
                get: { layout.safeZoneGuide },
                set: { workspace.setSafeZoneGuide($0) }
            )) {
                ForEach(SafeZoneGuide.allCases) { guide in
                    Text(guide.title).tag(guide)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Toggle("Show 3:4 Grid Crop on Reel", isOn: Binding(
                get: { layout.showReelGridCrop },
                set: { workspace.setShowReelGridCrop($0) }
            ))
        }
    }
}
