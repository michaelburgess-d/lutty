import AVFoundation
import CoreMedia
import Foundation
import os
import LuttyCore
import LuttyFoundation

// MARK: - Shared Concurrency Primitives

/// FIFO non-reentrant async serializer backed by `OSAllocatedUnfairLock` with both non-cancellable
/// (`withLock`, for teardown/cleanup paths) and cancellation-aware (`withLockCancellable`) entry points.
internal final class RecordAsyncSerialGate: Sendable {
    private enum Waiter: Sendable {
        case uncancellable(CheckedContinuation<Void, Never>)
        case cancellable(id: UInt64, continuation: CheckedContinuation<Void, Error>)

        func resumeSuccess() {
            switch self {
            case let .uncancellable(continuation):
                continuation.resume()
            case let .cancellable(_, continuation):
                continuation.resume()
            }
        }
    }

    private struct State: Sendable {
        var isLocked = false
        var nextWaiterID: UInt64 = 0
        var waiters: [Waiter] = []
        var preEnqueueIDs: Set<UInt64> = []
        var cancelledBeforeEnqueue: Set<UInt64> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Non-cancellable serialized execution for teardown/cleanup paths that must complete even if cancelled.
    func withLock<T>(_ operation: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    /// Cancellation-aware serialized execution: if the caller's task is cancelled while waiting in the queue,
    /// the waiter is immediately removed and resumed with `CancellationError` without leaking or double-resuming.
    func withLockCancellable<T>(_ operation: () async throws -> T) async throws -> T {
        try await acquireCancellable()
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async {
        let acquiredImmediately = state.withLock { s -> Bool in
            if !s.isLocked {
                s.isLocked = true
                return true
            }
            return false
        }
        if acquiredImmediately {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquired = state.withLock { s -> Bool in
                if !s.isLocked {
                    s.isLocked = true
                    return true
                }
                s.waiters.append(.uncancellable(continuation))
                return false
            }
            if acquired {
                continuation.resume()
            }
        }
    }

    private func acquireCancellable() async throws {
        try Task.checkCancellation()
        let maybeWaiterID: UInt64? = state.withLock { s in
            if !s.isLocked {
                s.isLocked = true
                return nil
            }
            s.nextWaiterID &+= 1
            let id = s.nextWaiterID
            s.preEnqueueIDs.insert(id)
            return id
        }
        guard let waiterID = maybeWaiterID else {
            return
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enum Action {
                    case resumeSuccess
                    case resumeCancelled
                    case parked
                }
                let action = state.withLock { s -> Action in
                    s.preEnqueueIDs.remove(waiterID)
                    if s.cancelledBeforeEnqueue.remove(waiterID) != nil {
                        return .resumeCancelled
                    }
                    if !s.isLocked {
                        s.isLocked = true
                        return .resumeSuccess
                    }
                    s.waiters.append(.cancellable(id: waiterID, continuation: continuation))
                    return .parked
                }
                switch action {
                case .resumeSuccess:
                    continuation.resume()
                case .resumeCancelled:
                    continuation.resume(throwing: CancellationError())
                case .parked:
                    break
                }
            }
        } onCancel: {
            let cancelledContinuation = state.withLock { s -> CheckedContinuation<Void, Error>? in
                if let index = s.waiters.firstIndex(where: { waiter in
                    if case let .cancellable(id, _) = waiter {
                        return id == waiterID
                    }
                    return false
                }) {
                    let removed = s.waiters.remove(at: index)
                    if case let .cancellable(_, continuation) = removed {
                        return continuation
                    }
                }
                if s.preEnqueueIDs.remove(waiterID) != nil {
                    s.cancelledBeforeEnqueue.insert(waiterID)
                }
                return nil
            }
            cancelledContinuation?.resume(throwing: CancellationError())
        }
    }

    private func release() {
        let next = state.withLock { s -> Waiter? in
            if !s.waiters.isEmpty {
                return s.waiters.removeFirst()
            }
            s.isLocked = false
            return nil
        }
        next?.resumeSuccess()
    }
}

/// Fault payload captured by `RecordStreamEventGate` for post-drain consumer handling.
internal struct RecordPendingFault: Sendable {
    let reason: RecordInterruptionReason
    let hostTime: CMTime?
    let detail: String?
}

/// Non-blocking O(1) per-stream event gate dropping duplicate faults and post-fault samples.
internal final class RecordStreamEventGate: Sendable {
    private struct State: Sendable {
        var acceptingEvents = true
        var pendingFault: RecordPendingFault?
        var faulted = false
        var faultStopInitiated = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation

