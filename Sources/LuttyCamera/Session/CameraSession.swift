import Foundation
import LuttyFoundation

/// How long the session waits for the camera. Tests shorten these.
public struct CameraTiming: Sendable {
    public var settle = Duration.seconds(3)
    public var poll = Duration.milliseconds(120)
    public var focus = Duration.seconds(2)
    public var touchPause = Duration.milliseconds(250)
    public var shutter = Duration.seconds(4)
    /// The camera ignores a press that follows the last one too closely. It needed 0.4 seconds in its fastest drive mode.
    public var shutterPause = Duration.milliseconds(500)
    public var movie = Duration.seconds(8)
    public var movieStart = Duration.seconds(2)
    public var lookInstall = Duration.seconds(12)
    public var retry = Duration.milliseconds(150)
    public var recovery = Duration.seconds(2)
    public var debounce = Duration.milliseconds(25)
    /// How long listings and copies give way to a camera that is still taking or writing pictures.
    public var cardPause = Duration.seconds(8)
    /// How long a shot may take to appear on the card before it is reported missing.
    public var cardWrite = Duration.seconds(20)
    /// How long live view still shows the old picture after the mode or Log Shooting reads back as changed.
    public var modePicture = Duration.seconds(1)
    /// The same for a monitor look.
    public var lookPicture = Duration.milliseconds(500)

    public init() {}
}

