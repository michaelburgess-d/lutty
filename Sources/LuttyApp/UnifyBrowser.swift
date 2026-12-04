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

    /// Selected Unify sources that are not in the open folder or the shown examples, such as files kept from
    /// a folder opened earlier. They still play in the video.
    var unifySelectionOutsideLibrary: [URL] {
        let library = Set(media + (showExamples ? examples : []))
        return unify.selection.filter { !library.contains($0) }
    }
}

struct UnifyBrowser: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @FocusState private var searchFocused: Bool

    var body: some View {
        let visible = workspace.unifyVisibleMedia
        VStack(spacing: 0) {
            toolbar(visible)
            if workspace.media.isEmpty && (workspace.examples.isEmpty || !workspace.showExamples) && unify.selection.isEmpty {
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
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            if request != 0 {
                searchFocused = true
                workspace.searchFocusRequest = 0
            }
        }
        .background {
            if workspace.awaitingCapture { SettingsCaptureProbe(workspace: workspace) }
        }
    }

    private func toolbar(_ visible: [URL]) -> some View {
        HStack(spacing: 10) {
            TextField("Search media", text: $unify.browserQuery)
                .focused($searchFocused)
                .frame(maxWidth: 220)
                .help("Show only files whose names contain this text. Focus Search moves here from anywhere on the tab.")
            LuttyPicker("Media kind", selection: $unify.browserKind,
                        choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
            Text(selectionSummary)
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .help(selectionSummary)
            otherFolders
            Spacer(minLength: 0)
            LuttyIconButton(title: "Add Visible in Order", systemImage: "checklist",
                            detail: "Add every file shown below that is not already in the video, in the order shown.",
                            shortcut: .selectVisible) {
                unify.add(visible)
            }
                .disabled(visible.allSatisfy(unify.contains))
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                            detail: "Remove every photo and video from the video, including any from other folders.",
                            shortcut: .clearSelection, action: unify.clear)
                .disabled(unify.selection.isEmpty)
        }
        .padding(12)
        .background(LuttyTheme.rail)
    }

    /// Files kept from folders opened earlier are not in the grid, so list them here where they can be removed.
    @ViewBuilder
    private var otherFolders: some View {
        let outside = workspace.unifySelectionOutsideLibrary
        if !outside.isEmpty {
            Menu {
                Section("Selected from other folders") {
                    ForEach(outside, id: \.self) { url in
                        Button("Remove \(url.lastPathComponent)") { unify.remove(url) }
                            .help(url.path)
                    }
                }
                Divider()
                Button(outside.count == 1 ? "Remove It" : "Remove All \(outside.count)") { unify.remove(outside) }
            } label: {
                Label("\(outside.count) from other folders", systemImage: "folder.badge.questionmark")
                    .font(LuttyTheme.secondaryFont)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(outside.count == 1
                  ? "1 selected file is from another folder. It still plays in the video. Choose it to remove it."
                  : "\(outside.count) selected files are from other folders. They still play in the video. Choose one to remove it.")
            .accessibilityLabel("\(outside.count) selected from other folders")
        }
    }

    private var selectionSummary: String {
        let stills = unify.stillCount
        let videos = unify.videoCount
        guard stills + videos > 0 else { return "Nothing selected" }
        var parts: [String] = []
        if stills > 0 { parts.append(UnifyFormat.count(stills, "photo")) }
        if videos > 0 { parts.append(UnifyFormat.count(videos, "video")) }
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
                                       position: unify.position(of: url), count: unify.selection.count,
                                       issue: unify.issues[url],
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
    let count: Int
    let issue: String?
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
                    .overlay(alignment: .bottomLeading) {
                        if issue != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                                .padding(4).background(.black.opacity(0.65), in: Circle()).padding(5)
                        }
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
        .accessibilityLabel("\(name), \(isVideo ? "video" : "photo")")
        .accessibilityValue(position.map { "Source \($0) of \(count) in the video" } ?? "Not in the video")
        .accessibilityHint(issue ?? (selected ? "Removes it from the video." : "Adds it to the end of the video."))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help([url.lastPathComponent, position.map { "Source \($0) of \(count). Click to remove it from the video." }
                ?? "Click to add it to the end of the video.", issue].compactMap { $0 }.joined(separator: "\n"))
        .task(id: posters.revision) { await load() }
    }
}

private struct UnifyPreview: View {
    @ObservedObject var unify: UnifyWorkspace

    /// The frame on screen belongs to an earlier storyboard or one that could not be updated.
    private var outOfDate: Bool { unify.plan == nil || unify.isStale }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if unify.showsDraft, unify.draftIsCurrent {
                    VideoPlayer(player: unify.player)
                        .accessibilityLabel("Draft playback")
                } else if let still = unify.still, !unify.selection.isEmpty {
                    Image(decorative: still, scale: 1).resizable().scaledToFit()
                        .opacity(outOfDate ? 0.4 : 1)
                        .accessibilityElement()
                        .accessibilityLabel(outOfDate ? "Storyboard frame, out of date"
                            : "Storyboard frame at \(UnifyFormat.duration(unify.inspectTime))")
                    if outOfDate {
                        placeholder.padding(12).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    } else if let error = unify.stillError {
                        problem(error).padding(12).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    }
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
                // The storyboard below says what to do; the preview only shows where the video will appear.
                Image(systemName: Page.unify.icon).font(.system(size: 30)).foregroundStyle(LuttyTheme.secondary)
                    .accessibilityLabel("Preview")
            case let .analyzing(done, total):
                ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 220)
                Text("Analyzing \(min(done + 1, total)) of \(total)…").foregroundStyle(LuttyTheme.secondary)
            case .planning:
                ProgressView().controlSize(.small)
                Text("Planning…").foregroundStyle(LuttyTheme.secondary)
            case .ready:
                if let error = unify.stillError { problem(error) } else { ProgressView().controlSize(.small) }
            case let .failed(message):
                problem(message)
            }
        }
    }

    private func problem(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 24)).foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text(message).multilineTextAlignment(.center).foregroundStyle(LuttyTheme.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Retry", systemImage: "arrow.clockwise",
                                detail: "Read the files and soundtrack again and rebuild the storyboard.", showsTitle: true) {
                    unify.retry()
                }
                if unify.soundtrackIssue != nil {
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark", showsTitle: true) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if let plan = unify.plan {
                let playing = unify.showsDraft && unify.playing
                LuttyIconButton(title: playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill",
                                detail: unify.draftIsCurrent || playing ? nil
                                    : "Render a half-size draft, then play it from the selected segment.",
                                shortcut: .playPause) {
                    unify.togglePlayback()
                }
                    .disabled(!unify.canTogglePlayback)
                Slider(value: Binding(get: { min(unify.inspectTime, plan.duration) }, set: { unify.scrub(to: $0) }),
                       in: 0...max(0.1, plan.duration)) {
                    Text("Storyboard time")
                }
                .labelsHidden()
                .disabled(unify.isStale)
                .accessibilityValue("\(UnifyFormat.duration(unify.inspectTime)) of \(UnifyFormat.duration(plan.duration))")
                Text("\(UnifyFormat.duration(unify.inspectTime)) / \(UnifyFormat.duration(plan.duration))")
                    .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
            } else {
                Spacer()
            }
            if case let .rendering(fraction) = unify.draft {
                ProgressView(value: fraction).frame(width: 60).accessibilityLabel("Draft progress")
            }
            if unify.draftIsCurrent {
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
            issueList
            if unify.selection.isEmpty {
                Text("Click photos and videos below in the order they should play.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) {
                            if let prepared = unify.prepared {
                                let hasEnd = prepared.plan.segments.contains { $0.kind == .end }
                                ForEach(prepared.plan.segments) { segment in
                                    // The end slot sits after the last photo or clip, before any end card.
                                    if segment.kind == .end, showsEndSlot { EndDropZone(unify: unify, beforeEndCard: true) }
                                    tile(segment, prepared: prepared)
                                }
                                if !hasEnd, showsEndSlot { EndDropZone(unify: unify, beforeEndCard: false) }
                            } else {
                                ForEach(Array(unify.selection.enumerated()), id: \.element) { index, url in
                                    provisionalTile(url, index: index)
                                }
                                if showsEndSlot { EndDropZone(unify: unify, beforeEndCard: unify.options.endCard != nil) }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                    .frame(height: 132)
                    .scrollIndicators(.automatic)
                    .opacity(unify.isStale ? 0.5 : 1)
                    // Keep the selected segment in view as the draft plays or the slider moves.
                    .onChange(of: unify.inspectedSegment) { _, index in
                        guard let index, unify.prepared != nil else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(index) }
                    }
                }
            }
        }
        .padding(.top, 8)
        .background(LuttyTheme.rail)
    }

    private var draggable: Bool { unify.options.order == .given }
    private var showsEndSlot: Bool { draggable && unify.selection.count > 1 }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("Storyboard").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                if let plan = unify.plan {
                    Text(planSummary(plan)).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .help(planSummary(plan))
                }
                if unify.isStale {
                    Text("Out of date").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(.yellow)
                        .help("The storyboard could not be updated. It shows the last plan that worked.")
                }
                Spacer(minLength: 0)
                if unify.options.order != .given, !unify.selection.isEmpty {
                    Text(unify.options.order == .date ? "Ordered by capture date." : "Shuffled.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                    Button("Use Selection Order") { unify.options.order = .given }
                        .buttonStyle(.link)
                        .font(LuttyTheme.secondaryFont)
                        .help("Play the files in the order you selected them, so they can be dragged into a new order.")
                }
            }
            if let warnings = unify.plan?.warnings, !warnings.isEmpty {
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    /// Files that could not be read or rendered, each with Retry and Remove.
    @ViewBuilder
    private var issueList: some View {
        let failing = unify.selection.filter { unify.issues[$0] != nil }
        if !failing.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(failing, id: \.self) { url in
                    let name = workspace.mediaTitle(url)
                    HStack(spacing: 6) {
                        Label(unify.issues[url] ?? "", systemImage: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(url.path)
                        Spacer(minLength: 0)
                        LuttyIconButton(title: "Retry \(name)", systemImage: "arrow.clockwise",
                                        detail: "Read the file again, for example after putting it back.") {
                            unify.retry(url)
                        }
                        LuttyIconButton(title: "Remove \(name) from the Video", systemImage: "minus.circle") {
                            unify.remove(url)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func planSummary(_ plan: UnifyPlan) -> String {
        var parts = [UnifyFormat.count(plan.segments.count, "segment"), UnifyFormat.duration(plan.duration),
                     "\(plan.width)×\(plan.height)", "\(plan.fps) fps", plan.hasAudio ? "audio" : "silent"]
        if let tempo = plan.tempo {
            parts.append(String(format: "%.0f BPM", tempo) + (plan.beatSynced ? " · cuts on beats" : ""))
        }
        return parts.joined(separator: " · ")
    }

    private func sourceURL(_ segment: UnifyPlan.Segment, _ prepared: UnifyWorkspace.Prepared) -> URL? {
        segment.item.flatMap { prepared.keys.indices.contains($0) ? prepared.keys[$0].url : nil }
    }

    private func tile(_ segment: UnifyPlan.Segment, prepared: UnifyWorkspace.Prepared) -> some View {
        let url = sourceURL(segment, prepared)
        let selected = unify.inspectedSegment == segment.index
        let issue = url.flatMap { unify.issues[$0] }
        let aspect = Double(prepared.plan.width) / Double(max(1, prepared.plan.height))
        let count = prepared.plan.segments.count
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
                    if issue != nil {
                        Color.black.opacity(0.45)
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(.yellow)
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
        .accessibilityLabel(accessibilityName(segment, url: url, count: count))
        .accessibilityValue(details(segment).joined(separator: ". "))
        .accessibilityHint(issue ?? (unify.showsDraft ? "Plays the draft from here." : "Shows this segment in the preview."))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(tooltip(segment, url: url, count: count, issue: issue))
        .id(segment.index)
        .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
    }

    private func provisionalTile(_ url: URL, index: Int) -> some View {
        let issue = unify.issues[url]
        let kind = GradeEngine.isVideo(url) ? "Video" : "Photo"
        return VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Color.black
                if let poster = workspace.posters.images[url] {
                    Image(decorative: poster, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo").foregroundStyle(.secondary)
                }
                if issue != nil {
                    Color.black.opacity(0.45)
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(.yellow)
                }
            }
            .frame(width: 124, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .topLeading) {
                Text((index + 1).formatted()).font(.system(size: 11, weight: .bold)).padding(3)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3)).padding(3)
            }
            Text(workspace.mediaTitle(url)).font(.system(size: 11)).lineLimit(1)
            Text(issue == nil ? kind : "Could not be read").font(.system(size: 11))
                .foregroundStyle(issue == nil ? LuttyTheme.secondary : .yellow)
        }
        .frame(width: 124, alignment: .leading)
        .padding(5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Source \(index + 1) of \(unify.selection.count), \(workspace.mediaTitle(url)), \(kind.lowercased())")
        .accessibilityValue(issue ?? "")
        .help([url.path, "Source \(index + 1) of \(unify.selection.count)", issue].compactMap { $0 }.joined(separator: "\n"))
        .modifier(SourceReordering(url: url, unify: unify, enabled: draggable))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url, allowsUnregistered: true) }
    }

    /// The badge shows the source number, matching the numbers in the picker below, rather than the timeline
    /// position, which title cards and date or shuffled order make different. Cards show only their symbol.
    @ViewBuilder
    private func badges(_ segment: UnifyPlan.Segment) -> some View {
        HStack(spacing: 3) {
            if let item = segment.item {
                Text((item + 1).formatted()).font(.system(size: 10, weight: .bold))
            }
            Image(systemName: symbol(segment.kind)).font(.system(size: 9))
            if segment.comparison != nil {
                Image(systemName: UnifyStyle.beforeAfter.icon).font(.system(size: 9))
            }
            if let beats = segment.beats {
                Text("♪\(beats)").font(.system(size: 10, weight: .semibold))
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
        .padding(3)
        .accessibilityHidden(true)
    }

    private func caption(_ segment: UnifyPlan.Segment) -> String {
        if let card = segment.card { return card.title }
        var text = segment.lookTitle
        if segment.index > 0, segment.transition != .cut { text += " · " + segment.transition.title }
        return text
    }

    private func kindName(_ kind: UnifyPlan.Segment.Kind) -> String {
        switch kind {
        case .title: "title card"
        case .photo: "photo"
        case .clip: "video"
        case .end: "end card"
        }
    }

    private func name(_ segment: UnifyPlan.Segment, url: URL?) -> String {
        url.map { workspace.mediaTitle($0) } ?? segment.card?.title ?? kindName(segment.kind).capitalized
    }

    private func accessibilityName(_ segment: UnifyPlan.Segment, url: URL?, count: Int) -> String {
        var parts = ["Shot \(segment.index + 1) of \(count)", kindName(segment.kind)]
        if let item = segment.item { parts[1] += " \(item + 1)" }
        parts.append(name(segment, url: url))
        return parts.joined(separator: ", ")
    }

    /// Full names that the caption may truncate: timing, look, incoming transition and features.
    private func details(_ segment: UnifyPlan.Segment) -> [String] {
        var lines = ["Starts at \(UnifyFormat.duration(segment.start)), lasts \(UnifyFormat.seconds(segment.duration))"]
        if segment.card == nil { lines.append("Look: \(segment.lookTitle)") }
        if segment.index > 0 {
            lines.append(segment.transition == .cut ? "Cuts in"
                         : "\(segment.transition.title) in over \(UnifyFormat.seconds(segment.transitionSeconds))")
        }
        if segment.comparison != nil { lines.append("Before / After wipe") }
        if let beats = segment.beats { lines.append(UnifyFormat.count(beats, "beat")) }
        return lines
    }

    private func tooltip(_ segment: UnifyPlan.Segment, url: URL?, count: Int, issue: String?) -> String {
        var heading = name(segment, url: url)
        if let item = segment.item { heading += " · source \(item + 1)" }
        heading += " · shot \(segment.index + 1) of \(count)"
        var lines = [heading] + details(segment)
        if let card = segment.card, let subtitle = card.subtitle { lines.insert(subtitle, at: 1) }
        if let url, url.lastPathComponent != name(segment, url: url) { lines.append(url.path) }
        if let issue { lines.append(issue) }
        return lines.joined(separator: "\n")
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

/// Drag a storyboard source onto another to take its place; the menu and VoiceOver actions offer the same moves.
private struct SourceReordering: ViewModifier {
    let url: URL?
    @ObservedObject var unify: UnifyWorkspace
    let enabled: Bool
    @StateObject private var drop = UnifyDropTarget()

    func body(content: Content) -> some View {
        if let url {
            let first = unify.selection.first == url
            let last = unify.selection.last == url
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
                    Button("Move to Start") { unify.move(url, by: -unify.selection.count) }
                        .disabled(!enabled || first)
                    Button("Move Earlier") { unify.move(url, by: -1) }
                        .disabled(!enabled || first)
                    Button("Move Later") { unify.move(url, by: 1) }
                        .disabled(!enabled || last)
                    Button("Move to End") { unify.move(url, before: nil) }
                        .disabled(!enabled || last)
                    if !enabled {
                        Button("Use Selection Order to Reorder") { unify.options.order = .given }
                    }
                    Divider()
                    if unify.issues[url] != nil {
                        Button("Retry Reading File") { unify.retry(url) }
                    }
                    Button("Remove from Video") { unify.remove(url) }
                }
                .accessibilityActions {
                    if enabled, !first {
                        Button("Move Earlier") { unify.move(url, by: -1) }
                    }
                    if enabled, !last {
                        Button("Move Later") { unify.move(url, by: 1) }
                    }
                    if unify.issues[url] != nil {
                        Button("Retry Reading File") { unify.retry(url) }
                    }
                    Button("Remove from Video") { unify.remove(url) }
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

/// A slot after the last photo or clip: dropping a source here makes it play last, before any end card.
private struct EndDropZone: View {
    @ObservedObject var unify: UnifyWorkspace
    let beforeEndCard: Bool
    @StateObject private var drop = UnifyDropTarget()

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.right.to.line").font(.system(size: 16))
            Text("Drop Here to Play Last").font(.system(size: 11)).multilineTextAlignment(.center)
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
        .help(beforeEndCard ? "Drop a photo or video here to play it last, just before the end card."
              : "Drop a photo or video here to play it last.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("End of the storyboard")
        .accessibilityHint("Drag a photo or video here to play it last. Each tile also has a Move to End action.")
    }
}
