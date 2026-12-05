import LuttyCore
import SwiftUI

/// Cull mode's viewer chrome (plan 51): the quality HUD at the top left, the Eye Loupe at the bottom right and the
/// 2-up Compare Best view. Shown only on Media in Cull mode when the single preview is active. It is SwiftUI drawn
/// over the canvas, so it never changes rendered or exported pixels; Compare Best shows unedited camera previews
/// side by side rather than re-rendering the Metal canvas.
struct CullOverlayView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.page == .media, workspace.selection != nil, !workspace.multiPreviewEffective,
           !workspace.cropEditing {
            CullOverlayContent(workspace: workspace, cull: workspace.cull)
        }
    }
}

private struct CullOverlayContent: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        if cull.isCullMode, let current = workspace.selection {
            let analysis = cull.analyses[current]
            let group = cull.group(for: current)
            ZStack {
                if cull.compareWithBest, let group, group.bestURL != current {
                    CompareBestView(cull: cull, current: current, best: group.bestURL)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if cull.showOverlay {
                        hud(current, analysis: analysis, group: group)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        if workspace.cullLoupeVisible(current), let analysis {
                            FaceLoupeStrip(cull: cull, url: current, analysis: analysis,
                                           reason: workspace.cullLoupeAutoReason(current))
                        }
                    }
                }
                .padding(PreviewOverlays.inset)
            }
        }
    }

    private func hud(_ url: URL, analysis: CullAnalysis?, group: CullGroup?) -> some View {
        let mark = workspace.workflow.mark(for: url)
        return CullChipFlowLayout(spacing: 5, lineSpacing: 4) {
            if mark != .unmarked {
                chip(mark.title, systemImage: mark.icon, tint: mark == .pick ? .green : .red)
            }
            if let analysis {
                if analysis.analysisFailed {
                    chip("Not analyzed", systemImage: "exclamationmark.triangle", tint: .orange)
                        .help(analysis.failureReason ?? "This file couldn't be analyzed.")
                } else {
                    chip("Score \(CullBrowsing.displayScore(analysis))", systemImage: nil, tint: nil)
                    if let group, let rank = CullBrowsing.rank(of: url, in: group) {
                        if group.bestURL == url {
                            chip("Best in Group (\(rank)/\(group.members.count))", systemImage: "star.fill",
                                 tint: .yellow)
                        } else {
                            chip("\(rank) of \(group.members.count) in Group", systemImage: "square.stack", tint: nil)
                        }
                    }
                    ForEach(analysis.issues, id: \.self) { issue in
                        chip(issue.title, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
            } else if cull.progress.running {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Analyzing…").lineLimit(1)
                }
                .modifier(CullChipStyle())
            }
            if cull.compareWithBest || workspace.canCompareWithBest {
                Button(action: workspace.toggleCompareWithBest) {
                    Label(cull.compareWithBest ? "Exit Compare" : "Compare Best",
                          systemImage: "rectangle.split.2x1")
                        .lineLimit(1)
                        .modifier(CullChipStyle(highlighted: cull.compareWithBest))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Compare with best in group")
                .accessibilityValue(cull.compareWithBest ? "On" : "Off")
                .optionTooltip("Compare with Best", detail: "View this shot beside the top-ranked frame in its group.",
                               action: .compareGroupBest)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull quality overlay")
        .accessibilityIdentifier("lutty.stage.cullOverlay")
    }

    private func chip(_ text: String, systemImage: String?, tint: Color?) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(tint ?? .white) }
            Text(text).lineLimit(1)
        }
        .modifier(CullChipStyle())
        .accessibilityElement(children: .combine)
    }
}

/// Wrapping horizontal layout for HUD chips so narrow previews wrap cleanly instead of clipping Compare Best.
private struct CullChipFlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            let itemWidth = min(size.width, maxWidth)
            if x > 0 && x + itemWidth > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + itemWidth)
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? min(usedWidth, maxWidth) : usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let itemWidth = min(size.width, maxWidth)
            if x > 0 && x + itemWidth > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                          proposal: ProposedViewSize(width: itemWidth, height: size.height))
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct CullChipStyle: ViewModifier {
    var highlighted = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(highlighted ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.62), in: Capsule())
    }
}

