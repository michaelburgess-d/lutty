import Darwin
import Dispatch
import Foundation

/// Launch phases for the `--profiling` log. Nothing is measured without it.
enum LaunchProfile {
    /// The start of a phase, or nil when profiling is off.
    static func begin() -> UInt64? {
        LuttyProfiler.active == nil ? nil : DispatchTime.now().uptimeNanoseconds
    }

    static func end(_ event: String, since start: UInt64?) {
        guard let start else { return }
        LuttyProfiler.active?.record(event, since: start)
    }

    /// `launch.process`: from the process starting to the first line of app code.
    static func recordProcessStart() {
        guard let profiler = LuttyProfiler.active else { return }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, size) == size else { return }
        let started = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        let age = max(0, Date().timeIntervalSince1970 - started)
        let now = DispatchTime.now().uptimeNanoseconds
        profiler.record("launch.process", since: now - min(now, UInt64(age * 1_000_000_000)))
    }
}

/// Counts view body passes for the `--profiling` log: one `ui.body` event with a count per view, at most four times
/// a second and only while bodies run.
@MainActor
enum BodyCounts {
    private static var counts: [String: Int] = [:]

    static func note(_ view: String) {
        guard let profiler = LuttyProfiler.active else { return }
        if counts.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                profiler.record("ui.body", counts: counts)
                counts = [:]
            }
        }
        counts[view, default: 0] += 1
    }
}
