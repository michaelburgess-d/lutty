import AVKit
import AVFoundation
import LuttyCamera
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Review originals independently of the delivery look. Saving a key creates a new file.
struct MotionReview: View {
    let desk: CameraDesk
    let item: RollItem
    @Environment(\.dismiss) private var dismiss
    private typealias Playback = MotionSelection.Playback
    @MainActor private final class Review: ObservableObject {
        @Published var selection = MotionSelection()
        @Published var history: [MotionSelection] = []
        @Published var store: MotionSelection.Store?
        @Published var rendering: Task<Void, Never>?
        @Published var exposure: MotionExposure.Result?
        var playback: Playback { selection.playback }
        @Published var movie: MovingPhoto?
        @Published var player: AVPlayer?
        @Published var frames: [RollItem] = []
        @Published var pictures: [NSImage] = []
        @Published var intervals: [Double] = []
        @Published var index = 0
        @Published var playing = false
        @Published var message = "Loading motion…"
        @Published var saving = false
    }
    @StateObject private var state = Review()

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(item.name).font(.headline)
                Spacer()
                Picker("Playback", selection: Binding(get: { state.playback }, set: { mode in
                    var choice = state.selection
                    choice.playback = mode
                    remember(choice)
                })) {
                    ForEach(Playback.allCases, id: \.self) { mode in Text(mode.rawValue.capitalized).tag(mode) }
                }.pickerStyle(.segmented).frame(width: 260).disabled(state.store == nil || state.saving)
                Button("Done") { dismiss() }.disabled(state.saving).keyboardShortcut(.cancelAction)
            }
            ZStack {
                Color.black
                if let exposure = state.exposure, let image = NSImage(data: exposure.png) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else if let player = state.player {
                    VideoPlayer(player: player)
                } else if state.pictures.indices.contains(state.index) {
                    Image(nsImage: state.pictures[state.index]).resizable().scaledToFit()
                } else if state.message.hasPrefix("Loading") {
                    ProgressView()
                }
            }
            if let exposure = state.exposure {
                HStack {
                    Button("Back to Motion") { state.exposure = nil }
                    Text("\(exposure.frames) aligned frames")
                    Spacer()
                    Button("Save Long Exposure…") { saveExposure(exposure) }
                }
            } else if let movie = state.movie, let player = state.player {
                HStack {
                    Text(movie.hasAudio ? "Audio available" : "Silent")
                    Spacer()
                    Button("Replay") {
                        player.seek(to: movie.start, toleranceBefore: .zero, toleranceAfter: .zero)
                        player.play()
                    }
                    Button("Save Key Photo…") { save(movie, player) }.disabled(state.saving)
                }
            } else if state.pictures.count > 1, state.pictures.count == state.frames.count {
                HStack {
                    Button(state.playing ? "Pause" : "Play") { state.playing.toggle() }
                    Slider(value: Binding(get: { Double(state.index) }, set: { state.playing = false; state.index = Int($0) }),
                           in: 0...Double(state.pictures.count - 1), step: 1)
                        .accessibilityLabel("Burst frame")
                    Text("\(state.index + 1) of \(state.pictures.count)").monospacedDigit()
                    Button("Select This Photo") {
                        var choice = state.selection
                        choice.frame = state.index
                        guard remember(choice) else { return }
                        desk.openBurst(item.id)
                        desk.click(state.frames[state.index].id)
                        dismiss()
                    }
                }
            }
            if state.store != nil, state.exposure == nil {
                HStack {
                    Button("Set Key Frame") { setKey() }
                    Button("Go to Key") { seekToKey() }
                    Button("Undo Choice") {
                        if let previous = state.history.last, remember(previous, record: false) {
                            state.history.removeLast()
                            seekToKey()
                        }
                    }.disabled(state.history.isEmpty)
                    Spacer()
                    Button("Long Exposure…") { expose() }
                }
            }
            Text(state.message).font(.callout).foregroundStyle(.secondary)
        }
        .disabled(state.saving)
        .overlay(alignment: .bottomTrailing) {
            if let rendering = state.rendering {
                Button("Cancel") { rendering.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .interactiveDismissDisabled(state.saving)
        .padding(20).frame(width: 760, height: 570)
        .task { await load() }
        .task(id: state.playing) { if state.playing { await animateBurst() } }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard let movie = state.movie, let player = state.player, let current = player.currentItem,
                  !state.saving, state.exposure == nil, note.object as? AVPlayerItem === current, state.playback != .once else { return }
            if state.playback == .bounce && player.currentTime() > movie.start + CMTime(seconds: 0.05, preferredTimescale: 600) {
                guard current.canPlayReverse else { state.message = "Reverse playback is unavailable for this clip."; return }
                player.rate = -1
            } else {
                player.seek(to: movie.start, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
        }
        .onDisappear { state.rendering?.cancel(); state.player?.pause() }
    }

    private func load() async {
        do {
            if item.hasMotion {
                state.message = "Loading Live Photo… This may download from iCloud."
                let files = try await desk.motionFiles(item)
                guard let url = files.first(where: { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }) else {
                    throw CameraError.card("Motion is missing. The original still is available in Pick.")
                }
                let clip = try await MovingPhoto(movie: url)
                try Task.checkCancellation()
                let video = AVPlayer(url: url)
                video.actionAtItemEnd = .pause
                let store = MotionSelection.Store(ids: [item.id])
                state.selection = try store.read()
                state.store = store
                state.player = video
                state.movie = clip
                state.message = "Pause or scrub to save a frame. The original still stays in Pick."
                if state.selection.seconds != nil { seekToKey() } else { video.play() }
            } else {
                let ids = desk.burst(of: item.id).reversed()
                state.frames = ids.compactMap { desk.roll[$0] }.sorted { ($0.taken, $0.name) < ($1.taken, $1.name) }
                guard state.frames.count == ids.count, (2...60).contains(state.frames.count) else {
                    throw CameraError.card("Review a burst of 2 to 60 available photos.")
                }
                for frame in state.frames {
                    try Task.checkCancellation()
                    state.message = "Loading \(state.pictures.count + 1) of \(state.frames.count)…"
                    guard let image = NSImage(data: try await desk.burstPreview(frame)) else { throw CameraError.card("Cannot read \(frame.name).") }
                    state.pictures.append(image)
                }
                let times = state.frames.map { $0.taken.milliseconds }
                state.intervals = MovingPhoto.intervals(times)
                state.message = "Silent burst" + (Set(times).count < times.count ? " · tied times shown at 8 fps" : "")
                    + (state.intervals.contains { $0 > 1 } ? " · gaps over one second" : "")
                let store = MotionSelection.Store(ids: state.frames.map(\.id))
                state.selection = try store.read()
                state.store = store
                if state.selection.frame != nil { seekToKey() } else { state.playing = true }
            }
        } catch { state.message = FailureText.cameraReason(for: error, doing: "review motion") }
    }

    private func animateBurst() async {
        if state.index == state.pictures.count - 1 { state.index = 0 }
        var step = 1
        while !Task.isCancelled {
            if state.index + step == state.pictures.count || state.index + step < 0 {
                switch state.playback {
                case .once: state.playing = false; return
                case .loop: step = 1
                case .bounce: step = -step
                }
            }
            let next = (state.index + step + state.pictures.count) % state.pictures.count
            let delay = state.intervals[min(state.index, next)]
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            state.index = next
        }
    }

    @discardableResult
    private func remember(_ choice: MotionSelection, record: Bool = true) -> Bool {
        guard let store = state.store else { return false }
        do {
            try store.save(choice)
            if record, choice != state.selection { state.history.append(state.selection) }
            state.selection = choice
            return true
        } catch {
            state.message = FailureText.cameraReason(for: error, doing: "save the motion choice")
            return false
        }
    }

    private func seekToKey() {
        state.playing = false
        if let clip = state.movie, let player = state.player {
            player.pause()
            let offset = CMTime(seconds: state.selection.seconds ?? 0, preferredTimescale: max(60_000, clip.duration.timescale))
            player.seek(to: clip.start + offset, toleranceBefore: .zero, toleranceAfter: .zero)
        } else if state.frames.indices.contains(state.selection.frame ?? 0) {
            state.index = state.selection.frame ?? 0
        } else {
            state.message = "The burst has changed. Choose another key frame."
        }
    }

    private func setKey() {
        state.playing = false
        var choice = state.selection
        guard let clip = state.movie, let player = state.player else {
            choice.frame = state.index
            if remember(choice) { state.message = "Key photo · \(state.frames[state.index].name)" }
            return
        }
        player.pause()
        let seconds = max(0, (player.currentTime() - clip.start).seconds)
        state.saving = true
        Task {
            defer { state.saving = false }
            do {
                let key = try await clip.key(at: seconds)
                choice.seconds = (key.time - clip.start).seconds
                if remember(choice) { state.message = "Key photo at \(key.time.value)/\(key.time.timescale) s." }
            } catch { state.message = FailureText.cameraReason(for: error, doing: "set the key photo") }
        }
    }

    private func expose() {
        state.playing = false
        state.player?.pause()
        state.saving = true
        state.message = "Aligning originals…"
        state.rendering = Task {
            defer { state.saving = false; state.rendering = nil }
            do {
                if let clip = state.movie {
                    state.exposure = try await MotionExposure.movie(clip.url, start: clip.start, duration: clip.duration,
                                                                   seconds: state.selection.seconds ?? 0)
                } else {
                    var originals: [URL] = []
                    for frame in state.frames {
                        try Task.checkCancellation()
                        let files = try await desk.motionFiles(frame)
                        let formats = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "arw"]
                        guard let file = formats.lazy.compactMap({ ext in files.first { $0.pathExtension.lowercased() == ext } }).first
                        else { throw CameraError.card("Missing original for \(frame.name).") }
                        originals.append(file)
                    }
                    state.exposure = try await MotionExposure.burst(originals, key: state.selection.frame ?? 0)
                }
                state.message = "Cropped to the shared area · up to 1536 pixels"
            } catch is CancellationError {
                state.message = "Long exposure cancelled."
            } catch { state.message = FailureText.cameraReason(for: error, doing: "align the long exposure") }
        }
    }

    private func saveExposure(_ result: MotionExposure.Result) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = item.name + "-long.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try result.png.write(to: url, options: .withoutOverwriting)
            state.message = "Saved \(url.lastPathComponent)."
        } catch { state.message = FailureText.cameraReason(for: error, doing: "save the long exposure") }
    }

    private func save(_ clip: MovingPhoto, _ player: AVPlayer) {
        player.pause()
        let seconds = max(0, (player.currentTime() - clip.start).seconds)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = item.name + "-key.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.saving = true
        Task {
            defer { state.saving = false }
            do {
                let key = try await clip.key(at: seconds)
                try key.png.write(to: url, options: .withoutOverwriting)
                var choice = state.selection
                choice.seconds = (key.time - clip.start).seconds
                guard remember(choice) else { return }
                state.message = "Saved \(url.lastPathComponent) at \(key.time.value)/\(key.time.timescale) s."
            } catch { state.message = FailureText.cameraReason(for: error, doing: "review motion") }
        }
    }
}
