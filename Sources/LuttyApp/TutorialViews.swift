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

    /// Marks a rail icon. While the tutorial expects a section reached from a grouped title, such as Workflows under
    /// Batch, and that title is not on screen, the group's rail icon stands in for it.
    func tutorialRailTarget(_ page: Page, current: Page, tutorials: GuidedTutorials) -> some View {
        modifier(TutorialRailTarget(tutorials: tutorials, page: page, current: current))
    }

    func tutorialViewport(_ area: TutorialArea) -> some View {
        transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            markers[.viewport(area)] = anchor
        }
    }
}

private struct TutorialRailTarget: ViewModifier {
    @ObservedObject var tutorials: GuidedTutorials
    let page: Page
    let current: Page

    func body(content: Content) -> some View {
        content.tutorialTarget(target)
    }

    private var target: TutorialTarget {
        if case .tab(let wanted) = tutorials.expected, wanted != page, wanted.railPage == page,
           current.railPage != page {
            return .tab(wanted)
        }
        return .tab(page)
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

/// File-scope state for `TutorialPanel` (Help search cache, inline topic expansion, CLI copy feedback).
/// Kept at file scope so `TutorialViews.swift` uses zero `@State`.
@MainActor
private final class HelpPanelState: ObservableObject {
    @Published var copiedCLI = false
    @Published var quickStartExpanded = false
    private var cachedEntries: [PaletteEntry]?
    private var cachedIndex: PaletteIndex?
    private var cachedShortcutSignature: ShortcutProfile?
    private var copyResetTask: Task<Void, Never>?

    func index(for profile: ShortcutProfile) -> PaletteIndex {
        if let cachedIndex, cachedShortcutSignature == profile {
            return cachedIndex
        }
        let releases = ReleaseChangelog.loadDefault().orderedForDisplay(
            installedVersion: ReleaseChangelog.bundleShortVersion(),
            includeUnreleased: !AppVersion.current.isPackagedRelease
        )
        let built = PaletteIndex.tutorialEntries()
            + PaletteIndex.helpTopicEntries()
            + PaletteIndex.whatsNewEntries(releases: releases)
            + PaletteIndex.settingEntries()
            + PaletteIndex.shortcutEntries(profile: profile)
        let builtIndex = PaletteIndex(entries: built)
        cachedEntries = built
        cachedIndex = builtIndex
        cachedShortcutSignature = profile
        return builtIndex
    }

    func copyCLIReference(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedCLI = true
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.copiedCLI = false
        }
    }
}

/// Help's inspector (`UX-127`, `UX-128`, `UX-129`): four shelves (`Start Here`, `By Job`, `Search Help`, `Reference`),
/// a compact top Resume banner when a paused tutorial exists, and a conditional `Last Tutorial` (`help.feedback`)
/// shelf that stays hidden until a completion exists.
struct TutorialPanel: View {
    /// Retained section id for backward compatibility (`help.feedback`), now titled `"Last Tutorial"`.
    static let feedbackID = "help.feedback"

    private static let cliQuickReference = """
    lutty-cli --help
    lutty-cli capabilities
    lutty-cli docs generate shortcuts|settings|commands
    """

    @ObservedObject private var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var panelState = HelpPanelState()

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var resumableGuide: TutorialGuide? {
        settings.resumeTutorialGuideID.flatMap(TutorialGuide.init(rawValue:))
    }

    private var starterGuides: [TutorialGuide] {
        TutorialGuide.guides(in: .startHere)
    }

    private var byJobGroups: [TutorialGroup] {
        TutorialGroup.allCases.filter { $0 != .startHere }
    }

