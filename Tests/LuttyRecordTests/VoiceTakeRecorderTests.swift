import AVFoundation
import Foundation
import LuttyTestSupport
import os
import Testing
@testable import LuttyRecord

@Suite(.timeLimit(.minutes(1)))
struct VoiceTakeRecorderTests {
    enum Ending: CaseIterable { case stop, unplugged, diskFull }

    /// However a take ends, everything recorded until then is in the file, including sound still waiting to be written.
    @Test(arguments: Ending.allCases)
    func aTakeKeepsEverythingRecordedBeforeItEnded(_ ending: Ending) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "voice-take-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "take.wav")

        // The first buffer holds the writer up until the take is ending, so the others are still queued by then.
        let gate = DispatchSemaphore(value: 0)
        let held = OSAllocatedUnfairLock(initialState: false)
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let microphone = CaptureTestKit.SyntheticStreamBackend(streamKind: .microphone, stopBehavior: {
            gate.signal()
        })
        let recorder = VoiceTakeRecorder(
            authorizer: CaptureTestKit.StubAuthorizer(),
            backendFactory: CaptureTestKit.SyntheticAVFactory(micBackend: microphone),
            write: { file, buffer in
                let count = writes.withLock { $0 += 1; return $0 }
                if ending == .diskFull, count == 3 {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
                }
                try file.write(from: buffer)
            }
        )
        let (interruptions, continuation) = AsyncStream.makeStream(of: String.self)
        try await recorder.start(deviceID: nil, destinationURL: url, onLevel: { _, _ in
            let first = held.withLock { was in
                defer { was = true }
                return !was
            }
            if first { gate.wait() }
        }, onInterrupt: { continuation.yield($0) })

        for index in 1...3 {
            microphone.emit(.audioBuffer(buffer: try Self.buffer(level: Float(index) / 10), presentationTime: .zero))
        }
        if ending == .unplugged {
            microphone.emit(.fault(reason: .deviceDisconnected, detail: "The microphone was unplugged."))
        }
        if ending != .stop {
            gate.signal()
            var iterator = interruptions.makeAsyncIterator()
            _ = await iterator.next()
        }

        let take = try await recorder.finish()
        let kept = ending == .diskFull ? 2 : 3
        #expect(take.durationSeconds == Double(kept * 4_800) / 48_000)
        #expect((take.interruption != nil) == (ending != .stop))
        #expect(!recorder.isRecording)

        let file = try AVAudioFile(forReading: take.url)
        #expect(file.length == AVAudioFramePosition(kept * 4_800))
        let read = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 14_400))
        try file.read(into: read)
        let samples = try #require(read.floatChannelData?[0])
        for index in 0..<kept {
            #expect(abs(samples[index * 4_800 + 4_799] - Float(index + 1) / 10) < 0.001)
        }
    }

    private static func buffer(level: Float) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<4_800 { samples[index] = level }
        return buffer
    }
}
