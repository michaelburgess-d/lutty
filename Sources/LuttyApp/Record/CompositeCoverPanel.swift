import AVFoundation
import LuttyComposite
import LuttyCore
import SwiftUI

struct CompositeCoverPanel: View {
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var draft = ValueBox<CompositeCover?>(nil)

    var body: some View {
        let sources = composite.project.sources.filter { $0.role.isVisual && !$0.isStillImage }
        if !sources.isEmpty {
            LuttyDisclosure("Remove Regions", id: "record.composite.regions.covers", level: .group) {
                LuttyRowNote("The editor shows the original recording, including hidden participants. Covers leave audio unchanged. Review the finished video before sharing.")
                Menu("Draw Cover on Original…") {
                    ForEach(sources) { source in
                        Button(source.label ?? source.id) {
                            composite.pause()
                            let sample = composite.plan?.clock.sampleTime(for: SourceSlotID(source.id),
                                at: TimelineEdits.roundedTime(composite.currentTime))
                            let time = max(0, sample?.sourceTime.seconds ?? 0)
                            draft.value = CompositeCover(sourceID: source.id, start: time, end: time + 3,
                                rect: CompositeRect(x: 0.65, y: 0.05, width: 0.3, height: 0.15))
                        }
                    }
                }
                ForEach(composite.project.covers) { cover in
                    HStack {
                        Button(String(format: "%@ · %.2f–%.2f s", cover.sourceID, cover.start, cover.end)) {
                            composite.pause()
                            draft.value = cover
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
                            Button("Delete", role: .destructive) {
                                commit(composite.project.covers.filter { $0.id != cover.id })
                            }
                        }
                    }
                }
            }
            .sheet(item: $draft.value) { item in
                if let source = composite.project.source(forID: item.sourceID) {
                    CoverEditor(cover: item, time: item.start, url: source.resolvedURL(relativeTo: composite.baseDirectory),
                                apply: save)
                }
            }
        }
    }

    private func save(_ cover: CompositeCover) {
        var covers = composite.project.covers
        if let index = covers.firstIndex(where: { $0.id == cover.id }) {
            covers[index] = cover
        } else { covers.append(cover) }
        commit(covers)
    }

    private func commit(_ covers: [CompositeCover]) {
        guard covers != composite.project.covers else { return }
        composite.commit("Remove Regions") { $0.covers = covers }
        composite.emitAutomationStep("Remove Regions", change: .covers(covers))
    }
}

private struct CoverEditor: View {
    @StateObject private var ui: Editing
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

    init(cover: CompositeCover, time: Double, url: URL, apply: @escaping (CompositeCover) -> Void) {
        _ui = StateObject(wrappedValue: Editing(cover, time))
        self.url = url
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove Regions · Original recording").font(.headline)
            Text("Drag inside to move, near the lower right to resize, or outside to redraw. Times use original seconds.")
            Group {
                if let frame = ui.frame {
                    Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .overlay { canvas }
                } else { Text("No frame at this time") }
            }
            .frame(width: 680, height: 380)
            .task(id: ui.time) {
                ui.frame = nil
                guard ui.time >= 0, ui.time.isFinite else { return }
                do {
                    let result = try await CompositeCover.generator(url).image(at: TimelineEdits.roundedTime(ui.time))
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
            if ui.cover.style == .blur { Text("Blurred text may still be readable.") }
            if ui.cover.end > ui.cover.start && ui.cover.start >= 0 {
                Slider(value: $ui.time, in: ui.cover.start...ui.cover.end)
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

    private var valid: Bool { (try? CompositeCover.validate([ui.cover])) != nil }

    private var canvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let box = ui.drawing ?? ui.cover.rect(at: ui.time)
            ZStack(alignment: .topLeading) {
                Color.clear
                Rectangle().fill(.black.opacity(ui.cover.style == .solid ? 1 : 0.35))
                    .overlay { Rectangle().stroke(LuttyTheme.accent, lineWidth: 2) }
                    .frame(width: box.width * size.width, height: box.height * size.height)
                    .offset(x: box.x * size.width, y: box.y * size.height)
            }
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
            .allowsHitTesting(ui.tracking == nil && ui.time >= ui.cover.start && ui.time <= ui.cover.end)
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
