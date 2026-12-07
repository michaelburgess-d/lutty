import AppKit
import ImageIO
import LuttyCore
import SwiftUI

/// The inspector's header: the Lutty wordmark over the tab's title on the left and, when Tab Artwork is on, the
/// tab's art on the right at the header's full height. Every tab uses this same layout at the same height, so the
/// title never moves when switching tabs and the pane's content always starts at the same place. A grouped page's
/// title is the group itself ("Media | Cull"), whose words open its pages. The title keeps its full size; the art
/// gives way when the title needs the room.
struct LuttyPaneMasthead: View {
    /// Compact masthead height so the first section starts higher while keeping wordmark + title balanced (`A1-09`).
    static let height: CGFloat = 48
    /// Padding above and below the header.
    static let verticalPadding: CGFloat = 7
    private static let wordmarkSize = CGSize(width: 68, height: 20)
    private static let titleHeight: CGFloat = 26
    private static let artWidth: CGFloat = 96

    let title: String
    let page: Page
    @EnvironmentObject private var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    private static let wordmark = Bundle.main.url(forResource: "LuttyWordmark", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: Self.height - Self.wordmarkSize.height - Self.titleHeight) {
                wordmarkView
                mastheadTitle
                    .frame(height: Self.titleHeight, alignment: .leading)
            }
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
        .frame(height: Self.height)
    }

    private var wordmarkView: some View {
        Group {
            if let wordmark = Self.wordmark {
                Image(nsImage: wordmark).resizable().scaledToFit()
            } else {
                Text("Lutty").font(.custom("SnellRoundhand", size: 22)).lineLimit(1)
            }
        }
        .frame(width: Self.wordmarkSize.width, height: Self.wordmarkSize.height, alignment: .leading)
        .accessibilityHidden(true)
    }

    /// Type size, width and word gap for a grouped title, widest first. Both groups fit at the normal title size:
    /// "Batch | Workflows" lays out well inside the 332pt a 368pt pane leaves. Later entries are a safety net only.
    private static let titleFits: [LuttyWordFit] = [
        .title, .init(size: 20, width: .standard, gap: 7),
        .init(size: 17, width: .standard, gap: 6), .init(size: 17, width: .condensed, gap: 5),
    ]

    private enum MediaMastheadSection: Hashable { case media, cull }
    private enum RecordMastheadSection: Hashable { case capture, stream }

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
                let resolvedTitle = sections.first?.sectionTitle ?? title
                let resolvedAX = sections.first?.accessibilityTitle ?? title
                let resolvedID = sections.first.map { "lutty.section." + $0.automationName }
                singleMastheadTitle(resolvedTitle, accessibilityTitle: resolvedAX, identifier: resolvedID)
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
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(symbolTint ?? LuttyTheme.accent)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(LuttyTheme.titleFont)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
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
        singleMastheadTitle(
            Page.generation.sectionTitle,
            accessibilityTitle: Page.generation.accessibilityTitle,
            identifier: "lutty.section.generation",
            systemImage: Page.generation.icon,
            symbolTint: LuttyTheme.railAccent(for: .generation)
        )
        .tutorialTarget(TutorialTarget.tab(.generation))
    }

    private func fittedSwitcher<Content: View>(@ViewBuilder content: (LuttyWordFit) -> Content) -> some View {
        let fits = Self.titleFits
        return ViewThatFits(in: .horizontal) {
            content(fits[0])
            content(fits[1])
            content(fits[2])
            content(fits[3])
        }
    }

    @ViewBuilder
    private func mediaMastheadTitle(policy: ProjectTabPolicy) -> some View {
        let current: MediaMastheadSection = workspace.cull.isCullMode ? .cull : .media
        let allWords: [(tab: ProjectTab, word: LuttyWord<MediaMastheadSection>)] = [
            (.media, LuttyWord(.media, title: "Media", accessibilityTitle: Page.media.accessibilityTitle,
                               detail: "Browse and filter photos and videos in the current folder.",
                               shortcut: .mediaTab, identifier: "lutty.section.media")),
            (.cull, LuttyWord(.cull, title: "Cull", accessibilityTitle: "Cull, review bursts and pick keepers",
                              detail: "Review bursts, pick keepers (P), and reject weak shots (X).",
                              shortcut: .toggleCullMode, identifier: "lutty.section.cull")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        if words.count <= 1 {
            let only = words.first
            singleMastheadTitle(
                only?.title ?? "Media",
                accessibilityTitle: only?.accessibilityTitle ?? Page.media.accessibilityTitle,
                identifier: only?.identifier ?? "lutty.section.media"
            )
        } else {
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: current, fit: fit, currentValue: "Current page") { chosen in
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
                                detail: Page.looks.detail, shortcut: .stylesTab,
                                identifier: "lutty.section.looks")),
            (.picture, LuttyWord(.touchUp, title: "TouchUp", accessibilityTitle: Page.touchUp.accessibilityTitle,
                                 detail: Page.touchUp.detail, shortcut: nil,
                                 identifier: "lutty.section.touchup")),
            (.picture, LuttyWord(.picture, title: "Frame", accessibilityTitle: Page.picture.accessibilityTitle,
                                 detail: Page.picture.detail, shortcut: .pictureTab,
                                 identifier: "lutty.section.picture")),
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
                identifier: only?.identifier ?? "lutty.section.looks"
            )
            .tutorialTarget(subtabTutorialTarget)
        } else {
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: page, fit: fit, currentValue: "Current page") { chosen in
                    guard workspace.page != chosen else { return }
                    workspace.page = chosen
                    workspace.tutorials.perform(.tab(chosen))
                }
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
                               detail: Page.video.detail, shortcut: Page.video.shortcut,
                               identifier: "lutty.section.video")),
            (.videoEffects, LuttyWord(.videoEffects, title: "Effects", accessibilityTitle: Page.videoEffects.accessibilityTitle,
                                      detail: Page.videoEffects.detail, shortcut: Page.videoEffects.shortcut,
                                      identifier: "lutty.section.videoEffects")),
            (.audio, LuttyWord(.audio, title: "Audio", accessibilityTitle: Page.audio.accessibilityTitle,
                               detail: Page.audio.detail, shortcut: .audioTab,
                               identifier: "lutty.section.audio")),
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
                identifier: only?.identifier ?? "lutty.section.video"
            )
            .tutorialTarget(subtabTutorialTarget)
        } else {
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: page, fit: fit, currentValue: "Current page") { chosen in
                    guard workspace.page != chosen else { return }
                    workspace.page = chosen
                    workspace.tutorials.perform(.tab(chosen))
                }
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
                               shortcut: .unifyTab, identifier: "lutty.section.unify")),
            (.composite, LuttyWord(.composite, title: "Composite", accessibilityTitle: "Composite, arrange multi-source scenes",
                                   detail: "Arrange camera, screen, and media sources into multi-scene compositions.",
                                   shortcut: .recordCompositeTab, identifier: "lutty.section.composite")),
        ]
        let words = allWords.filter { policy.isVisible($0.tab) }.map(\.word)
        if words.count == 1, let only = words.first {
            switch only.id {
            case .unify:
                singleMastheadTitle(
                    "Reel",
                    accessibilityTitle: "Reel, build a storyboard reel",
                    identifier: "lutty.section.unify"
                )
            case .composite:
                singleMastheadTitle(
                    "Composite",
                    accessibilityTitle: "Composite, arrange multi-source scenes",
                    identifier: "lutty.section.composite"
                )
            }
        } else if words.isEmpty {
            singleMastheadTitle(policy.composeRailLabel, identifier: "lutty.section.unify")
        } else {
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: workspace.composeSection, fit: fit, currentValue: "Current section") { chosen in
                    switch chosen {
                    case .unify:
                        workspace.composeSection = .unify
                    case .composite:
                        workspace.openCompositeTab()
                    }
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
                                       shortcut: .recordCaptureTab,
                                       identifier: "lutty.section.capture",
                                       hasLiveDot: captureLive)),
            (.recordStream, LuttyWord(.stream, title: "Stream",
                                      accessibilityTitle: streamLive ? "Stream, on air" : "Stream",
                                      detail: RecordSection.stream.detail,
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
                hasLiveDot: only.hasLiveDot
            )
        } else if words.isEmpty {
            singleMastheadTitle("Record", identifier: "lutty.section.record")
        } else {
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: current, fit: fit, currentValue: "Current section") { chosen in
                    switch chosen {
                    case .capture:
                        workspace.record.section = .capture
                    case .stream:
                        workspace.record.section = .stream
                    }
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
            singleMastheadTitle("Export Reel", accessibilityTitle: "Export Reel", identifier: "lutty.section.export")
        } else if workspace.activeProject?.kind == .composite {
            singleMastheadTitle("Export Composite", accessibilityTitle: "Export Composite", identifier: "lutty.section.export")
        } else {
            let mode = workspace.batchExportMode
            let words: [LuttyWord<BatchExportMode>] = [
                LuttyWord(.files, title: "Files", accessibilityTitle: "Files export",
                          detail: "Export each file using its Photo or Video preset.",
                          identifier: "lutty.section.export.files"),
                LuttyWord(.carousel, title: "Carousel", accessibilityTitle: "Carousel export",
                          detail: "Split a wide photo into seamless slides or export an ordered multi-slide carousel.",
                          identifier: "lutty.section.export.carousel"),
                LuttyWord(.exportSet, title: "Sets", accessibilityTitle: "Export Sets",
                          detail: "Export every compatible preset in a named Export Set.",
                          identifier: "lutty.section.export.sets"),
            ]
            fittedSwitcher { fit in
                LuttyWordSwitcher(words: words, current: mode, fit: fit, currentValue: "Current deliverable") { chosen in
                    guard workspace.batchExportMode != chosen else { return }
                    workspace.batchExportMode = chosen
                    if chosen == .carousel && workspace.effectiveCarouselDeliveryMode == .splitPanorama {
                        workspace.ensureValidCarouselSplitSlideCount()
                    }
                    workspace.persistExportConfigurationChange()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Export deliverable")
            .accessibilityValue(mode.mastheadTitle)
            .accessibilityIdentifier("lutty.export.deliveryMode")
        }
    }

    private func sectionTitle(_ sections: [Page]) -> some View {
        fittedSwitcher { fit in
            sectionTitle(sections, fit: fit)
        }
        // A section without its own rail icon, such as Workflows, is a tutorial step's target: the title that holds
        // it is highlighted. Marking the fitted title, not a word, keeps the variants ViewThatFits measures out of it.
        .tutorialTarget(sections.first { $0.railPage != $0 }.map(TutorialTarget.tab))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(page.railPage.rawValue + " sections")
        .accessibilityIdentifier("lutty.sections." + page.railPage.automationName)
    }

    private func sectionTitle(_ sections: [Page], fit: LuttyWordFit) -> some View {
        LuttyWordSwitcher(words: sections.map { section in
            LuttyWord(section, title: section.sectionTitle, accessibilityTitle: section.accessibilityTitle,
                      detail: section.detail, shortcut: section.shortcut,
                      identifier: "lutty.section." + section.automationName)
        }, current: page, fit: fit, currentValue: "Current page") { section in
            guard workspace.page != section else { return }
            workspace.page = section
            workspace.tutorials.perform(.tab(section))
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
    var shortcut: ShortcutAction?
    let identifier: String
    var hasLiveDot: Bool = false

    init(_ id: Value, title: String, accessibilityTitle: String? = nil, detail: String,
         shortcut: ShortcutAction? = nil, identifier: String, hasLiveDot: Bool = false) {
        self.id = id
        self.title = title
        self.accessibilityTitle = accessibilityTitle ?? title
        self.detail = detail
        self.shortcut = shortcut
        self.identifier = identifier
        self.hasLiveDot = hasLiveDot
    }
}

/// Type size, width and word gap for a `LuttyWordSwitcher`.
struct LuttyWordFit: Hashable {
    let size: CGFloat
    let width: Font.Width
    let gap: CGFloat

    /// A grouped page title, at the pane title's size.
    static let title = LuttyWordFit(size: 23, width: .standard, gap: 8)
    /// A switcher inside a pane (Settings: `UI | Edit | Plugins | AI | Keys`), sized to sit cleanly on one row
    /// with generous breathing room (`IDEAS #6`).
    static let pane = LuttyWordFit(size: 15, width: .standard, gap: 7)
}

/// Choices written as words with light "|" separators, such as "Media | AI" or Settings' sub-page switcher
/// (`UX-018`). Every word keeps the same weight so rows never shift as the choice changes. The active word shows a
/// persistent accent underline; inactive words show an option-surface pill on hover, press or keyboard focus.
struct LuttyWordSwitcher<Value: Hashable>: View {
    let words: [LuttyWord<Value>]
    let current: Value
    var fit = LuttyWordFit.title
    /// When true, wraps cleanly across multiple rows without orphan separators at line breaks.
    var wraps = false
    /// What VoiceOver reads as the current word's value.
    var currentValue = "Current"
    let select: (Value) -> Void

    var body: some View {
        Group {
            if wraps {
                WordSwitcherFlowLayout(rowSpacing: 2) {
                    ForEach(words) { word in
                        if word.id != words.first?.id {
                            flowSeparator
                        }
                        LuttySwitcherWord(word: word, current: word.id == current, fit: fit,
                                          minHitWidth: words.count == 2 ? 56 : nil,
                                          currentValue: currentValue) {
                            select(word.id)
                        }
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(words) { word in
                        if word.id != words.first?.id {
                            separatorText
                        }
                        LuttySwitcherWord(word: word, current: word.id == current, fit: fit,
                                          minHitWidth: words.count == 2 ? 56 : nil,
                                          currentValue: currentValue) {
                            select(word.id)
                        }
                    }
                }
                .fixedSize()
            }
        }
        // Each word's click area reaches the separators and 5pt above and below the text. The outer edge of that
        // area is taken back here, so the row still starts at the pane inset and keeps its text height.
        .padding(.horizontal, -fit.gap)
        .padding(.vertical, -LuttySwitcherWord<Value>.reach)
    }

    private var separatorText: some View {
        // Pipe-free whitespace grouping (`DESIGN-GUIDE.md §1`, DG-12).
        Color.clear
            .frame(width: 8, height: 1)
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

/// One word of a switcher (`UX-018`): persistent accent underline when active, option-surface pill on hover/press
/// when inactive, and keyboard-focusable with Space/Return activation.
private struct LuttySwitcherWord<Value: Hashable>: View {
    static var reach: CGFloat { 5 }

    let word: LuttyWord<Value>
    let current: Bool
    let fit: LuttyWordFit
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
            HStack(spacing: 5) {
                Text(word.title)
                    .font(.system(size: fit.size, weight: .semibold).width(fit.width))
                    .foregroundStyle(current || highlighted ? LuttyTheme.primary
                        : LuttyTheme.secondary.opacity(emphasise ? 1 : 0.72))
                    .lineLimit(1)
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
                        .fill(emphasise ? LuttyTheme.primary : LuttyTheme.accent)
                        .frame(height: emphasise ? 2.5 : 2)
                        .offset(y: 3)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(SwitcherWordButtonStyle(current: current, isHovered: hover.isHovered,
                                             isKeyboardFocused: isFocused && fullKeyboardAccess,
                                             gap: fit.gap, reach: Self.reach))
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
        let inset: CGFloat = 2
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
