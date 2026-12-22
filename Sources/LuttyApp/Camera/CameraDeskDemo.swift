import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyCamera
import LuttyCore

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
        case .storage: .storage(URL(fileURLWithPath: "/Volumes/Untitled", isDirectory: true))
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
        return CameraDeskServices(
            watcher: SimulatedWatcher(link), history: DeskDemoHistory(),
            makeSession: {
                if scene == .busy { await camera.unplug() }
                var timing = CameraTiming()
                if scene == .busy { timing.settle = .milliseconds(200) }
                return CameraSession(connector: SimulatedConnector(camera), timing: timing)
            },
            remoteRoll: { _ in roll }, cardRoll: { _ in roll },
            write: { try await QuickDelivery.write($0, grade: $1, target: $2, into: $3, engine: $4) },
            receiving: .pretend(environment, networks: environment["LUTTY_CAMERA_NETWORKS"]?.components(separatedBy: ",") ?? ["Wi-Fi"]),
            demo: DeskDemo(scene: scene, roll: roll))
    }
}

/// The oldest third of the card counts as dealt with, so every filter has something different to show.
private actor DeskDemoHistory: RollHistory {
    private var handled: Set<RollItem.ID> = []
    func isNew(_ items: [RollItem]) -> Set<RollItem.ID> {
        Set(items.prefix(max(3, items.count * 2 / 3)).map(\.id)).subtracting(handled)
    }
    func markHandled(_ ids: [RollItem.ID]) { handled.formUnion(ids) }
}

/// The pictures in a folder, as if they were on the card.
actor DeskDemoRoll: CameraRoll {
    private let delay: Duration
    private nonisolated let files: [RollItem.ID: URL]
    nonisolated let list: [RollItem]
    private let isListed: Bool
    private let engine = GradeEngine()

    init(folder: URL?, delay: Duration, isListed: Bool = true) {
        self.delay = delay
        self.isListed = isListed
        let urls = folder.map { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.fileSizeKey])) ?? [] } ?? []
        let usable = urls.filter { GradeEngine.isStill($0) || GradeEngine.isVideo($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        // Now, as a camera with no time zone would write it.
        let now = UInt64((Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) * 1000)
        let ratings = [0, 5, 0, 5, 3, 0, 5, 0]
        var files: [RollItem.ID: URL] = [:]
        list = usable.enumerated().map { index, url in
            let name = url.deletingPathExtension().lastPathComponent
            let isClip = GradeEngine.isVideo(url)
            let isRAW = url.pathExtension.lowercased() == "arw"
            let hours = index < 6 ? 0 : (index < 11 ? 5 : 29)
            files[name] = url
            return RollItem(id: name, name: name, kind: isClip ? .clip : .photo,
                            taken: CameraClock(milliseconds: now - UInt64(hours * 3_600_000 + index * 140_000)),
                            rating: isClip ? 0 : ratings[index % ratings.count], hasShotMarks: isClip, hasRAW: isRAW,
                            hasJPEG: !isClip && !isRAW, isSLog3: isClip && name.localizedCaseInsensitiveContains("log"),
                            bytes: UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        }
        self.files = files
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

    func preview(_ item: RollItem, _ size: RollPreview) async throws -> Data {
        if size == .screen { try await Task.sleep(for: delay) }
        return try await picture(item, longEdge: size == .tile ? 240 : 1616)
    }

    func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) throws -> [URL] {
        guard let file = files[item.id] else { throw CameraError.card("\(item.name) is no longer on the card.") }
        return [file]
    }

    func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
              progress: @escaping @Sendable (Double) -> Void) throws -> [URL] {
        let source = try files(item, which, progress: progress)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: source.lastPathComponent)
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        return [target]
    }

    private func picture(_ item: RollItem, longEdge: Int) async throws -> Data {
        guard let file = files[item.id] else { throw CameraError.card("\(item.name) is no longer on the card.") }
        let image = item.kind == .clip
            ? try await engine.videoFrameWithHDR(from: file, at: 1, input: .display).image
            : try engine.openStill(file, preview: true)
        return try Self.encode(PreviewMedia.scaled(image, longEdge: longEdge), engine: engine)
    }

    private static func encode(_ image: CIImage, engine: GradeEngine) throws -> Data {
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let data = engine.context.jpegRepresentation(of: image, colorSpace: GradeEngine.sRGB, options: [quality: 0.9]) else {
            throw LuttyError.message("The demo picture could not be encoded.")
        }
        return data
    }
}