/// Up to three faces cropped around the eye line from the preview the viewer already decoded.
private struct FaceLoupeStrip: View {
    @ObservedObject var cull: CullController
    let url: URL
    let analysis: CullAnalysis
    /// Why it opened on its own, if it did.
    let reason: String?

    private static let side: CGFloat = 88

    var body: some View {
        let faces = Array(analysis.faces.sorted { $0.area > $1.area }.prefix(3))
        let cropsState = cull.faceCrops?.url == url ? cull.faceCrops?.images : nil
        HStack(spacing: 6) {
            ForEach(faces.indices, id: \.self) { index in
                let face = faces[index]
                VStack(spacing: 3) {
                    ZStack {
                        Color.black
                        if let crops = cropsState {
                            if crops.indices.contains(index), let crop = crops[index] {
                                Image(decorative: crop, scale: 2)
                                    .resizable()
                                    .interpolation(crop.width <= 176 ? .none : .medium)
                                    .scaledToFill()
                            } else {
                                Image(systemName: "person.crop.square")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(face.eyesClosed ? Color.orange : Color.white.opacity(0.4), lineWidth: 1)
                    }
                    HStack(spacing: 3) {
                        Image(systemName: face.eyesClosed ? "eye.slash" : "eye")
                            .foregroundStyle(face.eyesClosed ? .orange : .green)
                        Text(faceLabel(face, primary: index == 0))
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Face \(index + 1), \(faceLabel(face, primary: index == 0))")
            }
        }
        .padding(6)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Face and eye loupe")
        .accessibilityValue(reason ?? "")
        .optionTooltip("Eye Loupe", detail: "Faces at 100% to check eye focus and blinks."
                       + (reason.map { " Opened because: \($0.lowercased())." } ?? ""), action: .toggleFaceLoupe)
        .task(id: LoupeKey(url: url, faces: faces.count)) { cull.requestFaceCrops(for: url) }
    }

    private func faceLabel(_ face: CullFace, primary: Bool) -> String {
        if face.eyesClosed { return "Eyes closed" }
        if primary, let sharpness = analysis.faceSharpnessScore, sharpness < CullScoring.faceBlurThreshold {
            return "Soft"
        }
        return "1:1 · Eyes open"
    }

    private struct LoupeKey: Hashable {
        let url: URL
        let faces: Int
    }
}

/// The current shot beside its group's best, as unedited previews. P marks the current shot as usual.
private struct CompareBestView: View {
    @ObservedObject var cull: CullController
    let current: URL
    let best: URL

    var body: some View {
        HStack(spacing: 2) {
            pane(current, title: "This shot")
            pane(best, title: "Best in Group")
        }
        .background(Color.black)
        .task(id: [current, best]) {
            cull.requestComparePreviews(current: current, best: best)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compare with best in group")
    }

    private func pane(_ url: URL, title: String) -> some View {
        let analysis = cull.analyses[url]
        let scoreText = analysis.flatMap { $0.analysisFailed ? nil : "Score \(CullBrowsing.displayScore($0))" }
        let accessibilityLabel = [title, scoreText, url.lastPathComponent].compactMap { $0 }.joined(separator: ", ")
        return ZStack(alignment: .bottom) {
            Color.black
            if let image = cull.previews[url] {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 4) {
                if url == best { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                Text(title)
                if let analysis, !analysis.analysisFailed {
                    Text("· \(CullBrowsing.displayScore(analysis))")
                }
                Text("· \(url.deletingPathExtension().lastPathComponent)").lineLimit(1).truncationMode(.middle)
            }
            .modifier(CullChipStyle())
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}
