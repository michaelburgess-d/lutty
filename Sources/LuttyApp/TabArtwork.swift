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

    let title: String
    let page: Page
    var inspectorWidth: CGFloat = LuttyTheme.inspectorMinWidth
    @EnvironmentObject private var workspace: Workspace
    /// Redraws the title when the theme changes.
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            mastheadTitle
                .frame(height: Self.titleHeight, alignment: .leading)
                .layoutPriority(1)
            Spacer(minLength: 0)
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

    @ViewBuilder
    private var mastheadTitle: some View {
        let pages = TabPage.beside(page.automationName).filter(workspace.shows)
        if page == .export, let kind = workspace.activeProject?.kind, kind == .reel || kind == .composite {
            singleMastheadTitle(kind == .reel ? "Export Reel" : "Export Composite", identifier: "lutty.section.export",
                                systemImage: kind == .reel ? "film.stack" : "rectangle.split.2x1")
        } else if page == .generation {
            CloudAIMastheadSwitcher(workspace: workspace, generation: workspace.generation, fit: mastheadFit, accent: tabAccent)
        } else if page == .media && workspace.clipsActive && pages.count > 1 {
            LuttyWordSwitcher(
                words: pages.map { tabPage in
                    let w = word(tabPage)
                    return LuttyWord(Optional(tabPage), title: w.title, accessibilityTitle: w.accessibilityTitle,
                                     detail: w.detail, systemImage: w.systemImage, shortcut: w.shortcut,
                                     also: w.also, identifier: w.identifier, hasLiveDot: w.hasLiveDot)
                },
                current: nil as TabPage?, fit: mastheadFit, accent: tabAccent,
                currentValue: "Current page"
            ) { if let target = $0 { workspace.open(target) } }
                .tutorialTarget(tutorialTarget)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(page.railPage.railLabel + " sections")
                .accessibilityIdentifier("lutty.sections." + page.railPage.automationName)
        } else if pages.count > 1 {
            LuttyWordSwitcher(words: pages.map(word), current: currentTabPage, fit: mastheadFit, accent: tabAccent,
                              currentValue: "Current page") { workspace.open($0) }
                .tutorialTarget(tutorialTarget)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(page.railPage.railLabel + " sections")
                .accessibilityIdentifier(page == .export ? "lutty.export.deliveryMode"
                                         : "lutty.sections." + page.railPage.automationName)
        } else if let only = pages.first.map(word) {
            singleMastheadTitle(only.title, accessibilityTitle: only.accessibilityTitle, identifier: only.identifier,
                                hasLiveDot: only.hasLiveDot, systemImage: only.systemImage)
                .tutorialTarget(tutorialTarget)
        } else {
            singleMastheadTitle(page == .unify ? page.railLabel(for: workspace.activeTabPolicy) : title,
                                systemImage: page.icon)
        }
    }

    private var currentTabPage: TabPage {
        switch page {
        case .media:
            workspace.collectionsActive ? .collections : (workspace.cull.isCullMode ? .cull : .media)
        case .touchUp: .touchUp
        case .picture: .frame
        case .video: .edit
        case .videoEffects: .effects
        case .audio: .audio
        case .record: workspace.loadedRecord?.section == .stream ? .stream : .capture
        case .unify: workspace.composeSection == .composite ? .composite : .reel
        case .batch: .batch
        case .automation: .workflows
        case .generation: workspace.generation.section == .edit ? .cloudEdit : .generate
        case .export:
            switch workspace.batchExportMode {
            case .files: .files
            case .carousel: .carousel
            case .exportSet: .sets
            }
        case .help: .help
        case .updates: .updates
        case .looks, .text, .settings: .look
        }
    }

    /// The page a tutorial step points at, when its word is in this title.
    private var tutorialTarget: TutorialTarget? {
        let expected = workspace.tutorials.expected
        return switch page {
        case .media: .cullEnter
        case .looks, .touchUp, .picture: expected == .tab(.touchUp) ? expected : .tab(.picture)
        case .video, .videoEffects, .audio: expected == .tab(.videoEffects) ? expected : .tab(.audio)
        case .batch, .automation: .tab(.automation)
        case .help, .updates: .tab(.updates)
        case .export: expected == .exportCarousel ? .exportCarousel : .exportSets
        default: nil
        }
    }

    private func word(_ tabPage: TabPage) -> LuttyWord<TabPage> {
        let live = tabPage == .capture ? workspace.loadedRecord?.isRecording == true
            : tabPage == .stream && workspace.loadedRecord?.stream.isOnAir == true
        return tabPage.word(accessibilityTitle: live ? (tabPage == .capture ? "Capture, recording" : "Stream, on air") : nil,
                            hasLiveDot: live)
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
                .minimumScaleFactor(min(1, 11 / metrics.fontSize))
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
}

