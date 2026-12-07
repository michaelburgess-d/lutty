import LuttyCore
import SwiftUI

/// Collapsible single-row "Suggested for this shot" shelf shown at the top of Style Library when
/// env-gated semantic style suggestions are available (Plan 50 Stage 4, inert without model).
///
/// Renders nothing (`EmptyView`) when `workspace.semantic.suggestedStyles` is empty so normal
/// launches with `LUTTY_SEMANTIC_MODEL_DIR` unset have zero visual or layout impact.
/// Reuses `StyleTile` directly so hover-preview, single-click replace, double-click stack,
/// scroll-wheel strength, Undo, and Automation behave identically to every other Style Library tile.
struct SuggestedStylesRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var semantic: SemanticSearchController
    @AppStorage(StyleTilePreviewMode.defaultsKey) private var tilePreviewModeRaw = StyleTilePreviewMode.thisPicture.rawValue
    @StateObject private var state = RowState()

    @MainActor
    private final class RowState: ObservableObject {
        @Published var expanded = true
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        let controller = workspace.semantic
        _semantic = ObservedObject(wrappedValue: controller)
        controller.scheduleSuggestionsRefreshIfNeeded(for: workspace.selection)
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
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Button {
                        state.expanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .rotationEffect(.degrees(state.expanded ? 90 : 0))
                                .frame(width: 12, height: 12)
                            Text("Suggested for this shot")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityLabel(state.expanded ? "Collapse suggested styles for this shot" : "Expand suggested styles for this shot")
                    .optionTooltip(
                        "Suggested for This Shot",
                        detail: "On-device style suggestions ranked for the current picture."
                    )

                    Spacer(minLength: 4)

                    Text("On-device")
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .accessibilityHidden(true)
                }

                if state.expanded {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(items, id: \.suggestion.styleToken) { item in
                                StyleTile(
                                    title: item.look.title,
                                    look: item.look,
                                    workspace: workspace,
                                    photo: tilePhoto,
                                    qualifier: item.suggestion.reason.isEmpty ? nil : item.suggestion.reason
                                )
                                .frame(width: StyleTile.libraryWidth)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Suggested styles for this shot")
            .accessibilityIdentifier("lutty.styles.suggestedRow")
        }
    }
}
