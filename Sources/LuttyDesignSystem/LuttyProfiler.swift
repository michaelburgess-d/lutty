import AppKit
import Darwin
import Foundation
import SwiftUI
import os

/// The buffer has its own lock. The file handle and byte count belong to the writer queue.
package final class LuttyProfiler: @unchecked Sendable {
    package static let active = open(arguments: CommandLine.arguments)

    private struct Event: Encodable, Sendable {
        let event: String
        let elapsedMS: Double
        let trace: UInt64?
        let durationMS: Double?
        let page: String?
        let outcome: String?
        let counts: [String: Int]?
    }

    private struct Buffer {
        var events: [Event] = []
        var dropped = 0
    }

    package let url: URL
    private let started = DispatchTime.now().uptimeNanoseconds
    private let queue = DispatchQueue(label: "Lutty.Profile.Writer", qos: .utility)
    private let file: FileHandle
    private let buffer = OSAllocatedUnfairLock(initialState: Buffer())
    private let writer: any DispatchSourceTimer
    private var bytesWritten = 0
    private var finished = false
    @MainActor private var heartbeat: Timer?

    private init(url: URL, file: FileHandle) {
        self.url = url
        self.file = file
        writer = DispatchSource.makeTimerSource(queue: queue)
        writer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
        writer.setEventHandler { [weak self] in self?.flush() }
        writer.resume()
        record("session.start", counts: ["schema": 1, "macOS": ProcessInfo.processInfo.operatingSystemVersion.majorVersion])
    }

    private static func open(arguments: [String]) -> LuttyProfiler? {
        guard arguments.contains("--profiling") else { return nil }
        do {
            let url: URL
            if let index = arguments.firstIndex(of: "--profile-output") {
                guard arguments.indices.contains(index + 1), arguments[index + 1].hasPrefix("/") else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                url = URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL
            } else {
                let directory = URL.libraryDirectory.appending(path: "Logs/Lutty", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = "profile-\(Int(Date().timeIntervalSince1970))-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8)).jsonl"
                url = directory.appending(path: name)
            }
            let descriptor = url.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) } ?? -1
            }
            guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
            FileHandle.standardError.write(Data("Lutty profiling: \(url.path)\n".utf8))
            return LuttyProfiler(url: url, file: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
        } catch {
            FileHandle.standardError.write(Data("Lutty could not create a new profiling log. Supply an unused absolute path.\n".utf8))
            return nil
        }
    }

    @discardableResult
    package func begin(_ event: String, page: String? = nil, outcome: String? = nil, counts: [String: Int]? = nil) -> UInt64 {
        let trace = DispatchTime.now().uptimeNanoseconds
        record(event, trace: trace, page: page, outcome: outcome, counts: counts)
        return trace
    }

    package func record(_ name: String, trace: UInt64? = nil, since start: UInt64? = nil, page: String? = nil,
                outcome: String? = nil, counts: [String: Int]? = nil) {
        let now = DispatchTime.now().uptimeNanoseconds
        let event = Event(event: name, elapsedMS: Self.milliseconds(now - started), trace: trace,
                          durationMS: start.map { Self.milliseconds(now - $0) }, page: page,
                          outcome: outcome, counts: counts)
        buffer.withLock {
            if $0.events.count < 512 { $0.events.append(event) }
            else { $0.dropped += 1 }
        }
    }

    @MainActor package func monitorMainThread() {
        guard heartbeat == nil else { return }
        let last = OSAllocatedUnfairLock(initialState: DispatchTime.now().uptimeNanoseconds)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            let now = DispatchTime.now().uptimeNanoseconds
            let previous = last.withLock { value in
                defer { value = now }
                return value
            }
            if now - previous >= 100_000_000 { self?.record("main.heartbeat.gap", since: previous) }
        }
        timer.tolerance = 0.01
        heartbeat = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @MainActor package func finish() {
        heartbeat?.invalidate()
        heartbeat = nil
        writer.cancel()
        record("session.end")
        queue.sync {
            flush()
            finished = true
            try? file.close()
        }
    }

    private func flush() {
        let pending = buffer.withLock { buffer in
            defer { buffer = Buffer() }
            return buffer
        }
        guard !finished, !pending.events.isEmpty else { return }
        let encoder = JSONEncoder()
        var data = Data()
        for event in pending.events {
            if let line = try? encoder.encode(event) {
                data.append(line)
                data.append(10)
            }
        }
        if pending.dropped > 0, let line = try? encoder.encode(marker("log.dropped", count: pending.dropped)) {
            data.append(line)
            data.append(10)
        }
        if bytesWritten + data.count > 8 * 1024 * 1024 - 256 {
            if let line = try? encoder.encode(marker("log.limit")) { try? file.write(contentsOf: line + Data([10])) }
            finished = true
            return
        }
        do {
            try file.write(contentsOf: data)
            bytesWritten += data.count
        } catch {
            finished = true
        }
    }

    private func marker(_ event: String, count: Int? = nil) -> Event {
        Event(event: event, elapsedMS: Self.milliseconds(DispatchTime.now().uptimeNanoseconds - started),
              trace: nil, durationMS: nil, page: nil, outcome: nil, counts: count.map { ["events": $0] })
    }

    private static func milliseconds(_ nanos: UInt64) -> Double { Double(nanos) / 1_000_000 }
}

package struct ProfileTabLayout: NSViewRepresentable {
    package let profiler: LuttyProfiler
    package let page: String
    package let trace: UInt64

    package func makeNSView(context: Context) -> Probe { Probe() }

    package func updateNSView(_ view: Probe, context: Context) {
        guard view.trace != trace else { return }
        view.trace = trace
        view.sample = {
            profiler.record("tab.layout", trace: trace, since: trace, page: page)
        }
        view.needsLayout = true
    }

    package final class Probe: NSView {
        package var trace: UInt64?
        package var sample: (() -> Void)?

        package override func hitTest(_ point: NSPoint) -> NSView? { nil }

        package override func layout() {
            super.layout()
            guard window != nil, !bounds.isEmpty else { return }
            sample?()
            sample = nil
        }

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, sample != nil { needsLayout = true }
        }
    }

    package init(
        profiler: LuttyProfiler,
        page: String,
        trace: UInt64
    ) {
        self.profiler = profiler
        self.page = page
        self.trace = trace
    }
}
