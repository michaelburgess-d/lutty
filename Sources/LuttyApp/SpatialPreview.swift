import LuttyCore
import ImageIO
import LuttyDesignSystem
import LuttyProject
import SceneKit
import SwiftUI

struct SpatialPhoto: View {
    let url: URL
    var tile = false
    @SpatialState private var image: CGImage? = nil
    @SpatialState private var failed = false

    var body: some View {
        LuttyTheme.canvas.overlay {
            if let image {
                Image(decorative: image, scale: 1).resizable()
                    .aspectRatio(contentMode: tile ? .fill : .fit)
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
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

/// Render only when the model, camera or viewport changes. A live Metal layer
/// can stop presenting frames when a sheet is occluded or moved between screens.
final class SpatialOrbitView: NSView {
    let renderer = SCNRenderer(device: nil, options: nil)
    private var target = SCNVector3Zero
    private var distance: CGFloat = 1
    private var yaw: CGFloat = 0
    private var pitch: CGFloat = 0
    private var zoom: CGFloat = 1
    private var dragging = false

    func show(_ scene: SCNScene, camera: SCNNode, center: SCNVector3) {
        renderer.autoenablesDefaultLighting = true
        renderer.scene = scene
        renderer.pointOfView = camera
        target = center
        let p = camera.position
        let x = p.x - center.x, y = p.y - center.y, z = p.z - center.z
        distance = hypot(hypot(x, z), y)
        yaw = atan2(x, z)
        pitch = atan2(y, hypot(x, z))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width > 1, bounds.height > 1, renderer.scene != nil else { return }
        let scale = min(window?.backingScaleFactor ?? 1, (dragging ? 800 : 2048) / max(bounds.width, bounds.height))
        let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        let frame = renderer.snapshot(atTime: 0, with: size, antialiasingMode: dragging ? .none : .multisampling4X)
        frame.draw(in: bounds)
    }

    private func updateCamera() {
        guard let camera = renderer.pointOfView else { return }
        var eye = target
        let radius = distance * zoom
        eye.x += sin(yaw) * cos(pitch) * radius
        eye.z += cos(yaw) * cos(pitch) * radius
        eye.y += sin(pitch) * radius
        camera.position = eye
        camera.look(at: target)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { dragging = true }
    override func mouseDragged(with event: NSEvent) {
        yaw -= event.deltaX * 0.009
        pitch = min(1.56, max(-1.56, pitch + event.deltaY * 0.009))
        updateCamera()
    }
    override func mouseUp(with event: NSEvent) {
        dragging = false
        needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
        let rate: CGFloat = event.hasPreciseScrollingDeltas ? 0.005 : 0.09
        zoom = min(8, max(0.12, zoom * exp(-event.scrollingDeltaY * rate)))
        updateCamera()
    }
}

private struct SpatialScene: NSViewRepresentable {
    let url: URL
    let mesh: Bool

    func makeNSView(context: Context) -> SpatialOrbitView {
        let view = SpatialOrbitView(frame: NSRect(x: 0, y: 0, width: 480, height: 360))
        do {
            let scene = try SCNScene(url: url, options: nil)
            // A tabletop object can fit entirely inside SceneKit's default near plane.
            let (center, radius) = scene.rootNode.boundingSphere
            let r = max(CGFloat(radius), 0.00001)
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 45
            camera.camera?.zNear = Double(r) / 1000
            camera.camera?.zFar = Double(r) * 100
            var eye = center
            eye.x += r
            eye.y += r
            eye.z += 2.7 * r
            camera.position = eye
            camera.look(at: center)
            scene.rootNode.addChildNode(camera)
            view.show(scene, camera: camera, center: center)
        } catch {
            let label = NSTextField(wrappingLabelWithString: FailureText.plainReason(for: error))
            label.frame = view.bounds.insetBy(dx: 20, dy: 20)
            label.autoresizingMask = [.width, .height]
            view.addSubview(label)
        }
        return view
    }

    func updateNSView(_ view: SpatialOrbitView, context: Context) {
        view.renderer.debugOptions = mesh ? [.showWireframe] : []
        view.needsDisplay = true
    }
}

struct SpatialPreview: View {
    let session: SpatialSession
    let model: URL?
    @Binding var focus: UUID?
    @Binding var photo: Bool
    @SpatialState private var mesh = false
    @SpatialState private var reset = UUID()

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
                                        .foregroundStyle(source.included ? LuttyTheme.success : LuttyTheme.warning, .black)
                                        .padding(5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                                .overlay(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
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

/// Plot linked camera centres in the reconstruction's X/Z plane, with equal axis units.
struct SpatialViewpoints: View {
    let model: URL
    let session: SpatialSession
    @Binding var focus: UUID?
    @Binding var photo: Bool
    @SpatialState private var poses: [SpatialCameraPose] = []

    var body: some View {
        VStack(alignment: .leading) {
            if !poses.isEmpty {
                Text("Camera positions · \(poses.count) linked").font(.headline)
                GeometryReader { proxy in
                    let xs = poses.map { CGFloat($0.translation[0]) }
                    let zs = poses.map { CGFloat($0.translation[2]) }
                    let x0 = xs.min() ?? 0, x1 = xs.max() ?? 0
                    let z0 = zs.min() ?? 0, z1 = zs.max() ?? 0
                    let unit = max(0, min((proxy.size.width - 24) / max(0.0001, x1 - x0),
                                          (proxy.size.height - 24) / max(0.0001, z1 - z0)))
                    ForEach(poses.indices, id: \.self) { index in
                        let id = poses[index].viewID
                        let name = session.views.first { $0.id == id }?.url.lastPathComponent ?? "View"
                        Button {
                            focus = id
                            photo = true
                        } label: {
                            Circle().fill(id == focus ? LuttyTheme.accent : LuttyTheme.secondary)
                                .frame(width: 8, height: 8).frame(width: 22, height: 22).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                            .position(x: proxy.size.width / 2 + (xs[index] - (x0 + x1) / 2) * unit,
                                      y: proxy.size.height / 2 + (zs[index] - (z0 + z1) / 2) * unit)
                    }
                }.frame(height: 142).background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
                Text("Top view · Select a position to see the photo.").font(.callout).foregroundStyle(.secondary)
            }
        }.task(id: model) { poses = (try? SpatialCameraPose.read(for: model)) ?? [] }
    }
}

/// Inspect the actual sample geometry, omitting the ceiling and two near walls.
struct SpatialRoomPreview: NSViewRepresentable {
    let preset: SpatialPreset

    func makeNSView(context: Context) -> SpatialOrbitView {
        let view = SpatialOrbitView(frame: NSRect(x: 0, y: 0, width: 480, height: 360))
        let scene = SCNScene()
        let materials = (try? SpatialRoom.materialMaps())?.compactMapValues { NSImage(data: $0) } ?? [:]
        for item in SpatialRoom.study {
            for part in item.parts {
                let p = part.center
                if item.id == "room", p[1] > 3 || p[0] > 3 || p[2] > 4 { continue }
                let shape = SCNBox(width: part.size[0], height: part.size[1], length: part.size[2], chamferRadius: 0)
                shape.firstMaterial?.diffuse.contents = materials[part.finish]
                let node = SCNNode(geometry: shape)
                node.position = SCNVector3(p[0] + item.position[0], p[1] + item.position[1], p[2] + item.position[2])
                scene.rootNode.addChildNode(node)
            }
            if preset == .assets || (preset == .game && item.id == "chair") {
                let marker = SCNNode(geometry: SCNSphere(radius: 0.105))
                marker.geometry?.firstMaterial?.diffuse.contents = NSColor.systemCyan
                marker.position = SCNVector3(item.position[0], 0.1, item.position[2])
                scene.rootNode.addChildNode(marker)
            }
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 48
        camera.position = SCNVector3(7, 10, 8)
        camera.look(at: SCNVector3(0, 0.7, 0))
        scene.rootNode.addChildNode(camera)
        view.show(scene, camera: camera, center: SCNVector3(0, 0.7, 0))
        return view
    }

    func updateNSView(_ nsView: SpatialOrbitView, context: Context) {}
}
