import AVFoundation
import CoreImage
import LuttyComposite
import LuttyCore
import LuttyWorkflow
import SwiftUI

struct VideoCoverPanel: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var draft = ValueBox<CompositeCover?>(nil)

    private var covers: [VideoCover] { workspace.grade.timeline.covers }

    var body: some View {
        LuttyDisclosure("Remove Regions", id: "video.covers", systemImage: "rectangle.dashed",
                        detail: covers.isEmpty ? nil : String(covers.count)) {
            LuttyRowNote("Draw on the original video before cropping. Audio stays unchanged. Review the finished video before sharing.")
            Button("Draw Cover on Original…") {
                workspace.stopTransport()
                let time = workspace.currentStabilisationSourceTime()?.seconds ?? 0
                let end = min(workspace.sourceDuration, time + 3)
                draft.value = CompositeCover(sourceID: "video", start: max(0, min(time, end - 0.001)), end: end,
                                             rect: .init(x: 0.65, y: 0.05, width: 0.3, height: 0.15))
            }
            .disabled(workspace.showingTimelineGap || workspace.sourceDuration <= 0)
            ForEach(covers) { cover in
                HStack {
                    Button(String(format: "%@ · %.2f–%.2f s", cover.style == .blur ? "Blur" : "Solid", cover.start, cover.end)) {
                        workspace.stopTransport()
                        draft.value = cover.editable
                    }
                    Spacer()
                    Menu(cover.enabled ? "On" : "Off") {
                        Button(cover.enabled ? "Bypass" : "Enable") {
                            var copy = cover
                            copy.enabled.toggle()
                            save(copy)
                        }
                        Button("Duplicate") {
                            var copy = cover
                            copy.id = UUID().uuidString
                            save(copy)
                        }
                        Button("Delete", role: .destructive) { commit(covers.filter { $0.id != cover.id }) }
                    }
                }
            }
        }
        .sheet(item: $draft.value) { item in
            if let url = workspace.selection {
                VideoRegionEditor(cover: item, time: item.start,
                                  url: URL(fileURLWithPath: VirtualCopyKey.sourcePath(of: url.path)),
                                  duration: workspace.sourceDuration) { edited in
                    if workspace.selection == url { save(VideoCover(edited)) }
                }
            }
        }
        .onChange(of: workspace.selection) { _, _ in draft.value = nil }
    }

    private func save(_ cover: VideoCover) {
        var updated = covers
        if let index = updated.firstIndex(where: { $0.id == cover.id }) { updated[index] = cover }
        else { updated.append(cover) }
        commit(updated)
    }

    private func commit(_ updated: [VideoCover]) {
        guard updated != covers else { return }
        var next = workspace.grade
        next.timeline.covers = updated
        workspace.edit("Remove Regions", scope: .timeline, grade: next, leavesTimedItems: true)
        workspace.requestViewerRedraw()
    }
}

private struct VideoRegionEditor: View {
    @StateObject private var ui: Editing
    let duration: Double
    let url: URL
    let apply: (CompositeCover) -> Void
    @Environment(\.dismiss) private var dismiss

    @MainActor private final class Editing: ObservableObject {
        @Published var cover: CompositeCover
        @Published var time: Double
        @Published var frame: CGImage?
        @Published var message: String?
        @Published var tracking: Task<Void, Never>?
        @Published var drawing: CompositeRect?
        @Published var keyframing = false

        init(_ cover: CompositeCover, _ time: Double) {
            self.cover = cover
            self.time = time
            keyframing = cover.points.count > 1
        }
    }