/// Observes `GenerationWorkspace.section` directly so switching between Cloud AI's `Generate` and `Edit` sub-tabs
/// (from the masthead or from TouchUp › Cloud AI) updates the active underline without forcing `Workspace` to forward
/// every generation property change.
private struct CloudAIMastheadSwitcher: View {
    let workspace: Workspace
    @ObservedObject var generation: GenerationWorkspace
    let fit: LuttyWordFit
    let accent: Color

    var body: some View {
        LuttyWordSwitcher(words: [TabPage.generate, .cloudEdit].map { $0.word() },
                          current: generation.section == .edit ? .cloudEdit : .generate, fit: fit, accent: accent,
                          currentValue: "Current page") { workspace.open($0) }
        .tutorialTarget(TutorialTarget.tab(.generation))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cloud AI sections")
        .accessibilityIdentifier("lutty.sections.generation")
    }
}

extension TabPage {
    /// This page's word at the top of its tab. The key is the page's own, then any command that opens it from anywhere.
    func word(accessibilityTitle: String? = nil, hasLiveDot: Bool = false) -> LuttyWord<TabPage> {
        let words: (spoken: String, detail: String, image: String, identifier: String, also: ShortcutAction?) = switch self {
        case .media: ("Media", "Browse and filter photos and videos in the current folder.",
                      "photo.on.rectangle.angled", "media", nil)
        case .cull: ("Cull, sort pictures and bursts", "Give the good ones five stars and reject the weak ones.",
                     "checkmark.circle", "cull", .toggleCullMode)
        case .collections: ("Collections, ordered picture sets",
                            "Build named sets of photos and film frames with shared Film and Collection looks.",
                            "square.stack", "collections", nil)
        case .capture: ("Capture", RecordSection.capture.detail, "record.circle", "capture", .recordCaptureTab)
        case .stream: ("Stream", RecordSection.stream.detail, "antenna.radiowaves.left.and.right", "stream", .recordStreamTab)
        case .reel: ("Reel, build a storyboard reel",
                     "Combine selected photos and videos into one finished reel with a shared style.", "film.stack", "unify", nil)
        case .composite: ("Composite, arrange multi-source scenes",
                          "Arrange camera, screen, and media sources into multi-scene compositions.",
                          "rectangle.split.2x1", "composite", .recordCompositeTab)
        case .generate: ("Generate, create images or videos with Cloud AI",
                         "Generate images or videos with optional paid OpenRouter models after upfront cost approval.",
                         "sparkles", "generation.generate", nil)
        case .cloudEdit: ("Edit, Cloud Edit an existing photo, video frame, or clip",
                          "Send the selected photo, video frame, or short clip to Cloud Edit with upfront cost approval.",
                          "wand.and.stars", "generation.edit", nil)
        case .files: ("Files export", "Export each file using its Photo or Video preset.", "doc.on.doc", "export.files", nil)
        case .carousel: ("Carousel export", "Split a wide photo into seamless slides or export an ordered multi-slide carousel.",
                         "rectangle.split.3x1", "export.carousel", nil)
        case .sets: ("Export Sets", "Export every compatible preset in a named Export Set.",
                     "square.stack.3d.up", "export.sets", nil)
        case .look: (Page.looks.accessibilityTitle, Page.looks.detail, "camera.filters", "looks", nil)
        case .touchUp: (Page.touchUp.accessibilityTitle, Page.touchUp.detail, "bandage", "touchup", nil)
        case .frame: (Page.picture.accessibilityTitle, Page.picture.detail, "crop", "picture", .pictureTab)
        case .edit: (Page.video.accessibilityTitle, Page.video.detail, "scissors", "video", nil)
        case .effects: (Page.videoEffects.accessibilityTitle, Page.videoEffects.detail, "wand.and.stars", "videoEffects", nil)
        case .audio: (Page.audio.accessibilityTitle, Page.audio.detail, "waveform", "audio", .audioTab)
        case .batch: (Page.batch.accessibilityTitle, Page.batch.detail, Page.batch.icon, "batch", nil)
        case .workflows: (Page.automation.accessibilityTitle, Page.automation.detail, Page.automation.icon, "automation", .automationTab)
        case .help: (Page.help.accessibilityTitle, Page.help.detail, Page.help.icon, "help", nil)
        case .updates: (Page.updates.accessibilityTitle, Page.updates.detail, "arrow.down.circle", "updates", .updatesTab)
        }
        return LuttyWord(self, title: title, accessibilityTitle: accessibilityTitle ?? words.spoken, detail: words.detail,
                         systemImage: words.image, shortcut: action, also: words.also,
                         identifier: "lutty.section." + words.identifier, hasLiveDot: hasLiveDot)
    }
}

