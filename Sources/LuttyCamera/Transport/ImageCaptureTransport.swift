import Foundation
@preconcurrency import ImageCaptureCore
import LuttyFoundation
import os

/// Finds Sony cameras through ImageCaptureCore, which needs no driver, licence or permission prompt.
///
/// Use `shared`. Reopening a session through one connector is instant, but macOS restarts its camera service for
/// each new process, and only once every 10 seconds.
public final class ImageCaptureConnector: NSObject, CameraConnector, ICDeviceBrowserDelegate, @unchecked Sendable {
    public static let shared = ImageCaptureConnector()
    private static let sonyVendor = 0x054C
    private static let appleVendor = 0x05AC

    private struct Device {
        var camera: ICCameraDevice
        /// Counts connections, so the same camera plugged in again is a new one.
        var number: Int
        var link: CameraLink? {
            ImageCaptureConnector.link(vendor: Int(camera.usbVendorID), transport: camera.transportType, capabilities: camera.capabilities)
        }
    }

    private struct State {
        var browser: ICDeviceBrowser?
        var devices: [Device] = []
        /// iPhones and iPads. They are kept apart, so that no Sony command can reach one.
        var phones: [PhoneLink] = []
        var count = 0
        var watcher: (@Sendable ([FoundCamera]) -> Void)?
        var phoneWatchers: [UUID: AsyncStream<Bool>.Continuation] = [:]
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public override init() { super.init() }

    deinit {
        let (browser, phoneWatchers) = state.withLockUnchecked { state -> (ICDeviceBrowser?, [AsyncStream<Bool>.Continuation]) in
            let watchers = Array(state.phoneWatchers.values)
            state.phoneWatchers = [:]
            return (state.browser, watchers)
        }
        phoneWatchers.forEach { $0.finish() }
        guard let browser else { return }
        DispatchQueue.main.async { browser.stop() }
    }

    public func connect(timeout: Duration?) async throws -> any CameraTransport {
        startBrowsing()
        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now.advanced(by: $0) }
        while true {
            if let camera = state.withLockUnchecked({ $0.devices.first { $0.link == .remote }?.camera }) {
                let transport = try ImageCaptureTransport(camera)
                do {
                    try await transport.open()
                    return transport
                } catch {
                    await transport.close()
                    throw error
                }
            }
            if let deadline, clock.now >= deadline { throw CameraError.notFound }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func startBrowsing() {
        DispatchQueue.main.async { [self] in
            let browser = state.withLockUnchecked { state -> ICDeviceBrowser? in
                guard state.browser == nil else { return nil }
                let browser = ICDeviceBrowser()
                state.browser = browser
                return browser
            }
            guard let browser else { return }
            browser.delegate = self
            let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
            if let mask = ICDeviceTypeMask(rawValue: mask) { browser.browsedDeviceTypeMask = mask }
            browser.start()
        }
    }

    public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice else { return }
        let isOurs = state.withLockUnchecked { state in
            let device = Device(camera: camera, number: state.count + 1)
            guard device.link != nil else { return false }
            state.count += 1
            state.devices.append(device)
            return true
        }
        guard isOurs else {
            // Connecting a phone never opens a session or notifies the Camera Desk; only explicit phone watchers hear it.
            if Self.isPhone(vendor: Int(camera.usbVendorID), transport: camera.transportType) {
                let (watchers, available) = state.withLockUnchecked { state -> ([AsyncStream<Bool>.Continuation], Bool) in
                    state.phones.append(PhoneLink(camera))
                    return (Array(state.phoneWatchers.values), !state.phones.isEmpty)
                }
                watchers.forEach { $0.yield(available) }
            }
            return
        }
        publish()
    }

    public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let (gone, watchers, available) = state.withLockUnchecked { state -> ([PhoneLink], [AsyncStream<Bool>.Continuation], Bool) in
            state.devices.removeAll { $0.camera === device }
            let gone = state.phones.filter { $0.isFor(device) }
            state.phones.removeAll { $0.isFor(device) }
            return (gone, gone.isEmpty ? [] : Array(state.phoneWatchers.values), !state.phones.isEmpty)
        }
        gone.forEach { $0.markGone() }
        watchers.forEach { $0.yield(available) }
        publish()
    }