/// A connected Sony camera: settings, live view, capture, card and looks behind one actor.
///
/// Every setting the session changes is remembered and put back by `close()`. Always call `close()`, also after
/// an error or cancellation: it does not depend on the caller's task still running.
public actor CameraSession {
    public enum Connection: Equatable, Sendable {
        case idle, connecting, connected
        /// The cable or power went. The session waits for the camera and carries on when it returns.
        case reconnecting
        case failed(CameraError)
        case closed
    }

    public enum Update: Sendable {
        case connection(Connection)
        case status(CameraStatus)
        case focus(FocusResult)
        /// Pictures or clips were added to or removed from the card.
        case cardChanged
    }

    public struct CloseReport: Equatable, Sendable {
        /// Everything that could not be put back, for the next session. It includes what other cameras still wait for.
        public var unrestored = UnrestoredSettings()
        /// The same in words, with the value each setting had.
        public var notRestored: [String] { unrestored.descriptions }
    }

    static let requiredOperations: Set<PTPOperation> = [
        .objectInfo, .object, .connect, .extensionInfo, .setProperty, .control, .properties,
    ]

    private let connector: any CameraConnector
    private let reconnects: Bool
    let timing: CameraTiming
    let clock = ContinuousClock()

    public private(set) var connection = Connection.idle
    public private(set) var device: CameraDeviceInfo?
    public private(set) var status: CameraStatus

    /// When Lutty last pressed the shutter fully, for measuring how long pictures take to arrive.
    public internal(set) var lastRelease: ContinuousClock.Instant?

    var lane: CommandLane?
    var properties: [UInt16: PTPProperty] = [:]
    var journal = SettingsJournal()
    /// The camera the journal is about.
    private var camera: CameraMark?
    /// What earlier sessions left behind, until its camera connects.
    private var earlier = UnrestoredSettings()
    /// Held by each multi-step sequence, so a shutter press and a mode switch never mix.
    let control = AsyncLock()
    private let propertyLock = AsyncLock()
    private var eventTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var closing: Task<CloseReport, Never>?
    private var lastFullRead: ContinuousClock.Instant?
    private var observers: [UUID: AsyncStream<Update>.Continuation] = [:]

    // Event bookkeeping, reset by the operation that waits on it.
    var sawEvent = false
    var focusEvent: FocusResult?
    var shutterFired = false
    var uploadResult: UInt32?
    var movieResult: UInt32?
    var shutterIsDown = false
    var isTouching = false
    var areaBeforeTouch: UInt64?
    /// Closing stops a recording only if Lutty started it. One that the person started since then is theirs.
    var startedRecording = false
    var isStartingRecording = false
    var cardHasContents = false
    var shutterReleased: ContinuousClock.Instant?

    // Live view and capture state, used by the extensions.
    var liveSubscribers: [UUID: AsyncStream<LiveViewFrame>.Continuation] = [:]
    var livePump: Task<Void, Never>?
    var liveFrameCount = 0
    var picturesChanging = 0
    var pictureSettles: ContinuousClock.Instant?
    var lastStaleFrame = 0
    var capture: CaptureState?

    /// `reconnects` keeps the session alive across an unplug, which suits the app. A command-line run turns it off.
    public init(connector: any CameraConnector = ImageCaptureConnector.shared, reconnects: Bool = true,
                timing: CameraTiming = CameraTiming()) {
        self.connector = connector
        self.reconnects = reconnects
        self.timing = timing
        status = CameraStatus(device: nil, properties: [:])
    }

    // MARK: Open and close

    /// Takes over what an earlier session could not put back. It happens when this session closes, not before,
    /// because the person still works with those values. Another camera's settings are kept for the close report.
    /// Call it before `open()`.
    public func adopt(_ earlier: UnrestoredSettings) { self.earlier.add(earlier) }

    /// Connects and reads every setting. `timeout` limits the search for a camera, nil waits for one.
    public func open(timeout: Duration? = .seconds(20)) async throws {
        switch connection {
        case .idle, .failed: break
        case .closed: throw CameraError.closed
        default: return
        }
        setConnection(.connecting)
        do {
            do {
                try await establish(timeout: timeout)
            } catch CameraError.refused, CameraError.timedOut {
                // The camera sometimes refuses a session opened just after the last one closed. A second try works.
                try await Task.sleep(for: timing.recovery)
                try await establish(timeout: timeout)
            }
        } catch {
            if connection != .closed { setConnection(.failed(error as? CameraError ?? .notFound)) }
            throw error
        }
    }

    private func establish(timeout: Duration?) async throws {
        let transport = try await connector.connect(timeout: timeout)
        guard connection != .closed else {
            await transport.close()
            throw CameraError.closed
        }
        let lane = CommandLane(transport)
        self.lane = lane
        sawEvent = false
        eventTask = Task { [weak self] in
            for await event in transport.events { await self?.receive(event, from: lane) }
        }
        do {
            if connection == .reconnecting {
                // In a task of its own, so `close()` does not cut it off.
                try await Task { try await handshake() }.value
            } else { try await handshake() }
        } catch {
            if self.lane === lane { self.lane = nil }
            await transport.close()
            throw error
        }
        setConnection(.connected)
        publishStatus()
    }

    private func handshake() async throws {
        let reply = try await require(.deviceInfo, step: "its description").data
        let info = try CameraDeviceInfo(reply), mark = try CameraDeviceInfo.mark(reply)
        guard info.manufacturer.localizedCaseInsensitiveContains("Sony"),
              Self.requiredOperations.allSatisfy({ info.operations.contains($0.rawValue) }) else {
            throw CameraError.unsupported("\(info.model) does not offer remote control. "
                + "On the camera, set USB Connection Mode to Remote Shooting (PC Remote).")
        }
        device = info
        if mark != camera { changeCamera(to: mark) }
        for phase in [UInt32(1), 2] { _ = try await require(.connect, [phase, 0, 0], step: "the connection") }
        _ = try await require(.extensionInfo, [0x12C], step: "the connection", attempts: 20)
        _ = try await require(.connect, [3, 0, 0], step: "the connection")
        // The property list is only trustworthy after the camera's first change event.
        let deadline = clock.now.advanced(by: .milliseconds(400))
        while !sawEvent, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        properties = [:]
        try await refresh(full: true)
        guard !properties.isEmpty else { throw CameraError.badReply("The settings list is empty.") }
        if raw(PropertyCode.hostPriority) != 1 { journal.forgetDial() }
    }

    /// Each camera gets back only its own settings, also when another one is plugged in while this session waits.
    private func changeCamera(to mark: CameraMark) {
        parkJournal()
        camera = mark
        startedRecording = false
        journal = earlier.take(mark)
    }

    private func parkJournal() {
        journal.forgetDial()
        if let camera { earlier.add(journal, of: camera) }
        journal = SettingsJournal()
    }

    /// Puts every changed setting back and ends the session. Safe to call twice and from a cancelled task.
    @discardableResult
    public func close() async -> CloseReport {
        if let closing { return await closing.value }
        let task = Task { await self.shutDown() }
        closing = task
        return await task.value
    }

    private func shutDown() async -> CloseReport {
        endCapture()
        // Stops waiting for the camera. If it is just back, the greeting is finished first, because only then can
        // settings be put back.
        reconnectTask?.cancel()
        await reconnectTask?.value
        livePump?.cancel()
        liveSubscribers.values.forEach { $0.finish() }
        liveSubscribers = [:]
        await control.acquire()
        defer { control.release() }
        var report = CloseReport()
        if lane != nil {
            await letGoOfButtons()
            await restoreSettings()
        }
        parkJournal()
        report.unrestored = earlier
        setConnection(.closed)
        if let lane { await lane.transport.close() }
        lane = nil
        eventTask?.cancel()
        observers.values.forEach { $0.finish() }
        observers = [:]
        return report
    }

    /// Makes the changes so far permanent, for a person who asked for the setting itself rather than a shot.
    /// The mode dial still takes over again when the session closes.
    public func keepChanges() {
        let modes = journal.modes
        journal = SettingsJournal()
        let context = context
        for code in [PropertyCode.hostPriority, PropertyCode.programMode] {
            if let original = modes[code] { journal.record(code, original: original, in: context) }
        }
    }

    // MARK: Updates

    /// Connection and status changes. Slow readers lose the oldest updates, never the latest.
    public func updates() -> AsyncStream<Update> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Update>.makeStream(bufferingPolicy: .bufferingNewest(64))
        guard connection != .closed else {
            continuation.finish()
            return stream
        }
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        continuation.yield(.connection(connection))
        continuation.yield(.status(status))
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
    private func publish(_ update: Update) { observers.values.forEach { $0.yield(update) } }

    private func setConnection(_ new: Connection) {
        guard connection != new, connection != .closed else { return }
        connection = new
        publish(.connection(new))
    }

    private func publishStatus() {
        let new = CameraStatus(device: device, properties: properties)
        guard new != status else { return }
        status = new
        publish(.status(new))
    }

    // MARK: Commands

    func send(_ operation: PTPOperation, _ parameters: [UInt32] = [], data: Data? = nil,
              priority: AsyncLock.Priority = .control) async throws -> PTPReply {
        guard let lane else { throw connection == .closed ? CameraError.closed : CameraError.disconnected }
        do {
            return try await lane.send(PTPCommand(operation, parameters), data: data, priority: priority)
        } catch CameraError.timedOut(let step) {
            // A camera that stops answering keeps the old transaction open, so only a new session recovers it.
            loseLink(lane, wasUnplugged: false)
            throw CameraError.timedOut(step)
        }
    }

    /// Sends until the camera says OK, waiting out "not now" answers.
    @discardableResult
    func require(_ operation: PTPOperation, _ parameters: [UInt32] = [], data: Data? = nil, step: String,
                 priority: AsyncLock.Priority = .control, attempts: Int = 8) async throws -> PTPReply {
        var attempt = 1
        while true {
            let reply = try await send(operation, parameters, data: data, priority: priority)
            if reply.isOK { return reply }
            guard attempt < attempts, PTPResponse.notNow.contains(reply.code) else {
                throw CameraError.refused(step, reply.code)
            }
            attempt += 1
            try await Task.sleep(for: timing.retry)
        }
    }

    func press(_ button: CameraControl, _ isDown: Bool) async throws {
        try await require(.control, [UInt32(button.rawValue), 1], data: Self.bytes(isDown ? 2 : 1, 2),
                          step: "a button press")
    }

    static func bytes(_ raw: UInt64, _ width: Int) -> Data {
        Data((0..<width).map { UInt8(truncatingIfNeeded: raw >> (8 * UInt64($0))) })
    }

    /// Runs one multi-step sequence at a time.
    func exclusively<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await control.acquire()
        defer { control.release() }
        guard closing == nil else { throw CameraError.closed }
        return try await body()
    }

    private func letGoOfButtons() async {
        if shutterIsDown { await releaseShutter() }
        if isTouching {
            try? await press(.cancelTouch, true)
            try? await press(.cancelTouch, false)
            isTouching = false
        }
        if startedRecording, raw(PropertyCode.recordingState) == 1 { try? await toggleRecording(to: false) }
    }

    // MARK: Events and properties

    private func receive(_ event: CameraTransportEvent, from source: CommandLane) {
        guard lane === source else { return }
        guard case .camera(let event) = event else { return loseLink(source, wasUnplugged: true) }
        sawEvent = true
        switch event.code {
        case PTPEventCode.captured:
            shutterFired = true
            capture?.fired += 1
        case PTPEventCode.focusStatus:
            let result = FocusResult(raw: UInt64(event.parameters.first ?? 0))
            focusEvent = result
            publish(.focus(result))
        case PTPEventCode.uploadResult: uploadResult = event.parameters.first
        case PTPEventCode.movieResult: movieResult = event.parameters.first
        case PTPEventCode.contentsChanged:
            // Kind 1 is an addition. After anything else the card may be empty.
            if event.parameters.dropFirst().first != 1 { cardHasContents = false }
            publish(.cardChanged)
            collectNewContents()
        default: break
        }
        scheduleRefresh()
    }

    /// Change events never say what changed and come in clusters, so one read covers several.
    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [timing] in
            try? await Task.sleep(for: timing.debounce)
            refreshTask = nil
            try? await refresh()
        }
    }

    /// Reads changed settings, or all of them on request and every few seconds in case a change was missed.
    func refresh(full: Bool = false) async throws {
        await propertyLock.acquire()
        defer { propertyLock.release() }
        let source = lane
        let isFull = full || lastFullRead.map { clock.now - $0 > .seconds(5) } ?? true
        let reply = try await require(.properties, [isFull ? 0 : 1, 1], step: "its settings")
        guard lane === source else { throw CameraError.disconnected }
        let changes: [PTPProperty]
        do {
            changes = try PTPProperty.decodeList(reply.data)
        } catch {
            LuttyLog.record.error("Camera settings reply not understood: \(String(describing: error), privacy: .public)")
            throw CameraError.badReply("Its settings list is damaged.")
        }
        if isFull { lastFullRead = clock.now }
        merge(changes)
    }

    private func merge(_ changes: [PTPProperty]) {
        let wasRecording = raw(PropertyCode.recordingState) == 1
        for property in changes { properties[property.code] = property }
        if !wasRecording, raw(PropertyCode.recordingState) == 1 { captureSawRecordingStart() }
        if raw(PropertyCode.recordingState) != 1, !isStartingRecording { startedRecording = false }
        if pendingImageIsReady { collectProofs() }
        publishStatus()
    }

    func raw(_ code: UInt16) -> UInt64? { properties[code]?.current.raw }

    /// Waits for the camera to reach a state. Returns false if it does not get there in time.
    func wait(_ timeout: Duration, until isDone: () -> Bool) async throws -> Bool {
        let start = clock.now
        var nextRead = start
        while true {
            if isDone() { return true }
            guard lane != nil else { throw CameraError.disconnected }
            if clock.now - start >= timeout { return false }
            if clock.now >= nextRead {
                try await refresh()
                nextRead = clock.now.advanced(by: timing.poll)
            } else {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    // MARK: Losing the link

    private func loseLink(_ source: CommandLane, wasUnplugged: Bool) {
        guard lane === source, connection != .closed else { return }
        lane = nil
        eventTask?.cancel()
        cardHasContents = false
        shutterIsDown = false
        shutterReleased = nil
        isTouching = false
        guard reconnects, closing == nil, connection == .connected else {
            if connection == .connected {
                setConnection(.failed(wasUnplugged ? .disconnected : .timedOut("a command")))
            }
            Task { await source.transport.close() }
            return
        }
        setConnection(.reconnecting)
        reconnectTask = Task { [timing] in
            await source.transport.close()
            do {
                // One retry only: a camera that stays silent needs a person, not a loop.
                if !wasUnplugged { try await Task.sleep(for: timing.recovery) }
                do {
                    try await establish(timeout: wasUnplugged ? nil : .seconds(20))
                } catch where !(error is CancellationError) {
                    try await Task.sleep(for: timing.recovery)
                    try await establish(timeout: .seconds(20))
                }
                resumeCapture()
            } catch {
                setConnection(.failed(error as? CameraError ?? .disconnected))
            }
        }
    }
}