    init(continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation) {
        self.continuation = continuation
    }

    var isFaulted: Bool {
        state.withLock { $0.faulted }
    }

    var hasFaultStopInitiated: Bool {
        state.withLock { $0.faultStopInitiated }
    }

    var isFaultedOrStopInitiated: Bool {
        state.withLock { $0.faulted || $0.faultStopInitiated }
    }

    func markFaultStopInitiated() {
        state.withLock { $0.faultStopInitiated = true }
    }

    func tryClaimFaultStop() -> Bool {
        state.withLock { s in
            if s.faultStopInitiated {
                return false
            }
            s.faultStopInitiated = true
            return true
        }
    }

    func handle(_ event: RecordCaptureStreamEvent) {
        enum Action {
            case ignore
            case finish
            case yield(RecordCaptureStreamEvent)
        }
        let action = state.withLock { s -> Action in
            guard s.acceptingEvents else {
                return .ignore
            }
            if case let .fault(reason, hostTime, detail) = event {
                s.acceptingEvents = false
                s.faulted = true
                s.pendingFault = RecordPendingFault(reason: reason, hostTime: hostTime, detail: detail)
                return .finish
            }
            return .yield(event)
        }
        switch action {
        case .ignore:
            break
        case .finish:
            continuation.finish()
        case let .yield(event):
            _ = continuation.yield(event)
        }
    }

    func closeNormally() {
        let shouldFinish = state.withLock { s -> Bool in
            if s.acceptingEvents {
                s.acceptingEvents = false
                return true
            }
            return false
        }
        if shouldFinish {
            continuation.finish()
        }
    }

    func takePendingFault() -> RecordPendingFault? {
        state.withLock { s in
            let fault = s.pendingFault
            s.pendingFault = nil
            return fault
        }
    }
}

/// Thread-safe monotonic high-water mark tracker for nanosecond timestamps.
internal final class RecordAtomicMaxInt64: Sendable {
    private let current = OSAllocatedUnfairLock<Int64?>(initialState: nil)

    var value: Int64? {
        current.withLock { $0 }
    }

    func record(_ sample: Int64) {
        current.withLock { existing in
            if let value = existing {
                if sample > value { existing = sample }
            } else {
                existing = sample
            }
        }
    }
}

// MARK: - Bounded Async Execution Helpers

/// Bounded async operation and cleanup runner backed by `RecordCaptureWriter.awaitCallbackWithTimeout`.
internal enum RecordBoundedOperation {
    /// Runs `operation` in an unstructured `Task` bounded by `RecordCaptureWriter.awaitCallbackWithTimeout`,
    /// guaranteeing prompt `.backendTimedOut` even if the backend ignores Swift task cancellation.
    internal static func runBoundedOperation<T: Sendable>(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let resultBox = LockedResultBox<T>()
        let taskBox = LockedTaskBox()
        do {
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                timeout,
                operationName: operationName,
                stream: stream
            ) { completion in
                let task = Task {
                    do {
                        let value = try await operation()
                        resultBox.set(.success(value))
                    } catch {
                        resultBox.set(.failure(error))
                    }
                    completion()
                }
                taskBox.store(task)
            }
        } catch let error as RecordCaptureWriterError {
            taskBox.cancel()
            if case let .writerTimedOut(op, st) = error {
                throw RecordCaptureAdapterError.backendTimedOut(operation: op, stream: st)
            }
            throw error
        } catch {
            taskBox.cancel()
            throw error
        }

