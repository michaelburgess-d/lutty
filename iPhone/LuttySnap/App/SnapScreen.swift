import LuttyCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SnapScreen: View {
    @Bindable var model: SnapModel
    @State private var isShowingSent = false
    @State private var isShowingHelp = false
    @State private var isPicking = false
    @State private var picked: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 12) {
            topBar
            PictureView(model: model)
            if let text = model.problem ?? model.notice { note(text, isProblem: model.problem != nil) }
            if model.source != nil { controls }
            recent
            mainButtons
        }
        .padding(.vertical, 8)
        .background(SnapTheme.canvas.ignoresSafeArea())
        .foregroundStyle(SnapTheme.primary)
        .tint(SnapTheme.accent)
        .preferredColorScheme(.dark)
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current, photoLibrary: .shared())
        .onChange(of: picked) { _, chosen in
            guard let chosen else { return }
            picked = nil
            Task { await open(chosen) }
        }
        .sheet(isPresented: $isShowingSent) { SentView(model: model) }
        .sheet(isPresented: $isShowingHelp) { HelpView() }
        .sheet(isPresented: $model.needsWelcome) {
            WelcomeView(model: model).interactiveDismissDisabled()
        }
        .sheet(item: $model.ready) { ready in
            ShareSheet(file: ready.file) { completed in
                Task { await model.finishSharing(ready, completed: completed) }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 8) {
            SnapIconButton(title: "Undo", icon: "arrow.uturn.backward") { model.undo() }
                .disabled(!model.history.canUndo).opacity(model.history.canUndo ? 1 : 0.4)
            SnapIconButton(title: "Redo", icon: "arrow.uturn.forward") { model.redo() }
                .disabled(!model.history.canRedo).opacity(model.history.canRedo ? 1 : 0.4)
            Spacer()
            SnapIconButton(title: "Show the original", icon: "square.lefthalf.filled", isOn: model.isShowingOriginal) {
                model.isShowingOriginal.toggle()
            }
            .disabled(model.original == nil)
            SnapIconButton(title: "Sent", icon: "clock.arrow.circlepath") { isShowingSent = true }
            SnapIconButton(title: "Help", icon: "questionmark") { isShowingHelp = true }
        }
        .padding(.horizontal, 16)
    }

    private func note(_ text: String, isProblem: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isProblem ? "exclamationmark.triangle" : "checkmark.circle")
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark") {
                model.problem = nil
                model.notice = nil
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .background(SnapTheme.surface, in: .rect(cornerRadius: 10))
        .padding(.horizontal, 16)
    }

    // MARK: Choices

    private var controls: some View {
        VStack(spacing: 12) {
            Picker("Controls", selection: $model.panel) {
                ForEach(model.panels) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            switch model.panel {
            case .look: LookPanel(model: model)
            case .shape: shapes
            case .trim: TrimPanel(model: model)
            }
        }
    }

    private var shapes: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(SnapEdit.Shape.allCases) { shape in
                    let isChosen = model.edit.shape == shape
                    Button {
                        var next = model.edit
                        next.shape = shape
                        next.place = nil
                        model.change(to: next)
                    } label: {
                        Text(shape.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isChosen ? SnapTheme.primary : SnapTheme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(isChosen ? SnapTheme.elevated : SnapTheme.surface, in: .rect(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            if model.edit.shape != .original {
                Text("Drag the picture to move the crop.").font(.footnote).foregroundStyle(SnapTheme.secondary)
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: Recent

    @ViewBuilder private var recent: some View {
        if model.access == .limited || model.access == .refused {
            Text(model.access == .limited ? "Snap can only see the photos you chose, so new ones won't appear here."
                : "Snap can't see your photos. All Photos still works.")
                .font(.footnote)
                .foregroundStyle(SnapTheme.secondary)
                .padding(.horizontal, 16)
            Button("Change in Settings") {
                if let settings = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(settings) }
            }
            .font(.footnote.weight(.semibold))
        }
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                Button { isPicking = true } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle")
                        Text("All Photos").font(.caption2)
                    }
                    .frame(width: 72, height: 60)
                    .background(SnapTheme.surface, in: .rect(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                ForEach(model.items) { item in
                    Button { model.open(item) } label: { Thumbnail(item: item, library: model.library) }
                        .buttonStyle(.plain)
                        .overlay {
                            if item == model.item {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(SnapTheme.accent, lineWidth: 2)
                            }
                        }
                        .accessibilityLabel(item.label)
                        .accessibilityAddTraits(item == model.item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .frame(height: 60)
        .disabled(model.making != nil)
    }

    // MARK: Main buttons

    @ViewBuilder private var mainButtons: some View {
        if let making = model.making {
            HStack(spacing: 12) {
                ProgressView(value: making.fraction) { Text(making.isShare ? "Getting it ready…" : "Saving…").font(.subheadline) }
                Button("Stop") { model.stop() }.frame(minWidth: 60, minHeight: 44)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
        } else {
            HStack(spacing: 8) {
                Button { model.save() } label: {
                    Text("Save to Photos")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(SnapTheme.surface, in: .rect(cornerRadius: 12))
                }
                Button { model.share() } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SnapTheme.accentInk)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(SnapTheme.accent, in: .rect(cornerRadius: 12))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .disabled(!model.canMake)
            .opacity(model.canMake ? 1 : 0.4)
        }
    }

    private func open(_ chosen: PhotosPickerItem) async {
        // With access, Photos gives the item itself, so it can be found again in Sent.
        if let name = chosen.itemIdentifier, let found = await model.library.item(name) {
            model.open(found)
            return
        }
        let isVideo = chosen.supportedContentTypes.contains { $0.conforms(to: .movie) }
        do {
            guard let copy = try await chosen.loadTransferable(type: PickedFile.self) else { throw SnapProblem.unreadable }
            model.open(picked: copy.file, name: chosen.itemIdentifier, isVideo: isVideo)
        } catch {
            model.problem = error.localizedDescription
        }
    }
}

/// A copy of what the system picker gave. The picker's own file disappears once it has been handed over.
private struct PickedFile: Transferable {
    var file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
    }

    private static func copy(_ file: URL) throws -> PickedFile {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Snap/Open/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: target)
        return PickedFile(file: target)
    }
}

// MARK: - Picture

private struct PictureView: View {
    var model: SnapModel
    @State private var isHolding = false
    @State private var dragStart: SnapEdit?

    var body: some View {
        let shown = isHolding || model.isShowingOriginal ? model.original ?? model.picture : model.picture
        ZStack {
            if let shown {
                GeometryReader { area in
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: area.size.width, height: area.size.height)
                        .contentShape(.rect)
                        .gesture(drag(in: area.size, picture: CGSize(width: shown.width, height: shown.height)))
                        .onLongPressGesture(minimumDuration: 0.25) {} onPressingChanged: { isHolding = $0 }
                }
            } else if model.item == nil {
                Text(model.hasLoaded ? "Take a photo or a clip, then come back here." : "").foregroundStyle(SnapTheme.secondary)
            }
            if let download = model.download {
                ProgressView(value: download) { Text("Getting it from iCloud…").font(.footnote) }
                    .padding(12)
                    .background(SnapTheme.panel.opacity(0.9), in: .rect(cornerRadius: 10))
                    .padding(40)
            } else if model.source == nil, model.item != nil, model.problem == nil {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.item?.label ?? "No picture")
        .accessibilityValue(model.edit.stockLook?.title ?? "No look")
        .accessibilityAdjustableAction { direction in
            if model.source != nil { model.step(direction == .increment ? 1 : -1) }
        }
    }

    private func drag(in area: CGSize, picture: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard model.panel == .shape, let source = model.source else { return }
                let start = dragStart ?? model.edit
                dragStart = start
                guard let crop = start.area(source.subjects), picture.width > 0, picture.height > 0 else { return }
                let scale = min(area.width / picture.width, area.height / picture.height)
                // The picture follows the finger, so the crop goes the other way.
                let offset = CGSize(width: -value.translation.width / (picture.width * scale) * crop.width,
                                    height: value.translation.height / (picture.height * scale) * crop.height)
                model.change(to: start.moved(by: offset, subjects: source.subjects), isDragging: true)
            }
            .onEnded { value in
                if dragStart != nil {
                    dragStart = nil
                    model.change(to: model.edit)
                } else if model.panel == .look, model.source != nil, abs(value.translation.width) > abs(value.translation.height),
                          abs(value.translation.width) > 40 {
                    model.step(value.translation.width < 0 ? 1 : -1)
                }
            }
    }
}

private struct Thumbnail: View {
    var item: LibraryItem
    var library: any SnapLibrary
    @State private var image: CGImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            SnapTheme.surface
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            if item.isVideo { Image(systemName: "video.fill").font(.caption2).padding(4).shadow(radius: 2) }
        }
        .frame(width: 60, height: 60)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: item.id) { image = await library.thumbnail(item, side: 180) }
    }
}

// MARK: - Look

private struct LookPanel: View {
    var model: SnapModel
    @State private var strength = 1.0

    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(SnapEdit.looks, id: \.self) { look in tile(look).id(look?.rawValue ?? "") }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .frame(height: 88)
                .onChange(of: model.edit.look, initial: true) { _, look in
                    withAnimation { scroll.scrollTo(look ?? "", anchor: .center) }
                }
            }
            HStack(spacing: 12) {
                Slider(value: $strength, in: 0...1) { Text("Strength") } onEditingChanged: { isEditing in
                    if !isEditing { change(isDragging: false) }
                }
                .onChange(of: strength) { if strength != model.edit.strength { change(isDragging: true) } }
                .onChange(of: model.edit.strength, initial: true) { strength = model.edit.strength }
                .disabled(model.edit.look == nil)
                Text(strength, format: .percent.precision(.fractionLength(0)))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(SnapTheme.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                    .accessibilityHidden(true)
                Toggle("Auto", isOn: Binding { model.edit.auto } set: { isOn in
                    var next = model.edit
                    next.auto = isOn
                    model.change(to: next)
                })
                .fixedSize()
                .font(.subheadline)
            }
            .padding(.horizontal, 16)
        }
    }

    private func change(isDragging: Bool) {
        var next = model.edit
        next.strength = strength
        model.change(to: next, isDragging: isDragging)
    }

    private func tile(_ look: StockLook?) -> some View {
        let isChosen = model.edit.stockLook == look
        return Button {
            var next = model.edit
            next.look = look?.rawValue
            model.change(to: next)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    SnapTheme.surface
                    if let tile = model.tiles[look?.rawValue ?? ""] {
                        Image(decorative: tile, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(width: 68, height: 64)
                .clipShape(.rect(cornerRadius: 8))
                .overlay { if isChosen { RoundedRectangle(cornerRadius: 8).strokeBorder(SnapTheme.accent, lineWidth: 2) } }
                Text(look?.title ?? "None")
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(isChosen ? SnapTheme.primary : SnapTheme.secondary)
                    .frame(width: 72)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(look?.title ?? "No look")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

// MARK: - Trim

private struct TrimPanel: View {
    var model: SnapModel

    var body: some View {
        if let duration = model.source?.duration?.seconds, duration > 0 {
            let kept = model.edit.kept(of: duration)
            VStack(spacing: 8) {
                GeometryReader { area in
                    let width = max(1, area.size.width - 2 * Self.handle)
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 8).fill(SnapTheme.surface)
                        RoundedRectangle(cornerRadius: 8)
                            .fill(SnapTheme.accent.opacity(0.25))
                            .frame(width: (kept.upperBound - kept.lowerBound) / duration * width + 2 * Self.handle)
                            .offset(x: kept.lowerBound / duration * width)
                        handle(isStart: true, kept: kept, duration: duration, width: width)
                        handle(isStart: false, kept: kept, duration: duration, width: width)
                    }
                    .coordinateSpace(.named("trim"))
                }
                .frame(height: 48)
                HStack {
                    Text("\(Self.time(kept.upperBound - kept.lowerBound)) of \(Self.time(duration))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(SnapTheme.secondary)
                    Spacer()
                    Toggle("Sound", isOn: Binding { !model.edit.isMuted } set: { isOn in
                        var next = model.edit
                        next.isMuted = !isOn
                        model.change(to: next)
                    })
                    .fixedSize()
                    .font(.subheadline)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private static let handle = 24.0

    private static func time(_ seconds: Double) -> String { "\(seconds.formatted(.number.precision(.fractionLength(1)))) s" }

    private func handle(isStart: Bool, kept: ClosedRange<Double>, duration: Double, width: Double) -> some View {
        let seconds = isStart ? kept.lowerBound : kept.upperBound
        func set(_ value: Double, isDragging: Bool) {
            let edit = model.edit
            let next = isStart ? edit.trimmed(start: value, duration: duration) : edit.trimmed(end: value, duration: duration)
            let shown = isStart ? next.kept(of: duration).lowerBound : next.kept(of: duration).upperBound
            model.change(to: next, isDragging: isDragging, at: shown)
        }
        func value(_ x: Double) -> Double { (x - (isStart ? 0.5 : 1.5) * Self.handle) / width * duration }
        return RoundedRectangle(cornerRadius: 8)
            .fill(SnapTheme.accent)
            .overlay { Capsule().fill(SnapTheme.accentInk).frame(width: 3, height: 18) }
            .frame(width: Self.handle, height: 48)
            // The handles stay slim, and a thumb still finds them.
            .contentShape(.rect.inset(by: -10))
            .offset(x: seconds / duration * width + (isStart ? 0 : Self.handle))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("trim"))
                .onChanged { set(value($0.location.x), isDragging: true) }
                .onEnded { set(value($0.location.x), isDragging: false) })
            .accessibilityElement()
            .accessibilityLabel(isStart ? "Start" : "End")
            .accessibilityValue(Self.time(seconds))
            .accessibilityAdjustableAction { set(seconds + ($0 == .increment ? 0.5 : -0.5), isDragging: false) }
    }
}
