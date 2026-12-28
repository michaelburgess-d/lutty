import CoreGraphics
import Foundation
import LuttyAppServices
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// One picture taken during this visit.
struct DeskShot: Identifiable {
    let id: Int
    var name: String
    /// The card's entry, once it is there. A clip stays on the card until it is wanted.
    var item: RollItem?
    var isClip: Bool { item?.kind == .clip }
    var proof: CGImage?
    var proofData: Data?
    /// The full file, once it has been copied from the card.
    var file: URL?
    var failure: String?
    var originals: [URL] = []
}

/// The Shoot side of the desk: exposure, focus, shutter, proofs and video. Live view frames never pass through here.
@MainActor
final class DeskShoot: ObservableObject {
    enum Message: Equatable {
        case info(String), problem(String)
        var text: String { switch self { case .info(let text), .problem(let text): text } }
        var isProblem: Bool { if case .problem = self { true } else { false } }
    }

    struct FocusMark: Equatable {
        var x: Double, y: Double
        var result: FocusResult?
    }

    nonisolated static let folders = DeskOutbox(root: URL.cachesDirectory.appending(path: "Lutty/Camera Desk/Shots", directoryHint: .isDirectory))
    /// The settings in the exposure row, in the order a photographer checks them.
    static let row: [CameraSetting] = [.shutter, .aperture, .iso, .exposureCompensation, .whiteBalance]

    weak var desk: CameraDesk?
    let live = DeskLiveFeed()

    @Published private(set) var status: CameraStatus?
    @Published private(set) var shots: [DeskShot] = []
    /// The finished proof, shown over live view for two seconds.
    @Published private(set) var proof: CGImage?
    /// What the look tiles show: the scene in front of the camera, then each new photo.
    @Published private(set) var lookPhoto: StyleThumbnailRenderer.Photo?
    @Published private(set) var isTaking = false
    @Published var sequence = SonySequence.single
    @Published private(set) var sequenceProgress: String?
    @Published var comparison: NSImage?
    @Published var groupFolder: URL?
    private var sequenceTask: Task<Void, Never>?
    private var shotOffset = 0
    private var waitingPhotos = 0
    @Published private(set) var isBusyWithVideo = false
    @Published private(set) var isSendingLook = false
    @Published private(set) var focusMark: FocusMark?
    @Published var message: Message? { didSet { messageChanged() } }
    /// Settings the camera has refused for longer than the moment around a shot.
    @Published private(set) var locked: Set<CameraSetting> = []
    /// Values on their way to the camera, shown at once.
    @Published private(set) var pending: [CameraSetting: String] = [:]

    private var session: CameraSession?
    private var services: CameraDeskServices?
    private var hasSaidChangesGoBack = false
    private var captureTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var captureRetry = DeskCaptureRetry()
    private var isCapturePaused = false
    private var proofTask: Task<Void, Never>?
    private var markTask: Task<Void, Never>?
    private var messageTask: Task<Void, Never>?
    private var lockTasks: [CameraSetting: Task<Void, Never>] = [:]
    private let finisher = DeskPictures()

    @Published private(set) var groupIDs: [Int] = []
    @Published private(set) var groupIndex = 0
    var latest: DeskShot? {
        if groupIDs.indices.contains(groupIndex) { return shots.last { $0.id == groupIDs[groupIndex] } }
        return shots.last
    }