        guard let outcome = resultBox.get() else {
            throw RecordCaptureAdapterError.backendTimedOut(operation: operationName, stream: stream)
        }
        return try outcome.get()
    }

    /// Runs cleanup in a non-cancelled unstructured `Task` bounded by `timeout` so teardown still
    /// executes when the caller's task was cancelled.
    internal static func runBoundedCleanup(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        let cleanupTask = Task<Bool, Never> {
            do {
                try await runBoundedOperation(timeout, operationName: operationName, stream: stream) {
                    await operation()
                }
                return true
            } catch {
                return false
            }
        }
        return await cleanupTask.value
    }
}

private final class LockedResultBox<T: Sendable>: Sendable {
    private let outcome = OSAllocatedUnfairLock<Result<T, Error>?>(initialState: nil)

    func set(_ result: Result<T, Error>) {
        outcome.withLock { current in
            if current == nil {
                current = result
            }
        }
    }

    func get() -> Result<T, Error>? {
        outcome.withLock { $0 }
    }
}

private final class LockedTaskBox: Sendable {
    private struct State: Sendable {
        var task: Task<Void, Never>?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func store(_ task: Task<Void, Never>) {
        let shouldCancel = state.withLock { s -> Bool in
            s.task = task
            return s.cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let existing = state.withLock { s -> Task<Void, Never>? in
            s.cancelled = true
            return s.task
        }
        existing?.cancel()
    }
}

// MARK: - Shared Preconverted Clock Mapper

/// Carries an already-converted host timestamp alongside the source-clock `rawPTS` so downstream
/// drift tracking observes the exact `(rawPTS, hostTime)` anchor pair without re-sampling `CMClock`.
internal struct RecordPreconvertedClockMapper: RecordCaptureClockMapping, Equatable, Sendable {
    let hostTime: CMTime

    init(hostTime: CMTime) {
        self.hostTime = hostTime
    }

    func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(hostTime), hostTime.value >= 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "Preconverted host timestamp must be a non-negative finite timeline CMTime."
            )
        }
        _ = try RecordClock.normalizeHostTimestamp(hostTime)
        return hostTime
    }
}

// MARK: - Shared Synchronous Audio PCM Buffer Extractor

/// Synchronously copies linear PCM audio from a `CMSampleBuffer` into an owned `AVAudioPCMBuffer`
/// with explicit channel-layout support (>2 channels) and release-safe `CMBlockBuffer` lifetime extension.
internal enum RecordAudioBufferExtractor {
    /// Returns serialized `AudioChannelLayout` bytes suitable for `AVChannelLayoutKey`
    /// (mono, stereo, or discrete-in-order for >2 channels).
    internal static func channelLayoutData(channelCount: Int) -> Data? {
        guard channelCount > 0, channelCount <= Int(UInt16.max) else {
            return nil
        }
        let layoutTag: AudioChannelLayoutTag
        switch channelCount {
        case 1:
            layoutTag = kAudioChannelLayoutTag_Mono
        case 2:
            layoutTag = kAudioChannelLayoutTag_Stereo
        default:
            layoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channelCount)
        }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = layoutTag
        layout.mChannelBitmap = AudioChannelBitmap(rawValue: 0)
        layout.mNumberChannelDescriptions = 0
        return withUnsafeBytes(of: &layout) { Data($0) }
    }

