import AppKit
import ImageIO
import LuttyCore
import SwiftUI

/// The inspector's header: the Lutty wordmark over the tab's title on the left and, when Tab Artwork is on, the
/// tab's art on the right at the header's full height. Every tab uses this same layout at the same height, so the
/// title never moves when switching tabs and the pane's content always starts at the same place. A grouped page's
/// title is the group itself ("Media | AI"), whose words open its pages. The title keeps its full size; the art
/// gives way when the title needs the room.
struct LuttyPaneMasthead: View {
    /// One and a half times the earlier one-row header, with the padding `LuttyWorkspaceSplit` adds around it.
    static let height: CGFloat = 60
    /// Padding above and below the header. The art reaches most of the way into it.
    static let verticalPadding: CGFloat = 10
    private static let wordmarkSize = CGSize(width: 84, height: 28)
    private static let titleHeight: CGFloat = 28
    private static let artBleed: CGFloat = 8
    private static let artWidth: CGFloat = 124

    let title: String
    let page: Page
    @EnvironmentObject private var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    private static let wordmark = Bundle.main.url(forResource: "LuttyWordmark", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let sections = page.sectionPages
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: Self.height - Self.wordmarkSize.height - Self.titleHeight) {
                wordmarkView
                Group {
                    if sections.isEmpty {
                        Text(title)
                            .font(LuttyTheme.titleFont)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        sectionTitle(sections)
                    }
                }
                .frame(height: Self.titleHeight, alignment: .leading)
            }
            .layoutPriority(1)
            if settings.showArt {
                // The art is taller than the row by the bleed on each side, which the row's padding absorbs. It
                // takes all the width the title leaves, up to its full size, at the trailing edge.
                TabArtwork(page: page)
                    .frame(minWidth: 0, maxWidth: Self.artWidth)
                    .frame(height: Self.height + 2 * Self.artBleed)
                    .padding(.vertical, -Self.artBleed)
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
    /// "Batch | Workflows" lays out well inside the 304pt a 340pt pane leaves. Later entries are a safety net only.
    private static let titleFits: [LuttyWordFit] = [
        .title, .init(size: 20, width: .standard, gap: 7),
        .init(size: 17, width: .standard, gap: 6), .init(size: 17, width: .condensed, gap: 5),
    ]

    private func sectionTitle(_ sections: [Page]) -> some View {
        let fits = Self.titleFits
        return ViewThatFits(in: .horizontal) {
            sectionTitle(sections, fit: fits[0])
            sectionTitle(sections, fit: fits[1])
            sectionTitle(sections, fit: fits[2])
            sectionTitle(sections, fit: fits[3])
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

/// Plan 57: the chevron at the trailing end of the rule under the masthead. It collapses every section of the
/// current tab, or of the Settings subsection shown, while any is open by choice, and expands them all otherwise.
/// It points down while it would collapse and right while it would expand, like each section's own chevron.
/// Sections that are not mounted, such as a conditional one, follow too, through `Workspace.setAllSections`.
struct LuttySectionsChevron: View {
    @ObservedObject var tracker: LuttySectionTracker
    let page: Page
    @EnvironmentObject private var workspace: Workspace

    var body: some View {
        let scope = tracker.scope(for: page)
        let action = tracker.action(in: scope)
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { workspace.setAllSections(action.expands, in: scope) }
        } label: {
            Image(systemName: action.systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 16, height: 16)
                .padding(.leading, 6)
                // The pane's colour behind the chevron, so the rule ends where it starts.
                .background(LuttyTheme.inspector)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip(action.title, detail: "\(action.expands ? "Opens" : "Closes") every section \(scope.name).")
        .accessibilityLabel(action.title)
        .accessibilityHint("\(action.expands ? "Opens" : "Closes") every section \(scope.name).")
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

    init(_ id: Value, title: String, accessibilityTitle: String? = nil, detail: String,
         shortcut: ShortcutAction? = nil, identifier: String) {
        self.id = id
        self.title = title
        self.accessibilityTitle = accessibilityTitle ?? title
        self.detail = detail
        self.shortcut = shortcut
        self.identifier = identifier
    }
}

/// Type size, width and word gap for a `LuttyWordSwitcher`.
struct LuttyWordFit: Hashable {
    let size: CGFloat
    let width: Font.Width
    let gap: CGFloat

    /// A grouped page title, at the pane title's size.
    static let title = LuttyWordFit(size: 23, width: .standard, gap: 8)
    /// A switcher inside a pane, one step below its title.
    static let pane = LuttyWordFit(size: 18, width: .standard, gap: 7)
}

/// Choices written as plain words with light "|" separators, such as "Media | AI" or "Keys | UI | Edit | AI". Each
/// word is a button that reads as title text: no background, border or pill. Every word keeps the same weight, so
/// the row does not shift as the choice changes. The current word is the brightest and the others are dimmer. The
/// grouped page titles and the Settings sections both use it.
struct LuttyWordSwitcher<Value: Hashable>: View {
    let words: [LuttyWord<Value>]
    let current: Value
    var fit = LuttyWordFit.title
    /// What VoiceOver reads as the current word's value.
    var currentValue = "Current"
    let select: (Value) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(words) { word in
                if word.id != words.first?.id {
                    Text("|")
                        .font(.system(size: fit.size, weight: .light).width(fit.width))
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
                        .accessibilityHidden(true)
                }
                LuttySwitcherWord(word: word, current: word.id == current, fit: fit, currentValue: currentValue) {
                    select(word.id)
                }
            }
        }
        .fixedSize()
        // Each word's click area reaches the separators and 5pt above and below the text. The outer edge of that
        // area is taken back here, so the row still starts at the pane inset and keeps its text height.
        .padding(.horizontal, -fit.gap)
        .padding(.vertical, -LuttySwitcherWord<Value>.reach)
    }
}

/// One word of a switcher. The pointer shows the word's tooltip; there is no hover state.
private struct LuttySwitcherWord<Value: Hashable>: View {
    static var reach: CGFloat { 5 }

    let word: LuttyWord<Value>
    let current: Bool
    let fit: LuttyWordFit
    let currentValue: String
    let open: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let emphasise = differentiateWithoutColor || contrast == .increased
        Button(action: open) {
            Text(word.title)
                .font(.system(size: fit.size, weight: .semibold).width(fit.width))
                .underline(current && emphasise)
                .foregroundStyle(current ? LuttyTheme.primary
                    : LuttyTheme.secondary.opacity(emphasise ? 1 : 0.72))
                .lineLimit(1)
                .padding(.horizontal, fit.gap)
                .padding(.vertical, Self.reach)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip(word.title, detail: word.detail, action: word.shortcut)
        .accessibilityLabel(word.accessibilityTitle)
        .accessibilityValue(current ? currentValue : "")
        .accessibilityAddTraits(current ? [.isSelected, .isHeader] : [])
        .accessibilityIdentifier(word.identifier)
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
                // The art is faint line work. Drawing it twice strengthens its lines without changing its colours.
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .opacity(0.8)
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
        .media: "TabMedia", .looks: "TabStyles", .picture: "TabPicture", .audio: "TabAudio", .text: "TabText",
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