    func chooseFrame(_ index: Int) {
        guard groupIDs.indices.contains(index) else { return }
        groupIndex = index
        comparison = nil
        proofTask?.cancel()
        proof = latest?.proof
        if let data = latest?.proofData { showLooks(on: data) }
        proofTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.proof = nil }
        }
    }
    var isRecording: Bool { status?.isRecording == true }
    var isVideo: Bool { status?.mode?.kind == .movie }

    // MARK: Session

    func begin(_ session: CameraSession, services: CameraDeskServices) {
        self.session = session
        self.services = services
        resumeCapture()
    }

    /// Stops waiting for new photos, for work the camera refuses meanwhile.
    func pauseCapture() async {
        sequenceTask?.cancel()
        await sequenceTask?.value
        isCapturePaused = true
        retryTask?.cancel()
        captureTask?.cancel()
        captureTask = nil
        await session?.stopCapture()
    }

    func resumeCapture() {
        isCapturePaused = false
        startCapture()
    }

    private func startCapture() {
        guard let session, captureTask == nil, !isCapturePaused else { return }
        retryTask?.cancel()
        captureTask = Task { [weak self] in
            do {
                let folder = try Self.folders.makeFolder()
                let events = try await session.startCapture(CaptureOptions(folder: folder, originals: .jpeg))
                guard !Task.isCancelled else { return }
                self?.captureStarted()
                for await event in events { await self?.captured(event) }
                if !Task.isCancelled { self?.captureTask = nil }
            } catch {
                if !Task.isCancelled { self?.captureFailed(error) }
            }
        }
    }

    private func captureStarted() {
        if captureRetry.hasFailed { message = .info("New photos appear here again.") }
        captureRetry.started()
    }

    private func captureFailed(_ error: any Error) {
        captureTask = nil
        let next = captureRetry.failed()
        if next.isNews { message = .problem("Photos will not appear here. \(FailureText.cameraReason(for: error, doing: "wait for new photos"))") }
        guard let wait = next.wait else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { self?.startCapture() }
        }
    }

    func end() {
        sequenceTask?.cancel()
        sequenceTask = nil
        sequenceProgress = nil
        comparison = nil
        groupFolder = nil
        shotOffset = 0
        groupIDs = []
        live.stop()
        for task in [captureTask, retryTask, proofTask, markTask, messageTask] { task?.cancel() }
        captureTask = nil
        captureRetry = DeskCaptureRetry()
        lockTasks.values.forEach { $0.cancel() }
        lockTasks = [:]
        session = nil
        status = nil
        shots = []
        proof = nil
        lookPhoto = nil
        focusMark = nil
        message = nil
        pending = [:]
        locked = []
        isTaking = false
        waitingPhotos = 0
        isBusyWithVideo = false
        isSendingLook = false
        hasSaidChangesGoBack = false
    }

    /// Live view only runs while it is on screen, which leaves the cable to the card.
    func watchLive(_ isOn: Bool) {
        guard isOn, let session else { return live.stop() }
        live.look = desk?.look.cube
        live.onFirst = { [weak self] in self?.showLooks(on: $0) }
        let services = services
        live.start(session, replacing: { await services?.demo?.picture() })
    }

    private func showLooks(on jpeg: Data) {
        guard let image = CIImage(data: jpeg, options: [.applyOrientationProperty: true]) else { return }
        lookPhoto = desk?.lookPhoto(of: image)
    }

    func lookChanged() { live.look = desk?.look.cube }

    func update(_ new: CameraStatus) {
        status = new
        if captureRetry.changed(to: .init(hasCard: new.hasCard, isSending: new.isSending)) { startCapture() }
        for setting in Self.row {
            // The camera refuses changes for up to a second around a shot. Only a lasting refusal is worth showing.
            if new[setting]?.isWritable == true {
                lockTasks.removeValue(forKey: setting)?.cancel()
                if locked.contains(setting) { locked.remove(setting) }
            } else if lockTasks[setting] == nil, !locked.contains(setting) {
                lockTasks[setting] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard !Task.isCancelled, let self else { return }
                    lockTasks[setting] = nil
                    locked.insert(setting)
                }
            }
        }
    }

    private func messageChanged() {
        messageTask?.cancel()
        guard let message else { return }
        luttyAnnounce(message.text, urgent: message.isProblem)
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(message.isProblem ? 10 : 6))
            if !Task.isCancelled { self?.message = nil }
        }
    }

    /// Over live view, and in the status bar and Activity for after the desk closes. What the camera merely will not
    /// do right now, such as a setting it holds back, is only said over live view.
    private func fail(_ error: any Error, doing: String) {
        let failure = FailureText.camera(error, doing: doing)
        message = .problem(failure.text)
        desk?.workspace.report(failure)
    }

    // MARK: Exposure

    func set(_ setting: CameraSetting, to value: String) {
        change { [weak self] session in
            self?.pending[setting] = value
            defer { self?.pending[setting] = nil }
            _ = try await session.set(setting, to: value)
        }
    }

    func setMode(_ kind: ShootingMode.Kind, _ program: ShootingMode.Program? = nil) {
        guard !isRecording else {
            message = .problem("Stop recording first.")
            return
        }
        change { try await $0.setMode(kind, program: program ?? self.status?.mode?.program) }
    }

    func setLog(_ isOn: Bool) { set(.log, to: isOn ? "on" : "off") }

    private func change(_ work: @escaping @MainActor (CameraSession) async throws -> Void) {
        guard let session, sequenceTask == nil else { return }
        Task { [weak self] in
            do {
                try await work(session)
                guard let self, self.session === session, !hasSaidChangesGoBack else { return }
                hasSaidChangesGoBack = true
                message = .info("Your camera goes back to its own settings when you leave.")
            } catch {
                guard let self, self.session === session else { return }
                message = .problem(FailureText.cameraReason(for: error, doing: "change a camera setting"))
            }
        }
    }

    // MARK: Focus

    /// A click on the live picture, as fractions from its top left corner.
    func focus(x: Double, y: Double) {
        guard let session, !isTaking else { return }
        markTask?.cancel()
        focusMark = FocusMark(x: x, y: y)
        markTask = Task { [weak self] in
            let result = try? await session.touch(x: x, y: y)
            guard !Task.isCancelled else { return }
            self?.focusMark?.result = result ?? .failed
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.focusMark = nil }
        }
    }

    func focused(_ result: FocusResult) {
        if result == .failed, isTaking { message = .problem("The camera could not focus.") }
    }

    // MARK: Photos

    func takePhoto() {
        guard let session else { return }
        guard sequenceTask == nil else { return }
        comparison = nil
        if sequence != .single, !isVideo, !isTaking, !isRecording {
            takeGroup(session, sequence)
            return
        }
        // Every press is a photo. One that comes while the camera is busy with the last waits its turn.
        guard !isTaking else {
            waitingPhotos += 1
            return
        }
        guard !isRecording else {
            message = .problem("Stop recording first. Then Space takes a photo.")
            return
        }
        isTaking = true
        Task { [weak self] in
            do {
                if self?.isVideo == true { try await session.setMode(.photo, program: self?.status?.mode?.program) }
                try await session.takePhoto()
                self?.desk?.workspace.succeeded(doing: "take the photo")
            } catch {
                guard let self, self.session === session else { return }
                waitingPhotos = 0
                fail(error, doing: "take the photo")
            }
            // A session that ended meanwhile has already been cleared.
            guard let self, self.session === session else { return }
            isTaking = false
            guard waitingPhotos > 0 else { return }
            waitingPhotos -= 1
            takePhoto()
        }
    }

    func cancelGroup() { sequenceTask?.cancel() }

    private func takeGroup(_ session: CameraSession, _ mode: SonySequence) {
        isTaking = true
        sequenceProgress = "Finishing previous transfers…"
        comparison = nil
        groupFolder = nil
        groupIDs = []
        isCapturePaused = true
        retryTask?.cancel()
        sequenceTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.session === session {
                    shotOffset = shots.last?.id ?? 0
                    sequenceTask = nil
                    sequenceProgress = nil
                    isTaking = false
                    resumeCapture()
                }
            }
            do {
                if let previous = captureTask {
                    do { _ = try await session.finishCapture() }
                    catch {
                        previous.cancel()
                        await session.stopCapture()
                        await previous.value
                        if self.session === session { captureTask = nil }
                        throw error
                    }
                    await previous.value
                }
                try Task.checkCancellation()
                let folder = try DeskOutbox(root: URL.picturesDirectory.appending(path: "Lutty Captures")).makeFolder()
                let group = try await session.photograph(mode, into: folder) { [weak self] text in
                    await self?.showProgress(text, for: session)
                }
                guard self.session === session else { return }
                groupFolder = folder
                let files = group.originals(in: folder)
                sequenceProgress = "Developing \(group.frames.count) pictures…"
                for frame in group.frames {
                    try Task.checkCancellation()
                    guard let name = frame.files.first(where: { !$0.lowercased().hasSuffix(".arw") }) ?? frame.files.first else { continue }
                    let url = folder.appending(path: name)
                    let image = try? await MovingPhoto.preview(url)
                    guard self.session === session else { return }
                    let id = (shots.last?.id ?? 0) + 1
                    shots.append(DeskShot(id: id, name: name, file: url, originals: frame.files.map { folder.appending(path: $0) }))
                    groupIDs.append(id)
                    if let image, let recipe = desk?.recipe {
                        showLooks(on: image)
                        let finished = try? await finisher.finish(image, recipe)
                        guard self.session === session else { return }
                        shots[shots.count - 1].proof = finished
                        shots[shots.count - 1].proofData = image
                    }
                }
                chooseFrame(group.frames.firstIndex { $0.stops == 0 } ?? 0)
                if [.hdr, .clean, .night].contains(group.mode), let raw = files.first(where: { $0.pathExtension.lowercased() == "arw" }) {
                    let proof = try await RawBurstProof.make(for: raw, in: files, verifiedCapture: true)
                    guard self.session === session, proof.frameCount == group.frames.count, proof.mode == group.mode.title else {
                        throw CameraError.card("The exposures did not match the requested group.")
                    }
                    comparison = NSImage(data: proof.png)
                }
                message = .info("\(group.mode.title) · \(group.frames.count) captured. Delivery uses the selected original.")
            } catch {
                guard self.session === session else { return }
                if error is CancellationError { message = .info("Stopped. Check the card for pictures already taken.") }
                else { message = .problem(FailureText.cameraReason(for: error, doing: "capture the group")) }
            }
        }
    }

    private func showProgress(_ text: String, for camera: CameraSession) {
        if session === camera { sequenceProgress = text }
    }

    private func captured(_ event: CaptureEvent) async {
        groupIDs = []
        comparison = nil
        switch event {
        case .proof(let shot, let jpeg):
            let data = await services?.demo?.picture() ?? jpeg
            note(shot) { $0.proofData = data }
            showLooks(on: data)
            guard let recipe = desk?.recipe, let image = try? await finisher.finish(data, recipe) else { return }
            note(shot) { $0.proof = image }
            proof = image
            proofTask?.cancel()
            proofTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { self?.proof = nil }
            }
        case .listed(let shot): note(shot) { _ in }
        case .original(let shot, _, let file):
            if let data = await services?.demo?.picture() { try? data.write(to: file.url) }
            note(shot) { if $0.file == nil || file.url.pathExtension.lowercased() != "arw" { $0.file = file.url } }
        case .failed(let shot, _, let error): note(shot) { $0.failure = FailureText.cameraReason(for: error, doing: "copy a new photo from the camera") }
        }
    }

    private func note(_ shot: CapturedShot, _ change: (inout DeskShot) -> Void) {
        let index = shots.lastIndex { $0.id == shot.id + shotOffset } ?? shots.endIndex
        if index == shots.endIndex { shots.append(DeskShot(id: shot.id + shotOffset, name: shot.name)) }
        shots[index].name = shot.name
        // The pretend camera's own shots are not among the pictures the desk shows for its card.
        if services?.demo == nil { shots[index].item = shot.item ?? shots[index].item }
        change(&shots[index])
    }

    /// The latest shot, for the main button. Its file may still be on the way, so the job waits for it.
    func jobs() -> [DeskDelivery.Job] {
        guard let shot = latest, let desk else { return [] }
        let id = shot.id, originals = shot.originals
        let quick: DeskDelivery.Fetch = { [weak self] _ in [try await self?.file(of: id) ?? { throw CameraError.closed }()] }
        if shot.isClip, let item = shot.item { return desk.job(for: item).map { [$0] } ?? [] }
        // The camera names a shot with its extension at times and without it at others.
        let stem = (shot.name as NSString).deletingPathExtension
        return [DeskDelivery.Job(id: shot.item?.id, name: stem, recipe: desk.recipe, taken: shot.item?.taken, quick: quick, copy: { [weak self, weak desk] folder, progress in
            if !originals.isEmpty { return try DeskShoot.copy(originals, into: folder) }
            let files = try await quick { _ in }
            // By now the card lists the shot, with the RAW beside the JPEG.
            if let item = await self?.item(of: id), let all = try await desk?.copy(shot: item, into: folder, progress: progress) { return all }
            return try DeskShoot.copy(files, into: folder)
        })]
    }

    private func item(of id: Int) -> RollItem? { shots.first { $0.id == id }?.item }

    /// Waits for the full file, and settles for the camera's two-megapixel proof when it never comes.
    private func file(of id: Int) async throws -> URL {
        for _ in 0..<150 {
            guard let shot = shots.first(where: { $0.id == id }) else { throw CameraError.closed }
            if let file = shot.file { return file }
            if shot.failure != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let shot = shots.first(where: { $0.id == id }), let data = shot.proofData else {
            throw CameraError.card("The photo has not reached the card yet. Try again in a moment.")
        }
        let file = try Self.folders.makeFolder().appending(path: (shot.name as NSString).deletingPathExtension + ".jpg")
        try data.write(to: file)
        message = .info("The full file did not arrive, so this is the camera's 2 megapixel version.")
        return file
    }

    /// For a shot the card has not listed yet. Never replaces a file.
    nonisolated private static func copy(_ files: [URL], into folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { file in
            let target = folder.appending(path: file.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                guard FileManager.default.contentsEqual(atPath: file.path, andPath: target.path) else {
                    throw CameraError.fileExists(target.lastPathComponent)
                }
                return target
            }
            try FileManager.default.copyItem(at: file, to: target)
            guard FileManager.default.contentsEqual(atPath: file.path, andPath: target.path) else {
                throw CameraError.verification("\(file.lastPathComponent) was not copied correctly.")
            }
            return target
        }
    }

    // MARK: Video

    func toggleRecording() {
        guard let session, sequenceTask == nil, !isBusyWithVideo else { return }
        isBusyWithVideo = true
        let isRecording = isRecording, isVideo = isVideo
        let doing = isRecording ? "stop recording on the camera" : "start recording on the camera"
        Task { [weak self] in
            do {
                if isRecording {
                    try await session.stopRecording()
                } else {
                    if !isVideo { try await session.setMode(.movie, program: self?.status?.mode?.program) }
                    try await session.startRecording()
                }
                self?.desk?.workspace.succeeded(doing: doing)
            } catch {
                guard let self, self.session === session else { return }
                fail(error, doing: doing)
            }
            self?.isBusyWithVideo = false
        }
    }

    /// Bakes the look for S-Log3, puts it in an empty slot and shows it on the camera's screen.
    func sendLook() {
        guard let session, let desk, !isSendingLook, !isRecording else { return }
        let look = desk.look
        guard look.cube != nil else {
            message = .problem("Choose a look first, then send it.")
            return
        }
        isSendingLook = true
        message = .info("Sending \(look.title) to the camera…")
        let grade = desk.recipe.grade(input: .slog3Cine)
        Task { [weak self] in
            do {
                let baked = try await Task.detached(priority: .userInitiated) { try LookBake.bake(grade, name: look.title) }.value
                let cube = try CameraCube(text: String(decoding: baked.fileData, as: UTF8.self), name: baked.fileName)
                let slot = try await session.sendLook(cube)
                if await session.status.isLogOn { try await session.monitor(.user(slot.slot)) }
                guard let self, self.session === session else { return }
                var text = isLogOn ? "\(look.title) is in slot \(slot.slot.number) and on the camera's screen."
                    : "\(look.title) is in slot \(slot.slot.number). Turn on S-Log3 to see it."
                if !baked.omissions.isEmpty {
                    text += " Not carried over: \(baked.omissions.map(\.title).formatted(.list(type: .and)).lowercasedFirst)."
                }
                message = .info(text)
                desk.workspace.succeeded(doing: "send the look to the camera")
            } catch {
                guard let self, self.session === session else { return }
                fail(error, doing: "send the look to the camera")
            }
            self?.isSendingLook = false
        }
    }

    var isLogOn: Bool { status?.isLogOn == true }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
