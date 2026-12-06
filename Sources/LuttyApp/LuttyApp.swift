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
            CommandGroup(replacing: .undoRedo) {
                // The Edit menu's one Undo/Redo pair (plan 65 UX-009): one label convention, routing to media
                // edits, the Unify reel, Composite, the Capture Layout Studio or Workflows › Graph, and to the
                // focused text field's own undo while typing.
                UnifiedHistoryMenuCommands(workspace: workspace)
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
    // Observed so the picker checkmarks the current guide when it changes elsewhere (plan 65 UX-011).
    @ObservedObject var workspace: Workspace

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

/// Watches window focus and text editing so the Edit menu's Undo/Redo pair re-renders when the focused
/// field's undo state changes (plan 65 UX-009). The pair observes `Workspace` for document titles, but
/// typing never touches `Workspace`, so without this the rendered item keeps whatever title and enabled
/// state the document had — and a disabled `⌘Z` item swallows the key equivalent before AppKit can reach
/// the field editor's undo manager, breaking text undo outright. The tracker caches no undo state for the
/// menu to read: `UnifiedHistoryMenuCommands` re-resolves the live first responder on every render and
/// again when an item fires; this object only bumps `revision` when that resolution may have changed.
@MainActor
private final class TextUndoMenuTracker: ObservableObject {
    static let shared = TextUndoMenuTracker()

    @Published private(set) var revision = 0

    private var tokens: [NSObjectProtocol] = []
    private var snapshot: Snapshot?

    private struct Snapshot: Equatable {
        var managerID: ObjectIdentifier?
        var canUndo: Bool
        var canRedo: Bool
        var undoTitle: String
        var redoTitle: String
    }

    private init() { start() }

    /// The undo manager of the key window's focused editable text, mirroring `ShortcutRouter`'s text check
    /// (editable or field editor, no marked IME text) so the menu and `⌘Z` always agree. Non-nil whenever
    /// such a field is editing, even with empty stacks: the field owns Undo while editing, so an empty
    /// stack shows a disabled "Undo" rather than falling back to the document's next edit.
    nonisolated static func currentTextUndoManager() -> UndoManager? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
              textView.isEditable || textView.isFieldEditor,
              !textView.hasMarkedText()
        else { return nil }
        return textView.undoManager
    }

    private func start() {
        snapshot = Self.makeSnapshot()
        // Undo-manager notes arrive for every manager in the app; `refresh()` re-snapshots only the key
        // window's focused field, so unrelated managers never bump `revision`.
        let names: [NSNotification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSText.didBeginEditingNotification,
            NSText.didChangeNotification,
            NSText.didEndEditingNotification,
            NSControl.textDidBeginEditingNotification,
            NSControl.textDidChangeNotification,
            NSControl.textDidEndEditingNotification,
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
        ]
        for name in names {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    private func refresh() {
        let next = Self.makeSnapshot()
        guard next != snapshot else { return }
        snapshot = next
        revision &+= 1
    }

    private static func makeSnapshot() -> Snapshot {
        guard let manager = currentTextUndoManager() else {
            return Snapshot(managerID: nil, canUndo: false, canRedo: false, undoTitle: "", redoTitle: "")
        }
        return Snapshot(managerID: ObjectIdentifier(manager), canUndo: manager.canUndo,
                        canRedo: manager.canRedo, undoTitle: manager.undoMenuItemTitle,
                        redoTitle: manager.redoMenuItemTitle)
    }
}

/// The Edit menu's single Undo/Redo pair with `Edit History…` below it (plan 65 UX-009, UXP-7), replacing the
/// system `.undoRedo` group. Titles name the next step and its target: media edits use
/// `EditHistoryLabelFormatter` so the menu matches the preview tray and History, and the reel, Composite,
/// Capture Layout Studio and Workflows › Graph stacks use their own step titles. While an editable text field
/// is first responder, the pair names and performs that field's undo instead (`"Undo Typing"`), enabled from
/// the field's own stacks; `TextUndoMenuTracker` re-renders the pair as focus and typing change, and the
/// manager is re-resolved again when an item fires. Each document branch touches its lazily created
/// workspace (`unify`, `record`) only while that history document is active, exactly as the retired
/// per-document items did.
struct UnifiedHistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var textUndo = TextUndoMenuTracker.shared

    var body: some View {
        pair
        Button("Edit History…", action: workspace.openHistory)
    }

    @ViewBuilder private var pair: some View {
        // Consumed only so a tracker bump re-renders the pair; the manager below is re-resolved live.
        let _ = textUndo.revision
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            HistoryMenuPair(undoTitle: manager.undoMenuItemTitle, redoTitle: manager.redoMenuItemTitle,
                            canUndo: manager.canUndo, canRedo: manager.canRedo,
                            undo: performUndo, redo: performRedo)
        } else {
            switch workspace.historyDocument {
            case .edits:
                UnifiedEditsHistoryMenuItems(workspace: workspace, undo: performUndo, redo: performRedo)
            case .reel:
                UnifiedReelHistoryMenuItems(unify: workspace.unify, undo: performUndo, redo: performRedo)
            case .composite:
                UnifiedCompositeHistoryMenuItems(composite: workspace.record.composite,
                                                 undo: performUndo, redo: performRedo)
            case .recordCapture:
                UnifiedRecordCaptureHistoryMenuItems(record: workspace.record,
                                                     undo: performUndo, redo: performRedo)
            case .workflowGraph:
                UnifiedWorkflowGraphHistoryMenuItems(automation: workspace.automation,
                                                     undo: performUndo, redo: performRedo)
            }
        }
    }

    // Resolved again when the item fires, so the keyboard path stays correct even if focus changed after
    // the menu last rendered. While a text field is editing it owns the step (an empty stack is a no-op,
    // never a document undo); document steps go through the one router, `Workspace.performHistory(_:)`.
    private func performUndo() {
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            if manager.canUndo { manager.undo() }
        } else {
            workspace.performHistory(.undo)
        }
    }

    private func performRedo() {
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            if manager.canRedo { manager.redo() }
        } else {
            workspace.performHistory(.redo)
        }
    }
}

