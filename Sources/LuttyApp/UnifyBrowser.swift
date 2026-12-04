import AVKit
import LuttyCore
import SwiftUI

extension Workspace {
    /// Library media (and examples while they are shown) that match the Unify browser filters.
    var unifyVisibleMedia: [URL] {
        let candidates = media + (showExamples ? examples.filter { !media.contains($0) } : [])
        let kind = unify.browserKind
        let query = unify.browserQuery
        return candidates.filter { url in
            (kind == .all || (kind == .video) == GradeEngine.isVideo(url)) &&
                (query.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(query))
        }
    }
}

struct UnifyBrowser: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        let visible = workspace.unifyVisibleMedia
        VStack(spacing: 0) {
            toolbar(visible)
            if workspace.media.isEmpty && (workspace.examples.isEmpty || !workspace.showExamples) {
                emptyLibrary
            } else {
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        // Nothing selected: keep the preview and storyboard compact so the picker gets the room.
                        UnifyPreview(unify: unify)
                            .frame(height: unify.selection.isEmpty
                                ? min(max(120, geometry.size.height * 0.22), 200)
                                : max(180, geometry.size.height * 0.44))
                        UnifyStoryboard(workspace: workspace, unify: unify)
                        Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                        picker(visible)
                    }
                }
            }
        }
        .background(LuttyTheme.canvas)
        .background {
            if workspace.awaitingCapture { SettingsCaptureProbe(workspace: workspace) }
        }
    }

    private func toolbar(_ visible: [URL]) -> some View {
        HStack(spacing: 10) {
            TextField("Search media", text: $unify.browserQuery)
                .frame(maxWidth: 220)
            LuttyPicker("Media kind", selection: $unify.browserKind,
                        choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
            Text(selectionSummary)
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .help(selectionSummary)
            Spacer(minLength: 0)
            LuttyIconButton(title: "Add Visible in Order", systemImage: "checklist", shortcut: .selectVisible) {
                unify.add(visible)
            }
                .disabled(visible.allSatisfy(unify.contains))
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark", shortcut: .clearSelection, action: unify.clear)
                .disabled(unify.selection.isEmpty)
        }
        .padding(12)
        .background(LuttyTheme.rail)
    }

    private var selectionSummary: String {
        let stills = unify.stillCount
        let videos = unify.videoCount
        guard stills + videos > 0 else { return "Nothing selected" }
        var parts: [String] = []
        if stills > 0 { parts.append(stills == 1 ? "1 photo" : "\(stills) photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
        return parts.joined(separator: " and ") + " selected"
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: Page.unify.icon).font(.system(size: 34)).accessibilityHidden(true)
            Text("Open a folder of photos and videos to make a Unify video.")
                .foregroundStyle(LuttyTheme.secondary)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, showsTitle: true,
                                action: workspace.openFolder)
                LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon, shortcut: .mediaTab, showsTitle: true) {
                    workspace.page = .media
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func picker(_ visible: [URL]) -> some View {
        if visible.isEmpty {
            ContentUnavailableView("No Matching Media", systemImage: "photo.on.rectangle.angled")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 150), spacing: 10)], spacing: 10) {
                    ForEach(visible, id: \.self) { url in
                        UnifyMediaTile(url: url, name: workspace.mediaTitle(url), posters: workspace.posters,
                                       position: unify.position(of: url),
                                       load: { await workspace.loadMediaThumbnail(url) }) {
                            unify.toggle(url)
                        }
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct UnifyMediaTile: View {
    let url: URL
    let name: String
    let posters: MediaPosters
    let position: Int?
    let load: () async -> Void
    let action: () -> Void

    var body: some View {
        let isVideo = GradeEngine.isVideo(url)
        let selected = position != nil
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Rectangle().fill(.black.opacity(0.7))
                    .aspectRatio(1.4, contentMode: .fit)
                    .overlay {
                        if let poster = posters.images[url] {
                            Image(decorative: poster, scale: 1).resizable().scaledToFit()
                        } else {
                            Image(systemName: isVideo ? "film" : "photo").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(alignment: .topTrailing) {
                        Group {
                            if let position {
                                Text(position.formatted()).font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(.black)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .background(LuttyTheme.accent, in: Capsule())
                            } else {
                                Image(systemName: "circle").font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .background(Color.black.opacity(0.65), in: Circle())
                            }
                        }
                        .padding(5)
                    }
                Label(name, systemImage: isVideo ? "film" : "photo").lineLimit(1)
                    .font(LuttyTheme.secondaryFont)
            }
            .padding(5)
            .background(selected ? Color.accentColor.opacity(0.19) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(position.map { "Number \($0) in the Unify video" } ?? "Not included")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(url.lastPathComponent)
        .task(id: posters.revision) { await load() }
    }
}

private struct UnifyPreview: View {
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if unify.showsDraft, unify.draft == .ready {
                    VideoPlayer(player: unify.player)
                        .accessibilityLabel("Draft playback")
                } else if let still = unify.still, unify.plan != nil {
                    Image(decorative: still, scale: 1).resizable().scaledToFit()
                        .accessibilityLabel("Storyboard frame at \(UnifyFormat.duration(unify.inspectTime))")
                } else {
                    placeholder
                }
            }
            .clipped()
            controls
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        VStack(spacing: 10) {
            switch unify.status {
            case .empty:
                Image(systemName: Page.unify.icon).font(.system(size: 30)).accessibilityHidden(true)
                Text("Choose photos and videos below, then pick a style.").foregroundStyle(LuttyTheme.secondary)
            case let .analyzing(done, total):
                ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 220)
                Text("Analyzing \(min(done + 1, total)) of \(total)…").foregroundStyle(LuttyTheme.secondary)
            case .planning:
                ProgressView().controlSize(.small)
                Text("Planning…").foregroundStyle(LuttyTheme.secondary)
            case .ready:
                ProgressView().controlSize(.small)
            case let .failed(message):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 24)).foregroundStyle(.yellow)
                    .accessibilityHidden(true)
                Text(message).multilineTextAlignment(.center).foregroundStyle(LuttyTheme.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if let plan = unify.plan {
                Slider(value: Binding(get: { unify.inspectTime }, set: { unify.inspect(time: $0) }),
                       in: 0...max(0.1, plan.duration)) {
                    Text("Storyboard time")
                }
                .labelsHidden()
                .disabled(unify.showsDraft)
                Text("\(UnifyFormat.duration(unify.inspectTime)) / \(UnifyFormat.duration(plan.duration))")
                    .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize()
            } else {
                Spacer()
            }
            if unify.draft == .ready {
                LuttySegments(title: "Preview", selection: $unify.showsDraft,
                              choices: [.init(false, "Frame"), .init(true, "Draft")]) { $0 ? "play.rectangle" : "photo" }
                    .frame(width: 92)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(LuttyTheme.rail)
    }
}

private struct UnifyStoryboard: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if unify.selection.isEmpty {
                Text("Click photos and videos below in the order they should play. They appear here as the storyboard.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        if let prepared = unify.prepared {
                            ForEach(prepared.plan.segments) { segment in
                                tile(segment, prepared: prepared)
                            }
                        } else {
                            ForEach(Array(unify.selection.enumerated()), id: \.element) { index, url in
                                provisionalTile(url, index: index)
                            }
                        }
                        if draggable, unify.selection.count > 1 {
                            EndDropZone(unify: unify)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
                .frame(height: 132)
                .scrollIndicators(.automatic)
            }
        }
        .padding(.top, 8)
        .background(LuttyTheme.rail)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("Storyboard").font(LuttyTheme.sectionFont)
                if let plan = unify.plan {
                    Text(planSummary(plan)).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if unify.options.order != .given, !unify.selection.isEmpty {
                    Text("Ordered by \(unify.options.order == .date ? "capture date" : "shuffle"). Choose As Selected to drag.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                }
            }
            if let warnings = unify.plan?.warnings, !warnings.isEmpty {
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.yellow)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func planSummary(_ plan: UnifyPlan) -> String {
        var parts = ["\(plan.segments.count) segments", UnifyFormat.duration(plan.duration), "\(plan.width)×\(plan.height)",
                     "\(plan.fps) fps", plan.hasAudio ? "audio" : "silent"]
        if let tempo = plan.tempo {
            parts.append(String(format: "%.0f BPM", tempo) + (plan.beatSynced ? " · cuts on beats" : ""))
        }
        return parts.joined(separator: " · ")
    }

    private var draggable: Bool { unify.options.order == .given }

    private func tile(_ segment: UnifyPlan.Segment, prepared: UnifyWorkspace.Prepared) -> some View {
        let url = segment.item.flatMap { prepared.keys.indices.contains($0) ? prepared.keys[$0].url : nil }
        let selected = unify.inspectedSegment == segment.index
        let aspect = Double(prepared.plan.width) / Double(max(1, prepared.plan.height))
        return Button { unify.inspect(segment: segment.index) } label: {
            VStack(alignment: .leading, spacing: 3) {
                ZStack {
                    Color.black
                    if let thumbnail = unify.thumbnails[segment.index] {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                    } else if let url, let poster = workspace.posters.images[url] {
                        Image(decorative: poster, scale: 1).resizable().scaledToFit().opacity(0.5)
                    } else {
                        Image(systemName: symbol(segment.kind)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 70 * aspect, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .topLeading) { badges(segment) }
                Text("\(UnifyFormat.duration(segment.start)) · \(UnifyFormat.seconds(segment.duration))")
                    .font(.system(size: 11).monospacedDigit())
                Text(caption(segment)).font(.system(size: 11)).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
            }
            .frame(width: max(70 * aspect, 96), alignment: .leading)
            .padding(5)
            .background(selected ? Color.accentColor.opacity(0.19) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Segment \(segment.index + 1), \(segment.kind.rawValue), \(caption(segment))")
        .accessibilityValue("Starts at \(UnifyFormat.duration(segment.start)), lasts \(UnifyFormat.seconds(segment.duration))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(url?.lastPathComponent ?? segment.card?.title ?? segment.kind.rawValue.capitalized)
        .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
    }

    private func provisionalTile(_ url: URL, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Color.black
                if let poster = workspace.posters.images[url] {
                    Image(decorative: poster, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo").foregroundStyle(.secondary)
                }
            }
            .frame(width: 124, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .topLeading) {
                Text((index + 1).formatted()).font(.system(size: 11, weight: .bold)).padding(3)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3)).padding(3)
            }
            Text(workspace.mediaTitle(url)).font(.system(size: 11)).lineLimit(1)
            Text(GradeEngine.isVideo(url) ? "Video" : "Photo").font(.system(size: 11)).foregroundStyle(LuttyTheme.secondary)
        }
        .frame(width: 124, alignment: .leading)
        .padding(5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
        .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url, allowsUnregistered: true) }
    }

    @ViewBuilder
    private func badges(_ segment: UnifyPlan.Segment) -> some View {
        HStack(spacing: 3) {
            Text((segment.index + 1).formatted()).font(.system(size: 10, weight: .bold))
            Image(systemName: symbol(segment.kind)).font(.system(size: 9))
            if segment.comparison != nil {
                Image(systemName: UnifyStyle.beforeAfter.icon).font(.system(size: 9)).accessibilityLabel("Before and after")
            }
            if let beats = segment.beats {
                Text("♪\(beats)").font(.system(size: 10, weight: .semibold)).accessibilityLabel("\(beats) beats")
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
        .padding(3)
    }

    private func caption(_ segment: UnifyPlan.Segment) -> String {
        if let card = segment.card { return card.title }
        var text = segment.lookTitle
        if segment.index > 0, segment.transition != .cut { text += " · " + segment.transition.title }
        return text
    }

    private func symbol(_ kind: UnifyPlan.Segment.Kind) -> String {
        switch kind {
        case .title: "textformat"
        case .photo: "photo"
        case .clip: "film"
        case .end: "flag.checkered"
        }
    }
}

/// Drag a storyboard source onto another to take its place; the menu offers the same moves.
private struct SourceReordering: ViewModifier {
    let url: URL?
    @ObservedObject var unify: UnifyWorkspace
    let enabled: Bool
    @StateObject private var drop = UnifyDropTarget()

    func body(content: Content) -> some View {
        if let url {
            content
                .overlay {
                    if drop.targeted {
                        RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.18))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 2.5) }
                            .allowsHitTesting(false)
                    }
                }
                .draggable(url.path) {
                    Label(url.lastPathComponent, systemImage: GradeEngine.isVideo(url) ? "film" : "photo")
                        .padding(6)
                }
                .dropDestination(for: String.self) { paths, _ in
                    drop.targeted = false
                    guard enabled, let path = paths.first,
                          let dragged = unify.selection.first(where: { $0.path == path }) else { return false }
                    unify.move(dragged, onto: url)
                    return true
                } isTargeted: { drop.targeted = enabled && $0 }
                .contextMenu {
                    Button("Move Earlier") { unify.move(url, by: -1) }
                        .disabled(!enabled || unify.selection.first == url)
                    Button("Move Later") { unify.move(url, by: 1) }
                        .disabled(!enabled || unify.selection.last == url)
                    Button("Move to End") { unify.move(url, before: nil) }
                        .disabled(!enabled || unify.selection.last == url)
                    Divider()
                    Button("Remove from Unify") { unify.remove(url) }
                }
        } else {
            content
        }
    }
}

/// Whether a drag is over a storyboard drop target, for its highlight.
private final class UnifyDropTarget: ObservableObject {
    @Published var targeted = false
}

/// A slot after the last storyboard tile: dropping a source here makes it play last.
private struct EndDropZone: View {
    @ObservedObject var unify: UnifyWorkspace
    @StateObject private var drop = UnifyDropTarget()

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.right.to.line").font(.system(size: 16))
            Text("Drop to Play Last").font(.system(size: 11)).multilineTextAlignment(.center)
        }
        .foregroundStyle(drop.targeted ? Color.accentColor : LuttyTheme.secondary)
        .frame(width: 84, height: 104)
        .background(drop.targeted ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(drop.targeted ? Color.accentColor : LuttyTheme.secondary.opacity(0.5),
                              style: StrokeStyle(lineWidth: drop.targeted ? 2.5 : 1, dash: drop.targeted ? [] : [4, 3]))
        }
        .dropDestination(for: String.self) { paths, _ in
            drop.targeted = false
            guard let path = paths.first, let dragged = unify.selection.first(where: { $0.path == path }) else { return false }
            unify.move(dragged, before: nil)
            return true
        } isTargeted: { drop.targeted = $0 }
        .accessibilityLabel("Drop here to play last")
    }
}
