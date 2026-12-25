import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyCamera
import LuttyCore
import os

/// A pretend camera for screenshots and for trying the desk without hardware. Chosen with `LUTTY_CAMERA=simulated`.
///
/// `LUTTY_CAMERA_SCENE` picks what goes wrong. `LUTTY_CAMERA_FILES` names a folder whose pictures stand in for the card.
struct DeskDemo: Sendable {
    enum Scene: String, Sendable {
        case remote, storage, streaming, mtp, none
        case empty, nocard, noList, busy, slow, unplugged, lowbattery
    }

    let scene: Scene
    let roll: DeskDemoRoll

    /// The simulator's own picture is a grey square, so live view and proofs borrow one from the folder.
    func picture() async -> Data? { await roll.liveView }

    func adjust(_ status: CameraStatus) -> CameraStatus {
        var status = status
        switch scene {
        case .lowbattery:
            status.batteryPercent = 7
            status.heat = .warm
            status.shotsRemaining = 12
        case .nocard: status.hasCard = false
        default: break
        }
        return status
    }
}

extension CameraDeskServices {
    static func simulated(_ environment: [String: String]) -> CameraDeskServices {
        let scene = environment["LUTTY_CAMERA_SCENE"].flatMap(DeskDemo.Scene.init(rawValue:)) ?? .remote
        let folder = environment["LUTTY_CAMERA_FILES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let roll = DeskDemoRoll(folder: [.empty, .nocard].contains(scene) ? nil : folder, delay: scene == .slow ? .seconds(60) : .zero,
                                isListed: scene != .noList)
        let camera = SimulatedCamera()
        let link: CameraLink? = switch scene {
        case .storage: .storage([URL(fileURLWithPath: "/Volumes/Untitled", isDirectory: true)])
        case .streaming: .streaming(deviceID: "simulated")
        case .mtp: .transferOnly
        case .none: nil
        default: .remote
        }
        if scene == .unplugged {
            Task {
                try? await Task.sleep(for: .seconds(9))
                await camera.unplug()
            }
        }
        var photos = CameraHardware.current.photos
        if folder != nil, photos.access().canRead {
            photos.photos = { _ in roll }
            photos.iPhone = { roll }
        }
        return CameraDeskServices(
            watcher: SimulatedWatcher(link), history: DeskDemoHistory(), marks: DeskDemoMarks(),
            makeSession: {
                if scene == .busy { await camera.unplug() }
                var timing = CameraTiming()
                if scene == .busy { timing.settle = .milliseconds(200) }
                return CameraSession(connector: SimulatedConnector(camera), timing: timing)
            },
            remoteRoll: { _ in roll }, cardRoll: { _ in roll },
            write: { try await QuickDelivery.write($0, grade: $1, target: $2, into: $3, engine: $4) },
            receiving: .pretend(environment, networks: environment["LUTTY_CAMERA_NETWORKS"]?.components(separatedBy: ",") ?? ["Wi-Fi"]),
            photos: photos, demo: DeskDemo(scene: scene, roll: roll))
    }
}

/// The oldest third of the card counts as dealt with, so every pile has something different to show.
private actor DeskDemoHistory: RollHistory {
    private var handled: Set<RollItem.ID> = []
    func isNew(_ items: [RollItem]) -> Set<RollItem.ID> {
        Set(items.prefix(max(3, items.count * 2 / 3)).map(\.id)).subtracting(handled)
    }
    func markHandled(_ ids: [RollItem.ID]) { handled.formUnion(ids) }
    func forget(_ ids: [RollItem.ID]) { handled.subtract(ids) }
}

/// Lasts as long as Lutty runs, so leaving the pretend camera and coming back shows what was chosen.
private final class DeskDemoMarks: RollMarks {
    private let marks = OSAllocatedUnfairLock(initialState: [RollItem.ID: MediaMark]())
    func all() async -> [RollItem.ID: MediaMark] { marks.withLock { $0 } }
    func save(_ changes: [RollItem.ID: MediaMark?], ended: @escaping @Sendable ((any Error)?) -> Void) {
        marks.withLock { marks in for (id, mark) in changes { marks[id] = mark } }
        ended(nil)
    }
    func finish() {}
}