    var body: some View {
        // section-inventory: header
        if let guide = resumableGuide, tutorials.run == nil {
            resumeBanner(guide: guide, stepIndex: settings.resumeTutorialStepIndex)
        }

        // section-inventory: header
        if let previousURL = tutorials.previousProjectURLBeforeTutorial, tutorials.run == nil {
            returnToProjectBanner(previousURL: previousURL)
        }

        // Shelf 1: Start Here (`UX-127`, `UX-129`)
        LuttyDisclosure("Start Here", id: "help.startHere", systemImage: "sparkles") {
            firstRunChecklist

            LargeIconMenu(columns: 2, spacing: 8) {
                ForEach(starterGuides) { guide in
                    tutorialCard(guide)
                }
            }

            Text("Tip: \(ShortcutAction.commandPalette.keyText ?? "the Command Palette") finds any control, setting or tutorial.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        // Shelf 2: By Job (`UX-127`, `UX-128`, `UX-218`)
        LuttyDisclosure("By Job", id: "help.tutorials", systemImage: "book.pages") {
            Text("Choose a tutorial to practise with Lutty’s bundled media. The guide highlights one control at a time and advances when you use it.")
                .fixedSize(horizontal: false, vertical: true)

            ForEach(byJobGroups, id: \.self) { group in
                let guides = TutorialGuide.guides(in: group)
                if !guides.isEmpty {
                    LargeIconMenu(group.title, columns: 2, spacing: 8) {
                        ForEach(guides) { guide in
                            tutorialCard(guide)
                        }
                    }
                }
            }

            Text("Tutorials that end with an export write new files to an export folder. The bundled samples are never overwritten.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        // Shelf 3: Search Help (`UX-127`)
        LuttyDisclosure("Search Help", id: "help.search", systemImage: "magnifyingglass") {
            searchHelpSection
        }

        // Shelf 4: Reference (`UX-127`)
        LuttyDisclosure("Reference", id: "help.reference", systemImage: "doc.text") {
            referenceSection
        }

        // Retired "Feedback" → "Last Tutorial": hidden completely until a completion exists (`UX-127`, `UX-128`).
        if let completion = tutorials.completion {
            LuttyDisclosure("Last Tutorial", id: Self.feedbackID, revealed: true) {
                feedback(completion)
            }
        }
    }

    // MARK: - Resume Banner (`UX-128`)

    private func resumeBanner(guide: TutorialGuide, stepIndex: Int) -> some View {
        let clampedStep = min(max(0, stepIndex), max(0, guide.steps.count - 1))
        return LuttyBanner(
            severity: .info,
            message: "Resume: \(guide.title), step \(clampedStep + 1)",
            systemImage: "play.circle.fill",
            actionTitle: "Resume",
            action: {
                OptionTooltips.dismissAll()
                Task {
                    if await workspace.prepareTutorialProjectIfNeeded(for: guide) {
                        workspace.resumeTutorial(guide, at: clampedStep)
                    }
                }
            },
            dismissal: .dismiss {
                settings.clearResumeTutorial()
            }
        )
        .accessibilityIdentifier("lutty.help.resumeBanner")
    }

    private func returnToProjectBanner(previousURL: URL) -> some View {
        let name = tutorials.previousProjectNameBeforeTutorial
            ?? previousURL.deletingPathExtension().lastPathComponent
        return LuttyBanner(
            severity: .info,
            message: "Practising in a temporary tutorial project.",
            systemImage: "arrow.uturn.backward.circle.fill",
            actionTitle: "Return to ‘\(name)’",
            action: {
                OptionTooltips.dismissAll()
                Task { await workspace.returnToProjectBeforeTutorial() }
            },
            dismissal: .dismiss {
                tutorials.clearPreviousProjectBeforeTutorial()
            }
        )
        .accessibilityIdentifier("lutty.help.returnToProjectBanner")
    }

    // MARK: - First-Run Checklist (`UX-129`)

    @ViewBuilder
    private var firstRunChecklist: some View {
        let steps: [(id: String, title: String, detail: String, action: () -> Void)] = [
            ("openFolder", "Add photos or videos", "Choose files, or drop files or a folder on the window. Examples count too.", { workspace.importMedia() }),
            ("enhance", ShortcutAction.enhance.named("Try Enhance"), "Run automatic colour and tone enhancement on the current file.", {
                if workspace.selection != nil {
                    workspace.triggerEnhanceShortcut()
                } else {
                    workspace.page = .media
                }
            }),
            ("export", "Export", "Open Export to save a finished photo or video copy.", {
                workspace.page = .export
                workspace.showLayoutRegion(.inspector)
            }),
        ]
        if !settings.firstRunChecklistDismissed {
            let doneCount = steps.count(where: { settings.firstRunCompletedSteps.contains($0.id) })
            let summaryText = settings.isFirstRunChecklistComplete
                ? "Quick Start · Complete"
                : "Quick Start · \(doneCount)/\(steps.count)"
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    luttyWithAnimation(.easeInOut(duration: 0.16)) {
                        panelState.quickStartExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(summaryText)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(settings.isFirstRunChecklistComplete ? LuttyTheme.accent : LuttyTheme.primary)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .rotationEffect(.degrees(panelState.quickStartExpanded ? 90 : 0))
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(summaryText)
                .accessibilityValue(panelState.quickStartExpanded ? "Expanded" : "Collapsed")
                .optionTooltip("Quick Start", detail: "A few first steps, ticked off as you do them. Click to show or hide them.")

                if panelState.quickStartExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(steps, id: \.id) { item in
                            let completed = settings.firstRunCompletedSteps.contains(item.id)
                            Button(action: item.action) {
                                HStack(spacing: 6) {
                                    Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                                        .font(LuttyTheme.secondaryFont.weight(.medium))
                                        .foregroundStyle(completed ? LuttyTheme.accent : LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    Text(item.title)
                                        .font(LuttyTheme.secondaryFont.weight(completed ? .regular : .medium))
                                        .foregroundStyle(completed ? LuttyTheme.secondary : LuttyTheme.primary)
                                        .strikethrough(completed, color: LuttyTheme.secondary)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title)
                            .accessibilityValue(completed ? "Completed" : "Not completed")
                            .optionTooltip(item.title, detail: item.detail)
                        }
                        HStack {
                            Spacer(minLength: 0)
                            Button("Hide checklist") {
                                settings.firstRunChecklistDismissed = true
                            }
                            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                            .accessibilityLabel("Dismiss Quick Start checklist")
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.help.firstRunChecklist")
        } else {
            Button("Show checklist") {
                settings.firstRunChecklistDismissed = false
                panelState.quickStartExpanded = true
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .optionTooltip("Show Checklist", detail: "Show the Quick Start checklist again.")
            .accessibilityIdentifier("lutty.help.showChecklist")
        }
    }

    // MARK: - Tutorial Card (`UX-128`)

    private func tutorialCard(_ guide: TutorialGuide) -> some View {
        let completed = settings.isTutorialCompleted(guide.rawValue)
        let isRunning = tutorials.run?.guide == guide
        let subtitleWithMeta = "\(guide.subtitle)\n\(guide.durationAndStepLabel)"
        let badge = tutorialBadge(for: guide)
        let accessibilitySummary = [
            guide.subtitle,
            guide.durationAndStepLabel,
            badge,
            completed ? "Completed" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
        return LargeIconButton(
            title: guide.title,
            subtitle: subtitleWithMeta,
            isSelected: isRunning,
            size: .regular,
            badge: badge,
            iconTint: LuttyTheme.accent,
            action: {
                OptionTooltips.dismissAll()
                Task { await workspace.beginIsolatedTutorial(guide) }
            },
            icon: {
                ZStack(alignment: .topTrailing) {
                    LargeIconButtonSystemIcon(
                        systemImage: guide.symbol,
                        size: .regular,
                        tint: LuttyTheme.accent
                    )
                    if completed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(LuttyTheme.captionFont.weight(.bold))
                            .foregroundStyle(LuttyTheme.success)
                            .background(Circle().fill(LuttyTheme.canvas).padding(-1))
                            .offset(x: 8, y: -4)
                            .accessibilityHidden(true)
                    }
                }
            }
        )
        .accessibilityValue(accessibilitySummary)
        .optionTooltip(
            guide.title,
            detail: "\(guide.durationAndStepLabel) · \(guide.subtitle)" + (completed ? " · Completed" : "")
        )
    }

    private func tutorialBadge(for guide: TutorialGuide) -> String? {
        switch guide {
        case .batch: "Batch"
        case .workflows: "Workflows"
        default: nil
        }
    }

    // MARK: - Search Help (`UX-127`)

    private var helpSearchResults: [PaletteEntry] {
        let query = workspace.helpSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let index = panelState.index(for: settings.shortcuts)
        let raw = index.search(query, limit: 36)
        // Rank tutorials, help topics and What’s New entries first, then matching settings & actions.
        let primary = raw.filter { $0.kind == .tutorial || $0.kind == .helpTopic || $0.kind == .whatsNew }
        let secondary = raw.filter { $0.kind != .tutorial && $0.kind != .helpTopic && $0.kind != .whatsNew }
        return Array((primary + secondary).prefix(20))
    }

    @ViewBuilder
    private var searchHelpSection: some View {
        let query = workspace.helpSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        LuttySearchField(
            "Search tutorials, topics, settings…",
            text: $workspace.helpSearchQuery,
            accessibilityIdentifier: "lutty.help.searchField"
        )
        .optionTooltip("Search Help", detail: "Finds tutorials, help topics and settings.")
        .onChange(of: workspace.helpSearchQuery) { _, next in
            if next.isEmpty { workspace.expandedHelpTopicID = nil }
        }

        if query.isEmpty {
            HStack(spacing: 6) {
                Text("Popular:")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                ForEach(["Export", "Batch", "Shortcuts"], id: \.self) { term in
                    Button(term) {
                        workspace.helpSearchQuery = term
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip(term, detail: "Search Help for “\(term)”.")
                }
            }
        } else {
            let results = helpSearchResults
            if results.isEmpty {
                LuttyRowNote("No matching tutorials, help topics, or settings.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { idx, entry in
                        if idx > 0 {
                            LuttyDivider().opacity(0.5)
                        }
                        helpSearchRow(entry)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func helpSearchRow(_ entry: PaletteEntry) -> some View {
        let topicID: String? = entry.kind == .helpTopic ? String(entry.id.dropFirst("help:".count)) : nil
        let topic: HelpTopic? = topicID.flatMap { id in HelpTopic.allHelpTopics.first(where: { $0.id == id }) }
        let isExpandedTopic = topicID != nil && workspace.expandedHelpTopicID == topicID

        VStack(alignment: .leading, spacing: 4) {
            Button {
                activateHelpSearchEntry(entry, topicID: topicID)
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: helpEntrySymbol(entry.kind))
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(isExpandedTopic || entry.kind == .tutorial || entry.kind == .helpTopic ? LuttyTheme.accent : LuttyTheme.secondary)
                        .frame(width: 15, alignment: .center)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(isExpandedTopic ? LuttyTheme.accent : LuttyTheme.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = entry.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.title), \(helpEntryKindBadge(entry.kind))")
            .accessibilityValue(topic != nil ? (isExpandedTopic ? "Expanded" : "Collapsed") : (entry.subtitle ?? ""))
            .optionTooltip(entry.title, detail: topic?.summary ?? entry.subtitle ?? helpEntryKindBadge(entry.kind))

            if isExpandedTopic, let topic {
                VStack(alignment: .leading, spacing: 8) {
                    Text(topic.summary)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(topic.sections, id: \.heading) { section in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.heading)
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                            Text(section.body)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let tutorialID = topic.tutorialID, let guide = TutorialGuide(rawValue: tutorialID) {
                        Button("Start Tutorial: \(guide.title)") {
                            OptionTooltips.dismissAll()
                            Task { await workspace.beginIsolatedTutorial(guide) }
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .optionTooltip(guide.title, detail: "Start the interactive walkthrough (\(guide.durationAndStepLabel)).")
                    }
                }
                .padding(.leading, 22)
                .padding(.bottom, 6)
            }
        }
    }

    private func helpEntrySymbol(_ kind: PaletteEntry.Kind) -> String {
        switch kind {
        case .tutorial: "graduationcap"
        case .helpTopic: "questionmark.circle"
        case .whatsNew: "sparkles"
        case .setting: "gearshape"
        default: "command"
        }
    }

    private func helpEntryKindBadge(_ kind: PaletteEntry.Kind) -> String {
        switch kind {
        case .tutorial: "Tutorial"
        case .helpTopic: "Topic"
        case .whatsNew: "What’s New"
        case .setting: "Setting"
        default: "Action"
        }
    }

    private func activateHelpSearchEntry(_ entry: PaletteEntry, topicID: String?) {
        OptionTooltips.dismissAll()
        switch entry.kind {
        case .tutorial:
            let raw = String(entry.id.dropFirst("tutorial:".count))
            if let guide = TutorialGuide(rawValue: raw) {
                Task { await workspace.beginIsolatedTutorial(guide) }
            }
        case .helpTopic:
            guard let topicID else { return }
            workspace.expandedHelpTopicID = (workspace.expandedHelpTopicID == topicID) ? nil : topicID
        case .whatsNew:
            workspace.page = .updates
            workspace.showLayoutRegion(.inspector)
            if let version = entry.subtitle, !version.isEmpty {
                LuttySectionRegistry.open("updates.release.\(version)")
            }
        case .setting:
            if let key = entry.settingKey {
                workspace.beginSettingJump(key)
            }
        case .action:
            if let action = entry.shortcutAction {
                _ = workspace.performPaletteAction(action)
            }
        default:
            break
        }
    }

    // MARK: - Reference (`UX-127`)

    @ViewBuilder
    private var referenceSection: some View {
        HStack(spacing: 6) {
            LuttyIconButton(
                title: "Keyboard Shortcuts",
                systemImage: "keyboard",
                detail: "See every key that works on a screen. Settings › Shortcuts changes them.",
                shortcut: .showShortcuts,
                showsTitle: true,
                action: workspace.toggleShortcutGuide
            )

            LuttyIconButton(
                title: "Settings",
                systemImage: "gearshape",
                detail: "Open Settings and focus the Settings search box.",
                shortcut: .settingsTab,
                showsTitle: true
            ) {
                OptionTooltips.dismissAll()
                if workspace.page != .settings { workspace.page = .settings }
                workspace.showLayoutRegion(.inspector)
                LuttySettingsFocusBus.shared.focusSearch()
            }
        }

        let jobHelpTopics = HelpTopic.allHelpTopics.filter { $0.tutorialID != nil }
        if !jobHelpTopics.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                LuttyGroupLabel("Job Guides")
                ForEach(jobHelpTopics) { topic in
                    Button(topic.title) {
                        workspace.openHelp(topicQuery: topic.id)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip(topic.title, detail: topic.summary)
                }
            }
        }

        LuttyDisclosure("Command Line", id: "help.reference.cli", systemImage: "terminal", level: .group) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                Text(Self.cliQuickReference)
                    .font(LuttyTheme.captionFont.monospaced())
                    .foregroundStyle(LuttyTheme.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(panelState.copiedCLI ? "Copied" : "Copy Commands") {
                        panelState.copyCLIReference(Self.cliQuickReference)
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .accessibilityLabel("Copy CLI quick reference")
                    .accessibilityValue(panelState.copiedCLI ? "Copied" : "Not copied")
                    .optionTooltip("Copy CLI Quick Reference", detail: "Copy the lutty-cli commands to the clipboard.")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Last Tutorial (`help.feedback`)

    @ViewBuilder
    private func feedback(_ completion: GuidedTutorials.Completion) -> some View {
        Label(completion.headline, systemImage: completion.symbol)
            .font(LuttyTheme.sectionFont)
            .foregroundStyle(LuttyTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        Text(completion.summary)
            .fixedSize(horizontal: false, vertical: true)
        if !completion.skippedStepTitles.isEmpty {
            Text("Skipped: \(completion.skippedStepTitles.joined(separator: ", "))")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Workflows writes no file, so it shows the recap only.
        if let output = completion.output {
            Text(output.lastPathComponent)
                .font(LuttyTheme.secondaryFont)
                .textSelection(.enabled)
                .foregroundStyle(LuttyTheme.secondary)
            LuttyIconButton(
                title: completion.outputIsFolder ? "Show Exports in Finder" : "Show Export in Finder",
                systemImage: "folder",
                detail: completion.outputIsFolder ? "Open the export folder in Finder." : "Reveal the exported file in Finder.",
                showsTitle: true
            ) {
                // A Batch export opens its folder; a single file is selected in its folder.
                if completion.outputIsFolder {
                    NSWorkspace.shared.open(output)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
            }
        }
        if let topicID = completion.guide.helpTopicID {
            LuttyIconButton(
                title: "Full Help Page",
                systemImage: "book",
                detail: "Open variants, setup, troubleshooting and command-line tips for \(completion.guide.title).",
                showsTitle: true
            ) {
                workspace.openHelp(topicQuery: topicID)
            }
        }
        if let next = completion.guide.nextSuggested {
            LuttyIconButton(
                title: "Next: \(next.title)",
                systemImage: "arrow.right.circle",
                detail: "Start \(next.title) (\(next.durationAndStepLabel)).",
                prominent: true,
                showsTitle: true
            ) {
                OptionTooltips.dismissAll()
                Task { await workspace.beginIsolatedTutorial(next) }
            }
        }
        if let previousURL = tutorials.previousProjectURLBeforeTutorial {
            let name = tutorials.previousProjectNameBeforeTutorial
                ?? previousURL.deletingPathExtension().lastPathComponent
            LuttyIconButton(
                title: "Return to ‘\(name)’",
                systemImage: "arrow.uturn.backward",
                detail: "Close the temporary tutorial project and reopen ‘\(name)’.",
                showsTitle: true
            ) {
                OptionTooltips.dismissAll()
                Task { await workspace.returnToProjectBeforeTutorial() }
            }
            .accessibilityIdentifier("lutty.help.feedback.returnToProject")
        }
    }
}

struct TutorialCoach: View {
    @ObservedObject private var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    @AccessibilityFocusState private var calloutFocused: Bool
    let anchors: [TutorialMarker: Anchor<CGRect>]

    /// Opens the folded sections that hold this step's control.
    private func openSections(for step: TutorialTarget) {
        switch step {
        case .streamConnectApp: LuttySectionRegistry.open("record.stream.connect")
        case .streamDisplayPreset: LuttySectionRegistry.open("record.stream.display")
        case .streamLayout, .streamRecordToo: LuttySectionRegistry.open("record.stream")
        case .reelCover:
            LuttySectionRegistry.open("export.settings")
            LuttySectionRegistry.open("export.settings.reelCover")
            // Once the sections have opened, there is something to scroll to.
            Task { tutorials.focusTarget() }
        case .copyCaption:
            LuttySectionRegistry.open("export.notes")
            Task { tutorials.focusTarget() }
        case .reorderCarousel:
            LuttySectionRegistry.open("export.carousel")
            Task { tutorials.focusTarget() }
        case .reelTransition:
            LuttySectionRegistry.open("unify.transitions")
            Task { tutorials.focusTarget() }
        case .reelAudio:
            LuttySectionRegistry.open("unify.audio")
            Task { tutorials.focusTarget() }
        default: break
        }
    }

    init(workspace: Workspace, anchors: [TutorialMarker: Anchor<CGRect>]) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _automation = ObservedObject(wrappedValue: workspace.automation)
        self.anchors = anchors
    }

    var body: some View {
        GeometryReader { geometry in
            if let run = tutorials.run {
                let target = targetFrame(for: run, in: geometry)
                let recordingDetour = isRecordingDetour(for: run)
                if let target, !run.isWaiting, !run.pendingReelChoice, !recordingDetour {
                    TutorialSpotlight(target: target, blocksOtherControls: run.step.target?.blocksOtherControls ?? true)
                }
                TutorialCalloutLayout(target: (run.pendingReelChoice || recordingDetour) ? nil : target) {
                    callout(for: run, targetVisible: target != nil, isRecordingDetour: recordingDetour)
                        .accessibilityFocused($calloutFocused)
                }
            } else if let completion = tutorials.inPlaceCompletion {
                TutorialCalloutLayout(target: nil) {
                    inPlaceCompletionCard(completion)
                }
            }
        }
        .background {
            // `Workspace.unify` is created on first use, so the reel is watched only while a reel step can need it.
            if tutorials.run?.steps.contains(where: { $0.action.kind == .reelAdd || $0.action.kind == .reelSwap }) == true {
                TutorialReelWatcher(tutorials: tutorials, unify: workspace.unify)
            }
        }
        .onChange(of: tutorials.expected, initial: true) { _, step in
            calloutFocused = step != nil
            // A step can be met already when it starts, such as a selection left from earlier.
            tutorials.selectionChanged(workspace.batchSelection)
            if let step { openSections(for: step) }
        }
        .onChange(of: workspace.batchSelection) { _, selection in tutorials.selectionChanged(selection) }
        .onChange(of: pendingJobStates, initial: true) { _, _ in
            for job in pendingJobs { tutorials.checkExport(job) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ExportSuccessCenter.didRevealNotification)) { _ in
            tutorials.perform(.revealExport)
        }
    }

    private var pendingJobs: [AppExportJob] {
        guard let ids = tutorials.run?.pendingExports, !ids.isEmpty else { return [] }
        return workspace.exportJobs.filter { ids.contains($0.id) }
    }

    /// Each pending job's id and status, so any job's change is checked.
    private var pendingJobStates: [String] {
        pendingJobs.map { "\($0.id.uuidString):\($0.status.rawValue)" }
    }

    private func waitingTitle(_ run: GuidedTutorials.Run) -> String {
        switch run.step.target {
        case .batchExport: "Rendering your samples"
        case .reelExport: "Rendering your reel"
        default: "Rendering your sample"
        }
    }

    private func waitingDetail(_ run: GuidedTutorials.Run) -> String {
        if run.index < run.steps.count - 1 {
            return "The tutorial will move to the next step when your export is ready."
        }
        switch run.step.target {
        case .batchExport: return "The tutorial will finish when every export is ready."
        case .reelExport: return "The tutorial will finish when the video is ready."
        default: return "The tutorial will finish when your export is ready."
        }
    }

    private func isRecordingDetour(for run: GuidedTutorials.Run) -> Bool {
        guard run.requiresActiveWorkflowRecording else { return false }
        guard let source = run.source else { return true }
        return !(automation.isRecording && automation.recordingAsset == source)
    }

    /// Returns a UXP-9 disabled-target explanation for non-model steps (`UX-287`).
    /// Model-backed steps use `TutorialModelDisabledBanner` so `Workspace.models` stays lazy on launch.
    private func disabledTargetExplanation(
        for run: GuidedTutorials.Run
    ) -> (message: String, actionTitle: String?, action: (() -> Void)?)? {
        guard !run.isWaiting, let target = run.step.target else { return nil }
        if target == .apply && workspace.batchApplyKind == .enhance {
            let stillStepsEmpty = settings.enhanceStillSteps.isEmpty
            let videoStepsEmpty = settings.enhanceVideoSteps.isEmpty
            if let reason = workspace.batchEnhanceUnavailableReason {
                if workspace.batchSelection.isEmpty {
                    return (
                        message: reason,
                        actionTitle: "Open Selection",
                        action: { workspace.openInspectorSection("media.selection") }
                    )
                }
                if stillStepsEmpty && videoStepsEmpty {
                    return (
                        message: reason,
                        actionTitle: "Open Enhance Settings",
                        action: { workspace.openInspectorSection("settings.editing.enhance") }
                    )
                }
                return (message: reason, actionTitle: nil, action: nil)
            }
            let targets = LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia, library: workspace.media)
            let summary = workspace.batchApplyTargetSummary(for: .enhance, targets: targets)
            if summary.eligibleCount == 0 {
                let hasVideos = targets.contains(where: GradeEngine.isVideo)
                let hasStills = targets.contains(where: GradeEngine.isStill)
                let message: String = if hasVideos && !hasStills && videoStepsEmpty {
                    "Apply is off because every video Enhance step is unticked. Tick one in Settings › Editing › Enhance."
                } else if hasStills && !hasVideos && stillStepsEmpty {
                    "Apply is off because every photo Enhance step is unticked. Tick one in Settings › Editing › Enhance."
                } else {
                    "Apply is off because no selected files have Enhance steps enabled in Settings › Editing › Enhance."
                }
                return (
                    message: message,
                    actionTitle: "Open Enhance Settings",
                    action: { workspace.openInspectorSection("settings.editing.enhance") }
                )
            }
        }
        return nil
    }

    private func requiredModelID(for run: GuidedTutorials.Run) -> String? {
        guard !run.isWaiting, let target = run.step.target else { return nil }
        switch target {
        case .depthPickFocus, .depthBlur, .depthHaze:
            return workspace.depthSession.hasCameraAuxiliaryDepth ? nil : CoreMLDepthBackend.manifestModelID
        default:
            return nil
        }
    }

    private func callout(for run: GuidedTutorials.Run, targetVisible: Bool, isRecordingDetour: Bool) -> some View {
        let disabledExplanation = disabledTargetExplanation(for: run)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text("Step \(run.index + 1) of \(run.steps.count)")
                    .font(LuttyTheme.secondaryFont.monospacedDigit().weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                Spacer(minLength: 4)
                if !run.isWaiting {
                    Button("Pause") {
                        workspace.pauseTutorial()
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle())
                    .accessibilityLabel("Pause Tutorial")
                    .optionTooltip("Pause Tutorial", detail: "Pause tutorial and save your place to resume later.")

                    Button("Skip Step") {
                        tutorials.skipStep()
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle())
                    .accessibilityLabel("Skip Step")
                    .optionTooltip("Skip Step", detail: "Skip this step and move on.")
                }
                LuttyCloseButton(label: "Cancel Tutorial", detail: "Stop this tutorial and return to Help.") {
                    Task { await workspace.cancelIsolatedTutorial() }
                }
                .keyboardShortcut(.cancelAction)
            }

            Text(run.isWaiting ? waitingTitle(run) : run.step.title)
                .font(LuttyTheme.sectionFont)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if run.isWaiting {
                ProgressView().controlSize(.small).accessibilityLabel("Rendering export")
            }

            Text(run.isWaiting ? waitingDetail(run) : run.step.detail)
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if run.pendingReelChoice {
                let count = workspace.unify.selection.count
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your reel has \(count) \(count == 1 ? "file" : "files"). Start a tutorial reel instead?")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("Start Fresh") {
                            workspace.unify.stashReelForTutorial()
                            tutorials.markStashedUnifyReel(true)
                            tutorials.setPendingReelChoice(false)
                        }
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .optionTooltip("Start Fresh", detail: "Stash your current reel and restore it automatically when the tutorial ends.")

                        Button("Use My Reel") {
                            tutorials.setPendingReelChoice(false)
                        }
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Use My Reel", detail: "Keep your current reel and add the tutorial samples to it.")
                    }
                }
                .padding(8)
                .background(LuttyTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            }

            if isRecordingDetour {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.warning)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text("Recording paused — press Record Steps to continue")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open Workflows") {
                        OptionTooltips.dismissAll()
                        workspace.page = .automation
                        workspace.showLayoutRegion(.inspector)
                        LuttySectionRegistry.open("workflows.record")
                    }
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .buttonStyle(LuttyButtonStyle())
                    .accessibilityLabel("Open Workflows to resume recording")
                    .optionTooltip("Open Workflows", detail: "Switches to Workflows so you can press Record Steps without cancelling the tutorial.")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LuttyTheme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.tutorial.recordingDetour")
            }

            if let disabled = disabledExplanation {
                VStack(alignment: .leading, spacing: 5) {
                    Text(disabled.message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    if let actionTitle = disabled.actionTitle, let action = disabled.action {
                        Button(actionTitle, action: action)
                            .buttonStyle(.plain)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .underline()
                            .optionTooltip(actionTitle, detail: "Open the section to resolve this.")
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LuttyTheme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            }

            if let modelID = requiredModelID(for: run) {
                TutorialModelDisabledBanner(
                    models: workspace.models,
                    modelID: modelID,
                    onOpenModels: { workspace.openInspectorSection("settings.models.available") }
                )
            }

            if let error = run.exportError {
                LuttyBanner(severity: .error, message: error, dismissal: .whileTrue("Clears when you export again."))
            }

            if !targetVisible && !run.isWaiting && !run.pendingReelChoice && !isRecordingDetour {
                LuttyIconButton(
                    title: "Find Control",
                    systemImage: "scope",
                    detail: "Switch to the required tab and scroll to this step’s control.",
                    showsTitle: true
                ) {
                    if let page = run.step.page, workspace.page != page { workspace.page = page }
                    if run.guide == .teachLive, workspace.page == .record { workspace.record.section = .stream }
                    if run.step.target?.followsSource ?? true, let source = run.source, workspace.selection != source {
                        workspace.openExample(source)
                    }
                    if run.step.target == .applyCrop, !workspace.cropEditing { workspace.beginCrop() }
                    if run.step.target == .copyForWhatsApp { workspace.showLayoutRegion(.selector) }
                    if let step = tutorials.expected { openSections(for: step) }
                    tutorials.focusTarget()
                }
            }
        }
        .padding(13)
        .background(LuttyTheme.raised, in: .rect(cornerRadius: LuttyTheme.controlCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.accent.opacity(0.6)))
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }

    /// In-place completion card shown on the user's current tab without teleporting to Help (`UX-128`).
    private func inPlaceCompletionCard(_ completion: GuidedTutorials.Completion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Label(completion.headline, systemImage: completion.symbol)
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                LuttyCloseButton(label: "Dismiss Completion Card", detail: "Close this card.") {
                    tutorials.dismissInPlaceCompletion()
                }
            }

            Text(completion.summary)
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !completion.skippedStepTitles.isEmpty {
                Text("Skipped: \(completion.skippedStepTitles.joined(separator: ", "))")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let output = completion.output {
                Text(output.lastPathComponent)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .textSelection(.enabled)
                LuttyIconButton(
                    title: completion.outputIsFolder ? "Show Exports in Finder" : "Show Export in Finder",
                    systemImage: "folder",
                    detail: completion.outputIsFolder ? "Open the export folder in Finder." : "Reveal the exported file in Finder.",
                    showsTitle: true
                ) {
                    if completion.outputIsFolder {
                        NSWorkspace.shared.open(output)
                    } else {
                        NSWorkspace.shared.activateFileViewerSelecting([output])
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    inPlaceCompletionActions(completion)
                }
                VStack(alignment: .leading, spacing: 6) {
                    inPlaceCompletionActions(completion)
                }
            }
        }
        .padding(13)
        .background(LuttyTheme.raised, in: .rect(cornerRadius: LuttyTheme.controlCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.accent.opacity(0.6)))
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tutorial.inPlaceCompletion")
    }

    @ViewBuilder
    private func inPlaceCompletionActions(_ completion: GuidedTutorials.Completion) -> some View {
        if let next = completion.guide.nextSuggested {
            Button("Next: \(next.title)") {
                OptionTooltips.dismissAll()
                tutorials.dismissInPlaceCompletion()
                Task { await workspace.beginIsolatedTutorial(next) }
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .fixedSize(horizontal: true, vertical: false)
            .optionTooltip("Next Tutorial", detail: "Start \(next.title) (\(next.durationAndStepLabel)).")
        }
        if let previousURL = tutorials.previousProjectURLBeforeTutorial {
            let name = tutorials.previousProjectNameBeforeTutorial
                ?? previousURL.deletingPathExtension().lastPathComponent
            Button("Return to ‘\(name)’") {
                OptionTooltips.dismissAll()
                tutorials.dismissInPlaceCompletion()
                Task { await workspace.returnToProjectBeforeTutorial() }
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle())
            .lineLimit(1)
            .truncationMode(.tail)
            .optionTooltip("Return to ‘\(name)’", detail: "Close the temporary tutorial project and reopen ‘\(name)’.")
            .accessibilityIdentifier("lutty.tutorial.inPlaceCompletion.returnToProject")
        }
        if let topicID = completion.guide.helpTopicID {
            Button("Full Help") {
                tutorials.dismissInPlaceCompletion()
                workspace.openHelp(topicQuery: topicID)
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .optionTooltip("Full Help", detail: "Open variants, setup, troubleshooting and command-line tips for \(completion.guide.title).")
        }
        Button("Done") {
            tutorials.dismissInPlaceCompletion()
        }
        .font(LuttyTheme.secondaryFont.weight(.medium))
        .buttonStyle(LuttyButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .optionTooltip("Done", detail: "Close this completion card.")
    }

    private func targetFrame(for run: GuidedTutorials.Run, in geometry: GeometryProxy) -> CGRect? {
        let step = run.step
        guard step.page == nil || step.page == workspace.page,
              let action = step.target,
              !action.followsSource || run.source == nil || run.source == workspace.selection,
              let anchor = anchors[.target(action)] else { return nil }
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let viewport = anchors[.viewport(action.area)].map { geometry[$0].intersection(bounds) } ?? bounds
        let target = geometry[anchor]
        let visible = target.intersection(viewport)
        guard visible.width > 0, visible.height >= target.height * 0.8 else { return nil }
        return visible
    }

}

/// Quiet one-line link placed on the screen where a whole-job tutorial begins.
struct TutorialStartLink: View {
    let guide: TutorialGuide
    @ObservedObject private var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(guide: TutorialGuide, workspace: Workspace) {
        self.guide = guide
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        if tutorials.run == nil {
            Button("Guide: \(guide.title)") {
                OptionTooltips.dismissAll()
                Task { await workspace.beginIsolatedTutorial(guide) }
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .optionTooltip(guide.title, detail: "\(guide.durationAndStepLabel) · \(guide.subtitle)")
            .accessibilityIdentifier("lutty.tutorial.start.\(guide.rawValue)")
        }
    }
}

/// Emits `reelAdd` from the Unify reel, which `Workspace` does not publish. It draws nothing.
private struct TutorialReelWatcher: View {
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: unify.selection, initial: true) { _, sources in tutorials.reelChanged(sources) }
            .onChange(of: tutorials.expected) { _, _ in tutorials.reelChanged(unify.selection) }
    }
}

/// Watches `ModelStoreController` only while a model-backed tutorial step is active so `Workspace.models` stays lazy (`UX-287`).
private struct TutorialModelDisabledBanner: View {
    @ObservedObject var models: ModelStoreController
    let modelID: String
    let onOpenModels: () -> Void

    var body: some View {
        if !models.isReady(modelID) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Download the on-device model in Settings › On-Device Models, or click Skip Step if offline.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open On-Device Models", action: onOpenModels)
                    .buttonStyle(.plain)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .underline()
                    .optionTooltip("Open On-Device Models", detail: "Open Settings › On-Device Models to download this model.")
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LuttyTheme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            .task { await models.refreshIfNeeded() }
        }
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
                path.addRoundedRect(
                    in: hole,
                    cornerSize: CGSize(width: LuttyTheme.controlCornerRadius, height: LuttyTheme.controlCornerRadius)
                )
            }
            .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            if blocksOtherControls {
                block(width: bounds.width, height: hole.minY, x: 0, y: 0)
                block(width: bounds.width, height: bounds.maxY - hole.maxY, x: 0, y: hole.maxY)
                block(width: hole.minX, height: hole.height, x: 0, y: hole.minY)
                block(width: bounds.maxX - hole.maxX, height: hole.height, x: hole.maxX, y: hole.minY)
            }
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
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