    /// Extracts an owned `AVAudioPCMBuffer` synchronously inside a capture callback so `CMSampleBuffer`
    /// is never retained across asynchronous boundaries.
    internal static func copyAudioPCMBuffer(
        from sampleBuffer: CMSampleBuffer,
        stream: RecordStreamKind
    ) throws -> AVAudioPCMBuffer {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Audio sample buffer is missing an audio format description."
            )
        }
        var asbd = asbdPointer.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Audio sample buffer is not linear PCM (formatID: \(asbd.mFormatID))."
            )
        }

        let format = resolveAudioFormat(asbd: &asbd, formatDescription: formatDescription)
        guard let format else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Could not construct AVAudioFormat from audio sample buffer."
            )
        }
        switch format.commonFormat {
        case .pcmFormatFloat32, .pcmFormatInt16, .pcmFormatInt32:
            break
        default:
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Unsupported audio PCM common format (\(format.commonFormat.rawValue))."
            )
        }

        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0, let frameCount = AVAudioFrameCount(exactly: sampleCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Audio sample buffer contains zero frames."
            )
        }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Could not allocate AVAudioPCMBuffer for \(frameCount) frames."
            )
        }
        pcmBuffer.frameLength = frameCount

        var bufferListSizeNeeded = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, bufferListSizeNeeded > 0 else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Failed to query audio buffer list size (OSStatus \(sizeStatus))."
            )
        }

        let rawMemory = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawMemory.deallocate() }
        let audioBufferListPointer = rawMemory.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let copyStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPointer,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard copyStatus == noErr else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: stream,
                detail: "Failed to extract audio buffer list (OSStatus \(copyStatus))."
            )
        }

        try withExtendedLifetime(blockBuffer) {
            let sourceList = UnsafeMutableAudioBufferListPointer(audioBufferListPointer)
            let destinationList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
            guard sourceList.count == destinationList.count else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: stream,
                    detail: "Audio buffer list count mismatch (\(sourceList.count) vs \(destinationList.count))."
                )
            }

            for index in 0..<sourceList.count {
                let src = sourceList[index]
                let dst = destinationList[index]
                guard let srcData = src.mData,
                      let dstData = dst.mData,
                      dst.mDataByteSize > 0,
                      src.mDataByteSize >= dst.mDataByteSize else {
                    throw RecordCaptureAdapterError.deviceSetupFailed(
                        stream: stream,
                        detail: "Audio buffer plane \(index) has invalid byte size (\(src.mDataByteSize) vs \(dst.mDataByteSize))."
                    )
                }
                memcpy(dstData, srcData, Int(dst.mDataByteSize))
            }
        }
        return pcmBuffer
    }

    private static func resolveAudioFormat(
        asbd: inout AudioStreamBasicDescription,
        formatDescription: CMAudioFormatDescription
    ) -> AVAudioFormat? {
        var layoutSize: Int = 0
        let headerSize = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) ?? 12
        let embeddedLayout: AVAudioChannelLayout?
        if let layoutPointer = CMAudioFormatDescriptionGetChannelLayout(formatDescription, sizeOut: &layoutSize),
           layoutSize >= headerSize {
            let descriptionCount = Int(layoutPointer.pointee.mNumberChannelDescriptions)
            let (descriptionsBytes, mulOverflow) = descriptionCount.multipliedReportingOverflow(
                by: MemoryLayout<AudioChannelDescription>.stride
            )
            let (requiredSize, addOverflow) = headerSize.addingReportingOverflow(descriptionsBytes)
            if !mulOverflow, !addOverflow, layoutSize >= requiredSize {
                let candidate = AVAudioChannelLayout(layout: layoutPointer)
                embeddedLayout = (candidate.channelCount == asbd.mChannelsPerFrame) ? candidate : nil
            } else {
                embeddedLayout = nil
            }
        } else {
            embeddedLayout = nil
        }

        if let embeddedLayout,
           let format = AVAudioFormat(streamDescription: &asbd, channelLayout: embeddedLayout) {
            return format
        }

        if asbd.mChannelsPerFrame > 2 {
            guard asbd.mChannelsPerFrame <= UInt32(UInt16.max),
                  let discreteLayout = AVAudioChannelLayout(
                      layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | asbd.mChannelsPerFrame
                  ) else {
                return nil
            }
            return AVAudioFormat(streamDescription: &asbd, channelLayout: discreteLayout)
        }

        return AVAudioFormat(streamDescription: &asbd)
    }
}