/// The pictures in a folder, as if they were on the card. Each photo stands for several shots, some of them bursts, so
/// that a handful of files makes a card worth sorting.
actor DeskDemoRoll: CameraRoll {
    private struct Shot: Sendable {
        var file: URL
        /// Moved during the exposure.
        var isBlurred = false
        /// Which frame of its burst, for pictures that are nearly but not quite the same.
        var frame = 0
    }

    private let delay: Duration
    private nonisolated let shots: [RollItem.ID: Shot]
    nonisolated let list: [RollItem]
    private let isListed: Bool
    private let engine = GradeEngine()
    private var pictures: [String: Data] = [:]

    /// How many frames each press of the shutter took, and the stars it got on the camera.
    private static let presses: [(frames: Int, stars: Int)] = [(1, 0), (1, 5), (5, 0), (1, 5), (1, 3), (4, 5), (1, 0), (3, 0), (1, 1), (1, 0)]

    init(folder: URL?, delay: Duration, isListed: Bool = true) {
        self.delay = delay
        self.isListed = isListed
        let urls = folder.map { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.fileSizeKey])) ?? [] } ?? []
        let usable = urls.filter { GradeEngine.isStill($0) || GradeEngine.isVideo($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let photos = usable.filter(GradeEngine.isStill), clips = usable.filter(GradeEngine.isVideo)
        // Now, as a camera with no time zone would write it.
        let now = UInt64((Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) * 1000)
        var shots: [RollItem.ID: Shot] = [:], list: [RollItem] = [], time = now, number = 7_412
        func add(_ name: String, _ shot: Shot, rating: Int = 0) {
            let isClip = GradeEngine.isVideo(shot.file), isRAW = shot.file.pathExtension.lowercased() == "arw"
            let taken = CameraClock(milliseconds: time), id = "\(name)-\(time / 1000)"
            shots[id] = shot
            list.append(RollItem(id: id, name: name, kind: isClip ? .clip : .photo, taken: taken, rating: rating, hasShotMarks: isClip,
                                 hasRAW: isRAW, hasJPEG: !isClip && !isRAW, isSLog3: isClip && name.localizedCaseInsensitiveContains("log"),
                                 bytes: UInt64((try? shot.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)))
        }
        for press in 0..<(photos.isEmpty ? 0 : 3 * Self.presses.count) {
            let (frames, stars) = Self.presses[press % Self.presses.count]
            // Three sessions: just now, this morning and yesterday.
            if press > 0 { time -= press % Self.presses.count == 0 ? 5 * 3_600_000 : 140_000 }
            for frame in 0..<frames {
                if frame > 0 { time -= 1_000 }
                // The camera's owner starred one frame of a burst.
                add("DSC0\(number)", Shot(file: photos[press % photos.count], isBlurred: frame == 2 || press == 6, frame: frame),
                    rating: frame == 1 || frames == 1 ? stars : 0)
                number -= 1
            }
        }
        for clip in clips {
            time -= 60_000
            add(clip.deletingPathExtension().lastPathComponent, Shot(file: clip))
        }
        self.shots = shots
        self.list = list
    }

    var liveView: Data? {
        get async {
            guard let item = list.first(where: { $0.kind == .photo && $0.hasJPEG }) else { return nil }
            return try? await picture(item, longEdge: 1024)
        }
    }

    nonisolated func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream { continuation in
            guard isListed else {
                continuation.finish(throwing: CameraError.card("The camera is set to send photos over the network. While that is on, its card cannot be read by USB. Turn sending off first."))
                return
            }
            continuation.yield(list)
            continuation.finish()
        }
    }

    func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if size == .screen { try await Task.sleep(for: delay) }
        return try await picture(item, longEdge: size == .tile ? 240 : 1616)
    }

    func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        guard let shot = shots[item.id] else { throw CameraError.card("\(item.name) is no longer on the card.") }
        guard item.hasJPEG, shot.isBlurred || shot.frame > 0 else { return [shot.file] }
        // The file has to be the picture the preview showed.
        let folder = (CameraDeskServices.pretendFolder ?? ProcessTempFolder.folder(prefix: ProcessTempFolder.pretendCameraPrefix))
            .appending(path: "Demo", directoryHint: .isDirectory)
        let file = folder.appending(path: "\(item.id).jpg")
        if !FileManager.default.fileExists(atPath: file.path) {
            let data = try await picture(item, longEdge: 3000)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
        return [file]
    }

    func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let source = try await files(item, which, progress: progress)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: "\(item.name).\(source.pathExtension)")
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        return [target]
    }

    private func picture(_ item: RollItem, longEdge: Int) async throws -> Data {
        guard let shot = shots[item.id] else { throw CameraError.card("\(item.name) is no longer on the card.") }
        let key = "\(shot.file.path)|\(shot.frame)|\(shot.isBlurred)|\(longEdge)"
        if let known = pictures[key] { return known }
        let image = item.kind == .clip
            ? try await engine.videoFrameWithHDR(from: shot.file, at: 1, input: .display).image
            : try engine.openStill(shot.file, preview: true)
        var small = PreviewMedia.scaled(image, longEdge: longEdge)
        let frame = small.extent
        if shot.isBlurred { small = small.clampedToExtent().applyingGaussianBlur(sigma: Double(longEdge) / 160).cropped(to: frame) }
        if shot.frame > 0 {
            let part = Double(shot.frame) * 0.004
            small = small.cropped(to: frame.insetBy(dx: frame.width * part, dy: frame.height * part))
        }
        let data = try Self.encode(small, engine: engine)
        if longEdge <= 1616 { pictures[key] = data }
        return data
    }

    private static func encode(_ image: CIImage, engine: GradeEngine) throws -> Data {
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let data = engine.context.jpegRepresentation(of: image, colorSpace: GradeEngine.sRGB, options: [quality: 0.9]) else {
            throw LuttyError.message("The demo picture could not be encoded.")
        }
        return data
    }
}
