import AppKit
import Combine
import LuttyAppServices
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import LuttySettings
import SwiftUI

/// The mode Lutty enters for a connected camera: what is connected, the card, the choice and the delivery.
/// Decisions live in `DeskPolicy.swift` and picture work in `DeskPictures`; this carries them out.
@MainActor
final class CameraDesk: ObservableObject {
    enum Connection: Equatable {
        case none, connecting, ready, reconnecting
        case failed(String)
        /// Let go of on purpose, for sleep or a cancelled quit.
        case released
    }

    enum Listing: Equatable {
        case reading, ready
        case failed(String)
    }

    enum Work: Equatable {
        case idle
        case running(String, Double?)
        case done(String, folder: URL? = nil)
        case failed(String)

        var isRunning: Bool { if case .running = self { true } else { false } }
    }

    enum Notice: Equatable {
        case arrived(CameraPresence)
        case notRestored([String])

        var isShownInDesk: Bool { if case .notRestored = self { true } else { false } }
    }

    /// Where the pictures on screen come from.
    enum Source: String, CaseIterable, Identifiable {
        case camera = "Camera", photos = "Photos", iPhone = "iPhone"

        var id: Self { self }
    }

    /// What Photos or the iPhone needs before there is anything to show. Always ready for a camera.
    enum Library: Equatable {
        case ready
        /// macOS is asking the person.
        case asking
        case refused
        /// Lutty carries on by itself once this is done.
        case waiting(PhotosError)
    }

    /// The picture in view.
    struct Shown {
        enum Stage: Equatable {
            case waiting
            /// It is taking longer than it should.
            case slow
            /// The camera's own preview. The delivered file is still on its way.
            case quick
            case full
            case failed(String)
        }

        var id: RollItem.ID?
        var image: CGImage?
        var stage = Stage.waiting
        var seconds: Double?
        /// Only its small picture is here. The file is downloaded once the person uses it.
        var isInCloud = false
    }

    /// A part of the picture in view at full size, for as long as Z is held.
    struct CloseLook {
        var id: RollItem.ID
        var image: CGImage
    }

    private(set) static weak var loaded: CameraDesk?
    /// For the views that watch keys by themselves. The desk leaves them in place underneath, where nobody sees them.
    static var coversWindow: Bool { loaded?.isOpen == true || FinishScreen.coversWindow }

    unowned let workspace: Workspace
    let services: CameraDeskServices
    @Published var motionReview: RollItem?
    let shoot = DeskShoot()
    let receiver: DeskReceiver
    let handover = DeskHandover()
    let arrivalDrafts: ArrivalDraftController
    let tiles = DeskTileStore()
    let lookTiles = StyleThumbnailRenderer()

    @Published private(set) var presences: [CameraPresence] = []
    @Published private(set) var isOpen = false
    @Published private(set) var source = Source.camera
    @Published private(set) var library = Library.ready
    /// True when Photos access is set to Selected Photos rather than Full Access.
    @Published private(set) var isLimitedPhotos = false
    @Published private(set) var screen = DeskScreen.connect
    @Published private(set) var presence: CameraPresence?
    /// Capabilities of the attached device, kept while its roll remains on screen after unplugging.
    @Published private(set) var activeCapabilities: SourceCapabilities?
    @Published private(set) var connection = Connection.none
    @Published private(set) var listing = Listing.reading
    @Published private(set) var roll = DeskRoll()
    @Published private(set) var pile = PickPile.review
    /// The pile on screen, which only changes when a mark, a score or the card does.
    @Published private(set) var rows = DeskPile()
    @Published private(set) var counts: [PickPile: Int] = [:]
    /// Titles over the first picture of each session, for the filmstrip.
    private(set) var titles: [RollItem.ID: String] = [:]
    /// The five-star pictures of this visit.
    private(set) var starred: [RollItem] = []
    @Published private(set) var selection = DeskSelection()
    @Published private(set) var shown = Shown()
    @Published private(set) var closeLook: CloseLook?
    @Published private(set) var lookPhoto: StyleThumbnailRenderer.Photo?
    @Published private(set) var looks = [DeskLook.none]
    @Published private(set) var lookID = DeskLook.none.id
    /// The look the last visit ended with, which has its own place in the row.
    @Published private(set) var lastLookID: String?
    @Published private(set) var crop = DeskCrop.none
    @Published private(set) var destination = DeskDestination.whatsApp
    @Published var work = Work.idle { didSet { workChanged() } }
    @Published private(set) var notice: Notice?
    /// The window the desk is in, whose keys it takes.
    weak var window: NSWindow?
    /// The view the share menu opens from.
    weak var shareAnchor: NSView?

    /// Nil: each picture starts with its own default.
    @Published private var autoChoice: Bool?
    private var arrivals = DeskArrivals()
    private var hasStarted = false
    private var startedAt = ContinuousClock.now
    private var projectAtStart: UUID?
    private(set) var session: CameraSession?
    private var sources = DeskSources()
    private var leftovers = DeskLeftovers()
    private var sleep: DeskSleep?
    /// Set once a quit has given the camera its time, so that it is asked only once.
    private var hasLetGo = false
    private let pictures = DeskPictures()
    /// Draws the camera's small pictures, so that they never wait for a RAW being developed.
    private let proofs = DeskPictures()
    private let closer = DeskPictures()
    private let ready = DeskReadyPictures()
    private let scorer = DeskScorer()
    /// Set by the person's first move, mark or choice. Until then the card may still open on another pile.
    @Published private(set) var hasActed = false
    /// The crop was just shown, and Return copies the picture with it.
    @Published private var isConfirmingCrop = false
    private var marks = DeskMarkHistory()
    private var hasFailedToSave = false
    /// Which way the person is going through the pictures.
    private var direction = 1
    /// Pictures being drawn before they are needed.
    private var nearTasks: [RollItem.ID: (recipe: String, task: Task<Void, Never>)] = [:]
    /// The key held for a close look, and what waits for its release.
    private var closeLookKey: (code: UInt16, monitor: Any?)?
    private var isLookingClosely = false
    private var fetching: RollItem.ID?
    private var fetched: Set<RollItem.ID> = []
    private var renderNumber = 0
    /// Counts deliveries and stops so stale progress updates can never re-enter `.running`.
    private var deliveryNumber = 0
    /// The destination of the delivery currently running, which may differ from the saved photo destination.
    private var activeDestination: DeskDestination?
    /// True once the person explicitly picked a crop in this visit.
    private var hasChosenCrop = false
    /// Only for profiling.
    private var openedAt: UInt64?
    private var smallPhotos = 0
    /// What each destination's last failure was called, so that a later success clears it.
    private var failedDeliveries: [DeskDestination: String] = [:]

    private var watchTask: Task<Void, Never>?
    private var busyTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var rollTask: Task<Void, Never>?
    private var pictureTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var quietTask: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    init(workspace: Workspace, services: CameraDeskServices = .current) {
        self.workspace = workspace
        self.services = services
        receiver = DeskReceiver(services.receiving)
        arrivalDrafts = ArrivalDraftController(workspace: workspace, services: services)
        Self.loaded = self
        shoot.desk = self
        receiver.desk = self
        handover.desk = self
        scorer.found = { [weak self] scores, bursts in
            guard let self, isOpen else { return }
            roll.score(scores, bursts: bursts)
            sort()
        }
        tiles.load = { [weak self] item in
            guard let source = self?.sources.quick(item.id) else { return nil }
            return try? await source.preview(item, .tile)
        }
        tiles.loaded = { [weak self] id in self?.standIn(for: id) }
    }

    // MARK: - Watching