/// Shared 4-pointed concave diamond star geometry and hover-sparkle specification used by both
/// `LuttyWatermarkWordmark`.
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

/// Watermarked Lutty wordmark at the end of every tab's content, at ~1.5x the former masthead size.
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

/// Plan 57 / `UX-022`: the labelled Collapse All / Expand All button at the trailing end of the rule under the
/// masthead. It collapses every section of the current tab (or of the active Settings subsection) while any is open
/// by choice, and expands them all otherwise. Sections that are not mounted, such as a conditional one, follow too,
/// through `Workspace.setAllSections`.
struct LuttySectionsChevron: View {
    @ObservedObject var tracker: LuttySectionTracker
    let page: Page
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let scope = tracker.scope(
            for: page,
            isComposite: workspace.isCompositeActive,
            isRecordStream: page == .record && workspace.loadedRecord?.section == .stream,
            isCollections: workspace.collectionsActive,
            isClips: workspace.clipsActive,
            projectKind: workspace.activeProject?.kind
        )
        let action = tracker.action(in: scope)
        let label = action.expands ? "Expand All" : "Collapse All"
        let detail = action.expands
            ? "Open every section on this tab."
            : "Close every section on this tab. Reset UI reopens the starting section."
        Button {
            luttyWithAnimation(.easeInOut(duration: 0.16)) {
                workspace.setAllSections(action.expands, in: scope)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: action.expands ? "arrow.up.and.line.horizontal.and.arrow.down"
                      : "arrow.down.and.line.horizontal.and.arrow.up")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .accessibilityHidden(true)
                Text(label)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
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
    /// A second command that opens the same thing.
    var also: ShortcutAction?
    let identifier: String
    var hasLiveDot: Bool = false

    init(_ id: Value, title: String, accessibilityTitle: String? = nil, detail: String,
         systemImage: String? = nil, shortcut: ShortcutAction? = nil, also: ShortcutAction? = nil, identifier: String,
         hasLiveDot: Bool = false) {
        self.id = id
        self.title = title
        self.accessibilityTitle = accessibilityTitle ?? title
        self.detail = detail
        self.systemImage = systemImage
        self.shortcut = shortcut
        self.also = also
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
                                   : LuttyTheme.secondary)
                        )
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Text(word.title)
                    .font(LuttyTheme.wordSwitcherFont(size: fit.size, width: fit.width))
                    .foregroundStyle(current || highlighted ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(min(1, 11 / fit.size))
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
        .optionTooltip(word.accessibilityTitle, detail: word.detail, action: word.shortcut, also: word.also)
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
