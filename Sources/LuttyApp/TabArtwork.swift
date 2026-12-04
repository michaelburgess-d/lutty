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
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    Group {
                        if let wordmark = Self.wordmark {
                            Image(nsImage: wordmark).resizable().scaledToFit()
                                .accessibilityHidden(true)
                        } else {
                            Text("Lutty").font(.custom("SnellRoundhand", size: 30)).accessibilityHidden(true)
                        }
                    }
                    .frame(width: 126, height: 42, alignment: .leading)
                    if sections.isEmpty || title != page.rawValue {
                        Text(title)
                            .font(LuttyTheme.titleFont)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if settings.showArt {
                    TabArtwork(page: page)
                        .frame(width: 146, height: sections.isEmpty ? 90 : 50, alignment: .topTrailing)
                }
            }
            if !sections.isEmpty {
                Picker(page.railPage.rawValue + " sections", selection: Binding(
                    get: { workspace.page },
                    set: { section in
                        workspace.page = section
                        workspace.tutorials.perform(.tab(section))
                    }
                )) {
                    ForEach(sections, id: \.self) { section in
                        Text(section.sectionTitle)
                            .help(section.detail)
                            .accessibilityLabel(section.sectionTitle)
                            .accessibilityHint(section.detail)
                            .tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("lutty.sections." + page.railPage.automationName)
            }
        }
        .frame(minHeight: 90, alignment: .top)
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
