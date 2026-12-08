import Foundation
import LuttyCore
import SwiftUI
import LuttySemantic

/// Collapsible "Suggested for this shot" shelf shown at the top of Style Library when
/// env-gated semantic style suggestions are available (Plan 50 Stage 4, inert without model).
///
/// Renders nothing (`EmptyView`) when `workspace.semantic.suggestedStyles` is empty and
/// `LUTTY_SEMANTIC_MODEL_DIR` is unset so normal launches have zero visual or layout impact.
/// Reuses `StyleTile` directly so hover-preview, single-click replace, double-click stack,
/// scroll-wheel strength, Undo, and Automation behave identically to every other Style Library tile.
struct SuggestedStylesRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var semantic: SemanticSearchController
    @AppStorage(StyleTilePreviewMode.defaultsKey) private var tilePreviewModeRaw = StyleTilePreviewMode.thisPicture.rawValue

    init(workspace: Workspace) {
        self.workspace = workspace
        _semantic = ObservedObject(wrappedValue: workspace.semantic)
    }

    private var tilePhoto: StyleThumbnailRenderer.Photo? {
        (StyleTilePreviewMode(rawValue: tilePreviewModeRaw) ?? .thisPicture) == .thisPicture
            ? workspace.styleLibraryThumbnailPhoto
            : nil
    }

    private var resolvedSuggestions: [(suggestion: StyleSuggestion, look: Cube)] {
        semantic.suggestedStyles.compactMap { suggestion in
            guard let stockLook = StockLook(rawValue: suggestion.styleToken), stockLook != .natural else {
                return nil
            }
            let cube = workspace.stockStyles.first { $0.stockLook == stockLook } ?? Cube(stock: stockLook)
            return (suggestion, cube)
        }
    }

    var body: some View {
        let items = resolvedSuggestions
        Group {
            if !items.isEmpty {
                LuttyDisclosure(
                    "Suggested for this shot",
                    id: "styles.library.suggested",
                    level: .group,
                    revealed: true
                ) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth), spacing: 7)],
                        alignment: .leading,
                        spacing: 7
                    ) {
                        ForEach(items, id: \.suggestion.styleToken) { item in
                            StyleTile(
                                title: item.look.title,
                                look: item.look,
                                workspace: workspace,
                                photo: tilePhoto,
                                qualifier: item.suggestion.reason.isEmpty ? nil : item.suggestion.reason
                            )
                        }
                    }
                }
                .accessory {
                    OnDeviceBadge(detail: "Style suggestions ranked for the current picture on this Mac.")
                }
                .padding(.bottom, 4)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Suggested styles for this shot")
                .accessibilityIdentifier("lutty.styles.suggestedRow")
            } else if ProcessInfo.processInfo.environment["LUTTY_SEMANTIC_MODEL_DIR"]?.isEmpty == false {
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .task(id: workspace.selection) {
            semantic.scheduleSuggestionsRefreshIfNeeded(for: workspace.selection)
        }
    }
}
