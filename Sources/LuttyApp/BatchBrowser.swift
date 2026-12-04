import AppKit
import LuttyCore
import SwiftUI

/// Batch's filters and selection commands. They sit above the shared preview canvas; the files themselves are
/// listed, previewed and added to or removed from the Batch selection in the shared media selector below, so
/// Batch has no second grid of the same media.
struct BatchToolbar: View {
    @ObservedObject var workspace: Workspace
    @FocusState private var searchFocused: Bool

    var body: some View {
        let assets = workspace.trayMedia
        HStack(spacing: 10) {
            TextField("Search batch media", text: Binding(
                get: { workspace.workflow.batchQuery }, set: { workspace.workflow.batchQuery = $0 }
            ))
                .focused($searchFocused)
                .frame(maxWidth: 235)
            LuttyPicker("Media kind", selection: Binding(
                get: { workspace.workflow.batchKind }, set: { workspace.workflow.batchKind = $0 }
            ), choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
            LuttyPicker("Mark", selection: Binding(
                get: { workspace.workflow.batchMarkFilter }, set: { workspace.workflow.batchMarkFilter = $0 }
            ), choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) }, showsTitle: false)
            Text(summary(visible: assets.count))
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            LuttyIconButton(title: "Select Visible", systemImage: "checklist", shortcut: .selectVisible) {
                workspace.batchSelection.formUnion(assets)
            }
                .disabled(assets.isEmpty)
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark", shortcut: .clearSelection) {
                workspace.batchSelection = []
                workspace.batchSelectionAnchor = nil
            }
            .disabled(workspace.batchSelection.isEmpty)
        }
        .padding(12)
        .background(LuttyTheme.rail)
        .onChange(of: workspace.workflow.batchQuery) { workspace.batchSelectionAnchor = nil }
        .onChange(of: workspace.workflow.batchKind) { workspace.batchSelectionAnchor = nil }
        .onChange(of: workspace.workflow.batchMarkFilter) { workspace.batchSelectionAnchor = nil }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            if request != 0 {
                searchFocused = true
                workspace.searchFocusRequest = 0
            }
        }
        .background {
            if workspace.awaitingCapture {
                BatchCaptureProbe(workspace: workspace)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.batch.toolbar")
    }

    private func summary(visible: Int) -> String {
        let selected = workspace.batchSelection.count
        return selected == 0 ? "\(visible) shown, none selected" : "\(visible) shown, \(selected) selected"
    }
}

private struct BatchCaptureProbe: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view, weak workspace] in
            workspace?.recordCaptureWindow(view?.window, image: nil)
        }
    }
}