/// One titled Undo/Redo pair. Key equivalents follow the effective `ShortcutAction.undo`/`.redo` bindings
/// (plan 65 UX-011) when a binding can be a real menu equivalent: Command-modified, with a key SwiftUI can
/// express. Anything else — an unmodified or ⌃/⌥-only chord (AppKit menus only match Command-modified
/// equivalents), a function or physical `code-` key (no `KeyEquivalent`), or no binding at all — keeps the
/// standard `⌘Z`/`⇧⌘Z` here and stays routed by `ShortcutRouter`, whose keys the modified menu equivalents
/// never intercept.
private struct HistoryMenuPair: View {
    @ObservedObject private var settings = LuttySettings.shared
    let undoTitle: String
    let redoTitle: String
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        Button(undoTitle, action: undo)
            .disabled(!canUndo)
            .keyboardShortcut(Self.menuShortcut(for: .undo, in: settings.shortcuts,
                                              standard: KeyboardShortcut("z", modifiers: .command)))
        Button(redoTitle, action: redo)
            .disabled(!canRedo)
            .keyboardShortcut(Self.menuShortcut(for: .redo, in: settings.shortcuts,
                                              standard: KeyboardShortcut("z", modifiers: [.command, .shift])))
    }

    private static func menuShortcut(for action: ShortcutAction, in profile: ShortcutProfile,
                                     standard: KeyboardShortcut) -> KeyboardShortcut {
        guard let chord = profile.bindings(for: action).first,
              chord.modifiers.contains(.command),
              let key = keyEquivalent(for: chord.key) else { return standard }
        var modifiers: EventModifiers = []
        if chord.modifiers.contains(.command) { modifiers.insert(.command) }
        if chord.modifiers.contains(.option) { modifiers.insert(.option) }
        if chord.modifiers.contains(.control) { modifiers.insert(.control) }
        if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    private static func keyEquivalent(for key: String) -> KeyEquivalent? {
        switch key {
        case "space": KeyEquivalent.space
        case "return": KeyEquivalent.return
        case "escape": KeyEquivalent.escape
        case "delete": KeyEquivalent.delete
        case "left": KeyEquivalent.leftArrow
        case "right": KeyEquivalent.rightArrow
        case "up": KeyEquivalent.upArrow
        case "down": KeyEquivalent.downArrow
        case "home": KeyEquivalent.home
        case "end": KeyEquivalent.end
        case "page-up": KeyEquivalent.pageUp
        case "page-down": KeyEquivalent.pageDown
        default: key.count == 1 ? KeyEquivalent(Character(key)) : nil
        }
    }
}

private struct UnifiedEditsHistoryMenuItems: View {
    @ObservedObject var workspace: Workspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let undoAvailability = workspace.editHistory.availability(.undo)
        let redoAvailability = workspace.editHistory.availability(.redo)
        // A pending Auto Frame suggestion is undone ahead of the edit stack (`applyHistory` reverts it
        // first), matching the preview tray's Undo button (`HistoryUndoRedoStatusItems` in HistoryBar).
        let hasPendingAutoFrameUndo = workspace.cropEditing && workspace.autoFrameUndo != nil
        HistoryMenuPair(
            undoTitle: hasPendingAutoFrameUndo
                ? "Undo Auto Frame"
                : (undoAvailability.entry.map {
                    EditHistoryLabelFormatter.title(for: .undo, entry: $0)
                } ?? "Undo"),
            redoTitle: redoAvailability.entry.map {
                EditHistoryLabelFormatter.title(for: .redo, entry: $0)
            } ?? "Redo",
            canUndo: undoAvailability.canApply || hasPendingAutoFrameUndo,
            canRedo: redoAvailability.canApply,
            undo: undo, redo: redo)
    }
}

private struct UnifiedReelHistoryMenuItems: View {
    @ObservedObject var unify: UnifyWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        HistoryMenuPair(undoTitle: unify.undoTitle ?? "Undo", redoTitle: unify.redoTitle ?? "Redo",
                        canUndo: unify.canUndo, canRedo: unify.canRedo, undo: undo, redo: redo)
    }
}

private struct UnifiedCompositeHistoryMenuItems: View {
    @ObservedObject var composite: CompositeWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        HistoryMenuPair(undoTitle: composite.undoTitle ?? "Undo", redoTitle: composite.redoTitle ?? "Redo",
                        canUndo: composite.canUndo, canRedo: composite.canRedo, undo: undo, redo: redo)
    }
}

private struct UnifiedRecordCaptureHistoryMenuItems: View {
    @ObservedObject var record: RecordWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        HistoryMenuPair(undoTitle: record.undoLayoutTitle ?? "Undo",
                        redoTitle: record.redoLayoutTitle ?? "Redo",
                        canUndo: record.canUndoLayout, canRedo: record.canRedoLayout,
                        undo: undo, redo: redo)
    }
}

private struct UnifiedWorkflowGraphHistoryMenuItems: View {
    @ObservedObject var automation: AutomationWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        HistoryMenuPair(undoTitle: automation.undoGraphTitle ?? "Undo",
                        redoTitle: automation.redoGraphTitle ?? "Redo",
                        canUndo: automation.canUndoGraph, canRedo: automation.canRedoGraph,
                        undo: undo, redo: redo)
    }
}
