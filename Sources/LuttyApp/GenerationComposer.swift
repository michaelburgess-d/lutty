import LuttyCore
import SwiftUI

/// AI Generation's Video or Image mode in the inspector, below the mode switch in `GenerationPanel`: one prompt,
/// the output's shown models (Settings ▸ AI Generation), their options, its references and Review Cost, top to
/// bottom in one column that fits the inspector at its narrowest. The prompt text follows a switch between Video
/// and Image; each output keeps its own model, options and references so switching back restores them.
struct GenerationComposer: View {
    static let promptHeight: CGFloat = 96
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    /// Opens Settings ▸ AI Generation.
    var chooseModels: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GenerationPromptField(workspace: workspace, model: model, draft: draft,
                                  title: "Describe what to make", height: Self.promptHeight)
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft, chooseModels: chooseModels)
            GenerationModelOptions(draft: draft)
                .id(ObjectIdentifier(draft))
            GenerationReferences(workspace: workspace, model: model, draft: draft)
            GenerationReviewButton(workspace: workspace, model: model, draft: draft)
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create \(draft.kind.title)")
        .accessibilityIdentifier("lutty.generation.actions")
    }
}

extension GenerationKind {
    var noun: String {
        switch self {
        case .image: "an image"
        case .video: "a video"
        case .svg: "SVG artwork"
        }
    }
}
