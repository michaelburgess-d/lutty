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
    private enum Playback: String, CaseIterable { case once = "Once", loop = "Loop", bounce = "Bounce" }
    @MainActor private final class Review: ObservableObject {
        @Published var playback = Playback.once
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
                Picker("Playback", selection: $state.playback) {
                    ForEach(Playback.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented).frame(width: 260)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ZStack {
                Color.black
                if let player = state.player {
                    VideoPlayer(player: player)
                } else if state.pictures.indices.contains(state.index) {
                    Image(nsImage: state.pictures[state.index]).resizable().scaledToFit()
                } else if state.message.hasPrefix("Loading") {
                    ProgressView()
                }
            }
            if let movie = state.movie, let player = state.player {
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
                        desk.openBurst(item.id)
                        desk.click(state.frames[state.index].id)
                        dismiss()
                    }
                }
            }
            Text(state.message).font(.callout).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 720, height: 530)
        .task { await load() }
        .task(id: state.playing) { if state.playing { await animateBurst() } }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard let movie = state.movie, let player = state.player, let current = player.currentItem,
                  note.object as? AVPlayerItem === current, state.playback != .once else { return }
            if state.playback == .bounce && player.currentTime() > movie.start + CMTime(seconds: 0.05, preferredTimescale: 600) {
                guard current.canPlayReverse else { state.message = "Reverse playback is unavailable for this clip."; return }
                player.rate = -1
            } else {
                player.seek(to: movie.start, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
        }
        .onDisappear { state.player?.pause() }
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
                state.player = video
                state.movie = clip
                state.message = "Pause or scrub to save a frame. The original still stays in Pick."
                video.play()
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
                state.playing = true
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
                state.message = "Saved \(url.lastPathComponent) at \(key.time.value)/\(key.time.timescale) s."
            } catch { state.message = FailureText.cameraReason(for: error, doing: "review motion") }
        }
    }
}
