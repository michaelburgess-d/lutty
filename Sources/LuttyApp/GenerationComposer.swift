import LuttyCore
import SwiftUI

/// AI Generation's main column: one prompt at the top, then one icon row each for Video, Image and SVG models.
/// Choosing a row or a model in it switches the output mode. The prompt text follows the switch; each mode keeps
/// its own model, options and references so switching back restores them. The mode's references and Review Cost
/// are in `GenerationActionBar`, pinned below the scrolling page.
///
/// Height budget: at 1280x820 with a clip selected, the page above the pinned bar is about 480 pt tall. The prompt,
/// the Output header and all three mode rows fit in it with the combined connection and service notice, and with a connected model
/// whose references show in the bar, because the prompt box is 60 pt (it scrolls for longer text) and each row is
/// 64 pt. That leaves about 7 pt, so a notice while connected goes in the pinned bar beside Review Cost, not above
/// the prompt. Smaller windows scroll the page; the bar stays put.
struct GenerationComposer: View {
    static let promptHeight: CGFloat = 60
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    /// Opens Model Options and scrolls the page to them. They sit below the three rows, under the pinned bar in a
    /// short window, so the header keeps a way to reach them.
    var showOptions: (() -> Void)?

    static let optionsSection = "lutty.generation.modelOptions"

    private var hasModels: Bool {
        GenerationWorkspace.modes.contains { !model.draft($0).catalog.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GenerationPromptField(workspace: workspace, model: model, draft: draft,
                                  title: "Describe what to make", height: Self.promptHeight)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Output").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    // Searching only helps once there are models to filter. A search in progress stays visible.
                    if hasModels || !model.catalogSearch.isEmpty {
                        TextField("Search models", text: $model.catalogSearch)
                            .font(LuttyTheme.bodyFont)
                            .frame(maxWidth: 240)
                            .accessibilityIdentifier("lutty.generation.search")
                    }
                    LuttyIconButton(title: "Refresh Models", systemImage: "arrow.clockwise") {
                        Task {
                            for kind in GenerationWorkspace.modes {
                                await model.loadModels(for: model.draft(kind), refresh: true)
                            }
                        }
                    }
                    .disabled(GenerationWorkspace.modes.contains { model.draft($0).loading })
                    if let showOptions, GenerationModelOptions.available(for: draft) {
                        LuttyIconButton(title: "Model Options", systemImage: "slider.horizontal.3",
                                        detail: "Duration, resolution and other settings for "
                                            + (draft.details?.name ?? "the chosen model")
                                            + ". They are below the model rows.",
                                        showsTitle: true, action: showOptions)
                    }
                }
                ForEach(GenerationWorkspace.modes) { kind in
                    GenerationModeRow(workspace: workspace, model: model, draft: model.draft(kind),
                                      search: model.catalogSearch, active: kind == model.mode) {
                        model.selectMode(kind)
                    }
                }
            }
            GenerationModelOptions(draft: draft, scrollID: Self.optionsSection)
                .id(ObjectIdentifier(draft))
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
    }
}

/// The bottom of AI Generation's main column, outside its scroll view and directly above the shared tray: the
/// current mode's references and Review Cost with the reason it is unavailable. It is the only place these
/// appear for the composer, so a short window never hides them under the tray. Clean Up keeps its own Review
/// Cost inside its section, because it reviews a different draft.
struct GenerationActionBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GenerationReferences(workspace: workspace, model: model, draft: draft)
            HStack(spacing: 10) {
                // While connected, a service notice shares the Review Cost row. At two lines it is no taller than
                // the button, so it costs the page no height. Disconnected, the connect banner carries it instead.
                if model.hasCredential, let message = model.message { notice(message) }
                GenerationReviewButton(workspace: workspace, model: model, draft: draft)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.canvas)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(draft.kind.title) references and cost review")
        .accessibilityIdentifier("lutty.generation.actions")
    }

    private func notice(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
            Text(message)
                .font(LuttyTheme.secondaryFont)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(message)
                .accessibilityLabel(message)
                .accessibilityIdentifier("lutty.generation.notice")
            LuttyIconButton(title: "Dismiss Notice", systemImage: "xmark") { model.message = nil }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One output mode: an icon button that selects the mode, followed by that mode's model tiles.
private struct GenerationModeRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    let search: String
    let active: Bool
    let select: () -> Void

    var body: some View {
        let available = draft.catalog.matching(search)
        HStack(alignment: .center, spacing: 8) {
            Button(action: select) {
                VStack(spacing: 4) {
                    Image(systemName: draft.kind.symbol).font(.system(size: 17, weight: .medium))
                    Text(draft.kind.title).font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                .frame(width: 64, height: 59)
                .background { LuttyTheme.optionSurface(selected: active) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(draft.kind.title)
            .accessibilityHint("Generate \(draft.kind.noun) with the prompt above.")
            .accessibilityAddTraits(active ? .isSelected : [])
            .optionTooltip(draft.kind.title, detail: "Generate \(draft.kind.noun) with the prompt above.")
            .accessibilityIdentifier("lutty.generation.mode.\(draft.kind.rawValue)")

            Group {
                if draft.loading && available.isEmpty {
                    // The catalog is public, so it loads with or without a key; say what the spinner is doing.
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Listing \(draft.kind.title) models…")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                } else if available.isEmpty {
                    Text(search.isEmpty ? GenerationModelTiles.emptyMessage(for: draft)
                         : "No matching models.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    GenerationModelTiles(model: model, draft: draft, models: available, active: active,
                                         compact: true, choose: select)
                }
            }
            .frame(height: 60)
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(active ? LuttyTheme.accent.opacity(0.55) : LuttyTheme.divider)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(draft.kind.title) models")
        .task(id: model.catalogRevision) { if !workspace.isCaptureSession { await model.loadModels(for: draft) } }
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