    private func publish() {
        let (watcher, devices) = state.withLockUnchecked { ($0.watcher, $0.devices) }
        watcher?(devices.compactMap { device in
            device.link.map { FoundCamera(key: "\(device.number)", name: FoundCamera.displayName(device.camera.name ?? ""), link: $0) }
        })
    }

    /// What Lutty can do with a device macOS calls a camera, or nil to leave it alone.
    ///
    /// Phones and other makers' cameras arrive here too, and Sony commands must never reach them. So does every
    /// mounted card, with no vendor and a false claim that it takes camera commands. `CardVolumeSource` finds those.
    static func link(vendor: Int, transport: String?, capabilities: [String]) -> CameraLink? {
        guard vendor == sonyVendor, transport != ICDeviceTransport.transportTypeMassStorage.rawValue else { return nil }
        return capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) ? .remote : .transferOnly
    }

    /// An iPhone or iPad on a cable. Its photos are listed and copied through `PhoneLink`, which has no commands.
    static func isPhone(vendor: Int, transport: String?) -> Bool {
        vendor == appleVendor && transport == ICDeviceTransport.transportTypeUSB.rawValue
    }

    /// True when an iPhone or iPad is currently connected by USB. Opens no session.
    var hasPhone: Bool { state.withLockUnchecked { !$0.phones.isEmpty } }

    /// Reports whether an iPhone or iPad is connected by USB, starting with the current value. Opens no session.
    func phoneAvailability() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLockUnchecked { _ = $0.phoneWatchers.removeValue(forKey: id) }
        }
        state.withLockUnchecked { state in
            state.phoneWatchers[id] = continuation
            continuation.yield(!state.phones.isEmpty)
        }
        startBrowsing()
        return stream
    }

    /// The connected phone, or an error once `limit` has passed without one. macOS takes a moment to list it.
    func phone(within limit: Duration) async throws -> PhoneLink {
        startBrowsing()
        let deadline = ContinuousClock.now + limit
        while true {
            if let phone = state.withLockUnchecked({ $0.phones.first }) { return phone }
            guard ContinuousClock.now < deadline else { throw PhotosError.noPhone }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

extension ImageCaptureConnector: PresenceSource {
    func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void) {
        state.withLockUnchecked { $0.watcher = report }
        // The browser reports on the main queue too, so lists never overtake each other.
        DispatchQueue.main.async { self.publish() }
        startBrowsing()
    }
}

final class ImageCaptureTransport: NSObject, CameraTransport, ICCameraDeviceDelegate, @unchecked Sendable {
    private static let commandTimeout = 10.0

    private struct State {
        var transaction: UInt32 = 0
        var isOpen = false
        var isGone = false
        var pending: [UInt32: CheckedContinuation<PTPReply, any Error>] = [:]
    }

    let events: AsyncStream<CameraTransportEvent>
    private let continuation: AsyncStream<CameraTransportEvent>.Continuation
    private let device: ICCameraDevice
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let hold: CameraHold

    init(_ device: ICCameraDevice) throws {
        self.device = device
        hold = try CameraHold()
        (events, continuation) = AsyncStream.makeStream()
        super.init()
    }

    func open() async throws {
        device.delegate = self
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, any Error>) in
            device.requestOpenSession(options: nil) { error in
                guard once.claim() else { return }
                if let error {
                    LuttyLog.record.error("Camera session failed to open: \(error.localizedDescription, privacy: .public)")
                    result.resume(throwing: CameraError.unsupported("macOS could not open the camera. "
                        + "Close Photos, Image Capture and other camera apps, then try again."))
                } else { result.resume() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                if once.claim() { result.resume(throwing: CameraError.timedOut("opening the session")) }
            }
        }
        state.withLockUnchecked { $0.isOpen = true }
    }

    func transact(_ command: PTPCommand, data: Data?) async throws -> PTPReply {
        try await withCheckedThrowingContinuation { result in
            let transaction = state.withLockUnchecked { state -> UInt32? in
                guard state.isOpen, !state.isGone else { return nil }
                state.transaction &+= 1
                state.pending[state.transaction] = result
                return state.transaction
            }
            guard let transaction else { return result.resume(throwing: CameraError.disconnected) }
            let step = String(format: "0x%04X", Int(command.operation.rawValue))
            // ImageCaptureCore has no timeout of its own, so a silent camera would hang the caller.
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.commandTimeout) { [weak self] in
                self?.finish(transaction, .failure(CameraError.timedOut(step)))
            }
            device.requestSendPTPCommand(command.container(transaction: transaction), outData: data) { [weak self] payload, response, error in
                guard let self else { return }
                if let container = try? PTPContainer(response) {
                    finish(transaction, .success(PTPReply(code: container.code, parameters: container.parameters,
                                                          data: payload)))
                } else {
                    let gone = state.withLockUnchecked { $0.isGone }
                    finish(transaction, .failure(gone || error != nil
                        ? CameraError.disconnected : CameraError.badReply("No response to \(step).")))
                }
            }
        }
    }

    private func finish(_ transaction: UInt32, _ outcome: Result<PTPReply, any Error>) {
        state.withLockUnchecked { $0.pending.removeValue(forKey: transaction) }?.resume(with: outcome)
    }

    func close() async {
        let wasOpen = state.withLockUnchecked { state in
            defer { state.isOpen = false }
            return state.isOpen && !state.isGone
        }
        if wasOpen {
            let once = OnceFlag()
            await withCheckedContinuation { (result: CheckedContinuation<Void, Never>) in
                device.requestCloseSession(options: nil) { _ in if once.claim() { result.resume() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if once.claim() { result.resume() } }
            }
        }
        hold.release()
        failPending()
        continuation.finish()
    }

    private func failPending() {
        let pending = state.withLockUnchecked { state in
            defer { state.pending = [:] }
            return Array(state.pending.values)
        }
        pending.forEach { $0.resume(throwing: CameraError.disconnected) }
    }

    private func markGone() {
        let isNews = state.withLockUnchecked { state in
            defer { state.isGone = true }
            return !state.isGone && state.isOpen
        }
        guard isNews else { return }
        failPending()
        continuation.yield(.disconnected)
        continuation.finish()
    }

    // MARK: Device delegate

    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        guard let event = try? PTPEvent(container: eventData) else { return }
        continuation.yield(.camera(event))
    }

    func didRemove(_ device: ICDevice) { markGone() }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { markGone() }
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
    func device(_ device: ICDevice, didEncounterError error: (any Error)?) {}
    func deviceDidBecomeReady(_ device: ICDevice) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem,
                      error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem,
                      error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// Keeps a second Lutty process off the camera, because two sessions corrupt each other's transactions.
private final class CameraHold: Sendable {
    private let descriptor: OSAllocatedUnfairLock<Int32?>

    init() throws {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let file = folder.appendingPathComponent("d.michaelburgess.lutty.camera.lock")
        let opened = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard opened >= 0 else { throw CameraError.unsupported("Lutty could not reserve the camera.") }
        do {
            try POSIXFileLock.acquireFlock(descriptor: opened, operation: LOCK_EX, wait: false)
        } catch {
            Darwin.close(opened)
            throw CameraError.inUse
        }
        descriptor = OSAllocatedUnfairLock(initialState: opened)
    }

    func release() {
        let open = descriptor.withLock { descriptor -> Int32? in
            defer { descriptor = nil }
            return descriptor
        }
        if let open { Darwin.close(open) }
    }

    deinit { release() }
}

private final class OnceFlag: Sendable {
    private let used = OSAllocatedUnfairLock(initialState: false)
    func claim() -> Bool {
        used.withLock { used in
            defer { used = true }
            return !used
        }
    }
}
