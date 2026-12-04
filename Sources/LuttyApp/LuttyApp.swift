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
                Button("Copy Debug Info", action: workspace.copyDebugInfo)
                    .disabled(!workspace.loadedExamples)
                if let profile = LuttyProfiler.active {
                    Button("Reveal Profiling Log") { NSWorkspace.shared.activateFileViewerSelecting([profile.url]) }
                }
                Divider()
                Button("Quick Export", action: workspace.quickExport)
                    .disabled(!workspace.loadedExamples)
                Button("AI Generation") { workspace.page = .generation }
                Button("Automation") { workspace.page = .automation }
                Button("Workflows") { workspace.page = .workflows }
                Button("Settings…") { workspace.page = .settings }
            }
            CommandGroup(replacing: .help) {
                Button("Lutty Tutorials") { workspace.page = .help }
            }
            CommandGroup(after: .undoRedo) {
                Button("Undo Edit") { workspace.applyHistory(.undo) }
                    .disabled(!workspace.editHistory.availability(.undo).canApply)
                Button("Redo Edit") { workspace.applyHistory(.redo) }
                    .disabled(!workspace.editHistory.availability(.redo).canApply)
                Button("Edit History", action: workspace.openHistory)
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