    /// Starts looking for cameras once Lutty has finished starting. Looking opens no session and sends nothing.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        startedAt = .now
        projectAtStart = workspace.projectSession.activeProject?.id
        let center = NSWorkspace.shared.notificationCenter
        sleep = DeskSleep { [weak self] in
            guard let self else { return }
            release()
            await waitForClosing(until: .now + .seconds(10))
        }
        center.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.resume() } }.store(in: &observers)
        // A key let go in another app, or after the window went away, is never heard of here.
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.endCloseLook() } }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [services] _ in services.marks.finish() }.store(in: &observers)
        // Going somewhere else from a menu leaves the desk, so nothing changes unseen underneath it.
        workspace.$page.dropFirst().removeDuplicates()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.leave() } }.store(in: &observers)
        if Self.isNormalLaunch && !workspace.isCaptureSession {
            watch()
            arrivalDrafts.start()
        }
    }

    /// Capture, command-line, tutorial and project launches never open the desk or show the notice.
    private static let isNormalLaunch: Bool = {
        let arguments = CommandLine.arguments.dropFirst()
        let routed = ["--project", "--project-kind", "--capture-", "--tutorial", "--examples", "--samples"]
        return !arguments.contains { argument in
            routed.contains { argument.hasPrefix($0) }
                || (!argument.hasPrefix("-") && FileManager.default.fileExists(atPath: argument))
        }
    }()

    private func watch() {
        guard watchTask == nil else { return }
        let watcher = services.watcher
        watchTask = Task { [weak self] in
            for await list in watcher.presences() {
                guard let self else { return }
                changed(to: list)
            }
        }
    }

    /// A camera that is plugged in while macOS lists none, which happens until the person allows removable volumes.
    @Published private(set) var blockedCamera: String?

    /// Runs while the desk waits for a camera.
    func watchForBlockedCamera() async {
        defer { blockedCamera = nil }
        // Finding a camera takes a moment, and its card up to ten seconds to mount.
        var looks = 0
        while !Task.isCancelled {
            let name = await Task.detached { CameraHardware.current.cameraOnUSB() }.value
            looks = name == nil ? 0 : looks + 1
            let blocked = looks > 5 ? name : nil
            if blocked != blockedCamera { blockedCamera = blocked }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    private func changed(to list: [CameraPresence]) {
        let previous = Set(presences.map(\.id))
        let gone = previous.subtracting(list.map(\.id))
        let arrived = list.filter { !previous.contains($0.id) }
        presences = list
        arrivals.update(list)
        if case .arrived(let presence) = notice {
            if gone.contains(presence.id) {
                notice = nil
                noticeRoll = nil
            } else if let updated = list.first(where: { $0.id == presence.id }), updated != presence {
                notice = .arrived(updated)
                countNew(on: updated)
            }
        }
        if isOpen { adapt(arrived: arrived) }
        react()
    }

    private var surroundings: DeskArrivals.Surroundings {
        let isStarting = startedAt.duration(to: .now) < .seconds(8) && workspace.projectSession.activeProject?.id == projectAtStart
        return .init(isNormalLaunch: Self.isNormalLaunch, isStarting: isStarting, hasProject: workspace.hasActiveProject,
                     isBusy: isWorkspaceBusy, isDeskOpen: isOpen)
    }

    private var isWorkspaceBusy: Bool {
        let record = RecordWorkspace.loaded
        if record?.blocksQuit == true || record?.stream.isOnAir == true || workspace.hasPendingExports { return true }
        if workspace.previewFullscreen || workspace.tutorials.run != nil { return true }
        // Something else has the person's attention: a project on its way in or out, a question or the palette.
        if workspace.projectSession.isTransitioning || workspace.commandPalette.isPresented { return true }
        if NSApp.modalWindow != nil || window?.attachedSheet != nil { return true }
        // Lutty was opened with a file from Finder, so the camera waits its turn.
        return ExportAppDelegate.wasLaunchedWithFiles && startedAt.duration(to: .now) < .seconds(8)
    }

    private func react() {
        let preference = SettingsStore.shared.string(for: "camera.onConnect").flatMap(DeskArrivals.Preference.init(rawValue:)) ?? .open
        let around = surroundings
        switch arrivals.react(preference, around) {
        case .none:
            // Ask again when the recording, stream, export or full-screen preview ends.
            guard around.isBusy, !presences.isEmpty, busyTask == nil else { return }
            busyTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                busyTask = nil
                react()
            }
        case .open(let presence): open(presence)
        case .notice(let presence): show(.arrived(presence), for: .seconds(12))
        }
    }

    private func show(_ new: Notice, for time: Duration) {
        notice = new
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled { self?.notice = nil }
        }
        if case .arrived(let presence) = new { countNew(on: presence) }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    /// What is new on a mounted card, for the notice. A camera under remote control is not opened just to count.
    @Published private(set) var noticeRoll: DeskRoll?
    private func countNew(on presence: CameraPresence) {
        noticeRoll = nil
        guard case .storage(let volumes) = presence.link else { return }
        let roll = services.cardRoll(volumes), history = services.history, marks = services.marks
        Task { [weak self] in
            var counted = DeskRoll()
            counted.choose(await marks.all().mapValues { $0 })
            do {
                for try await items in roll.items() { counted.replace(items, new: await history.isNew(items)) }
            } catch { return }
            guard let self, notice == .arrived(presence) else { return }
            noticeRoll = counted
        }
    }

    // MARK: - Opening and leaving

    /// The Camera button: opens the desk, which looks for the camera at once.
    func open(_ wanted: CameraPresence? = nil) {
        guard !isOpen else { return }
        start()
        watch()
        isOpen = true
        // It may have come up by itself, over a guide to keys that no longer work.
        workspace.shortcutGuide.close()
        openedAt = LuttyProfiler.active.map { _ in DispatchTime.now().uptimeNanoseconds }
        if case .arrived = notice { dismissNotice() }
        busyTask?.cancel()
        busyTask = nil
        arrivals.markAnswered()
        workspace.player.pause()
        if workspace.unifyLoaded { workspace.unify.pausePlayback() }
        RecordWorkspace.loaded?.composite.pause()
        // A field or a control of the project underneath must not go on taking keys.
        window?.makeFirstResponder(nil)
        autoChoice = nil
        hasActed = false
        hasFailedToSave = false
        isLimitedPhotos = false
        hasChosenCrop = false
        work = .idle
        loadChoices()
        receiver.refresh()
        Task.detached(priority: .utility) {
            DeskOutbox.standard.removeOld()
            DeskShoot.folders.removeOld()
            DeskScoreStore.standard.trim()
        }
        let target = wanted.map { wanted in presences.first { $0.id == wanted.id } ?? wanted } ?? DeskArrivals.best(presences)
        if let target {
            source = .camera
            library = .ready
            attach(target)
        } else {
            let saved = services.defaults?.string(forKey: Self.sourceKey).flatMap(Source.init(rawValue:)) ?? .camera
            switch saved {
            case .photos where services.photos.access().canRead:
                source = .photos
                openLibrary()
            case .iPhone:
                source = .iPhone
                openLibrary()
            default:
                // Never ask for Photos permission on open: if not allowed yet, open as today.
                source = .camera
                library = .ready
                attach(nil)
            }
        }
    }

    /// Leaves at once. The camera's settings go back behind the scenes.
    func leave() {
        guard isOpen else { return }
        isOpen = false
        workspace.shortcutGuide.close(.camera)
        arrivals.markAnswered()
        stopWork()
        handover.stop()
        endCloseLook()
        receiver.stop()
        receiver.closePage()
        detach()
        presence = nil
        activeCapabilities = nil
        screen = .connect
        source = .camera
        library = .ready
        isLimitedPhotos = false
        hasChosenCrop = false
        clearPictures()
        tellIfIdle()
    }

    private func clearPictures() {
        roll = DeskRoll()
        rows = DeskPile()
        pile = .review
        counts = [:]
        titles = [:]
        starred = []
        marks = DeskMarkHistory()
        isConfirmingCrop = false
        sources = DeskSources()
        selection = DeskSelection()
        shown = Shown()
        lookPhoto = nil
        tiles.clear()
        scorer.clear()
        fetched = []
        stopDrawing()
        ready.clear()
        Task { [pictures] in await pictures.close() }
    }

    /// True while a session is open or still putting settings back, or a port is open. Also while a camera waits for its
    /// settings, because quitting forgets them.
    var holdsCamera: Bool {
        !hasLetGo && (isRestoring || session != nil || connection == .connecting || leftovers.settings != nil || receiver.isBusy)
    }
    private var isRestoring: Bool { closing != nil }

    /// Waiting on the task itself would have no limit.
    private func waitForClosing(until limit: ContinuousClock.Instant) async {
        while isRestoring, .now < limit { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// For quitting: gives the camera a few seconds to take its settings back, and says so if it did not.
    func letGoForQuit() async {
        let limit = ContinuousClock.now + .seconds(6)
        receiver.stop()
        release()
        await waitForClosing(until: limit)
        while receiver.isBusy, .now < limit { try? await Task.sleep(for: .milliseconds(50)) }
        hasLetGo = true
        let left = isRestoring ? nil : leftovers.settings?.descriptions ?? []
        guard left?.isEmpty != true else { return }
        let alert = NSAlert()
        alert.messageText = "Check the settings on the camera"
        alert.informativeText = left.map { "Lutty changed these and could not put them back. They were \($0.formatted(.list(type: .and)))." }
            ?? "The camera stopped answering, so settings changed in Lutty may still be set on it."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
    }

    /// Ends the session but keeps the desk, for sleep and for a quit that may still be cancelled.
    func release() {
        guard session != nil || connection == .connecting else { return }
        detach()
        connection = .released
    }

    private func resume() {
        guard isOpen, connection == .released else { return }
        attach(presence)
    }

    func tryAgain() {
        detach()
        switch source {
        case .camera: attach(DeskArrivals.best(presences) ?? presence)
        case .photos, .iPhone: openLibrary()
        }
    }

    /// Changes the screen, or the session, to suit what is connected now.
    private func adapt(arrived: [CameraPresence]) {
        switch source {
        case .photos, .iPhone:
            // Only a newly arrived camera or card switches away from Photos or iPhone, and never changes the remembered source.
            guard let best = DeskArrivals.best(arrived), sourceLock == nil, library != .asking else { return }
            endCloseLook()
            receiver.stop()
            receiver.closePage()
            detach()
            presence = nil
            activeCapabilities = nil
            clearPictures()
            hasActed = false
            autoChoice = nil
            isLimitedPhotos = false
            hasChosenCrop = false
            work = .idle
            source = .camera
            library = .ready
            attach(best)
            tellIfIdle()
            return
        case .camera:
            break
        }
        if let presence, let current = presences.first(where: { $0.id == presence.id }) {
            if current != presence {
                if case .storage(let volumes) = current.link, case .storage = presence.link {
                    self.presence = current
                    activeCapabilities = current.capabilities
                    connection = .ready
                    stopFetching()
                    fetched = []
                    stopDrawing()
                    sources.use(card: services.cardRoll(volumes))
                    read()
                    if screen == .pick, case .failed = shown.stage { showCurrent() }
                } else {
                    detach()
                    attach(current)
                    tellIfIdle()
                }
                return
            }
            // Something better may have joined, such as Remote Shoot after MTP.
            if let best = DeskArrivals.best(presences), best != presence, !screen.showsPictures { attach(best) }
            return
        }
        if session != nil {
            // The session waits for the same camera by itself. Any other mode means the person switched it.
            if let remote = presences.first(where: { $0.link == .remote }) {
                presence = remote
            } else if let other = DeskArrivals.best(presences) {
                detach()
                attach(other)
                tellIfIdle()
            }
        } else if let best = DeskArrivals.best(presences) {
            detach()
            attach(best)
            tellIfIdle()
        } else {
            presence = nil
            connection = .none
            if receiver.isOn { screen = .pick } else if roll.items.isEmpty || !screen.showsPictures {
                screen = .connect
                activeCapabilities = nil
            }
            if screen == .pick { showCurrent() }
        }
    }

    private func attach(_ new: CameraPresence?) {
        presence = new
        activeCapabilities = new?.capabilities
        screen = new?.screen(shooting: receiver.isOn ? false : nil) ?? (receiver.isOn ? .pick : .connect)
        switch new?.link {
        case .remote: openSession()
        case .storage(let volumes):
            connection = .ready
            sources.use(card: services.cardRoll(volumes))
            read()
        default: connection = .none
        }
    }

    private func detach() {
        for task in [sessionTask, updateTask, rollTask, pictureTask] { task?.cancel() }
        sessionTask = nil
        updateTask = nil
        rollTask = nil
        pictureTask = nil
        scorer.stop()
        stopFetching()
        fetched = []
        stopDrawing()
        shoot.end()
        sources.use(card: nil)
        connection = .none
        guard let session else { return }
        self.session = nil
        closing = Task { [weak self] in
            let left = await session.close().unrestored
            guard let self else { return }
            closing = nil
            tell(leftovers.closed(left, isNextOpening: connection == .connecting))
        }
    }

    /// Says what the person has to check on the camera.
    private func tell(_ left: [String]?) {
        if let left, !left.isEmpty { show(.notRestored(left), for: .seconds(60)) }
    }

    /// For when the session that was to put the rest back never got that far.
    private func tellIfIdle() {
        if closing == nil, connection != .connecting { tell(leftovers.settings?.descriptions) }
    }

    private func openSession() {
        connection = .connecting
        listing = .reading
        hasLetGo = false
        let previous = closing
        sessionTask = Task { [weak self, services] in
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            let session = await services.makeSession()
            guard let self else { return }
            let left = leftovers.settings
            if let left { await session.adopt(left) }
            guard !Task.isCancelled else { return }
            leftovers.handOver()
            self.session = session
            follow(session)
            do {
                try await session.open(timeout: .seconds(20))
                guard self.session === session else { return }
                connection = .ready
                if case .notRestored = notice { dismissNotice() }
                sources.use(card: services.remoteRoll(session))
                read()
                shoot.begin(session, services: services)
                shoot.watchLive(screen == .shoot)
            } catch {
                guard self.session === session, !Task.isCancelled else { return }
                // The watcher sees it, so the engine's advice to connect it would be wrong.
                let isMissing = (error as? CameraError) == .notFound && presence != nil
                connection = .failed(isMissing ? "Lutty sees the camera but cannot open it."
                    : FailureText.cameraReason(for: error, doing: "open the camera"))
                tell(left?.descriptions)
            }
        }
    }

    private func follow(_ session: CameraSession) {
        updateTask = Task { [weak self] in
            for await update in await session.updates() {
                guard let self, self.session === session else { return }
                switch update {
                case .connection(.reconnecting): connection = .reconnecting
                case .connection(.connected) where connection == .reconnecting: connection = .ready
                case .connection(.failed(let error)): connection = .failed(FailureText.cameraReason(for: error, doing: "stay connected to the camera"))
                case .connection: break
                case .status(let status): shoot.update(services.demo?.adjust(status) ?? status)
                case .focus(let result): shoot.focused(result)
                case .cardChanged: read()
                }
            }
        }
    }

    // MARK: - Photos and iPhone

    /// How many of the newest items in Photos the page shows.
    static let photosLimit = 500

    /// Nil: another source can be chosen now.
    var sourceLock: String? {
        if shoot.isRecording { return "Stop recording first." }
        return work.isRunning || handover.progress != nil ? "Wait until the pictures are copied, or press Stop." : nil
    }

    /// Only ever on the person's own press, and the only place where Lutty asks to read Photos.
    func choose(_ new: Source) {
        guard isOpen, new != source, sourceLock == nil else { return }
        endCloseLook()
        receiver.stop()
        receiver.closePage()
        detach()
        presence = nil
        activeCapabilities = nil
        clearPictures()
        hasActed = false
        autoChoice = nil
        isLimitedPhotos = false
        hasChosenCrop = false
        work = .idle
        source = new
        services.defaults?.set(new.rawValue, forKey: Self.sourceKey)
        library = .ready
        switch new {
        case .camera: attach(DeskArrivals.best(presences))
        case .photos, .iPhone: openLibrary()
        }
        tellIfIdle()
    }

    private func openLibrary() {
        screen = .pick
        connection = .ready
        listing = .reading
        guard source == .photos else {
            library = .ready
            sources.use(card: services.photos.iPhone())
            return read()
        }
        let photos = services.photos, access = photos.access()
        guard access == .notAsked else { return openPhotos(access) }
        library = .asking
        sessionTask = Task { [weak self] in
            let answer = await photos.requestAccess()
            guard !Task.isCancelled, let self, source == .photos else { return }
            openPhotos(answer)
        }
    }

    private func openPhotos(_ access: PhotosAccess) {
        guard access.canRead else {
            isLimitedPhotos = false
            library = .refused
            return
        }
        isLimitedPhotos = access == .limited
        library = .ready
        sources.use(card: services.photos.photos(.init(limit: Self.photosLimit)))
        read()
    }

    func openPhotosSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
    }

    // MARK: - Screens

    /// What the active source can do and what it is called.
    var capabilities: SourceCapabilities {
        switch source {
        case .camera: presence?.capabilities ?? activeCapabilities ?? .sony
        case .photos: .photos
        case .iPhone: .iPhone
        }
    }

    var canSwitchScreen: Bool { presence != nil && capabilities.canShoot && (screen.showsPictures || screen == .needsRemote) }
    /// The device whose card is on screen has gone.
    var isCardGone: Bool { presence == nil && sources.card != nil && activeCapabilities != nil }

    func show(shooting: Bool) {
        guard let presence else { return }
        let next = presence.screen(shooting: shooting)
        guard next != screen else { return }
        screen = next
        work = .idle
        shoot.watchLive(next == .shoot)
        endCloseLook()
        if next == .pick { showCurrent() } else { stopDrawing() }
        workAhead()
    }

    // MARK: - The card

    var current: RollItem? { selection.current.flatMap { roll[$0] } }

    /// Adds pictures to Pick as they come in, from any roll. The newest comes into view like a shot just taken.
    func insert(_ items: [RollItem], from roll: any CameraRoll) {
        guard isOpen, !items.isEmpty else { return }
        sources.receive(items, in: roll)
        let history = services.history, marks = services.marks
        Task { [weak self] in
            let new = await history.isNew(items), saved = await marks.all()
            guard let self, isOpen else { return }
            recall(saved)
            // The second file of a shot replaces what the first one said about it.
            let ids = Set(items.map(\.id))
            arrange(self.roll.items.filter { !ids.contains($0.id) }, new: new)
        }
    }

    // MARK: - Receiving

    /// Setting up changes the camera, so it needs the cable and Remote Shoot.
    var canSetUpReceiving: Bool { session != nil && connection == .ready && capabilities.hasCameraSettings }
    var canReceiveWithoutCable: Bool { capabilities.hasConnectionHelp && presence == nil && receiver.isSetUp && screen.showsPictures }

    /// The card cannot be read because the camera sends its photos instead.
    var offersReceiving: Bool { capabilities.hasCameraSettings && receiver.isSetUp && canSetUpReceiving }

    /// Only ever on the person's own press.
    func startReceiving() {
        guard isOpen else { return }
        work = .idle
        hasLetGo = false
        if presence == nil {
            screen = .pick
            listing = .ready
        } else if screen == .shoot {
            show(shooting: false)
        }
        hasActed = false
        receiver.start()
        // Photos that come in now are all wanted, with or without stars.
        show(.all)
    }

    func receivingChanged() {
        guard isOpen, capabilities.hasConnectionHelp, presence == nil, receiver.state == .off, roll.items.isEmpty, screen == .pick else { return }
        screen = .connect
    }

    /// Something to know that is no reason to stop, unless the person is in the middle of something.
    func say(_ failure: FailureText) {
        if !work.isRunning { work = .failed(failure.text) }
        workspace.report(failure)
    }

    /// Reads the card again after it could not be read.
    func readAgain() {
        if sources.card != nil, connection == .ready { read() } else { tryAgain() }
    }

    private func read() {
        guard let card = sources.card else { return }
        listing = .reading
        rollTask?.cancel()
        let history = services.history, marks = services.marks
        // A card that is read again arrives day by day once more. What is already on screen stays until all of it is in.
        let known = roll.items
        rollTask = Task { [weak self] in
            var last: [RollItem] = []
            self?.recall(await marks.all())
            do {
                for try await items in card.items() {
                    last = items
                    let ids = Set(items.map(\.id)), oldest = items.map(\.taken).min()
                    let list = items + known.filter { item in !ids.contains(item.id) && oldest.map { item.taken < $0 } ?? true }
                    let new = await history.isNew(list)
                    guard let self, !Task.isCancelled else { return }
                    if library != .ready { library = .ready }
                    sources.list(items, isComplete: false)
                    arrange(list, new: new)
                }
                let new = await history.isNew(last)
                guard let self, !Task.isCancelled else { return }
                sources.list(last, isComplete: true)
                arrange(last, new: new)
                listing = .ready
                if let ready = readyText { luttyAnnounce(ready) }
            } catch {
                guard !Task.isCancelled else { return }
                if let problem = error as? PhotosError, problem.isWaitingForPhone {
                    guard let self, source == .iPhone else { return }
                    library = .waiting(problem)
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { read() }
                    return
                }
                if self?.library != .ready { self?.library = .ready }
                self?.listing = .failed(FailureText.cameraReason(for: error, doing: "read the card"))
            }
        }
    }

    /// Marks from earlier visits. What was chosen since they were asked for is newer.
    private func recall(_ saved: [RollItem.ID: MediaMark]) {
        roll.choose(saved.filter { roll.chosen[$0.key] == nil }.mapValues { $0 })
    }

    private func arrange(_ items: [RollItem], new: Set<RollItem.ID>) {
        let newest = roll.items.first?.id
        // The same picture keeps one place, whichever way it came.
        roll.replace(items + sources.received(without: items), new: new)
        sort()
        if !hasActed {
            // The newest picture is what the person came for. Five-star ones are one key away.
            if pile != .all {
                show(.all)
                return workAhead()
            }
        }
        var selection = selection
        if let first = roll.items.first?.id, newest != nil, first != newest, rows.contains(first), !work.isRunning,
           selection.givesWay(done: roll.done) {
            selection.show(first)
        }
        selection.settle(in: rows)
        choose(selection)
        drawNear()
        workAhead()
    }

    /// Works out the pile again after a mark, a score or the card changed. Nothing moves under the person's hands.
    private func sort() {
        starred = roll.fiveStars
        var next = rows
        next.show(roll.rows(pile, shown: rows.rows, current: selection.current), in: roll)
        if next != rows {
            rows = next
            titles = Self.titles(next.pictures.compactMap { roll[$0.id] })
        }
        let counts: [PickPile: Int] = [.picks: starred.count, .review: roll.rows(.review).count, .all: roll.items.count]
        if counts != self.counts { self.counts = counts }
        fetchStarred()
    }

    /// One that would run into the next title is shorter.
    private static func titles(_ items: [RollItem]) -> [RollItem.ID: String] {
        let now = CameraClock(milliseconds: UInt64(max(0, Date.now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) * 1000))
        var titles: [RollItem.ID: String] = [:]
        for session in DeskRoll.sessions(items) {
            guard let first = session.items.first else { continue }
            let title = DeskRoll.title(session.began, now: now)
            titles[first.id] = session.items.count > 1 ? title : title.split(separator: " ").dropLast().joined(separator: " ")
        }
        return titles
    }

    private func show(_ pile: PickPile) {
        self.pile = pile
        rows = DeskPile()
        sort()
        var selection = selection
        // A burst shows its best picture, which need not be the one that was in view.
        if let id = selection.current, !rows.contains(id) { selection.show(rows.row(of: id)?.id) }
        selection.settle(in: rows)
        choose(selection)
    }

    /// The person does something, so the desk no longer decides what is in view.
    private func act() {
        hasActed = true
        isConfirmingCrop = false
    }

    /// Said once, before anything else happens.
    var readyText: String? {
        guard !hasActed, pile != .picks, roll.newFiveStarCount > 0 else { return nil }
        let count = roll.newFiveStarCount
        return count == 1 ? "1 five-star \(noun(starred)) is ready. Press 1 to see it."
            : "\(count) five-star \(noun(starred)) are ready. Press 1 to see them."
    }

    private func noun(_ items: [RollItem]) -> String {
        let one = items.count == 1
        if items.allSatisfy({ $0.kind == .photo }) { return one ? "photo" : "photos" }
        return items.allSatisfy { $0.kind == .clip } ? (one ? "clip" : "clips") : "photos and clips"
    }

    // MARK: - Moving

    func choose(_ pile: PickPile) {
        act()
        show(pile)
    }

    func click(_ id: RollItem.ID, modifiers: NSEvent.ModifierFlags = []) {
        act()
        var selection = selection
        if modifiers.contains(.shift) { selection.extend(to: id, in: rows) } else { selection.show(id) }
        choose(selection)
        if modifiers.contains(.command) { toggleStars() }
    }

    func move(_ step: Int, extending: Bool = false) {
        act()
        direction = step
        var selection = selection
        if extending, let current = selection.current {
            if let next = rows.neighbour(of: current, by: step) { selection.extend(to: next, in: rows) }
        } else {
            selection.show(rows.moved(from: selection.current, by: step))
        }
        choose(selection)
    }

    /// To another picture of the same burst, which opens it.
    func step(_ step: Int) {
        guard let current = selection.current else { return }
        let burst = burst(of: current)
        guard burst.count > 1, let now = burst.firstIndex(of: current) else { return }
        act()
        open(burst)
        direction = step
        let next = now + step
        if burst.indices.contains(next) {
            var selection = selection
            selection.show(burst[next])
            choose(selection)
        }
    }

    /// The pictures of its burst that are in this pile, newest first.
    func burst(of id: RollItem.ID) -> [RollItem.ID] {
        if let row = rows.row(of: id), row.members.count > 1 { return row.members.sorted { roll.place($0) < roll.place($1) } }
        return roll.burst(of: id).filter(rows.contains)
    }

    private func open(_ burst: [RollItem.ID]) {
        rows.open(burst)
        sort()
    }

    func openBurst(_ id: RollItem.ID) {
        act()
        open(burst(of: id))
    }

    func clearRange() {
        var selection = selection
        selection.show(selection.current)
        choose(selection)
    }

    private func choose(_ new: DeskSelection) {
        let changed = new.current != shown.id
        selection = new
        if changed {
            if !work.isRunning { work = .idle }
            scorer.follow(new.current)
            showCurrent()
            // The picture that was in view may have stayed in a pile it no longer belongs to.
            if rows.rows.count != counts[pile] { sort() }
        }
    }

    // MARK: - Marks

    /// Marks the picture in view or the selected ones, and moves on unless it only clears.
    func mark(_ mark: MediaMark) {
        guard let current = selection.current else { return }
        act()
        var ids: Set<RollItem.ID> = [], passed: Set<RollItem.ID> = []
        for id in selection.targets {
            guard let row = rows.row(of: id) else { continue }
            let isOpen = rows.isOpen(row)
            // In an opened burst it is always the one picture.
            if isOpen { ids.insert(id) } else { ids.formUnion(PickOrder.targets(mark, on: row, isOpen: false)) }
            // Five stars settle the whole burst.
            passed.formUnion(isOpen && mark != .pick ? [id] : row.members)
        }
        // Worked out before the marks change the pile.
        let next = mark == .unmarked ? current : rows.next(after: passed) ?? current
        put(mark, on: ids, current: current)
        guard next != current else { return }
        direction = 1
        var selection = selection
        selection.show(next)
        if !rows.contains(next) { selection.settle(in: rows) }
        choose(selection)
    }

    /// Switches five stars and stays. A selection gets them all, unless all have them.
    func toggleStars() {
        guard let current = selection.current else { return }
        act()
        let ids = selection.targets
        put(ids.allSatisfy { roll.mark($0) == .pick } ? .unmarked : .pick, on: ids, current: current)
    }

    /// From the filmstrip's menu, without going there.
    func mark(_ mark: MediaMark, only id: RollItem.ID) {
        act()
        put(mark, on: [id], current: selection.current ?? id)
    }

    private func put(_ mark: MediaMark, on ids: Set<RollItem.ID>, current: RollItem.ID) {
        let ordered = ids.sorted { roll.place($0) < roll.place($1) }
        guard let step = marks.record(mark, on: ordered, in: roll, current: current, pile: pile) else { return }
        roll.markNew(step.returned)
        remember { await $0.forget(Array(step.returned)) }
        save(step.after)
        let what = ids.count == 1 ? "" : ", \(ids.count) pictures"
        luttyAnnounce(mark == .reject ? "Rejected\(what)" : "\(mark.title)\(what)")
    }

    func undo() { restore(marks.undo(), undoing: true) }
    func redo() { restore(marks.redo(), undoing: false) }

    private func restore(_ step: DeskMarkHistory.Step?, undoing: Bool) {
        guard let step else { return NSSound.beep() }
        act()
        if undoing {
            roll.markSeen(step.returned)
            remember { await $0.markHandled(Array(step.returned)) }
        } else {
            roll.markNew(step.returned)
            remember { await $0.forget(Array(step.returned)) }
        }
        save(undoing ? step.before : step.after)
        if pile != step.pile { show(step.pile) }
        // Back to where it was done. The marks are already as they were, so the picture has its place again.
        if roll[step.current] != nil {
            if !rows.contains(step.current), let row = rows.row(of: step.current) { open(row.members) }
            var selection = selection
            if rows.contains(step.current) { selection.show(step.current) }
            choose(selection)
        }
        luttyAnnounce(undoing ? "Undone" : "Done again")
    }

    /// At once, so that neither leaving nor a pulled cable can lose a choice.
    private func save(_ changes: [RollItem.ID: MediaMark?]) {
        roll.choose(changes)
        sort()
        let doing = "save the stars you gave"
        services.marks.save(changes) { [weak self] error in
            Task { @MainActor in
                guard let self, self.hasFailedToSave != (error != nil) else { return }
                self.hasFailedToSave = error != nil
                if let error {
                    self.say(FailureText(doing: doing, unaffected: "Lutty keeps them and tries again.", error: error))
                } else { self.workspace.succeeded(doing: doing) }
            }
        }
    }

    /// Takes pictures out of To Review without copying anything.
    func markSeen(_ id: RollItem.ID) {
        act()
        let ids = selection.range.contains(id) ? selection.range : [id]
        if let current = selection.current, ids.contains(current), pile == .review, let next = rows.next(after: ids) {
            var selection = selection
            selection.show(next)
            choose(selection)
        }
        roll.markSeen(ids)
        sort()
        remember { await $0.markHandled(Array(ids)) }
    }

    private func finish(_ ids: [RollItem.ID]) {
        roll.markDone(ids)
        remember { await $0.markHandled(ids) }
    }

    /// One after another, so that an undo is never overtaken by what it undoes.
    private func remember(_ change: @escaping @Sendable (any RollHistory) async -> Void) {
        let history = services.history, before = historyTask
        historyTask = Task {
            await before?.value
            await change(history)
        }
    }

    // MARK: - Working ahead

    /// Scores the card and fetches what will be wanted, while the pictures are on screen.
    private func workAhead() {
        guard isOpen, screen == .pick else {
            scorer.stop()
            return stopFetching()
        }
        let photos = roll.items.filter { $0.kind == .photo }
        // An iPhone would have to send every picture for it, and has no time for that.
        guard source != .iPhone else { return }
        // A camera answers one request at a time. A card and this Mac's disk serve several.
        let isLocal = session == nil
        scorer.score(photos, first: starred.map(\.id), width: isLocal ? 3 : 1) { [weak self] item in
            guard let source = self?.sources.quick(item.id) else { throw CameraError.disconnected }
            let photo = isLocal && item.hasRAW ? await source.inPlace(item) : nil
            return (try await source.preview(item, .screen, .background), photo)
        }
        fetchStarred()
    }

    /// Fetches the files of five-star photos into the private cache, so that handing them over is nearly immediate.
    private func fetchStarred() {
        let wanted = isOpen && screen == .pick && connection == .ready && handover.progress == nil
            ? starred.filter { $0.kind == .photo && roll.new.contains($0.id) } : []
        if let fetching, wanted.contains(where: { $0.id == fetching }) { return }
        stopFetching()
        guard let item = wanted.first(where: { !fetched.contains($0.id) && !sources.isInPlace($0.id) }),
              let source = sources.originals(item.id) else { return }
        fetching = item.id
        let kept = Set(wanted.map(\.id))
        fetchTask = Task(priority: .utility) { [weak self] in
            // One that fails is simply copied later, and says then what is wrong.
            let hasRoom = (try? await source.fetchAhead(item, keeping: kept)) ?? true
            guard !Task.isCancelled, let self else { return }
            fetching = nil
            // Without room for this one there is none for the rest either.
            fetched.formUnion(hasRoom ? [item.id] : kept)
            fetchStarred()
        }
    }

    private func stopFetching() {
        fetchTask?.cancel()
        fetchTask = nil
        fetching = nil
    }

    // MARK: - The picture in view

    var isMounted: Bool { if case .storage = presence?.link { true } else { false } }

    /// Shows what is ready at once, and works on the rest: the camera's small picture first, and the file itself once the
    /// person stays with it.
    private func showCurrent() {
        pictureTask?.cancel()
        guard let item = current, let source = sources.quick(item.id) else {
            shown = Shown()
            lookPhoto = nil
            endCloseLook()
            return
        }
        let started = LuttyProfiler.active.map { _ in DispatchTime.now().uptimeNanoseconds }
        if shown.id != item.id || shown.stage != .full || ready[item.id, recipe(for: item)] == nil {
            var next = Shown(id: item.id)
            if let picture = ready[item.id, recipe(for: item)] {
                next = Shown(id: item.id, image: picture.image, stage: picture.isFull ? .full : .quick, seconds: picture.seconds)
            } else {
                next.image = tiles.image(for: item.id)
            }
            shown = next
            if next.stage != .waiting { LuttyProfiler.active?.record("camera.step", since: started, page: "ready") }
        }
        drawNear()
        if isLookingClosely { lookClosely() }
        let isMounted = isMounted || sources.isReceived(item.id)
        let opensClipsInLutty = capabilities.opensClipsInLutty
        pictureTask = Task { [weak self, pictures, proofs] in
            let slow = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, let self, shown.id == item.id, shown.stage == .waiting { shown.stage = .slow }
            }
            defer { slow.cancel() }
            do {
                let proof = try await source.preview(item, .screen, .now)
                if let self, ready[item.id, recipe(for: item)] == nil {
                    let recipe = recipe(for: item)
                    let image = try await proofs.finish(proof, proofRecipe(item))
                    try Task.checkCancellation()
                    drawn(item, image, recipe)
                    LuttyProfiler.active?.record("camera.step", since: started, page: "drawn")
                    if let opened = openedAt {
                        LuttyProfiler.active?.record("camera.open", since: opened)
                        openedAt = nil
                    }
                }
                // Holding an arrow key never gets further than this.
                try await Task.sleep(for: .milliseconds(120))
                if let self, let image = CIImage(data: proof, options: [.applyOrientationProperty: true]) { lookPhoto = lookPhoto(of: image) }
                if await source.needsDownload(item) {
                    if let self, !Task.isCancelled, shown.id == item.id { shown.isInCloud = true }
                    return
                }
                // The delivered file settles what is seen. A clip is too big to fetch over the cable just to look at, and
                // a drone clip already shows its 720p embedded preview without holding a file handle on the volume.
                let opensClipInPlace = isMounted && (!opensClipsInLutty || item.isSLog3)
                guard (item.kind == .photo && item.canOpen) || (item.kind == .clip && opensClipInPlace) else { return }
                try await Task.sleep(for: .milliseconds(180))
                guard let file = try await source.files(item, .quick, progress: { _ in }).first else { return }
                let seconds = try await pictures.open(file, key: item.id)
                await self?.render(item.id, isFinal: true, seconds: seconds)
                if item.kind == .clip || !item.hasJPEG { await self?.refreshLookPhoto(item.id) }
            } catch {
                guard !Task.isCancelled, let self, shown.id == item.id else { return }
                shown.stage = .failed(FailureText.cameraReason(for: error, doing: "show the picture"))
            }
        }
    }

    /// The filmstrip's small picture stands in until the camera has sent a better one, so the stage is never empty.
    private func standIn(for id: RollItem.ID) {
        guard shown.id == id, shown.image == nil, let image = tiles.image(for: id) else { return }
        shown.image = image
    }

    /// Auto for a RAW is measured on the RAW. The camera's picture of it is corrected already.
    private func proofRecipe(_ item: RollItem) -> DeskRecipe {
        var recipe = recipe(for: item)
        if !item.hasJPEG { recipe.auto = false }
        return recipe
    }

    /// Keeps a drawn picture, and shows it when its turn has come.
    private func drawn(_ item: RollItem, _ image: CGImage, _ recipe: DeskRecipe) {
        guard isOpen, recipe.key == self.recipe(for: item).key else { return }
        if ready[item.id, recipe]?.isFull != true { ready.keep(.init(image: image, recipe: recipe.key), for: item.id) }
        guard shown.id == item.id, shown.stage != .full else { return }
        shown.image = image
        shown.stage = .quick
    }

    /// Has several pictures ready in the direction of travel and one behind, so that a step only has to show one.
    private func drawNear() {
        guard isOpen, screen == .pick, let current = selection.current else { return stopDrawing() }
        let near = rows.near(current, going: direction).compactMap { roll[$0] }
        // The one in view may have been on its way already, and that is still the quickest.
        let wanted = Set(near.map(\.id)).union([current])
        for (id, entry) in nearTasks where !wanted.contains(id) || roll[id].map({ recipe(for: $0).key }) != entry.recipe {
            entry.task.cancel()
            nearTasks[id] = nil
        }
        for item in near where nearTasks[item.id] == nil {
            let recipe = recipe(for: item)
            guard ready[item.id, recipe] == nil, let source = sources.quick(item.id) else { continue }
            let toDraw = proofRecipe(item)
            nearTasks[item.id] = (recipe.key, Task { [weak self, proofs] in
                let image: CGImage? = if let proof = try? await source.preview(item, .screen, .ahead), !Task.isCancelled {
                    try? await proofs.finish(proof, toDraw)
                } else { nil }
                guard !Task.isCancelled, let self else { return }
                nearTasks[item.id] = nil
                if let image { drawn(item, image, recipe) }
            })
        }
    }

    private func stopDrawing() {
        nearTasks.values.forEach { $0.task.cancel() }
        nearTasks = [:]
    }

    /// A picture for the look tiles that did not come from the picture in view. Numbered downwards, so the tiles never
    /// take it for one that did.
    func lookPhoto(of image: CIImage) -> StyleThumbnailRenderer.Photo {
        smallPhotos -= 1
        return .init(revision: smallPhotos, image: image)
    }

    /// Draws the file itself. False when it is not open.
    @discardableResult
    private func render(_ id: RollItem.ID, isFinal: Bool = false, seconds: Double? = nil) async -> Bool {
        guard let item = roll[id] else { return false }
        renderNumber += 1
        let number = renderNumber, recipe = recipe(for: item)
        do {
            guard let image = try await pictures.render(id, recipe) else { return false }
            guard number == renderNumber, shown.id == id else { return true }
            let seconds = seconds ?? shown.seconds
            ready.keep(.init(image: image, recipe: recipe.key, isFull: true, seconds: seconds), for: id)
            // It fades in, because a developed RAW never quite matches the camera's own picture of it.
            luttyWithAnimation(isFinal && shown.stage != .full ? .easeOut(duration: 0.2) : nil) {
                shown = Shown(id: id, image: image, stage: .full, seconds: seconds)
            }
        } catch {
            guard number == renderNumber, shown.id == id, !(error is CancellationError) else { return true }
            shown.stage = .failed(FailureText.cameraReason(for: error, doing: "draw the picture"))
        }
        return true
    }

    private func refreshLookPhoto(_ id: RollItem.ID) async {
        let photo = await pictures.tilePhoto()
        if shown.id == id { lookPhoto = photo }
    }

    private func recipeChanged() {
        if !work.isRunning { work = .idle }
        isConfirmingCrop = false
        shoot.lookChanged()
        guard screen == .pick, let item = current else { return }
        Task { [weak self, proofs] in
            guard let self, await !render(item.id), let source = sources.quick(item.id) else { return }
            // The file is not open yet, so the camera's small picture gets the new look.
            let recipe = recipe(for: item)
            guard let proof = try? await source.preview(item, .screen, .now),
                  let image = try? await proofs.finish(proof, proofRecipe(item)) else { return }
            drawn(item, image, recipe)
        }
        drawNear()
    }

    // MARK: - A close look

    /// For as long as `key` is held: the eyes or the focus point, as sharp as the best picture at hand has them.
    func beginCloseLook(key: UInt16?) {
        guard !isLookingClosely, current?.kind == .photo else { return }
        act()
        isLookingClosely = true
        if let key {
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
                MainActor.assumeIsolated {
                    if event.keyCode == self?.closeLookKey?.code { self?.endCloseLook() }
                }
                return event
            }
            closeLookKey = (key, monitor)
        }
        lookClosely()
    }

    func endCloseLook() {
        closeLookKey?.monitor.map(NSEvent.removeMonitor)
        closeLookKey = nil
        closeTask?.cancel()
        closeTask = nil
        isLookingClosely = false
        if closeLook != nil { closeLook = nil }
    }

    /// For VoiceOver and the mouse, which cannot hold a key.
    func toggleCloseLook() { if isLookingClosely { endCloseLook() } else { beginCloseLook(key: nil) } }

    /// Moving on while the key is held compares the same place in the next picture.
    private func lookClosely() {
        closeTask?.cancel()
        guard let item = current, item.kind == .photo, let source = sources.quick(item.id) else { return endCloseLook() }
        let point = roll.scores[item.id]?.closeUp ?? CGPoint(x: 0.5, y: 0.5), look = look
        closeTask = Task { [weak self, proofs, closer] in
            if let proof = try? await source.preview(item, .screen, .now), let image = try? await proofs.closeUp(proof, look: look, at: point) {
                self?.showCloseUp(image, of: item.id)
            }
            // A file that can be read where it is comes first. Over the cable the quickest one is fetched.
            var file = await source.inPlace(item)
            if file == nil, await !source.needsDownload(item) { file = try? await source.files(item, .quick, progress: { _ in }).first }
            if !Task.isCancelled, let file, let image = try? await closer.closeUp(file, look: look, at: point) {
                self?.showCloseUp(image, of: item.id)
            }
        }
    }

    private func showCloseUp(_ image: CGImage, of id: RollItem.ID) {
        if !Task.isCancelled, isLookingClosely, selection.current == id { closeLook = CloseLook(id: id, image: image) }
    }

    // MARK: - Look, Auto and crop

    var look: DeskLook { looks.first { $0.id == lookID } ?? .none }

    var isAuto: Bool {
        if let autoChoice { return autoChoice }
        return screen == .shoot ? false : current?.startsWithAuto ?? false
    }

    var recipe: DeskRecipe { DeskRecipe(look: look, auto: isAuto, crop: crop) }

    func recipe(for item: RollItem) -> DeskRecipe {
        DeskRecipe(look: look, auto: autoChoice ?? item.startsWithAuto, crop: crop)
    }

    /// True once the person has decided about Auto, so a project does not go back to its own default.
    var hasChosenAuto: Bool { autoChoice != nil }

    private static let lookKey = "LuttyCameraDeskLook.v1"
    private static let destinationKey = "LuttyCameraDeskDestination.v1"
    private static let sourceKey = "LuttyCameraDeskSource.v1"

    private func loadChoices() {
        // The bundled example styles repeat two of the stock ones.
        let stock = Set(workspace.stockStyles.map(\.title)), bundle = Bundle.main.bundlePath
        let own = workspace.looks.filter { look in
            look.suggestedRole != "input"
                && !(stock.contains(look.title) && workspace.styleToken(look)?.hasPrefix(bundle) == true)
        }
        var list = (own + workspace.stockStyles).compactMap { cube in
            workspace.styleToken(cube).map {
                DeskLook(id: $0, title: cube.kind != .stock && stock.contains(cube.title) ? "\(cube.title) · Yours" : cube.title, cube: cube)
            }
        }
        let last = services.defaults?.string(forKey: Self.lookKey)
        lastLookID = list.contains { $0.id == last } ? last : nil
        if let index = list.firstIndex(where: { $0.id == lastLookID }) { list.insert(list.remove(at: index), at: 0) }
        looks = [.none] + list
        lookID = lastLookID ?? DeskLook.none.id
        destination = services.defaults?.string(forKey: Self.destinationKey).flatMap(DeskDestination.init(rawValue:)) ?? .whatsApp
        crop = destination.crop ?? .none
        hasChosenCrop = false
    }

    func chooseLook(_ id: String) {
        guard id != lookID, looks.contains(where: { $0.id == id }) else { return }
        lookID = id
        services.defaults?.set(id, forKey: Self.lookKey)
        recipeChanged()
    }

    func stepLook(_ step: Int) {
        let now = looks.firstIndex { $0.id == lookID } ?? 0
        chooseLook(looks[min(looks.count - 1, max(0, now + step))].id)
    }

    func toggleAuto() {
        autoChoice = !isAuto
        recipeChanged()
    }

    func chooseCrop(_ new: DeskCrop) {
        guard new != crop else { return }
        crop = new
        hasChosenCrop = true
        // The two Instagram shapes are one choice: the crop decides which it is.
        if destination.crop != nil, new != .none { choose(new == .portrait ? .instagramPost : .instagramStory) }
        recipeChanged()
    }

    private func choose(_ new: DeskDestination) {
        destination = new
        services.defaults?.set(new.rawValue, forKey: Self.destinationKey)
    }

    // MARK: - Delivery

    /// How many pictures a quick delivery acts on: the selected ones, or the one in view.
    var targetCount: Int { screen == .shoot ? (shoot.latest == nil ? 0 : 1) : selection.targets.count }

    /// The pictures the solid button hands over: this visit's five-star ones. Older ones only while they are on screen.
    var toStyle: [RollItem] { screen == .pick && (pile == .picks || roll.newFiveStarCount > 0) ? starred : [] }

    /// The items in Pick that the quick delivery button acts on.
    var targetItems: [RollItem] {
        screen == .pick ? selection.targets.sorted { roll.place($0) < roll.place($1) }.compactMap { roll[$0] } : []
    }

    /// True when Return on the current selection opens clips directly in Lutty (copying and verifying first).
    var opensSelectedClipDirectly: Bool {
        screen == .pick && !isConfirmingCrop && capabilities.opensClipsInLutty
            && !targetItems.isEmpty && targetItems.allSatisfy { $0.kind == .clip }
    }

    /// The destination shown on the quick button and pressed by Return when not styling.
    var primaryDestination: DeskDestination {
        screen == .pick && !isConfirmingCrop
            ? DeskDestination.primary(chosen: destination, targets: targetItems, capabilities: capabilities)
            : destination
    }

    /// The solid button is **Style 42 Photos** as soon as one picture has five stars. A crop that was just shown is
    /// copied first, because that is what Return was announced to do. On a drone, clips still open directly in Lutty.
    var isStyling: Bool { !toStyle.isEmpty && !isConfirmingCrop && !opensSelectedClipDirectly }

    var styleTitle: String {
        let items = toStyle
        // With another pile open, the picture in view need not be one of them.
        let which = pile == .picks ? "" : "Five-Star "
        return "Style \(items.count) \(which)" + noun(items).capitalized.replacingOccurrences(of: " And ", with: " and ")
    }

    func style() {
        act()
        handover.start()
        stopFetching()
    }

    func originals(_ id: RollItem.ID) -> (any CameraRoll)? { sources.originals(id) }

    /// The picture is on a card or iPhone that cannot be reached now.
    func isAway(item id: RollItem.ID) -> Bool {
        if source == .iPhone { return !services.photos.isPhoneAvailable() && !sources.isInPlace(id) }
        return connection != .ready && !sources.isInPlace(id)
    }

    func waitForDelivery() async {
        while work.isRunning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    func deliver(_ wanted: DeskDestination) {
        guard !work.isRunning, screen.showsPictures, library == .ready, targetCount > 0 else { return }
        let keepsPhotoDestination = opensSelectedClipDirectly && wanted == .openInLutty
        let allClips = screen == .pick && !targetItems.isEmpty && targetItems.allSatisfy { $0.kind == .clip }
        let deliveryCapabilities = capabilities
        act()
        let previousCrop = destination.crop
        if !keepsPhotoDestination { choose(wanted) }
        if wanted.crop == nil, previousCrop != nil, !hasChosenCrop, crop == previousCrop {
            crop = .none
            recipeChanged()
        }
        if let needed = wanted.crop, crop != needed {
            crop = needed
            recipeChanged()
            isConfirmingCrop = screen == .pick
            work = .done("This is the crop. Press Return to copy.")
            return
        }
        let jobs = screen == .shoot ? shoot.jobs() : targetItems.compactMap(job)
        guard !jobs.isEmpty else { return }
        deliveryNumber += 1
        let run = deliveryNumber
        activeDestination = wanted
        let delivery = DeskDelivery(jobs: jobs, destination: wanted, sourceCapabilities: deliveryCapabilities, write: services.write)
        work = .running(delivery.progressText(0), nil)
        workTask = Task { [weak self] in
            let outcome = await delivery.run { [weak self] text, fraction in
                guard let self, self.deliveryNumber == run, self.workTask != nil, self.work.isRunning else { return }
                self.work = .running(text, fraction)
            }
            guard let self, self.deliveryNumber == run, !Task.isCancelled else { return }
            self.workTask = nil
            self.activeDestination = nil
            await complete(outcome, wanted, count: jobs.count, isClip: allClips)
        }
    }

    func stopWork() {
        deliveryNumber += 1
        activeDestination = nil
        workTask?.cancel()
        workTask = nil
        if work.isRunning { work = .idle }
    }

    /// Pictures are being copied to this Mac, or wait for the camera to come back. Quitting asks first.
    var isCopyingOriginals: Bool {
        (work.isRunning && (activeDestination ?? primaryDestination).takesOriginals) || handover.progress != nil
    }

    func stopCopyingOriginals() {
        if work.isRunning, (activeDestination ?? primaryDestination).takesOriginals { stopWork() }
        handover.stop()
    }

    func motionFiles(_ item: RollItem) async throws -> [URL] {
        guard let source = sources.originals(item.id) else { throw CameraError.closed }
        return try await source.files(item, .all) { _ in }
    }

    func burstPreview(_ item: RollItem) async throws -> Data {
        guard let source = sources.quick(item.id) else { throw CameraError.closed }
        return try await source.preview(item, .screen, .now)
    }

    func job(for item: RollItem) -> DeskDelivery.Job? {
        guard let source = sources.quick(item.id), let originals = sources.originals(item.id) else { return nil }
        return DeskDelivery.Job(id: item.id, name: item.name, recipe: recipe(for: item), taken: item.taken,
                                canOpen: item.canOpen,
                                quick: { try await source.files(item, .quick, progress: $0) },
                                copy: { try await originals.copy(item, .all, into: $0, progress: $1) })
    }

    /// A shot from this visit, which the camera has on its card even when the list on screen is older.
    func copy(shot item: RollItem, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL]? {
        try await sources.card?.copy(item, .all, into: folder, progress: progress)
    }

    private func complete(_ outcome: DeskDelivery.Outcome, _ destination: DeskDestination, count: Int, isClip: Bool = false) async {
        let files = outcome.files
        let doing = destination.doing(count: count, isClip: isClip)
        guard !files.isEmpty else {
            fail(destination, FailureText(doing: doing, reason: outcome.failure ?? "Nothing was copied."))
            return
        }
        var text: String, folder: URL?
        switch destination {
        case .whatsApp, .whatsAppHD, .instagramPost, .instagramStory:
            let contents = await Task.detached(priority: .userInitiated) { DeskClipboard.read(files) }.value
            guard let contents, DeskClipboard.write(contents, to: services.pasteboard) else {
                fail(destination, FailureText(doing: doing, reason: "macOS did not take the picture onto the clipboard. Try again."))
                return
            }
            text = files.count == 1 ? "Copied. Press ⌘V in the chat." : "Copied \(files.count). Press ⌘V in the chat."
            if destination.crop != nil { text = "Copied. Press ⌘V in Instagram, or in Finder to save the file." }
        case .share:
            ShareButton.present(urls: files, relativeTo: shareAnchor)
            text = "Ready to share."
        case .photos:
            do {
                try await DeskDelivery.saveToPhotos(files)
            } catch {
                fail(destination, FailureText.camera(error, doing: doing))
                return
            }
            text = files.count == 1 ? "Saved to Photos." : "Saved \(files.count) to Photos."
        case .importFiles:
            folder = files.first?.deletingLastPathComponent()
            let isHere = !outcome.ids.isEmpty && outcome.ids.allSatisfy(sources.isInPlace)
            text = isHere ? "Already on this Mac." : "Imported \(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files") and checked."
        case .openInLutty:
            guard !outcome.imports.isEmpty else {
                fail(destination, FailureText(doing: doing, reason: outcome.failure ?? "Lutty cannot open this kind of file."))
                return
            }
            finish(outcome.ids)
            work = .idle
            settled(destination)
            // The hand-over leaves the desk, which cancels `workTask`. A cancelled task can't save or create a project.
            workTask = nil
            await openInLutty(outcome.imports, problem: outcome.failure)
            return
        }
        finish(outcome.ids)
        recordSharedDeliveries(outcome.delivered, destination: destination)
        clearRange()
        // It has been downloaded now.
        if shown.isInCloud { showCurrent() }
        if let failure = outcome.failure {
            fail(destination, FailureText(doing: destination.doing(count: nil), unaffected: text, reason: failure))
        } else {
            settled(destination)
            work = .done(text, folder: folder)
        }
    }

    /// Beside the button, and in the status bar and Activity for after the desk closes.
    private func fail(_ destination: DeskDestination, _ failure: FailureText) {
        settled(destination)
        failedDeliveries[destination] = failure.doing
        work = .failed(failure.text)
        workspace.report(failure)
    }

    /// Clears what an earlier try at the same delivery left in the status bar.
    private func settled(_ destination: DeskDestination) {
        if let doing = failedDeliveries.removeValue(forKey: destination) { workspace.succeeded(doing: doing) }
    }

    private func recordSharedDeliveries(_ delivered: [DeskDelivery.Delivered], destination: DeskDestination) {
        guard !delivered.isEmpty else { return }
        let label: (id: String, name: String)? = switch destination {
        case .whatsApp: ("whatsapp", "WhatsApp")
        case .whatsAppHD: ("whatsapp-hd", "WhatsApp HD")
        case .instagramPost: ("instagram-feed", "Instagram Feed")
        case .instagramStory: ("instagram-story", "Instagram Story")
        case .share: ("share", "Share")
        case .photos: ("photos", "Photos")
        case .importFiles, .openInLutty: nil
        }
        guard let label else { return }
        for item in delivered {
            let edit = SharedHistoryStore.libraryEdit(from: item.grade, lookToken: item.lookToken)
            workspace.recordSharedExport(
                source: item.source,
                outputs: [item.output],
                edit: edit,
                destinationID: label.id,
                destinationName: label.name,
                projectID: nil,
                projectPath: nil
            )
        }
    }

    private func workChanged() {
        quietTask?.cancel()
        switch work {
        case .idle, .running: return
        case .done(let text, _): luttyAnnounce(text)
        case .failed(let text): luttyAnnounce(text, urgent: true)
        }
        guard case .done = work else { return }
        quietTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.work = .idle }
        }
    }

    // MARK: - Keys

    /// With Full Keyboard Access on, Tab moves between the desk's own controls instead of its screens.
    static var tabSwitchesScreen: Bool { !NSApp.isFullKeyboardAccessEnabled }

    /// Returns true when the desk took the key. Keys it has no use for are kept from the project underneath, except
    /// the ones that belong to macOS.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if !Self.tabSwitchesScreen {
            let isTab = event.keyCode == 48 && flags.isDisjoint(with: [.command, .option, .control])
            if isTab || ShortcutRouter.focusOwns(event) { return false }
        }
        if let page = receiver.page, flags.isDisjoint(with: [.command, .option, .control]) {
            switch event.keyCode {
            case 53: receiver.closePage()
            case 36, 76: if !event.isARepeat { answer(page) }
            default: break
            }
            return true
        }
        let key = DeskKey(code: event.keyCode, character: event.charactersIgnoringModifiers?.lowercased() ?? "",
                          command: flags.contains(.command), shift: flags.contains(.shift),
                          option: flags.contains(.option), control: flags.contains(.control))
        if let command = key.command(on: screen) {
            // A step that comes late is left out, so the pictures stop when the key is let go.
            if event.isARepeat, ProcessInfo.processInfo.systemUptime - event.timestamp > 0.1 { return true }
            // First, so nothing that opens finds the guide in front of it.
            if workspace.shortcutGuide.isOpen, canRun(command) { workspace.shortcutGuide.ran(keepsOpen: command == .switchScreen) }
            guard library == .ready || command == .leave || command == .fullScreen || command == .main else { return true }
            if command == .closeLook { if !event.isARepeat { beginCloseLook(key: event.keyCode) } } else {
                perform(command, isRepeat: event.isARepeat)
            }
            return true
        }
        if workspace.isGuideKey(event) {
            workspace.toggleShortcutGuide()
            return true
        }
        return !key.isForSystem
    }

    func perform(_ command: DeskCommand, isRepeat: Bool = false) {
        switch command {
        case .move(let step, let extending): move(step, extending: extending)
        case .step(let step): self.step(step)
        case .look(let step): stepLook(step)
        // Holding any other key down must not repeat it.
        case _ where isRepeat: break
        case .mark(let mark): self.mark(mark)
        case .toggleStars: toggleStars()
        case .undo: undo()
        case .redo: redo()
        case .closeLook: toggleCloseLook()
        case .auto: toggleAuto()
        case .pile(let pile): choose(pile)
        case .main: mainAction()
        case .deliver(let destination): deliver(destination)
        case .switchScreen: show(shooting: screen == .pick)
        case .shutter: shoot.takePhoto()
        case .record: shoot.toggleRecording()
        case .fullScreen: window?.toggleFullScreen(nil)
        case .leave: leave()
        }
    }

    /// Whether a key would do something now. The guide leaves out the ones that would not.
    func canRun(_ command: DeskCommand) -> Bool {
        switch command {
        case .leave, .fullScreen: true
        case .main: solidButton != nil
        case .switchScreen: Self.tabSwitchesScreen && canSwitchScreen
        case .pile, .auto: hasControls
        case .look: hasControls && looks.count > 1
        case .move: hasControls && rows.pictures.count > 1
        case .step: hasControls && selection.current.map { burst(of: $0).count > 1 } == true
        case .mark, .toggleStars: hasControls && selection.current != nil
        case .closeLook: hasControls && current?.kind == .photo
        case .undo: hasControls && marks.canUndo
        case .redo: hasControls && marks.canRedo
        case .deliver: hasControls && targetCount > 0 && !work.isRunning
        case .shutter: hasControls && connection == .ready && !shoot.isRecording
        case .record: hasControls && connection == .ready
        }
    }

    /// The pictures or live view are on screen, and not a panel in their place.
    private var hasControls: Bool {
        guard screen.showsPictures, receiver.page == nil, library == .ready else { return false }
        switch connection {
        case .failed, .released: return false
        case .connecting where roll.items.isEmpty: return false
        default: return screen == .shoot || !roll.items.isEmpty
        }
    }

    /// The one solid button on the screen, which Return presses.
    enum SolidButton: Equatable {
        case tryAgain, readAgain, receive, openCopied, style, deliver, backToPick, privacySettings, photosSettings
        case openRecord(String)
    }

    /// Nil: there is none, or it can't be pressed now.
    var solidButton: SolidButton? {
        if library != .ready { return library == .refused ? .photosSettings : nil }
        switch screen {
        case .pick, .shoot:
            if case .failed = connection { return .tryAgain }
            if connection == .released { return .tryAgain }
            if case .stopped = receiver.state, screen == .pick, roll.items.isEmpty { return .receive }
            if case .failed = listing, screen == .pick, roll.items.isEmpty { return offersReceiving ? .receive : .readAgain }
            if source == .photos, isLimitedPhotos, listing == .ready, screen == .pick, roll.items.isEmpty { return .photosSettings }
            if let progress = handover.progress, screen == .pick { return progress.isWaiting && progress.done > 0 ? .openCopied : nil }
            if isStyling { return .style }
            return targetCount > 0 && !work.isRunning ? .deliver : nil
        case .webcam(let deviceID): return .openRecord(deviceID)
        case .needsRemote: return .backToPick
        case .connect:
            if blockedCamera != nil { return .privacySettings }
            return receiver.isSetUp ? .receive : nil
        case .transferOnly: return nil
        }
    }

    private func mainAction() {
        switch solidButton {
        case .tryAgain: tryAgain()
        case .readAgain: readAgain()
        case .receive: startReceiving()
        case .openCopied: handover.openNow()
        case .style: style()
        case .deliver: deliver(primaryDestination)
        case .backToPick: show(shooting: false)
        case .privacySettings: openPrivacySettings()
        case .photosSettings: openPhotosSettings()
        case .openRecord(let deviceID): openRecord(deviceID)
        case nil: break
        }
    }

    /// Return on a receiving page presses its solid button.
    private func answer(_ page: DeskReceiver.Page) {
        switch page {
        case .overview, .ready: startReceiving()
        case .setUp: receiver.setUp()
        case .failed: receiver.show(receiver.isSetUp ? .overview : .setUp)
        case .working: break
        }
    }
}
