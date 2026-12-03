import AppKit
import ImageIO
import SwiftUI

struct TabHeading: View {
    let title: String
    let page: Page
    var wide = false
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(wide ? .title2.weight(.semibold) : .title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if settings.showArt {
                TabArtwork(page: page)
                    .frame(width: wide ? 186 : 120, height: wide ? 82 : 61)
            }
        }
        .frame(minHeight: 29)
    }
}

struct TabArtwork: View {
    let page: Page

    @StateObject private var artwork = Artwork()

    private final class Artwork: ObservableObject {
        @Published var loaded: (page: Page, image: CGImage)?
    }

    var body: some View {
        GeometryReader { bounds in
            if let loaded = artwork.loaded, loaded.page == page {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: bounds.size.width, height: bounds.size.height, alignment: .topTrailing)
                    .clipped()
            }
        }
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
        .media: "TabMedia", .looks: "TabStyles", .picture: "TabPicture", .text: "TabText",
        .export: "TabExport", .batch: "TabBatch", .settings: "TabSettings",
        .generation: "TabGeneration", .automation: "TabAutomation", .workflows: "TabWorkflows",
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
