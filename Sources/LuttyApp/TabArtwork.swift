import AppKit
import ImageIO
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

/// The inspector's top header: the tab's title / sub-tab switcher aligned right at the very top of the pane and,
/// when Tab Artwork is on, subtle tab art on the trailing side. Every tab uses this same compact single-row height
/// so the title never moves when switching tabs and the pane's content always starts at the same place. A grouped
/// page's title is the group itself ("Media  Cull"), whose words open its pages. The Lutty wordmark sits separately
/// as an interactive watermark in the bottom-left of every tab (`LuttyWatermarkWordmark`).
struct LuttyPaneMasthead: View {
    /// Single-row masthead height aligned to the top of the inspector (`verticalPadding + height == PreviewTopStripMetrics.height`).
    static let height: CGFloat = 30
    /// Compact top inset so tab titles sit flush at the top edge while preserving hover-pill clearance.
    static let verticalPadding: CGFloat = 4
    private static let titleHeight: CGFloat = 28
    private static let artWidth: CGFloat = 72

    let title: String
    let page: Page
    var inspectorWidth: CGFloat = LuttyTheme.inspectorMinWidth
    @EnvironmentObject private var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            mastheadTitle
                .frame(height: Self.titleHeight, alignment: .leading)
                .layoutPriority(1)
            if settings.showArt {
                TabArtwork(page: page)
                    .frame(minWidth: 0, maxWidth: Self.artWidth)
                    .frame(height: Self.height)
                    .opacity(0.28)
                    .mask(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.85), .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: Self.height, alignment: .top)
    }

    private var mastheadMetrics: LuttyMastheadMetrics {
        LuttyTheme.mastheadMetrics(forInspectorWidth: inspectorWidth)
    }

    private var mastheadFit: LuttyWordFit {
        LuttyWordFit(metrics: mastheadMetrics)
    }

    private var tabAccent: Color {
        LuttyTheme.railAccent(for: page)
    }

    private enum MediaMastheadSection: Hashable { case media, cull }
    private enum RecordMastheadSection: Hashable { case capture, stream }

    private static func mastheadIcon(for page: Page) -> String {
        switch page {
        case .video: "scissors"
        case .updates: "arrow.down.circle"
        default: page.icon
        }
    }

    @ViewBuilder
    private var mastheadTitle: some View {
        let policy = workspace.activeTabPolicy
        switch page {
        case .media:
            mediaMastheadTitle(policy: policy)
        case .generation:
            cloudAIMastheadTitle
        case .looks, .touchUp, .picture:
            stylesMastheadTitle(policy: policy)
        case .video, .videoEffects, .audio:
            videoMastheadTitle(policy: policy)
        case .unify:
            composeMastheadTitle(policy: policy)
        case .record:
            recordMastheadTitle(policy: policy)
        case .export:
            exportMastheadTitle
        default:
            let sections = page.sectionPages.filter { sectionPage in
                switch sectionPage {
                case .batch: policy.isVisible(.batch)
                case .automation: policy.isVisible(.workflows)
                case .help: policy.isVisible(.help)
                case .updates: policy.isVisible(.updates)
                default: true
                }
            }
            if sections.count <= 1 {
                let targetPage = sections.first ?? page
                let resolvedTitle = sections.first?.sectionTitle ?? title
                let resolvedAX = sections.first?.accessibilityTitle ?? title
                let resolvedID = sections.first.map { "lutty.section." + $0.automationName }
                singleMastheadTitle(
                    resolvedTitle,
                    accessibilityTitle: resolvedAX,
                    identifier: resolvedID,
                    systemImage: Self.mastheadIcon(for: targetPage)
                )
            } else {
                sectionTitle(sections)
            }
        }
    }

    private func singleMastheadTitle(
        _ text: String,
        accessibilityTitle: String? = nil,
        identifier: String? = nil,
        hasLiveDot: Bool = false,
        systemImage: String? = nil,
        symbolTint: Color? = nil
    ) -> some View {
        let metrics = mastheadMetrics
        return HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(LuttyTheme.mastheadIconFont(for: metrics))
                    .foregroundStyle(symbolTint ?? tabAccent)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(LuttyTheme.mastheadFont(for: metrics))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if hasLiveDot {
                Circle()
                    .fill(LuttyTheme.live)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityTitle ?? text)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(identifier ?? "lutty.masthead.title")
    }

    private var cloudAIMastheadTitle: some View {
        CloudAIMastheadSwitcher(
            generation: workspace.generation,
            fit: mastheadFit,
            accent: LuttyTheme.railAccent(for: .generation)
        )
    }

    @ViewBuilder
    private func mediaMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let current: MediaMastheadSection = workspace.cull.isCullMode ? .cull : .media
        let allWords: [(tab: ProjectTab, word: LuttyWord<MediaMastheadSection>)] = [
            (.media, LuttyWord(.media, title: "Media", accessibilityTitle: Page.media.accessibilityTitle,
                               detail: "Browse and filter photos and videos in the current folder.",
                               systemImage: "photo.on.rectangle.angled",
                               shortcut: .mediaTab, identifier: "lutty.section.media")),
            (.cull, LuttyWord(.cull, title: "Cull", accessibilityTitle: "Cull, review bursts and pick keepers",
                              detail: "Review bursts, pick keepers (P), and reject weak shots (X).",
                              systemImage: "checkmark.circle",
                              shortcut: .toggleCullMode, identifier: "lutty.section.cull")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        if words.count <= 1 {
            let only = words.first
            singleMastheadTitle(
                only?.title ?? "Media",
                accessibilityTitle: only?.accessibilityTitle ?? Page.media.accessibilityTitle,
                identifier: only?.identifier ?? "lutty.section.media",
                systemImage: only?.systemImage ?? "photo.on.rectangle.angled"
            )
        } else {
            LuttyWordSwitcher(words: words, current: current, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current page") { chosen in
                switch chosen {
                case .media:
                    workspace.setCullMode(false)
                    if workspace.page != .media { workspace.page = .media }
                    workspace.tutorials.perform(.tab(.media))
                case .cull:
                    if workspace.page != .media { workspace.page = .media }
                    workspace.setCullMode(true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Media sections")
            .accessibilityIdentifier("lutty.sections.media")
        }
    }

    @ViewBuilder
    private func stylesMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let allWords: [(tab: ProjectTab, word: LuttyWord<Page>)] = [
            (.styles, LuttyWord(.looks, title: "Look", accessibilityTitle: Page.looks.accessibilityTitle,
                                detail: Page.looks.detail, systemImage: "camera.filters",
                                shortcut: .stylesTab, identifier: "lutty.section.looks")),
            (.picture, LuttyWord(.touchUp, title: "TouchUp", accessibilityTitle: Page.touchUp.accessibilityTitle,
                                 detail: Page.touchUp.detail, systemImage: "bandage",
                                 shortcut: nil, identifier: "lutty.section.touchup")),
            (.picture, LuttyWord(.picture, title: "Frame", accessibilityTitle: Page.picture.accessibilityTitle,
                                 detail: Page.picture.detail, systemImage: "crop",
                                 shortcut: .pictureTab, identifier: "lutty.section.picture")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        let subtabTutorialTarget: TutorialTarget = workspace.tutorials.expected == .tab(.touchUp)
            ? .tab(.touchUp)
            : .tab(.picture)
        if words.count <= 1 {
            let only = words.first
            singleMastheadTitle(
                only?.title ?? "Look",
                accessibilityTitle: only?.accessibilityTitle ?? Page.looks.accessibilityTitle,
                identifier: only?.identifier ?? "lutty.section.looks",
                systemImage: only?.systemImage ?? "camera.filters"
            )
            .tutorialTarget(subtabTutorialTarget)
        } else {
            LuttyWordSwitcher(words: words, current: page, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current page") { chosen in
                guard workspace.page != chosen else { return }
                workspace.page = chosen
                workspace.tutorials.perform(.tab(chosen))
            }
            .tutorialTarget(subtabTutorialTarget)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Styles sections")
            .accessibilityIdentifier("lutty.sections.looks")
        }
    }

    @ViewBuilder
    private func videoMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let allWords: [(tab: ProjectTab, word: LuttyWord<Page>)] = [
            (.video, LuttyWord(.video, title: "Edit", accessibilityTitle: Page.video.accessibilityTitle,
                               detail: Page.video.detail, systemImage: "scissors",
                               shortcut: Page.video.shortcut, identifier: "lutty.section.video")),
            (.videoEffects, LuttyWord(.videoEffects, title: "Effects", accessibilityTitle: Page.videoEffects.accessibilityTitle,
                                      detail: Page.videoEffects.detail, systemImage: "wand.and.stars",
                                      shortcut: Page.videoEffects.shortcut, identifier: "lutty.section.videoEffects")),
            (.audio, LuttyWord(.audio, title: "Audio", accessibilityTitle: Page.audio.accessibilityTitle,
                               detail: Page.audio.detail, systemImage: "waveform",
                               shortcut: .audioTab, identifier: "lutty.section.audio")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        let subtabTutorialTarget: TutorialTarget = workspace.tutorials.expected == .tab(.videoEffects)
            ? .tab(.videoEffects)
            : .tab(.audio)
        if words.count <= 1 {
            let only = words.first
            singleMastheadTitle(
                only?.title ?? "Edit",
                accessibilityTitle: only?.accessibilityTitle ?? Page.video.accessibilityTitle,
                identifier: only?.identifier ?? "lutty.section.video",
                systemImage: only?.systemImage ?? "scissors"
            )
            .tutorialTarget(subtabTutorialTarget)
        } else {
            LuttyWordSwitcher(words: words, current: page, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current page") { chosen in
                guard workspace.page != chosen else { return }
                workspace.page = chosen
                workspace.tutorials.perform(.tab(chosen))
            }
            .tutorialTarget(subtabTutorialTarget)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Video sections")
            .accessibilityIdentifier("lutty.sections.video")
        }
    }

    @ViewBuilder
    private func composeMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let allWords: [(tab: ProjectTab, word: LuttyWord<ComposeSection>)] = [
            (.unify, LuttyWord(.unify, title: "Unify", accessibilityTitle: "Unify, build a storyboard reel",
                               detail: "Combine selected photos and videos into one finished reel with a shared style.",
                               systemImage: "film.stack",
                               shortcut: .unifyTab, identifier: "lutty.section.unify")),
            (.composite, LuttyWord(.composite, title: "Composite", accessibilityTitle: "Composite, arrange multi-source scenes",
                                   detail: "Arrange camera, screen, and media sources into multi-scene compositions.",
                                   systemImage: "rectangle.split.2x1",
                                   shortcut: .recordCompositeTab, identifier: "lutty.section.composite")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        if words.count == 1, let only = words.first {
            switch only.id {
            case .unify:
                singleMastheadTitle(
                    "Reel",
                    accessibilityTitle: "Reel, build a storyboard reel",
                    identifier: "lutty.section.unify",
                    systemImage: "film.stack"
                )
            case .composite:
                singleMastheadTitle(
                    "Composite",
                    accessibilityTitle: "Composite, arrange multi-source scenes",
                    identifier: "lutty.section.composite",
                    systemImage: "rectangle.split.2x1"
                )
            }
        } else if words.isEmpty {
            singleMastheadTitle(
                policy.composeRailLabel,
                identifier: "lutty.section.unify",
                systemImage: Page.unify.railIcon(for: policy)
            )
        } else {
            LuttyWordSwitcher(words: words, current: workspace.composeSection, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current section") { chosen in
                switch chosen {
                case .unify:
                    workspace.composeSection = .unify
                case .composite:
                    workspace.openCompositeTab()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Compose sections")
            .accessibilityIdentifier("lutty.sections.unify")
        }
    }

    @ViewBuilder
    private func recordMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let current: RecordMastheadSection = (workspace.loadedRecord?.section == .stream) ? .stream : .capture
        let captureLive = workspace.loadedRecord?.isRecording == true
        let streamLive = workspace.loadedRecord?.stream.isOnAir == true
        let allWords: [(tab: ProjectTab, word: LuttyWord<RecordMastheadSection>)] = [
            (.recordCapture, LuttyWord(.capture, title: "Capture",
                                       accessibilityTitle: captureLive ? "Capture, recording" : "Capture",
                                       detail: RecordSection.capture.detail,
                                       systemImage: "record.circle",
                                       shortcut: .recordCaptureTab,
                                       identifier: "lutty.section.capture",
                                       hasLiveDot: captureLive)),
            (.recordStream, LuttyWord(.stream, title: "Stream",
                                      accessibilityTitle: streamLive ? "Stream, on air" : "Stream",
                                      detail: RecordSection.stream.detail,
                                      systemImage: "antenna.radiowaves.left.and.right",
                                      shortcut: .recordStreamTab,
                                      identifier: "lutty.section.stream",
                                      hasLiveDot: streamLive)),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        if words.count == 1, let only = words.first {
            singleMastheadTitle(
                only.title,
                accessibilityTitle: only.accessibilityTitle,
                identifier: only.identifier,
                hasLiveDot: only.hasLiveDot,
                systemImage: only.systemImage
            )
        } else if words.isEmpty {
            singleMastheadTitle("Record", identifier: "lutty.section.record", systemImage: "record.circle")
        } else {
            LuttyWordSwitcher(words: words, current: current, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current section") { chosen in
                switch chosen {
                case .capture:
                    workspace.record.section = .capture
                case .stream:
                    workspace.record.section = .stream
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Record sections")
            .accessibilityIdentifier("lutty.sections.record")
        }
    }

    @ViewBuilder
    private var exportMastheadTitle: some View {
        if workspace.activeProject?.kind == .reel {
            singleMastheadTitle(
                "Export Reel",
                accessibilityTitle: "Export Reel",
                identifier: "lutty.section.export",
                systemImage: "film.stack"
            )
        } else if workspace.activeProject?.kind == .composite {
            singleMastheadTitle(
                "Export Composite",
                accessibilityTitle: "Export Composite",
                identifier: "lutty.section.export",
                systemImage: "rectangle.split.2x1"
            )
        } else {
            let mode = workspace.batchExportMode
            let words: [LuttyWord<BatchExportMode>] = [
                LuttyWord(.files, title: "Files", accessibilityTitle: "Files export",
                          detail: "Export each file using its Photo or Video preset.",
                          systemImage: "doc.on.doc",
                          identifier: "lutty.section.export.files"),
                LuttyWord(.carousel, title: "Carousel", accessibilityTitle: "Carousel export",
                          detail: "Split a wide photo into seamless slides or export an ordered multi-slide carousel.",
                          systemImage: "rectangle.split.3x1",
                          identifier: "lutty.section.export.carousel"),
                LuttyWord(.exportSet, title: "Sets", accessibilityTitle: "Export Sets",
                          detail: "Export every compatible preset in a named Export Set.",
                          systemImage: "square.stack.3d.up",
                          identifier: "lutty.section.export.sets"),
            ]
            LuttyWordSwitcher(words: words, current: mode, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current deliverable") { chosen in
                if chosen == .exportSet { workspace.tutorials.perform(.exportSets) }
                guard workspace.batchExportMode != chosen else { return }
                workspace.batchExportMode = chosen
                if chosen == .carousel && workspace.effectiveCarouselDeliveryMode == .splitPanorama {
                    workspace.ensureValidCarouselSplitSlideCount()
                }
                workspace.persistExportConfigurationChange()
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Export deliverable")
            .accessibilityValue(mode.mastheadTitle)
            .accessibilityIdentifier("lutty.export.deliveryMode")
            .tutorialTarget(.exportSets)
        }
    }

    private func sectionTitle(_ sections: [Page]) -> some View {
        LuttyWordSwitcher(words: sections.map { section in
            LuttyWord(section, title: section.sectionTitle, accessibilityTitle: section.accessibilityTitle,
                      detail: section.detail, systemImage: Self.mastheadIcon(for: section),
                      shortcut: section.shortcut,
                      identifier: "lutty.section." + section.automationName)
        }, current: page, fit: mastheadFit, accent: tabAccent, currentValue: "Current page") { section in
            guard workspace.page != section else { return }
            workspace.page = section
            workspace.tutorials.perform(.tab(section))
        }
        // A section without its own rail icon, such as Workflows, is a tutorial step's target: the title that holds
        // it is highlighted.
        .tutorialTarget(sections.first { $0.railPage != $0 }.map(TutorialTarget.tab))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(page.railPage.rawValue + " sections")
        .accessibilityIdentifier("lutty.sections." + page.railPage.automationName)
    }
}

/// Observes `GenerationWorkspace.section` directly so switching between Cloud AI's `Generate` and `Edit` sub-tabs
/// (from the masthead or from TouchUp › Use AI) updates the active underline without forcing `Workspace` to forward
/// every generation property change.
private struct CloudAIMastheadSwitcher: View {
    @ObservedObject var generation: GenerationWorkspace
    let fit: LuttyWordFit
    let accent: Color

    var body: some View {
        let words: [LuttyWord<CloudAISection>] = [
            LuttyWord(.generate, title: "Generate",
                      accessibilityTitle: "Generate, create images or videos with Cloud AI",
                      detail: "Generate images or videos with optional paid OpenRouter models after upfront cost approval.",
                      systemImage: "sparkles",
                      identifier: "lutty.section.generation.generate"),
            LuttyWord(.edit, title: "Edit",
                      accessibilityTitle: "Edit, Cloud Edit an existing photo, video frame, or clip",
                      detail: "Send the selected photo, video frame, or short clip to Cloud Edit with upfront cost approval.",
                      systemImage: "wand.and.stars",
                      identifier: "lutty.section.generation.edit"),
        ]
        LuttyWordSwitcher(words: words, current: generation.section, fit: fit, accent: accent,
                          currentValue: "Current section") { chosen in
            generation.selectSection(chosen)
        }
        .tutorialTarget(TutorialTarget.tab(.generation))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cloud AI sections")
        .accessibilityIdentifier("lutty.sections.generation")
    }
}

/// Shared 4-pointed concave diamond star geometry and hover-sparkle specification used by both
/// `LuttyWatermarkWordmark` (LHS) and `TabWatermarkBadge` (RHS).
private enum WatermarkSparkle {
    struct Spec {
        let nx: CGFloat
        let ny: CGFloat
        let maxRadius: CGFloat
        let speed: Double
        let phase: Double
        let usesTabAccent: Bool
    }

    static func starPath(center: CGPoint, radius: CGFloat, rotation: CGFloat) -> Path {
        let inner = radius * 0.22
        let points: [CGPoint] = (0..<8).map { index in
            let r = index.isMultiple(of: 2) ? radius : inner
            let theta = rotation + CGFloat(index) * (.pi / 4)
            return CGPoint(x: center.x + cos(theta) * r, y: center.y + sin(theta) * r)
        }
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }
}

/// Watermarked Lutty wordmark placed in the bottom-left of every tab at ~1.5x the former masthead size.
/// Stays quiet and low-contrast at rest with zero idle animation; on mouse-over it illuminates with a luminous
/// halo, a masked specular sheen across the calligraphy, and twinkling 4-pointed sparkles around the strokes.
struct LuttyWatermarkWordmark: View {
    /// ~1.5x the previous 68x20 masthead box, matching `LuttyWordmark.svg`'s exact 3:1 aspect ratio (`138x46`).
    static let size = CGSize(width: 102, height: 34)

    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = HoverState()

    private static let wordmark = Bundle.main.url(forResource: "LuttyWordmark", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
        var hoverStartedAt = Date.now
    }

    /// Curated sparkle anchors aligned with `LuttyWordmark.svg`'s twin stars and sweeping calligraphic loops.
    private static let sparkles: [WatermarkSparkle.Spec] = [
        WatermarkSparkle.Spec(nx: 0.87, ny: 0.27, maxRadius: 6.4, speed: 3.2, phase: 0.2, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.94, ny: 0.22, maxRadius: 4.5, speed: 3.9, phase: 1.5, usesTabAccent: true),
        WatermarkSparkle.Spec(nx: 0.19, ny: 0.17, maxRadius: 4.8, speed: 2.7, phase: 2.4, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.08, ny: 0.62, maxRadius: 3.6, speed: 3.5, phase: 3.8, usesTabAccent: true),
        WatermarkSparkle.Spec(nx: 0.55, ny: 0.23, maxRadius: 4.4, speed: 2.9, phase: 0.9, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.39, ny: 0.75, maxRadius: 3.8, speed: 3.6, phase: 4.7, usesTabAccent: true),
        WatermarkSparkle.Spec(nx: 0.68, ny: 0.72, maxRadius: 4.0, speed: 2.5, phase: 5.4, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.79, ny: 0.84, maxRadius: 4.6, speed: 3.3, phase: 2.9, usesTabAccent: true),
    ]

    var body: some View {
        let hovered = hoverState.isHovered
        ZStack(alignment: .leading) {
            // Soft radial illumination halo behind the calligraphy on hover.
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            LuttyTheme.accent.opacity(0.32),
                            accent.opacity(0.18),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 64
                    )
                )
                .frame(width: Self.size.width + 26, height: Self.size.height + 16)
                .offset(x: -10, y: 0)
                .blur(radius: 9)
                .scaleEffect(hovered ? 1.04 : 0.76)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(false)

            // Base wordmark: understated watermark at rest, full luminous silver on hover.
            wordmarkBase
                .opacity(hovered ? 1.0 : 0.18)
                .saturation(hovered ? 1.0 : 0.15)
                .brightness(hovered ? 0.12 : 0)
                .shadow(color: LuttyTheme.accent.opacity(hovered ? 0.68 : 0), radius: hovered ? 9 : 0, x: 0, y: 0)
                .shadow(color: Color.white.opacity(hovered ? 0.40 : 0), radius: hovered ? 3 : 0, x: 0, y: 0)
                .overlay {
                    if hovered && !reduceMotion {
                        animatedSheenAndSparkles
                            .allowsHitTesting(false)
                    } else if hovered && reduceMotion {
                        staticReducedMotionSparkles
                            .allowsHitTesting(false)
                    }
                }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: hovered)
        .onHover { inside in
            if inside && !hoverState.isHovered {
                hoverState.hoverStartedAt = .now
            }
            hoverState.isHovered = inside
        }
        .accessibilityHidden(true)
    }

    private var wordmarkBase: some View {
        Group {
            if let wordmark = Self.wordmark {
                Image(nsImage: wordmark)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("Lutty")
                    .font(.custom("SnellRoundhand", size: 33))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
    }

    /// Mounted strictly while hovered (with Reduce Motion off) so idle tabs run zero animation frames.
    private var animatedSheenAndSparkles: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(hoverState.hoverStartedAt))
            let entry = min(1.0, elapsed / 0.22)
            let sweepCycle = elapsed.truncatingRemainder(dividingBy: 2.6) / 2.6
            let sweepOffset = CGFloat(-0.65 + sweepCycle * 2.3) * Self.size.width

            ZStack {
                // Travelling specular sheen masked strictly to the wordmark calligraphy.
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(0.45 * entry),
                        LuttyTheme.accent.opacity(0.32 * entry),
                        .clear,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: 40, height: Self.size.height + 16)
                .rotationEffect(.degrees(18))
                .offset(x: sweepOffset)
                .frame(width: Self.size.width, height: Self.size.height)
                .mask { wordmarkBase }
                .blendMode(.plusLighter)

                // Twinkling 4-pointed concave star sparkles around the strokes and signature stars.
                Canvas { graphics, canvasSize in
                    for spec in Self.sparkles {
                        let wave = 0.5 + 0.5 * sin(elapsed * spec.speed + spec.phase)
                        let twinkle = pow(wave, 2.4)
                        let intensity = twinkle * entry
                        guard intensity > 0.04 else { continue }

                        let driftY = CGFloat(-1.8 * sin(elapsed * spec.speed * 0.5 + spec.phase))
                        let center = CGPoint(
                            x: spec.nx * canvasSize.width,
                            y: spec.ny * canvasSize.height + driftY
                        )
                        let radius = spec.maxRadius * CGFloat(0.38 + 0.78 * twinkle)
                        let angle = CGFloat(0.28 * sin(elapsed * spec.speed * 0.6 + spec.phase))
                        let coreColor: Color = spec.usesTabAccent ? accent : .white
                        let haloColor: Color = spec.usesTabAccent ? accent : LuttyTheme.accent

                        let haloRadius = radius * 1.05
                        let haloRect = CGRect(
                            x: center.x - haloRadius,
                            y: center.y - haloRadius,
                            width: haloRadius * 2,
                            height: haloRadius * 2
                        )
                        graphics.fill(
                            Path(ellipseIn: haloRect),
                            with: .color(haloColor.opacity(intensity * 0.36))
                        )

                        let star = WatermarkSparkle.starPath(center: center, radius: radius, rotation: angle)
                        graphics.fill(star, with: .color(coreColor.opacity(0.20 + 0.80 * intensity)))
                    }
                }
                .frame(width: Self.size.width + 16, height: Self.size.height + 14)
                .offset(x: 2, y: 0)
            }
        }
    }

    private var staticReducedMotionSparkles: some View {
        Canvas { graphics, canvasSize in
            for spec in Self.sparkles.prefix(2) {
                let center = CGPoint(x: spec.nx * canvasSize.width, y: spec.ny * canvasSize.height)
                let star = WatermarkSparkle.starPath(center: center, radius: spec.maxRadius * 0.85, rotation: 0)
                let color: Color = spec.usesTabAccent ? accent : .white
                graphics.fill(star, with: .color(color.opacity(0.9)))
            }
        }
        .frame(width: Self.size.width + 16, height: Self.size.height + 14)
        .offset(x: 2, y: 0)
    }
}

/// Watermarked rail tab icon and title placed in the bottom-right of every inspector pane, directly opposite
/// `LuttyWatermarkWordmark` (`Plan 131`). Quiet at rest with zero idle animation; on mouse-over it illuminates with
/// a tab-accent radial glow, a masked specular sheen across the icon and title, and twinkling 4-pointed sparkles.
struct TabWatermarkBadge: View {
    static let height: CGFloat = LuttyWatermarkWordmark.size.height

    let page: Page
    var projectKind: ProjectKind? = nil
    var policy: ProjectTabPolicy? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
        var hoverStartedAt = Date.now
    }

    private static let sparkles: [WatermarkSparkle.Spec] = [
        WatermarkSparkle.Spec(nx: 0.14, ny: 0.24, maxRadius: 5.6, speed: 3.3, phase: 0.4, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.88, ny: 0.22, maxRadius: 5.0, speed: 3.7, phase: 1.7, usesTabAccent: true),
        WatermarkSparkle.Spec(nx: 0.48, ny: 0.18, maxRadius: 4.2, speed: 2.8, phase: 2.9, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.26, ny: 0.78, maxRadius: 3.8, speed: 3.5, phase: 4.1, usesTabAccent: true),
        WatermarkSparkle.Spec(nx: 0.72, ny: 0.76, maxRadius: 4.4, speed: 2.6, phase: 5.2, usesTabAccent: false),
        WatermarkSparkle.Spec(nx: 0.95, ny: 0.62, maxRadius: 3.9, speed: 3.1, phase: 1.1, usesTabAccent: true),
    ]

    private var rootPage: Page {
        page.railPage
    }

    private var resolvedPolicy: ProjectTabPolicy? {
        policy ?? projectKind.map { ProjectTabPolicy(kind: $0) }
    }

    private var title: String {
        if let resolvedPolicy {
            return rootPage.railLabel(for: resolvedPolicy)
        }
        return rootPage.railLabel
    }

    private var symbol: String {
        if let resolvedPolicy {
            return rootPage.railIcon(for: resolvedPolicy)
        }
        return rootPage.icon
    }

    private var accent: Color {
        LuttyTheme.railAccent(for: rootPage)
    }

    var body: some View {
        let hovered = hoverState.isHovered
        badgeBase
            .opacity(hovered ? 1.0 : 0.20)
            .saturation(hovered ? 1.0 : 0.45)
            .brightness(hovered ? 0.10 : 0)
            .shadow(color: accent.opacity(hovered ? 0.68 : 0), radius: hovered ? 9 : 0, x: 0, y: 0)
            .shadow(color: Color.white.opacity(hovered ? 0.36 : 0), radius: hovered ? 3 : 0, x: 0, y: 0)
            .background {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [
                                accent.opacity(0.36),
                                accent.opacity(0.16),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: 68
                        )
                    )
                    .padding(.horizontal, -14)
                    .padding(.vertical, -8)
                    .blur(radius: 9)
                    .scaleEffect(hovered ? 1.04 : 0.76)
                    .opacity(hovered ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay {
                if hovered && !reduceMotion {
                    animatedSheenAndSparkles
                        .allowsHitTesting(false)
                } else if hovered && reduceMotion {
                    staticReducedMotionSparkles
                        .allowsHitTesting(false)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: hovered)
            .onHover { inside in
                if inside && !hoverState.isHovered {
                    hoverState.hoverStartedAt = .now
                }
                hoverState.isHovered = inside
            }
            .accessibilityHidden(true)
    }

    private var badgeBase: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(LuttyTheme.watermarkIconFont)
                .fixedSize()
            Text(title)
                .font(LuttyTheme.watermarkTitleFont)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(accent)
        .frame(height: Self.height, alignment: .trailing)
    }

    /// Mounted strictly while hovered (with Reduce Motion off) so idle tabs run zero animation frames.
    private var animatedSheenAndSparkles: some View {
        GeometryReader { proxy in
            let size = proxy.size
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(hoverState.hoverStartedAt))
                let entry = min(1.0, elapsed / 0.22)
                let sweepCycle = elapsed.truncatingRemainder(dividingBy: 2.6) / 2.6
                let sweepOffset = CGFloat(-0.65 + sweepCycle * 2.3) * max(size.width, 64)

                ZStack {
                    LinearGradient(
                        colors: [
                            .clear,
                            Color.white.opacity(0.45 * entry),
                            accent.opacity(0.32 * entry),
                            .clear,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: 40, height: Self.height + 16)
                    .rotationEffect(.degrees(18))
                    .offset(x: sweepOffset)
                    .frame(width: size.width, height: size.height)
                    .mask { badgeBase }
                    .blendMode(.plusLighter)

                    Canvas { graphics, canvasSize in
                        for spec in Self.sparkles {
                            let wave = 0.5 + 0.5 * sin(elapsed * spec.speed + spec.phase)
                            let twinkle = pow(wave, 2.4)
                            let intensity = twinkle * entry
                            guard intensity > 0.04 else { continue }

                            let driftY = CGFloat(-1.8 * sin(elapsed * spec.speed * 0.5 + spec.phase))
                            let center = CGPoint(
                                x: spec.nx * canvasSize.width,
                                y: spec.ny * canvasSize.height + driftY
                            )
                            let radius = spec.maxRadius * CGFloat(0.38 + 0.78 * twinkle)
                            let angle = CGFloat(0.28 * sin(elapsed * spec.speed * 0.6 + spec.phase))
                            let coreColor: Color = spec.usesTabAccent ? accent : .white
                            let haloColor: Color = accent

                            let haloRadius = radius * 1.05
                            let haloRect = CGRect(
                                x: center.x - haloRadius,
                                y: center.y - haloRadius,
                                width: haloRadius * 2,
                                height: haloRadius * 2
                            )
                            graphics.fill(
                                Path(ellipseIn: haloRect),
                                with: .color(haloColor.opacity(intensity * 0.36))
                            )

                            let star = WatermarkSparkle.starPath(center: center, radius: radius, rotation: angle)
                            graphics.fill(star, with: .color(coreColor.opacity(0.20 + 0.80 * intensity)))
                        }
                    }
                    .frame(width: size.width + 14, height: size.height + 14)
                }
                .frame(width: size.width, height: size.height)
            }
        }
    }

    private var staticReducedMotionSparkles: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { graphics, canvasSize in
                for spec in Self.sparkles.prefix(2) {
                    let center = CGPoint(x: spec.nx * canvasSize.width, y: spec.ny * canvasSize.height)
                    let star = WatermarkSparkle.starPath(center: center, radius: spec.maxRadius * 0.85, rotation: 0)
                    let color: Color = spec.usesTabAccent ? accent : .white
                    graphics.fill(star, with: .color(color.opacity(0.9)))
                }
            }
            .frame(width: size.width + 14, height: size.height + 14)
            .frame(width: size.width, height: size.height)
        }
    }
}

/// Plan 57 / `UX-022`: the labelled Collapse All / Expand All button at the trailing end of the rule under the
/// masthead. It collapses every section of the current tab (or of the active Settings subsection) while any is open
/// by choice, and expands them all otherwise. Sections that are not mounted, such as a conditional one, follow too,
/// through `Workspace.setAllSections`.
struct LuttySectionsChevron: View {
    @ObservedObject var tracker: LuttySectionTracker
    let page: Page
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let scope = tracker.scope(
            for: page,
            isComposite: workspace.isCompositeActive,
            isRecordStream: page == .record && workspace.loadedRecord?.section == .stream,
            projectKind: workspace.activeProject?.kind
        )
        let action = tracker.action(in: scope)
        let label = action.expands ? "Expand All" : "Collapse All"
        let detail = action.expands
            ? "Open every section on this tab."
            : "Close every section on this tab. Reset UI reopens the starting section."
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                workspace.setAllSections(action.expands, in: scope)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: action.expands ? "chevron.up.chevron.down" : "chevron.down.chevron.up")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .accessibilityHidden(true)
                Text(label)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.muted)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                if hover.isHovered {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .onHover { hover.isHovered = $0 }
        .optionTooltip(action.title, detail: detail)
        .accessibilityLabel(action.title)
        .accessibilityHint(detail)
        .accessibilityIdentifier("lutty.inspector.allSections")
    }
}

/// One word of a `LuttyWordSwitcher`: what it shows, reads aloud and opens.
struct LuttyWord<Value: Hashable>: Identifiable {
    let id: Value
    let title: String
    let accessibilityTitle: String
    let detail: String
    var systemImage: String? = nil
    var shortcut: ShortcutAction?
    let identifier: String
    var hasLiveDot: Bool = false

    init(_ id: Value, title: String, accessibilityTitle: String? = nil, detail: String,
         systemImage: String? = nil, shortcut: ShortcutAction? = nil, identifier: String,
         hasLiveDot: Bool = false) {
        self.id = id
        self.title = title
        self.accessibilityTitle = accessibilityTitle ?? title
        self.detail = detail
        self.systemImage = systemImage
        self.shortcut = shortcut
        self.identifier = identifier
        self.hasLiveDot = hasLiveDot
    }
}

/// Type size, icon size, width and inter-word gap for a `LuttyWordSwitcher`.
struct LuttyWordFit: Hashable {
    let size: CGFloat
    let iconSize: CGFloat
    let width: Font.Width
    let gap: CGFloat

    init(size: CGFloat, iconSize: CGFloat? = nil, width: Font.Width, gap: CGFloat) {
        self.size = size
        self.iconSize = iconSize ?? max(10, (size * 0.7).rounded())
        self.width = width
        self.gap = gap
    }

    init(metrics: LuttyMastheadMetrics) {
        self.size = metrics.fontSize
        self.iconSize = metrics.iconSize
        self.width = metrics.wordWidth
        self.gap = metrics.gap
    }

    /// A grouped page title, sized for the default inspector width.
    static let title = LuttyWordFit(metrics: LuttyTheme.mastheadMetrics(forInspectorWidth: LuttyTheme.inspectorMinWidth))
    /// A switcher inside a pane, sized to sit cleanly on one row with generous breathing room.
    static let pane = LuttyWordFit(size: 15, iconSize: 11, width: .standard, gap: 8)
}

/// Choices written as words with leading icons and subtle hover pills (`UX-018`, `Plan 131`). Every word keeps the
/// same weight so rows never shift as the choice changes. The active word shows a persistent underline tinted in the
/// tab's icon colour; inactive words show an option-surface pill on hover, press or keyboard focus.
struct LuttyWordSwitcher<Value: Hashable>: View {
    let words: [LuttyWord<Value>]
    let current: Value
    var fit = LuttyWordFit.title
    var accent: Color = LuttyTheme.accent
    /// When true, wraps cleanly across multiple rows without orphan separators at line breaks.
    var wraps = false
    /// What VoiceOver reads as the current word's value.
    var currentValue = "Current"
    let select: (Value) -> Void

    private var pillHorizontalPadding: CGFloat {
        max(3, fit.gap / 2)
    }

    var body: some View {
        Group {
            if wraps {
                WordSwitcherFlowLayout(rowSpacing: 2) {
                    ForEach(words) { word in
                        if word.id != words.first?.id {
                            flowSeparator
                        }
                        LuttySwitcherWord(word: word, current: word.id == current, fit: fit,
                                          accent: accent, pillPadding: pillHorizontalPadding,
                                          minHitWidth: words.count == 2 ? 52 : nil,
                                          currentValue: currentValue) {
                            select(word.id)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 0) {
                    ForEach(words) { word in
                        LuttySwitcherWord(word: word, current: word.id == current, fit: fit,
                                          accent: accent, pillPadding: pillHorizontalPadding,
                                          minHitWidth: words.count == 2 ? 52 : nil,
                                          currentValue: currentValue) {
                            select(word.id)
                        }
                    }
                }
            }
        }
        // Each word's click area reaches halfway into the inter-word gap and 5pt above/below the text. Taking back
        // the outer horizontal padding here keeps the first word flush with `LuttyTheme.paneInset`.
        .padding(.horizontal, -pillHorizontalPadding)
        .padding(.vertical, -LuttySwitcherWord<Value>.reach)
    }

    private var separatorText: some View {
        Color.clear
            .frame(width: 4, height: 1)
            .accessibilityHidden(true)
    }

    /// Drops to zero size when `WordSwitcherFlowLayout` omits a separator at a line break.
    private var flowSeparator: some View {
        ViewThatFits(in: .horizontal) {
            separatorText
            Color.clear.frame(width: 0, height: 0)
        }
        .accessibilityHidden(true)
    }
}

/// Wraps alternating word and separator subviews across rows, suppressing separators that fall at a line break.
private struct WordSwitcherFlowLayout: Layout {
    var rowSpacing: CGFloat = 2

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(subviews: Subviews, maxWidth: CGFloat?) -> (rows: [Row], skipped: [Int]) {
        guard !subviews.isEmpty else { return ([], []) }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var rows: [Row] = []
        var skipped: [Int] = []
        var current = Row()

        var index = 0
        while index < subviews.count {
            if index == 0 {
                let wordSize = sizes[0]
                current.items.append((0, wordSize))
                current.width = wordSize.width
                current.height = wordSize.height
                index += 1
            } else {
                let sepIndex = index
                let wordIndex = index + 1
                guard wordIndex < subviews.count else {
                    skipped.append(sepIndex)
                    break
                }
                let sepSize = sizes[sepIndex]
                let wordSize = sizes[wordIndex]
                let combinedWidth = current.width + sepSize.width + wordSize.width
                if let maxWidth, !current.items.isEmpty, combinedWidth > maxWidth + 0.5 {
                    rows.append(current)
                    skipped.append(sepIndex)
                    current = Row(items: [(wordIndex, wordSize)], width: wordSize.width, height: wordSize.height)
                } else {
                    current.items.append((sepIndex, sepSize))
                    current.items.append((wordIndex, wordSize))
                    current.width = combinedWidth
                    current.height = max(current.height, max(sepSize.height, wordSize.height))
                }
                index += 2
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return (rows, skipped)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let (rows, _) = computeRows(subviews: subviews, maxWidth: maxWidth)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * rowSpacing
        return CGSize(width: maxWidth.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (rows, skipped) = computeRows(subviews: subviews, maxWidth: bounds.width)
        for index in skipped {
            subviews[index].place(at: bounds.origin, anchor: .topLeading,
                                  proposal: ProposedViewSize(width: 0, height: 0))
        }
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                subviews[item.index].place(at: CGPoint(x: x, y: itemY), anchor: .topLeading,
                                           proposal: ProposedViewSize(item.size))
                x += item.size.width
            }
            y += row.height + rowSpacing
        }
    }
}

/// One word of a switcher (`UX-018`, `Plan 131`): leading SF Symbol, persistent tab-accent underline when active,
/// option-surface pill on hover/press when inactive, and keyboard-focusable with Space/Return activation.
private struct LuttySwitcherWord<Value: Hashable>: View {
    static var reach: CGFloat { 5 }

    let word: LuttyWord<Value>
    let current: Bool
    let fit: LuttyWordFit
    var accent: Color = LuttyTheme.accent
    let pillPadding: CGFloat
    var minHitWidth: CGFloat? = nil
    let currentValue: String
    let open: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var hover = LuttyHoverBox()
    @FocusState private var isFocused: Bool

    var body: some View {
        let emphasise = differentiateWithoutColor || contrast == .increased
        let highlighted = !current && (hover.isHovered || isFocused)
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        Button(action: open) {
            HStack(spacing: 4) {
                if let systemImage = word.systemImage {
                    Image(systemName: systemImage)
                        .font(LuttyTheme.wordSwitcherIconFont(size: fit.iconSize))
                        .foregroundStyle(
                            current
                                ? (emphasise ? LuttyTheme.primary : accent)
                                : (highlighted ? LuttyTheme.primary.opacity(0.88)
                                   : LuttyTheme.secondary.opacity(emphasise ? 1 : 0.72))
                        )
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Text(word.title)
                    .font(LuttyTheme.wordSwitcherFont(size: fit.size, width: fit.width))
                    .foregroundStyle(current || highlighted ? LuttyTheme.primary
                        : LuttyTheme.secondary.opacity(emphasise ? 1 : 0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if word.hasLiveDot {
                    Circle()
                        .fill(LuttyTheme.live)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .frame(minWidth: minHitWidth, alignment: .center)
            .overlay(alignment: .bottom) {
                if current {
                    Capsule()
                        .fill(emphasise ? LuttyTheme.primary : accent)
                        .frame(height: emphasise ? 2.5 : 2)
                        .offset(y: 3)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(SwitcherWordButtonStyle(current: current, isHovered: hover.isHovered,
                                             isKeyboardFocused: isFocused && fullKeyboardAccess,
                                             gap: pillPadding, reach: Self.reach))
        .onHover { hover.isHovered = $0 }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled(!fullKeyboardAccess)
        .onKeyPress(keys: [.return, .space]) { press in
            guard press.phase == .down else { return .ignored }
            open()
            return .handled
        }
        .optionTooltip(word.accessibilityTitle, detail: word.detail, action: word.shortcut)
        .accessibilityLabel(word.accessibilityTitle)
        .accessibilityValue(current ? currentValue : "")
        .accessibilityAddTraits(current ? [.isSelected, .isHeader] : [])
        .accessibilityIdentifier(word.identifier)
    }
}

private struct SwitcherWordButtonStyle: ButtonStyle {
    let current: Bool
    let isHovered: Bool
    let isKeyboardFocused: Bool
    let gap: CGFloat
    let reach: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let showHover = !current && (isHovered || configuration.isPressed)
        let inset: CGFloat = 1
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        configuration.label
            .padding(.horizontal, max(2, gap - inset))
            .padding(.vertical, max(2, reach - inset))
            .background {
                if showHover {
                    shape.fill(configuration.isPressed ? LuttyTheme.elevated : LuttyTheme.surface)
                }
            }
            .overlay {
                if isKeyboardFocused {
                    shape.strokeBorder(LuttyTheme.primary.opacity(0.65), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, inset)
            .padding(.vertical, inset)
            .contentShape(Rectangle())
    }
}

struct TabArtwork: View {
    let page: Page

    @StateObject private var artwork = Artwork()

    private final class Artwork: ObservableObject {
        @Published var loaded: (page: Page, image: CGImage)?
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let loaded = artwork.loaded, loaded.page == page {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .opacity(0.65)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: page) {
            guard let name = Self.names[page] else { return }
            let key = name as NSString
            if let cached = Self.cache.object(forKey: key) {
                artwork.loaded = (page, cached)
                return
            }
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, [
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }.value
            guard let image, !Task.isCancelled else { return }
            Self.cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            artwork.loaded = (page, image)
        }
    }

    private static let names: [Page: String] = [
        .media: "TabMedia", .looks: "TabStyles", .touchUp: "TabPicture", .picture: "TabPicture",
        .video: "TabAudio", .videoEffects: "TabAudio", .audio: "TabAudio", .text: "TabText",
        .export: "TabExport", .unify: "TabUnify", .batch: "TabBatch", .settings: "TabSettings",
        .generation: "TabGeneration", .automation: "TabWorkflows", .help: "TabHelp", .updates: "TabHelp",
    ]
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
}


struct SettingsCaptureProbe: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view, weak workspace] in
            workspace?.recordCaptureWindow(view?.window, image: nil)
        }
    }
}
