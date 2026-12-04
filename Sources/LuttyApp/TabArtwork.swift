import AppKit
import ImageIO
import SwiftUI

struct LuttyPaneMasthead: View {
    let title: String
    let page: Page
    @EnvironmentObject private var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    private static let wordmark = Bundle.main.url(forResource: "LuttyWordmark", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let sections = page.sectionPages
        Group {
            if sections.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        wordmarkView
                        Text(title)
                            .font(LuttyTheme.titleFont)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if settings.showArt {
                        TabArtwork(page: page).frame(width: 146, height: 90, alignment: .topTrailing)
                    }
                }
            } else {
                // A grouped page's title is the group itself: "Media | AI". It needs the full pane width, so it
                // sits under the wordmark and art at the same place for every page in the group.
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 6) {
                        wordmarkView.frame(maxWidth: .infinity, alignment: .leading)
                        if settings.showArt {
                            TabArtwork(page: page).frame(width: 146, height: 50, alignment: .topTrailing)
                        }
                    }
                    sectionTitle(sections)
                    // The line is reserved on every page in the group so the pane below does not move.
                    let context = title == page.rawValue ? "" : title
                    Text(context.isEmpty ? " " : context)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .accessibilityHidden(context.isEmpty)
                }
            }
        }
        .frame(minHeight: 90, alignment: .top)
    }

    private var wordmarkView: some View {
        Group {
            if let wordmark = Self.wordmark {
                Image(nsImage: wordmark).resizable().scaledToFit()
                    .accessibilityHidden(true)
            } else {
                Text("Lutty").font(.custom("SnellRoundhand", size: 30)).accessibilityHidden(true)
            }
        }
        .frame(width: 126, height: 42, alignment: .leading)
    }

    /// Type size, width and word gap for a grouped title, widest first. Two words fit at the normal title size.
    /// The five Export words do not: at 17pt condensed with 5pt gaps they lay out at 294pt of the 304pt a 340pt
    /// pane leaves, so that is their one normal size at every pane width. Later entries are a safety net only.
    private static func titleFits(for count: Int) -> [SectionTitleFit] {
        count > 3
            ? [.init(size: 17, width: .condensed, gap: 5), .init(size: 16, width: .condensed, gap: 5),
               .init(size: 15, width: .condensed, gap: 4), .init(size: 14, width: .compressed, gap: 3)]
            : [.init(size: 23, width: .standard, gap: 8), .init(size: 20, width: .standard, gap: 7),
               .init(size: 17, width: .standard, gap: 6), .init(size: 17, width: .condensed, gap: 5)]
    }

    private func sectionTitle(_ sections: [Page]) -> some View {
        let fits = Self.titleFits(for: sections.count)
        return ViewThatFits(in: .horizontal) {
            sectionTitle(sections, fit: fits[0])
            sectionTitle(sections, fit: fits[1])
            sectionTitle(sections, fit: fits[2])
            sectionTitle(sections, fit: fits[3])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(page.railPage.rawValue + " sections")
        .accessibilityIdentifier("lutty.sections." + page.railPage.automationName)
    }

    private func sectionTitle(_ sections: [Page], fit: SectionTitleFit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(sections, id: \.self) { section in
                if section != sections.first {
                    Text("|")
                        .font(.system(size: fit.size, weight: .light).width(fit.width))
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.5))
                        .accessibilityHidden(true)
                }
                SectionTitleWord(section: section, current: section == page, fit: fit) {
                    guard workspace.page != section else { return }
                    workspace.page = section
                    workspace.tutorials.perform(.tab(section))
                }
            }
        }
        .fixedSize()
        // Each word's click area reaches the separators and 5pt above and below the text. The outer edge of that
        // area is taken back here, so the title still starts at the pane inset and keeps its text height.
        .padding(.horizontal, -fit.gap)
        .padding(.vertical, -SectionTitleWord.reach)
    }
}

private struct SectionTitleFit: Hashable {
    let size: CGFloat
    let width: Font.Width
    let gap: CGFloat
}

/// One word of a grouped page title. It is a button, but reads as title text: no background, border or pill.
/// Every word keeps the same weight, so the title does not shift as the current page changes. The current word is
/// the brightest; the others are dimmer and brighten under the pointer.
private struct SectionTitleWord: View {
    static let reach: CGFloat = 5

    let section: Page
    let current: Bool
    let fit: SectionTitleFit
    let open: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    var body: some View {
        let emphasise = differentiateWithoutColor || contrast == .increased
        Button(action: open) {
            Text(section.sectionTitle)
                .font(.system(size: fit.size, weight: .semibold).width(fit.width))
                .underline(current && emphasise)
                .foregroundStyle(current || hovering ? LuttyTheme.primary
                    : LuttyTheme.secondary.opacity(emphasise ? 1 : 0.72))
                .lineLimit(1)
                .padding(.horizontal, fit.gap)
                .padding(.vertical, Self.reach)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .optionTooltip(section.sectionTitle, detail: section.detail, action: section.shortcut)
        .accessibilityLabel(section.accessibilityTitle)
        .accessibilityValue(current ? "Current page" : "")
        .accessibilityAddTraits(current ? [.isSelected, .isHeader] : [])
        .accessibilityIdentifier("lutty.section." + section.automationName)
    }
}

struct TabArtwork: View {
    let page: Page

    @StateObject private var artwork = Artwork()

    private final class Artwork: ObservableObject {
        @Published var loaded: (page: Page, image: CGImage)?
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let loaded = artwork.loaded, loaded.page == page {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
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
        .generation: "TabGeneration", .automation: "TabAutomation", .workflows: "TabWorkflows", .help: "TabHelp",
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
