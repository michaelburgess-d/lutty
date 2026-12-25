import Foundation
import LuttyCore

/// `export inspect`: checks an exported file, against what its export meant it to be when a job made it.
enum DeliveryCommands {
    static func inspect(_ command: Invocation, workspace: String?) async throws -> Any {
        let target = command.arguments[0]
        let full = command["full"] != nil
        if command["seconds"] != nil, !full { throw CLIError.usage("--seconds needs --full.") }
        let seconds = try command["seconds"].map { try command.number($0, in: 0...86_400, label: "seconds") }
        guard let job = try workspace.flatMap({ try exportJob(target, in: $0) }) else {
            return try await json(report(on: try file(target), expecting: nil, full: full, seconds: seconds))
        }
        guard job.status == "done" else {
            throw CLIError.failed("E_EXPORT", "This export hasn’t finished, so there is no file to inspect.")
        }
        let outputs = job.carouselSplitOutputs?.isEmpty == false ? job.carouselSplitOutputs! : [job.output]
        var files: [[String: Any]] = []
        for (index, output) in outputs.enumerated() {
            let url = URL(fileURLWithPath: output)
            let record = job.deliveries.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            let found = try await report(on: url, expecting: record?.expectation, full: full, seconds: seconds)
            files.append(["index": index, "changedSinceExport": record.map { !$0.report.applies(to: url) } ?? false,
                          "report": try json(found)])
        }
        return ["job": job.id, "files": files] as [String: Any]
    }

    private static func exportJob(_ id: String, in workspace: String) throws -> WorkspaceState.Job? {
        try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: WorkspaceState.path(workspace))).jobs.first { $0.id == id }
    }

    private static func file(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: WorkspaceState.path(path))
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.failed("E_MEDIA", "There is no file at \(url.path).")
        }
        return url
    }

    /// `seconds` ends a full scan early. What it found by then comes back as a cancelled report.
    private static func report(on url: URL, expecting expectation: DeliveryExpectation?, full: Bool,
                               seconds: Double?) async throws -> DeliveryReport {
        guard !["gif", "webp"].contains(url.pathExtension.lowercased()) else {
            throw CLIError.failed("E_MEDIA", "Lutty checks photos, video and sound that it can export, not \(url.pathExtension.uppercased()) files.")
        }
        let expected = expectation ?? DeliveryExpectation(kind: MediaFormats.isStill(url) ? .still
            : MediaFormats.isVideo(url) ? .video : .audio)
        guard full else { return try await DeliveryInspector.quick(url, expecting: expected) }
        let scan = Task { try await DeliveryInspector.full(url, expecting: expected) }
        let limit = seconds.map { seconds in
            Task {
                try await Task.sleep(for: .seconds(seconds))
                scan.cancel()
            }
        }
        defer { limit?.cancel() }
        return try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
    }
}