    init(cover: CompositeCover, time: Double, url: URL, duration: Double, apply: @escaping (CompositeCover) -> Void) {
        _ui = StateObject(wrappedValue: Editing(cover, time))
        self.duration = duration
        self.url = url
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove Regions · Original recording").font(.headline)
            Text("Drag inside to move, near the lower right to resize, or outside to redraw. Times use original seconds.")
            Group {
                if let frame = ui.frame {
                    Image(decorative: preview(frame), scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .overlay { canvas }
                } else { Text("No frame at this time") }
            }
            .frame(width: 680, height: 380)
            .task(id: ui.time) {
                ui.frame = nil
                guard ui.time >= 0, ui.time.isFinite else { return }
                do {
                    let generator = CompositeCover.generator(url)
                    let result = try await generator.image(at: TimelineEdits.roundedTime(ui.time))
                    if !Task.isCancelled { ui.frame = result.image }
                } catch { if !Task.isCancelled { ui.message = FailureText.plainReason(for: error) } }
            }
            HStack {
                TextField("Start", value: $ui.cover.start, format: .number)
                TextField("End", value: $ui.cover.end, format: .number)
                TextField("Frame", value: $ui.time, format: .number)
                Picker("Cover", selection: $ui.cover.style) {
                    Text("Solid").tag(CompositeCover.Style.solid)
                    Text("Blur").tag(CompositeCover.Style.blur)
                }
            }
            if ui.cover.style == .blur { Text("Blurred text may still be readable. Use a solid cover for sensitive information.") }
            if !valid { Text("Choose a positive interval within the original video.").foregroundStyle(.secondary) }
            if valid {
                Slider(value: $ui.time, in: 0...duration)
                    .accessibilityLabel("Frame in original recording")
            }
            HStack {
                Toggle("Add keyframes", isOn: $ui.keyframing)
                    .disabled(ui.cover.points.count > 1)
                Button("Make Static") {
                    ui.cover.points = [.init(seconds: ui.cover.start, rect: ui.cover.rect(at: ui.time))]
                    ui.keyframing = false
                }
                Button("Track from Here") { track() }
                    .disabled(!valid || ui.time >= ui.cover.end || ui.time < ui.cover.start || ui.frame == nil)
                Text("Replaces later keyframes. Review all movement.")
            }
            .disabled(ui.tracking != nil)
            if let message = ui.message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                if ui.tracking != nil {
                    ProgressView().controlSize(.small)
                    Button("Stop Tracking") { ui.tracking?.cancel() }
                }
                Button("Apply") { apply(ui.cover); dismiss() }
                    .disabled(!valid || ui.tracking != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear { ui.keyframing = ui.cover.points.count > 1 }
        .onDisappear { ui.tracking?.cancel() }
        .onChange(of: ui.cover.start) { _, value in ui.time = max(0, value) }
    }

    private var valid: Bool {
        ui.cover.end <= duration && (try? VideoCover.validate([VideoCover(ui.cover)])) != nil
    }

    private func preview(_ frame: CGImage) -> CGImage {
        var draft = ui.cover
        if let drawing = ui.drawing { draft.points = [.init(seconds: ui.time, rect: drawing)] }
        // Show the proposed region even when editing a bypassed cover.
        draft.enabled = true
        let source = CIImage(cgImage: frame)
        let result = VideoCover.applying([VideoCover(draft)], to: source, at: ui.time)
        return SharedCIContexts.working.createCGImage(result, from: source.extent) ?? frame
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let box = ui.drawing ?? ui.cover.rect(at: ui.time)
            ZStack(alignment: .topLeading) {
                Color.clear
                Rectangle().stroke(LuttyTheme.accent, lineWidth: 2)
                    .frame(width: box.width * size.width, height: box.height * size.height)
                    .offset(x: box.x * size.width, y: box.y * size.height)
            }
            .opacity(ui.time >= ui.cover.start && ui.time < ui.cover.end ? 1 : 0)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                let initial = ui.cover.rect(at: ui.time)
                let frame = CGRect(x: initial.x * size.width, y: initial.y * size.height,
                                   width: initial.width * size.width, height: initial.height * size.height)
                let start = drag.startLocation
                if abs(start.x - frame.maxX) <= 10 && abs(start.y - frame.maxY) <= 10 {
                    var resized = initial
                    resized.width = min(1 - initial.x, max(0.005, initial.width + drag.translation.width / size.width))
                    resized.height = min(1 - initial.y, max(0.005, initial.height + drag.translation.height / size.height))
                    ui.drawing = resized
                    return
                }
                if frame.contains(start) {
                    var moved = initial
                    moved.x = max(0, min(1 - initial.width, initial.x + drag.translation.width / size.width))
                    moved.y = max(0, min(1 - initial.height, initial.y + drag.translation.height / size.height))
                    ui.drawing = moved
                    return
                }
                let rect = CGRect(x: min(drag.startLocation.x, drag.location.x), y: min(drag.startLocation.y, drag.location.y),
                                  width: abs(drag.translation.width), height: abs(drag.translation.height))
                    .intersection(CGRect(origin: .zero, size: size))
                guard !rect.isEmpty else { return }
                ui.drawing = CompositeRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                        width: rect.width / size.width, height: rect.height / size.height)
            }.onEnded { _ in
                defer { ui.drawing = nil }
                guard let drawing = ui.drawing else { return }
                if ui.keyframing { ui.cover.place(drawing, at: ui.time) }
                else { ui.cover.points = [.init(seconds: ui.cover.start, rect: drawing)] }
            })
            .allowsHitTesting(ui.tracking == nil && ui.time >= ui.cover.start && ui.time < ui.cover.end)
        }
    }

    private func track() {
        let original = ui.cover
        let start = ui.time
        ui.message = nil
        ui.tracking = Task {
            defer { ui.tracking = nil }
            do {
                let result = try await original.tracked(url: url, from: start)
                guard !Task.isCancelled, original == ui.cover else { return }
                ui.cover = result.cover
                ui.keyframing = true
                if let review = result.reviewFrom {
                    ui.time = review
                    ui.message = "Tracking lost here. The last box stays in place. Draw a correction and track again."
                } else { ui.message = "Review the track and redraw any incorrect boxes." }
            } catch { if !Task.isCancelled { ui.message = FailureText.plainReason(for: error) } }
        }
    }
}
