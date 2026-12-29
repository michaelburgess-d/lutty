import ImageIO
import LuttyDesignSystem
import LuttyProject
import SceneKit
import SwiftUI

struct SpatialPhoto: View {
    let url: URL
    var tile = false
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        LuttyTheme.canvas.overlay {
            if let image {
                Image(decorative: image, scale: 1).resizable()
                    .aspectRatio(contentMode: tile ? .fill : .fit)
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipped()
        .task(id: url) {
            image = nil
            failed = false
            let thumbnail = await Self.load(url, pixels: tile ? 200 : 2200)
            guard !Task.isCancelled else { return }
            image = thumbnail
            failed = thumbnail == nil
        }
    }

    private nonisolated static func load(_ url: URL, pixels: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary)
    }
}

private struct SpatialScene: NSViewRepresentable {
    let url: URL
    let mesh: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        do {
            view.scene = try SCNScene(url: url, options: nil)
        } catch {
            let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
            label.frame = view.bounds.insetBy(dx: 20, dy: 20)
            label.autoresizingMask = [.width, .height]
            view.addSubview(label)
        }
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        view.debugOptions = mesh ? [.showWireframe] : []
    }
}

struct SpatialPreview: View {
    let session: SpatialSession
    let model: URL?
    @Binding var focus: UUID?
    @Binding var photo: Bool
    @State private var mesh = false
    @State private var reset = UUID()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.name).font(.headline).lineLimit(1)
                Spacer()
                if model != nil {
                    Picker("Preview", selection: Binding(
                        get: { photo ? 2 : mesh ? 1 : 0 },
                        set: { photo = $0 == 2; mesh = $0 == 1 }
                    )) {
                        Text("Texture").tag(0)
                        Text("Mesh").tag(1)
                        Text("Photo").tag(2)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 205)
                }
            }.padding(14)
            ZStack {
                RadialGradient(colors: [LuttyTheme.elevated, LuttyTheme.canvas],
                               center: .center, startRadius: 0, endRadius: 530)
                if let model, !photo {
                    SpatialScene(url: model, mesh: mesh).id(model).id(reset)
                } else if let source = session.views.first(where: { $0.id == focus }) ?? session.views.first {
                    SpatialPhoto(url: source.url).id(source.url)
                }
            }
            HStack {
                if model != nil && !photo {
                    Button("Reset view", systemImage: "arrow.counterclockwise") { reset = UUID() }
                    Spacer()
                    Text("Drag to orbit · Scroll to zoom")
                } else {
                    Text("Source photograph")
                    Spacer()
                    Text("Choose a view below")
                }
            }.font(.callout).foregroundStyle(.secondary).padding(12)
            Divider()
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(session.views) { source in
                        Button {
                            focus = source.id
                            photo = true
                        } label: {
                            SpatialPhoto(url: source.url, tile: true)
                                .frame(width: 88, height: 62)
                                .opacity(source.included ? 1 : 0.5)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: source.included ? "checkmark.circle.fill" : "minus.circle.fill")
                                        .foregroundStyle(source.included ? Color.mint : .orange, .black)
                                        .padding(5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder((focus ?? session.views.first?.id) == source.id
                                                  ? LuttyTheme.accent : .clear, lineWidth: 2))
                        }.buttonStyle(.plain).help(source.url.lastPathComponent)
                            .accessibilityLabel(source.url.lastPathComponent)
                    }
                }.padding(12)
            }.frame(height: 92)
        }
    }
}
