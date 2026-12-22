import Foundation

extension CameraSession {
    /// Frames from the camera's sensor, with its own look and settings applied. A slow reader gets the newest
    /// frame and skips the rest. End the stream by cancelling the task that reads it. It survives a reconnect.
    ///
    /// After Lutty changes the mode, Log Shooting or the monitor look, the stream pauses until the picture shows it.
    public func liveView() -> AsyncStream<LiveViewFrame> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LiveViewFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard connection != .closed else {
            continuation.finish()
            return stream
        }
        liveSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.endLiveView(id) } }
        if livePump == nil { livePump = Task { await pumpLiveView() } }
        // The buffer may hold a frame from before a change, so each one is checked as it is handed over.
        let reader = LiveReader(stream)
        return AsyncStream { [weak self] in
            while let frame = await reader.next() {
                guard let self else { return nil }
                if await isCurrent(frame) { return frame }
            }
            return nil
        }
    }

    private func isCurrent(_ frame: LiveViewFrame) -> Bool { frame.number > lastStaleFrame }

    /// Runs a change that shows in the picture. The camera reports the new value first and shows it later, so frames
    /// are dropped until then.
    func changingPicture(_ code: UInt16, _ change: () async throws -> Void) async throws {
        let lag: Duration
        switch code {
        case PropertyCode.programMode, PropertyCode.logMode: lag = timing.modePicture
        case PropertyCode.monitorLook: lag = timing.lookPicture
        default: return try await change()
        }
        picturesChanging += 1
        defer {
            picturesChanging -= 1
            pictureSettles = max(pictureSettles ?? clock.now, clock.now.advanced(by: lag))
            lastStaleFrame = liveFrameCount
        }
        try await change()
    }

    private var pictureIsSettled: Bool { picturesChanging == 0 && pictureSettles.map { clock.now >= $0 } ?? true }

    private func endLiveView(_ id: UUID) { liveSubscribers[id] = nil }

    private func pumpLiveView() async {
        while !Task.isCancelled, !liveSubscribers.isEmpty {
            let wasSettled = pictureIsSettled
            // Access denied only means that no new frame is ready.
            let reply = try? await send(.object, [CameraObject.liveView], priority: .live)
            if let reply, reply.isOK, var frame = try? LiveViewFrame(reply.data) {
                if wasSettled, pictureIsSettled {
                    liveFrameCount += 1
                    frame.number = liveFrameCount
                    liveSubscribers.values.forEach { $0.yield(frame) }
                }
                try? await Task.sleep(for: .milliseconds(12))
            } else {
                try? await Task.sleep(for: .milliseconds(reply == nil ? 100 : 4))
            }
        }
        livePump = nil
        if case .failed = connection { liveSubscribers.values.forEach { $0.finish() } }
    }
}

/// Lets one reader take frames from a buffered stream inside a closure.
private final class LiveReader: @unchecked Sendable {
    private var iterator: AsyncStream<LiveViewFrame>.Iterator
    init(_ stream: AsyncStream<LiveViewFrame>) { iterator = stream.makeAsyncIterator() }
    func next() async -> LiveViewFrame? { await iterator.next() }
}
