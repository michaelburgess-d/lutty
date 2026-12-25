import LuttyCore
import SwiftUI

/// One quiet line at the top of an editing tab: the file its controls change, and the shot when they change only
/// that. With several files selected it says the controls still change one, so nobody edits the wrong thing.
///
/// Shows nothing while no file is open. Mark the call with `// section-inventory: header`, because it sits above
/// the tab's sections.
struct EditingScopeLine: View {
    @ObservedObject var workspace: Workspace
    /// The part of the file the controls change, such as "Shot 2". Nil when they change the whole file.
    var part: String?
    /// Whether the tab has styles, which change every file with a linked look.
    var hasStyles = false

    var body: some View {
        if let file = workspace.selection {
            let name = workspace.mediaTitle(file)
            let linked = hasStyles ? workspace.linkedLookOtherCount(for: file) + 1 : 1
            let detail = EditingScope.detail(
                part: part,
                selectedCount: workspace.batchSelection.count,
                includesCurrent: workspace.batchSelection.contains(file),
                linkedCount: linked
            )
            HStack(spacing: 0) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    // The file name gives way first: what the controls change matters more than its full name.
                    Text(" · " + detail)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
            }
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Editing \(name)" + (detail.map { ", \($0)" } ?? ""))
            .accessibilityIdentifier("lutty.editingScope")
            .optionTooltip(
                name,
                detail: linked > 1
                    ? "Styles change all \(linked) files with a linked look. The other controls change this file."
                    : "The controls below change " + (part.map { "\($0) of this file." } ?? "this file.")
                        + " To change several files, use Apply Edits to…"
            )
        }
    }
}
