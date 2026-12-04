import AppKit
import LuttyCore
import SwiftUI

enum TutorialMarker: Hashable {
    case target(TutorialTarget)
    case viewport(TutorialArea)
    /// A control the command palette can jump to (PaletteJump.swift). Never a tutorial step.
    case control(PaletteDestination)
}

struct TutorialTargetPreference: PreferenceKey {
    static let defaultValue: [TutorialMarker: Anchor<CGRect>] = [:]

    static func reduce(value: inout [TutorialMarker: Anchor<CGRect>], nextValue: () -> [TutorialMarker: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct GuidedTutorialsKey: EnvironmentKey {
    static let defaultValue: GuidedTutorials? = nil
}

extension EnvironmentValues {
    var guidedTutorials: GuidedTutorials? {
        get { self[GuidedTutorialsKey.self] }
        set { self[GuidedTutorialsKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder
    func tutorialTarget(_ target: TutorialTarget?, enabled: Bool = true) -> some View {
        if let target {
            id(target)
                .anchorPreference(key: TutorialTargetPreference.self, value: .bounds) {
                    enabled ? [.target(target): $0] : [:]
                }
        } else {
            self
        }
    }

    func tutorialViewport(_ area: TutorialArea) -> some View {
        transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            markers[.viewport(area)] = anchor
        }
    }
}

struct TutorialAutoScroll: ViewModifier {
    @ObservedObject var tutorials: GuidedTutorials
    let area: TutorialArea
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .onChange(of: tutorials.expected, initial: true) { _, target in
                if let target, target.area == area { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: tutorials.scrollRequest) { _, _ in
                if let target = tutorials.expected, target.area == area { proxy.scrollTo(target, anchor: .center) }
            }
    }
}

struct TutorialPanel: View {
    @ObservedObject private var tutorials: GuidedTutorials
    let paneWidth: CGFloat

    init(workspace: Workspace, paneWidth: CGFloat) {
        self.paneWidth = paneWidth
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .help) {
            LuttyWorkspacePage(title: "Guided Tutorials") {
                if let completion = tutorials.completion {
                    Label("Well done. You finished \(completion.guide.title).", systemImage: "checkmark.circle.fill")
                        .font(LuttyTheme.sectionFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityAddTraits(.isHeader)
                    Text(completion.guide.recap)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(completion.output.lastPathComponent)
                        .font(LuttyTheme.secondaryFont)
                        .textSelection(.enabled)
                        .foregroundStyle(LuttyTheme.secondary)
                    LuttyIconButton(title: "Show Export in Finder", systemImage: "folder", showsTitle: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([completion.output])
                    }
                } else {
                    Text("Choose a tutorial to practice with Lutty’s bundled media. The guide highlights one control at a time and advances when you use it.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("The final step renders a copy of your sample to the folder shown in Export.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
        } inspector: {
            Text("Choose a tutorial").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(TutorialGuide.allCases) { guide in
                    Button {
                        OptionTooltips.dismissAll()
                        tutorials.begin(guide)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: guide.symbol)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(LuttyTheme.accent)
                            LuttyOptionLabel(title: guide.title, subtitle: guide.subtitle)
                        }
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 94)
                        .background { LuttyTheme.optionSurface(selected: tutorials.run?.guide == guide) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(guide.title, detail: "\(guide.steps.count) steps · \(guide.subtitle)")
                    .accessibilityLabel(guide.title)
                    .accessibilityHint(guide.subtitle)
                }
            }
        }
    }
}

struct TutorialCoach: View {
    @ObservedObject private var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @AccessibilityFocusState private var calloutFocused: Bool
    let anchors: [TutorialMarker: Anchor<CGRect>]

    init(workspace: Workspace, anchors: [TutorialMarker: Anchor<CGRect>]) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        self.anchors = anchors
    }

    var body: some View {
        GeometryReader { geometry in
            if let run = tutorials.run {
                let target = targetFrame(for: run, in: geometry)
                if let target, run.pendingExport == nil {
                    TutorialSpotlight(target: target, blocksOtherControls: run.step.target != .split && run.step.target != .export)
                }
                TutorialCalloutLayout(target: target) {
                    callout(for: run, targetVisible: target != nil)
                        .accessibilityFocused($calloutFocused)
                }
            }
        }
        .onChange(of: tutorials.expected) { _, step in calloutFocused = step != nil }
        .onChange(of: pendingJob?.status, initial: true) { _, _ in
            if let pendingJob { tutorials.checkExport(pendingJob) }
        }
        .onChange(of: tutorials.completion?.id) { _, id in
            if id != nil { workspace.page = .help }
        }
    }

    private var pendingJob: AppExportJob? {
        guard let id = tutorials.run?.pendingExport else { return nil }
        return workspace.exportJobs.first { $0.id == id }
    }

    private func callout(for run: GuidedTutorials.Run, targetVisible: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                Text("Step \(run.index + 1) of \(run.steps.count)")
                    .font(LuttyTheme.secondaryFont.monospacedDigit().weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                Spacer(minLength: 6)
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 23, height: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel Tutorial")
                .help("Cancel Tutorial")
            }
            Text(run.pendingExport == nil ? run.step.title : "Rendering your sample")
                .font(LuttyTheme.sectionFont)
                .accessibilityAddTraits(.isHeader)
            if run.pendingExport != nil {
                ProgressView().controlSize(.small).accessibilityLabel("Rendering export")
            }
            Text(run.pendingExport == nil ? run.step.detail : "The tutorial will finish when your export is ready.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = run.exportError {
                Text(error)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }
            if !targetVisible && run.pendingExport == nil {
                LuttyIconButton(title: "Find Control", systemImage: "scope", showsTitle: true) {
                    if let page = run.step.page, workspace.page != page { workspace.page = page }
                    if let source = run.source, workspace.selection != source { workspace.openExample(source) }
                    if run.step.target == .applyCrop, !workspace.cropEditing { workspace.setCropPreset(.square) }
                    tutorials.focusTarget()
                }
            }
        }
        .padding(13)
        .background(LuttyTheme.raised, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LuttyTheme.accent.opacity(0.6)))
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }

    private func targetFrame(for run: GuidedTutorials.Run, in geometry: GeometryProxy) -> CGRect? {
        let step = run.step
        guard step.page == nil || step.page == workspace.page,
              run.source == nil || run.source == workspace.selection,
              let action = step.target, let anchor = anchors[.target(action)] else { return nil }
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let viewport = anchors[.viewport(action.area)].map { geometry[$0].intersection(bounds) } ?? bounds
        let target = geometry[anchor]
        let visible = target.intersection(viewport)
        guard visible.width > 0, visible.height >= target.height * 0.8 else { return nil }
        return visible
    }

    private func cancel() {
        tutorials.cancel()
        workspace.cancelCrop()
        workspace.page = .help
    }
}

private struct TutorialSpotlight: View {
    let target: CGRect
    let blocksOtherControls: Bool

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let hole = target.insetBy(dx: -4, dy: -4).intersection(bounds)
            Path { path in
                path.addRect(bounds)
                path.addRoundedRect(in: hole, cornerSize: CGSize(width: 7, height: 7))
            }
            .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            if blocksOtherControls {
                block(width: bounds.width, height: hole.minY, x: 0, y: 0)
                block(width: bounds.width, height: bounds.maxY - hole.maxY, x: 0, y: hole.maxY)
                block(width: hole.minX, height: hole.height, x: 0, y: hole.minY)
                block(width: bounds.maxX - hole.maxX, height: hole.height, x: hole.maxX, y: hole.minY)
            }
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                .frame(width: hole.width, height: hole.height)
                .position(x: hole.midX, y: hole.midY)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func block(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        if width > 0, height > 0 {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .onTapGesture {}
                .position(x: x + width / 2, y: y + height / 2)
        }
    }
}

private struct TutorialCalloutLayout: Layout {
    let target: CGRect?
    private let margin: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let callout = subviews.first else { return }
        let width = min(300, max(1, bounds.width - margin * 2))
        let cardProposal = ProposedViewSize(width: width, height: nil)
        let height = callout.sizeThatFits(cardProposal).height
        let safe = bounds.insetBy(dx: margin, dy: margin)
        let center = position(for: CGSize(width: width, height: height), in: safe)
        callout.place(at: center, anchor: .center, proposal: cardProposal)
    }

    private func position(for size: CGSize, in bounds: CGRect) -> CGPoint {
        guard let target else { return CGPoint(x: bounds.midX, y: bounds.minY + size.height / 2) }
        let halfWidth = size.width / 2
        let halfHeight = size.height / 2
        let x = min(bounds.maxX - halfWidth, max(bounds.minX + halfWidth, target.midX))
        let y = min(bounds.maxY - halfHeight, max(bounds.minY + halfHeight, target.midY))
        let gap: CGFloat = 14
        if target.minX - gap - size.width >= bounds.minX {
            return CGPoint(x: target.minX - gap - halfWidth, y: y)
        }
        if target.minY - gap - size.height >= bounds.minY {
            return CGPoint(x: x, y: target.minY - gap - halfHeight)
        }
        if target.maxX + gap + size.width <= bounds.maxX {
            return CGPoint(x: target.maxX + gap + halfWidth, y: y)
        }
        if target.maxY + gap + size.height <= bounds.maxY {
            return CGPoint(x: x, y: target.maxY + gap + halfHeight)
        }
        return CGPoint(x: x, y: target.midY > bounds.midY ? bounds.minY + halfHeight : bounds.maxY - halfHeight)
    }
}
