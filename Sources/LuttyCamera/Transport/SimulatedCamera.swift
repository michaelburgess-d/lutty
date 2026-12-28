import Foundation

/// An in-memory camera that behaves like the real ILCE-7CM2, including its bad habits: it answers OK to writes
/// it ignores, refuses while busy, and can be unplugged in the middle of a transfer.
///
/// Tests and the command-line contract suite use it, so neither needs hardware.
public actor SimulatedCamera {
    /// What goes wrong, and when.
    public struct Faults: Sendable {
        /// Writes to these settings answer OK and change nothing.
        public var ignoredWrites: Set<UInt16> = []
        /// A new server entry answers OK and is not stored.
        public var ignoresServers = false
        /// Operations that answer "device busy" this many more times.
        public var busyReplies: [PTPOperation: Int] = [:]
        /// Unplugs the camera after this many more file reads.
        public var unplugAfterReads: Int?
        /// File reads that return one byte too few.
        public var shortReads = 0
        /// Stops the camera from firing, as when focus fails.
        public var shutterIsStuck = false
        /// Never focuses, so it fires in manual focus only.
        public var cannotFocus = false
        /// Stops the camera from recording, as when the card is full.
        public var movieIsStuck = false
        /// Drops the proof of every shot, as when the camera's queue is full.
        public var losesProofs = false
        /// How long live view keeps showing the picture from before a mode or look change.
        public var pictureLag = Duration.zero
        /// Stops answering altogether.
        public var isSilent = false

        public init() {}
    }

    /// A real picture or clip for the simulated card. Its files are read from disk only when the camera is asked.
    struct Stock: Sendable {
        var item: RollItem
        var files: [(kind: CardFile.Kind, url: URL)]
    }

    public static let model = "ILCE-7CM2"
    private static let cardStart: UInt64 = 1_797_900_000_000

    public var faults = Faults()
    /// Every command received, in order.
    public private(set) var log: [PTPCommand] = []
    public private(set) var contents: [CardContent] = []
    public private(set) var looks: [Int: String] = [:]
    /// The places the camera can send files to, with the passwords it was given.
    private(set) var servers = (1...9).map { CameraServer(id: $0) }
    public private(set) var isPlugged = true
    /// Made up, and different for each simulated camera.
    private let serial = UUID().uuidString

    private var properties: [UInt16: PTPProperty] = [:]
    private var changed: Set<UInt16> = []
    private var pending: [(info: PendingImageInfo, data: Data)] = []
    private var upload: LookUpload?
    private var links: [UUID: AsyncStream<CameraTransportEvent>.Continuation] = [:]
    private var burst: Task<Void, Never>?
    /// The real camera remembers a frame rate for each movie format and a quality for each rate.
    private var rates: [UInt64: UInt64] = [:]
    private var qualities: [UInt64: UInt64] = [:]
    private var focusPoint = (x: 0.5, y: 0.5)
    private var ignoresTouchUntil = ContinuousClock.now
    private var ignoresShutterUntil = ContinuousClock.now
    private var nextFile = 1
    private var nextID: UInt32 = 0x20000
    private var clockTick = cardStart
    private var liveFrames = 0
    private var liveWasRead = false
    /// What live view shows, and since when something else is due.
    private var shown: UInt64 = 0
    private var due: (picture: UInt64, at: ContinuousClock.Instant)?
    private var fileSize: Int
    private var stock: (@Sendable () -> [Stock])?
    /// Card paths whose bytes come from a real file.
    private var realFiles: [String: URL] = [:]

    public init(fileSize: Int = 200_000) {
        self.fileSize = fileSize
        for property in Self.initialProperties { properties[property.code] = property }
    }

    /// `stock` fills the card when the first link opens, so making the camera costs nothing.
    init(isPlugged: Bool = true, stock: @escaping @Sendable () -> [Stock]) {
        fileSize = 200_000
        self.isPlugged = isPlugged
        self.stock = stock
        for property in Self.initialProperties { properties[property.code] = property }
    }

    public func inject(_ change: @Sendable (inout Faults) -> Void) { change(&faults) }
    public func value(_ setting: CameraSetting) -> UInt64? { properties[setting.code]?.current.raw }
    public func value(code: UInt16) -> UInt64? { properties[code]?.current.raw }

    /// Changes a setting on the body, as a person would.
    public func turnDial(_ setting: CameraSetting, to raw: UInt64) { assign(setting.code, raw) }

    func assume(_ code: UInt16, _ raw: UInt64) { assign(code, raw) }

    /// The camera's own shutter button.
    public func pressShutterButton() { shoot() }

    /// The camera's own movie button.
    public func pressMovieButton() { toggleMovie() }

    /// Puts an existing shot on the card, so a listing has something to show.
    public func addPhoto(named stem: String, rating: Int = 0, isProtected: Bool = false, kinds: [CardFile.Kind] = [.jpeg, .raw]) {
        clockTick += 1_000
        store(stem: stem, rating: rating, isProtected: isProtected, kinds: kinds)
    }

    public func addClip(named stem: String, shotMarks: Int = 0, gamma: Int = 53) {
        clockTick += 1_000
        nextID += 1
        let file = CardFile(id: 5, path: "B:/PRIVATE/M4ROOT/CLIP/\(stem).MP4", kind: .movie, size: UInt64(fileSize * 2),
                            width: 1920, height: 1080,
                            video: .init(codec: "H264", framesPerSecond: 50, megabitsPerSecond: 50, gamma: gamma))
        contents.append(CardContent(id: nextID, kind: .clip, createdUTC: .init(milliseconds: clockTick),
                                    created: .init(milliseconds: clockTick), shotMarks: shotMarks, files: [file]))
        listChanged()
    }

    private func add(_ entry: Stock) {
        nextID += 1
        let isClip = entry.item.kind == .clip
        let files = entry.files.enumerated().map { index, file in
            let path = (isClip ? "B:/PRIVATE/M4ROOT/CLIP/" : "B:/DCIM/100MSDCF/") + file.url.lastPathComponent
            realFiles[path] = file.url
            let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let video = CardFile.Video(codec: "H264", framesPerSecond: 50, megabitsPerSecond: 50, gamma: entry.item.isSLog3 ? 85 : 53)
            return CardFile(id: UInt16(index + 1), path: path, kind: file.kind, size: UInt64(size), width: isClip ? 1920 : 7008,
                            height: isClip ? 1080 : 4672, video: isClip ? video : nil)
        }
        clockTick = max(clockTick, entry.item.taken.milliseconds)
        contents.append(CardContent(id: nextID, kind: isClip ? .clip : .still, createdUTC: entry.item.taken, created: entry.item.taken,
                                    rating: entry.item.rating, isProtected: entry.item.isProtected,
                                    shotMarks: entry.item.hasShotMarks ? 1 : 0, files: files))
        listChanged()
    }

    public func unplug() {
        isPlugged = false
        burst?.cancel()
        links.values.forEach {
            $0.yield(.disconnected)
            $0.finish()
        }
        links = [:]
    }

    public func plugIn() {
        isPlugged = true
        assign(PropertyCode.hostPriority, 0)
        leaveRemoteMode()
    }

    // MARK: Link

    fileprivate func attach() -> (UUID, AsyncStream<CameraTransportEvent>) {
        stock?().forEach(add)
        stock = nil
        let id = UUID()
        let (stream, continuation) = AsyncStream<CameraTransportEvent>.makeStream()
        links[id] = continuation
        return (id, stream)
    }

    fileprivate func detach(_ id: UUID) {
        links.removeValue(forKey: id)?.finish()
        // The real body gives the mode dial back when the session closes, and keeps everything else.
        assign(PropertyCode.hostPriority, 0)
        leaveRemoteMode()
    }

    private func emit(_ code: UInt16, _ parameters: [UInt32] = []) {
        links.values.forEach { $0.yield(.camera(PTPEvent(code, parameters))) }
    }

    private func assign(_ code: UInt16, _ raw: UInt64) {
        guard properties[code]?.current != .integer(raw) else { return }
        properties[code]?.current = .integer(raw)
        changed.insert(code)
        emit(PTPEventCode.propertyChanged, [0xFFFF_FFFF])
    }

    private func setAvailability(_ codes: [UInt16], _ availability: PTPProperty.Availability) {
        for code in codes where properties[code]?.availability != availability {
            properties[code]?.availability = availability
            changed.insert(code)
        }
    }

    fileprivate func answer(_ command: PTPCommand, _ data: Data?, link: UUID) async throws -> PTPReply {
        guard isPlugged, links[link] != nil else { throw CameraError.disconnected }
        log.append(command)
        if faults.isSilent { throw CameraError.timedOut(String(format: "0x%04X", Int(command.operation.rawValue))) }
        if let left = faults.busyReplies[command.operation], left > 0 {
            faults.busyReplies[command.operation] = left - 1
            return PTPReply(code: 0x2019)
        }
        return try reply(to: command, data)
    }

    private func reply(to command: PTPCommand, _ data: Data?) throws -> PTPReply {
        let parameters = command.parameters
        switch command.operation {
        case .deviceInfo:
            return PTPReply(data: CameraDeviceInfo(manufacturer: "Sony Corporation", model: Self.model, firmware: "2.01",
                                                   operations: Set(PTPOperation.allCases.map(\.rawValue)))
                .encoded(serial: serial))
        case .connect: return PTPReply(data: Data(count: 8))
        case .extensionInfo:
            emit(PTPEventCode.propertyChanged, [0xFFFF_FFFF])
            return PTPReply(data: Data(count: 8))
        case .properties:
            let isFull = parameters.first == 0
            let list = properties.values.filter { isFull || changed.contains($0.code) }.sorted { $0.code < $1.code }
            changed = []
            return PTPReply(data: PTPProperty.encodeList(list))
        case .setProperty: return set(UInt16(truncatingIfNeeded: parameters.first ?? 0), data ?? Data())
        case .control: return press(UInt16(truncatingIfNeeded: parameters.first ?? 0), data ?? Data())
        case .objectInfo:
            guard let image = pending.first else { return PTPReply(code: PTPResponse.accessDenied) }
            return PTPReply(data: image.info.encoded)
        case .object: return object(parameters.first)
        case .displayStrings:
            let named: [CameraLabelList.Label] = [.init(value: 1, text: "S-Log3"), .init(value: 2, text: "s709"),
                                                  .init(value: 3, text: "709(800%)")]
            let slots = (1...16).map { slot in
                CameraLabelList.Label(value: UInt64(0x100 + slot), text: "User\(slot):\(looks[slot] ?? CameraLookSlot.emptyLabel)")
            }
            return PTPReply(data: CameraLabelList.encode([.init(kind: CameraLabelList.baseLooks, type: .u16, labels: named + slots)]))
        case .uploadLook:
            guard let data, let upload = try? LookUpload(data) else { return PTPReply(code: 0x2002) }
            self.upload = upload
            return PTPReply()
        case .installLook: return install(data ?? Data())
        case .servers:
            guard pending.isEmpty else { return PTPReply(code: 0x2019) }
            // Passwords never come back.
            return PTPReply(data: ServerList.encode(servers.map {
                var server = $0
                server.password = Secret("")
                return server
            }))
        case .setServer: return setServer(data ?? Data())
        case .captureDates:
            return PTPReply(data: CardListing.encode(dates: Set(contents.map(\.created.startOfDay)).sorted()))
        case .contents: return list(parameters)
        case .readFile: return try readFile(parameters)
        case .previewImage: return PTPReply(data: preview(parameters))
        }
    }

    // MARK: Settings and controls

    private func set(_ code: UInt16, _ data: Data) -> PTPReply {
        let raw = data.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let property = properties[code], property.isWritable, property.allows(raw),
              !faults.ignoredWrites.contains(code) else { return PTPReply() }
        if code == PropertyCode.removeLook {
            looks[Int(raw)] = nil
            return PTPReply()
        }
        let format = value(.movieFormat) ?? 0, rate = value(.frameRate) ?? 0
        rates[format] = rate
        qualities[format << 8 | rate] = value(.movieQuality)
        assign(code, raw)
        switch code {
        case CameraSetting.movieFormat.code, CameraSetting.frameRate.code:
            if code == CameraSetting.movieFormat.code { assign(CameraSetting.frameRate.code, rates[raw] ?? 6) }
            let key = (value(.movieFormat) ?? 0) << 8 | (value(.frameRate) ?? 0)
            assign(CameraSetting.movieQuality.code, qualities[key] ?? 0x3F)
        case PropertyCode.hostPriority:
            setAvailability([PropertyCode.programMode], raw == 1 ? .writable : .displayOnly)
            if raw == 0 { leaveRemoteMode() }
        case PropertyCode.programMode: modeChanged()
        case PropertyCode.logMode: modeChanged()
        case PropertyCode.sending:
            let isOn = raw == 2
            assign(PropertyCode.cardListReady, isOn ? 0 : 1)
            setAvailability([PropertyCode.serverConnection, PropertyCode.serverError], isOn ? .displayOnly : .unavailable)
            assign(PropertyCode.serverConnection, isOn ? 1 : 4)
        default: break
        }
        return PTPReply()
    }

    /// Says how the camera's own connection to its server went.
    func connectToServer(_ status: UInt64, error: UInt64 = 0) {
        assign(PropertyCode.serverError, error)
        assign(PropertyCode.serverConnection, status)
    }

    private func setServer(_ data: Data) -> PTPReply {
        // With pictures waiting it says yes and does nothing.
        guard pending.isEmpty, !faults.ignoresServers else { return PTPReply() }
        guard let new = try? ServerList.decode(data) else { return PTPReply(code: 0x2002) }
        // An entry cannot be cleared: without a host the camera says yes and keeps the old one.
        for server in new where !server.isEmpty { servers = servers.map { $0.id == server.id ? server : $0 } }
        if servers.contains(where: { !$0.isEmpty }) { setAvailability([PropertyCode.sending], .writable) }
        return PTPReply()
    }

    func fill(server: CameraServer) { servers = servers.map { $0.id == server.id ? server : $0 } }

    private func leaveRemoteMode() {
        assign(PropertyCode.programMode, 1)
        setAvailability([PropertyCode.programMode], .displayOnly)
        modeChanged()
    }

    private func modeChanged() {
        let isMovie = ShootingMode(raw: value(code: PropertyCode.programMode) ?? 1)?.kind == .movie
        let isLog = value(code: PropertyCode.logMode) == 0x501
        let movie: PTPProperty.Availability = isMovie ? .writable : .unavailable
        setAvailability([PropertyCode.logMode, PropertyCode.removeLook, PropertyCode.lookSlotToEdit, PropertyCode.lookSlotInput], movie)
        setAvailability([0xE001, PropertyCode.monitorLook], isMovie && isLog ? .writable : .unavailable)
        setAvailability([PropertyCode.transferSize, CameraSetting.fileFormat.code], isMovie ? .displayOnly : .writable)
        setAvailability([CameraSetting.pictureProfile.code, CameraSetting.creativeLook.code], isMovie && isLog ? .unavailable : .writable)
        assign(PropertyCode.lookImportAllowed, isMovie ? 1 : 0)
        assign(PropertyCode.touchAllowed, isMovie ? 0 : 1)
    }

    private func press(_ code: UInt16, _ data: Data) -> PTPReply {
        guard let control = CameraControl(rawValue: code) else { return PTPReply(code: 0x2005) }
        let isDown = data.first == 2
        switch control {
        case .halfPress:
            let isManual = value(.focusMode) == 1
            if !isDown { ignoresTouchUntil = .now + .milliseconds(20) }
            assign(PropertyCode.focusStatus, isDown && !isManual ? (faults.shutterIsStuck || faults.cannotFocus ? 3 : 2) : 1)
            emit(PTPEventCode.focusStatus, [UInt32(value(code: PropertyCode.focusStatus) ?? 1)])
        case .release:
            burst?.cancel()
            burst = nil
            guard isDown else {
                ignoresShutterUntil = .now + .milliseconds(20)
                break
            }
            guard !faults.shutterIsStuck, !faults.cannotFocus || value(.focusMode) == 1, .now >= ignoresShutterUntil else { break }
            let drive = value(.drive) ?? 1
            if let seconds = CameraSetting.selfTimer(CameraSetting.drive.name(for: drive)) {
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    shoot()
                }
                break
            }
            shoot()
            if drive != 1 {
                burst = Task {
                    while (try? await Task.sleep(for: .milliseconds(25))) != nil { shoot() }
                }
            }
        case .movieButton:
            if isDown, !faults.movieIsStuck { toggleMovie() }
        case .touch:
            guard value(code: PropertyCode.touchAllowed) == 1, .now >= ignoresTouchUntil else { break }
            moveFocus(data)
            assign(PropertyCode.cancelTouchAllowed, 1)
        case .cancelTouch:
            focusPoint = (0.5, 0.5)
            assign(PropertyCode.cancelTouchAllowed, 0)
        case .focusSpot:
            if (value(.focusArea) ?? 0) >= 0x101 { moveFocus(data) }
        }
        return PTPReply()
    }

    private func toggleMovie() {
        let isRecording = value(code: PropertyCode.recordingState) == 1
        assign(PropertyCode.recordingState, isRecording ? 0 : 1)
        emit(PTPEventCode.movieResult, [1, 0, 0])
        if isRecording { addClip(named: String(format: "C%04d", contents.count + 1), gamma: value(.log) == 0x501 ? 85 : 53) }
    }

    private func moveFocus(_ data: Data) {
        var reader = PTPReader(data)
        guard let point = try? reader.u32() else { return }
        focusPoint = (Double(point >> 16) / 639, Double(point & 0xFFFF) / 479)
    }

    private func install(_ data: Data) -> PTPReply {
        guard data.count == 6, let upload else { return PTPReply(code: 0x2002) }
        let slot = Int(data[data.startIndex + 4]) | Int(data[data.startIndex + 5]) << 8
        let isMovie = value(code: PropertyCode.lookImportAllowed) == 1
        if isMovie { looks[slot] = upload.name }
        emit(PTPEventCode.uploadResult, [isMovie ? 1 : 4, LookUpload.installParameter, 0])
        return PTPReply()
    }

    // MARK: Pictures

    private func shoot() {
        clockTick += 100
        let stem = String(format: "DSC%05d", nextFile)
        nextFile += 1
        let kinds: [CardFile.Kind] = switch value(.fileFormat) {
        case 1: [.raw]
        case 2: [.jpeg, .raw]
        default: [.jpeg]
        }
        emit(PTPEventCode.captured)
        if !faults.losesProofs {
            pending.append((PendingImageInfo(format: 0x3801, size: Self.jpeg.count, name: stem + ".JPG"), Self.jpeg))
            showPending()
            emit(PTPEventCode.objectAdded, [CameraObject.pendingImage])
        }
        store(stem: stem, kinds: kinds)
    }

    private func store(stem: String, rating: Int = 0, isProtected: Bool = false, kinds: [CardFile.Kind]) {
        nextID += 1
        let files = kinds.enumerated().map { index, kind in
            CardFile(id: UInt16(index + 1), path: "B:/DCIM/100MSDCF/\(stem).\(kind == .raw ? "ARW" : "JPG")", kind: kind,
                     size: UInt64(kind == .raw ? fileSize : fileSize / 8), width: 7008, height: 4672)
        }
        contents.append(CardContent(id: nextID, kind: .still, createdUTC: .init(milliseconds: clockTick),
                                    created: .init(milliseconds: clockTick), rating: rating, isProtected: isProtected,
                                    files: files))
        listChanged()
    }

    private func listChanged() {
        assign(PropertyCode.cardListTime, clockTick)
        emit(PTPEventCode.contentsChanged, [1, 1, 0])
    }

    private func showPending() {
        assign(PropertyCode.pendingImages, pending.isEmpty ? 0 : 0x8000 | UInt64(pending.count))
    }

    private func object(_ handle: UInt32?) -> PTPReply {
        if handle == CameraObject.pendingImage {
            guard !pending.isEmpty else { return PTPReply(code: PTPResponse.accessDenied) }
            defer { showPending() }
            return PTPReply(data: pending.removeFirst().data)
        }
        // Every second read finds no new frame, as happens when the Mac polls faster than the sensor.
        liveWasRead.toggle()
        guard liveWasRead else { return PTPReply(code: PTPResponse.accessDenied) }
        liveFrames += 1
        let box = LiveViewBox(isFocused: true, centreX: focusPoint.x, centreY: focusPoint.y, width: 0.1, height: 0.125)
        return PTPReply(data: LiveViewFrame(jpeg: Self.jpeg, focusBoxes: [box], level: .init(x: pictureNow(), y: liveFrames % 10)).encoded)
    }

    /// Which settings the frame shows, given as its level: 0 photo, 1 movie, and 2 or more for a log look.
    private func pictureNow() -> Int {
        let isMovie = ShootingMode(raw: value(code: PropertyCode.programMode) ?? 1)?.kind == .movie
        let isLog = isMovie && value(code: PropertyCode.logMode) == 0x501
        let wanted = !isMovie ? 0 : isLog ? 1 + (value(code: PropertyCode.monitorLook) ?? 0) : 1
        if due?.picture != wanted { due = wanted == shown ? nil : (wanted, .now + faults.pictureLag) }
        if let next = due, ContinuousClock.now >= next.at { (shown, due) = (next.picture, nil) }
        return Int(shown)
    }

    private func list(_ parameters: [UInt32]) -> PTPReply {
        guard parameters.count == 5 else { return PTPReply(code: 0x201D) }
        let start = UInt64(parameters[0]) | UInt64(parameters[1]) << 32
        let page = contents.filter { (parameters[4] == 0 ? $0.createdUTC : $0.created).milliseconds >= start }
            .sorted { $0.created < $1.created }.prefix(Int(parameters[2]))
        return PTPReply(data: CardListing.encode(Array(page)))
    }

    private func readFile(_ parameters: [UInt32]) throws -> PTPReply {
        guard parameters.count == 5, let content = contents.first(where: { $0.id == parameters[0] }),
              let file = content.files.first(where: { UInt32($0.id) == parameters[1] & 0xFFFF }) else {
            return PTPReply(code: 0x2009)
        }
        if let left = faults.unplugAfterReads {
            guard left > 0 else {
                faults.unplugAfterReads = nil
                unplug()
                throw CameraError.disconnected
            }
            faults.unplugAfterReads = left - 1
        }
        let offset = UInt64(parameters[2]) | UInt64(parameters[3]) << 32
        var count = Int(min(UInt64(parameters[4] & 0x7FFF_FFFF), file.size - min(offset, file.size)))
        if faults.shortReads > 0 {
            faults.shortReads -= 1
            count = max(0, count - 1)
        }
        if let url = realFiles[file.path] {
            guard let data = try? CardFileReader(url).bytes(at: Int(offset), count: count) else { return PTPReply(code: 0x2009) }
            return PTPReply(data: data)
        }
        return PTPReply(data: Self.bytes(of: content, file, at: Int(offset), count: count))
    }

    private func preview(_ parameters: [UInt32]) -> Data {
        guard parameters.count == 3, let content = contents.first(where: { $0.id == parameters[0] }), content.kind == .still,
              let url = content.files.first.flatMap({ realFiles[$0.path] }), let screen = try? CardPreview.screen(photo: url) else { return Self.jpeg }
        return parameters[2] == 2 ? screen : (try? CardPreview.reduce(screen, to: 160)) ?? screen
    }

    /// The bytes a simulated card file holds, so a test can check a copy.
    public static func bytes(of content: CardContent, _ file: CardFile, at offset: Int = 0, count: Int? = nil) -> Data {
        let seed = Int(content.id) &* 31 &+ Int(file.id)
        // A block of prime length, so the pattern never lines up with a read size.
        let block = Data((0..<4_099).map { UInt8(truncatingIfNeeded: ($0 &* 167 &+ seed) >> ($0 & 3)) })
        let start = offset % block.count, count = count ?? Int(file.size)
        var bytes = Data(capacity: start + count + block.count)
        while bytes.count < start + count { bytes.append(block) }
        return Data(bytes[start..<(start + count)])
    }

    /// An 8 by 8 grey JPEG.
    private static let jpeg = Data(base64Encoded: """
        /9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1x\
        eXBkeFxlZ2P/wAALCAAIAAgBAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQR\
        BRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4\
        eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/9oACAEB\
        AAA/AKFf/9k=
        """) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])

    // MARK: Starting state

    private static let initialProperties: [PTPProperty] = {
        func choice(_ code: UInt16, _ type: PTPDataType, _ now: UInt64, _ values: [UInt64],
                    _ availability: PTPProperty.Availability = .writable) -> PTPProperty {
            PTPProperty(code: code, type: type, availability: availability, current: .integer(now),
                        form: .choices(settable: values.map { .integer($0) }, reportable: values.map { .integer($0) }))
        }
        func reading(_ code: UInt16, _ type: PTPDataType, _ now: UInt64) -> PTPProperty {
            PTPProperty(code: code, type: type, acceptsWrites: false, current: .integer(now))
        }
        let settings: [PTPProperty] = [
            choice(CameraSetting.iso.code, .u32, 0xFF_FFFF, [0xFF_FFFF, 0x1000_0032, 100, 200, 400, 800, 1600, 3200]),
            choice(CameraSetting.shutter.code, .u32, 0x1_0064, [0x12C_000A, 0x4_000A, 0x1_0019, 0x1_0032, 0x1_0064, 0x1_00C8, 0x1_0190]),
            choice(CameraSetting.aperture.code, .u16, 180, [180, 200, 280, 400, 560, 800]),
            choice(CameraSetting.exposureCompensation.code, .i16, 0, [1000, 700, 300, 0, 0xFED4, 0xFD44, 0xFC18]),
            choice(CameraSetting.whiteBalance.code, .u16, 2, [2, 4, 0x8011, 0x8010, 6, 0x8012]),
            choice(CameraSetting.focusMode.code, .u16, 0x8005, [2, 0x8005, 0x8004, 0x8006, 1]),
            choice(CameraSetting.focusArea.code, .u16, 1, [1, 2, 3, 0x101, 0x102, 0x103, 0x104]),
            choice(CameraSetting.drive.code, .u32, 1, [1, 0x18010, 0x10002, 0x18015, 0x18012, 0x38005, 0x38003, 0x38004]),
            choice(CameraSetting.fileFormat.code, .u8, 2, [1, 2, 3]),
            choice(CameraSetting.rawType.code, .u8, 1, [5, 2, 3, 4, 1]),
            choice(CameraSetting.pictureProfile.code, .u8, 0, [0, 1, 2, 3, 4, 5, 6, 0xA, 0xB]),
            choice(CameraSetting.creativeLook.code, .u16, 1, [1, 2, 3, 4]),
            choice(CameraSetting.log.code, .u16, 1, [1, 0x501], .unavailable),
            choice(CameraSetting.logGamut.code, .u8, 1, [1, 2], .unavailable),
            choice(CameraSetting.monitorLook.code, .u16, 2, [1, 2, 3] + LookSlot.all.map(\.baseLookValue), .unavailable),
            choice(CameraSetting.movieFormat.code, .u8, 9, [0xB, 8, 9, 0xE, 0xF]),
            choice(CameraSetting.movieQuality.code, .u16, 0x3F, [0x3D, 0x3F, 0x42]),
            choice(CameraSetting.frameRate.code, .u8, 4, [4, 6, 2]),
            PTPProperty(code: CameraSetting.colourTemperature.code, type: .u16, availability: .unavailable, current: .integer(5500),
                        form: .range(min: .integer(2500), max: .integer(9900), step: .integer(100))),
        ]
        let controls: [PTPProperty] = [
            choice(PropertyCode.programMode, .u32, 1, [1, 0x10002, 0x20003, 0x30004, 0x78050, 0x78051, 0x78052, 0x78053], .displayOnly),
            choice(PropertyCode.hostPriority, .u8, 0, [0, 1]),
            choice(PropertyCode.transferSize, .u8, 1, [1, 2]),
            choice(PropertyCode.lookSlotToEdit, .u16, 0, (1...16).map { $0 }, .unavailable),
            choice(PropertyCode.lookSlotInput, .u8, 0, [1, 2], .unavailable),
            choice(PropertyCode.sending, .u8, 1, [1, 2], .displayOnly),
            choice(PropertyCode.sendsNewFiles, .u8, 1, [1, 2]),
            choice(PropertyCode.sentPhotos, .u8, 1, [1, 2]),
            choice(PropertyCode.sentClips, .u8, 1, [1, 2, 3]),
            choice(PropertyCode.selectedServer, .u8, 1, (1...9).map { $0 }),
            choice(PropertyCode.removeLook, .u16, 0, (1...16).map { $0 } + [0xFFFF], .unavailable),
        ]
        let readings: [PTPProperty] = [
            PTPProperty(code: PropertyCode.lens, type: .string, acceptsWrites: false, current: .string("FE 85mm F1.8")),
            reading(PropertyCode.battery, .i8, 80), reading(PropertyCode.cardStatus, .u8, 1),
            reading(PropertyCode.shotsRemaining, .u32, 1200), reading(PropertyCode.recordingState, .u8, 0),
            reading(PropertyCode.overheating, .u8, 0), reading(PropertyCode.cardWriting, .u8, 1),
            reading(PropertyCode.pendingImages, .u16, 0), reading(PropertyCode.focusStatus, .u8, 1),
            reading(PropertyCode.cardListReady, .u8, 1), reading(PropertyCode.cardListTime, .u64, cardStart),
            PTPProperty(code: PropertyCode.serverConnection, type: .u8, acceptsWrites: false, availability: .unavailable, current: .integer(4)),
            PTPProperty(code: PropertyCode.serverError, type: .u16, acceptsWrites: false, availability: .unavailable, current: .integer(0)),
            reading(PropertyCode.lookImportAllowed, .u8, 0), reading(PropertyCode.touchAllowed, .u8, 1),
            reading(PropertyCode.cancelTouchAllowed, .u8, 0),
        ]
        return settings + controls + readings
    }()
}

/// Hands out links to one simulated camera.
public struct SimulatedConnector: CameraConnector {
    public let camera: SimulatedCamera

    public init(_ camera: SimulatedCamera) { self.camera = camera }

    public func connect(timeout: Duration?) async throws -> any CameraTransport {
        let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
        while await !camera.isPlugged {
            if let deadline, ContinuousClock.now >= deadline { throw CameraError.notFound }
            try await Task.sleep(for: .milliseconds(5))
        }
        let (id, events) = await camera.attach()
        return SimulatedTransport(camera: camera, id: id, events: events)
    }
}

private struct SimulatedTransport: CameraTransport {
    let camera: SimulatedCamera
    let id: UUID
    let events: AsyncStream<CameraTransportEvent>

    func transact(_ command: PTPCommand, data: Data?) async throws -> PTPReply {
        try await camera.answer(command, data, link: id)
    }

    func close() async { await camera.detach(id) }
}
