import Foundation
import LuttyCore
import LuttyFoundation

enum AdditionalCommands {
    struct Defaults: Codable {
        var input: String?
        var auto: String?
        var enhance: Bool?
        var analyzeOnOpen: Bool?
    }

    static func workspace(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "workspace defaults":
            return try defaults(command, state: &state)
        case "workspace recent":
            let paths = state.recentFolders ?? state.folder.map { [$0] } ?? []
            return (paths.map { ["path": $0] }, nil)
        case "workspace relink":
            return try relink(command, state: &state)
        case "debug info":
            return (try debugInfo(command, state: state), nil)
        default:
            throw CLIError.usage("Unsupported workspace command.")
        }
    }

    static func mediaMissing(_ command: Invocation, state: inout WorkspaceState,
                             fingerprints: [String: UnifyFileFingerprint]) throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "media missing list":
            return (mediaMissingList(state: state), nil)
        case "media missing relink":
            return try mediaMissingRelink(command, state: &state)
        case "media missing relink-folder":
            return try mediaMissingRelinkFolder(command, state: &state, fingerprints: fingerprints)
        case "media missing dismiss":
            return try mediaMissingDismiss(command, state: &state)
        default:
            throw CLIError.usage("Unsupported media missing command.")
        }
    }

    private static func missingPaths(in state: WorkspaceState) -> [String] {
        var referenced = Set(state.files)
        referenced.formUnion(state.decisions.keys)
        if let moments = state.momentsByFile { referenced.formUnion(moments.keys) }
        if let marks = state.marks { referenced.formUnion(marks.keys) }
        if let enhance = state.enhanceByFile { referenced.formUnion(enhance.keys) }
        if let snapshots = state.editSnapshots { referenced.formUnion(snapshots.keys) }
        // A virtual copy is missing when its file is, and comes back with it.
        return Set(referenced.map(VirtualCopyKey.sourcePath)).filter { !FileManager.default.fileExists(atPath: $0) }.sorted()
    }

    private static func allReferencedPaths(in state: WorkspaceState) -> Set<String> {
        var referenced = Set(state.files)
        referenced.formUnion(state.dropped)
        referenced.formUnion(state.selected)
        if let current = state.current { referenced.insert(current) }
        referenced.formUnion(state.decisions.keys)
        if let moments = state.momentsByFile { referenced.formUnion(moments.keys) }
        if let marks = state.marks { referenced.formUnion(marks.keys) }
        if let enhance = state.enhanceByFile { referenced.formUnion(enhance.keys) }
        if let inherited = state.inheritedDefaults { referenced.formUnion(inherited.keys) }
        if let postNotes = state.postNotes { referenced.formUnion(postNotes.keys) }
        if let snapshots = state.editSnapshots { referenced.formUnion(snapshots.keys) }
        if let orders = state.profileGridOrder {
            for list in orders.values { referenced.formUnion(list) }
        }
        return referenced
    }

    private static func defaultSamplesDirectory() -> URL? {
        let manager = FileManager.default
        if let binary = Bundle.main.executableURL,
           let samples = SamplePack.directory(for: binary.deletingLastPathComponent().appending(path: "Lutty.app")) {
            return samples
        }
        let cwdSamples = URL(fileURLWithPath: manager.currentDirectoryPath).appending(path: "Samples")
        if manager.fileExists(atPath: cwdSamples.appending(path: "Media").path)
            || manager.fileExists(atPath: cwdSamples.appending(path: "Extra").path) {
            return cwdSamples
        }
        return SamplePack.directory(for: URL(fileURLWithPath: "/Applications/Lutty.app"))
    }

    private static func mediaMissingList(state: WorkspaceState) -> [String: Any] {
        let index = MissingMediaResolver.SampleIndex(samplesDirectory: defaultSamplesDirectory())
        let entries: [[String: Any]] = missingPaths(in: state).map { path in
            let url = URL(fileURLWithPath: path)
            let copies = state.virtualCopyPaths(of: path)
            var item: [String: Any] = [
                "path": path,
                "name": url.itemName,
                "hasEdits": state.decisions[path] != nil || !state.snapshots(for: path).isEmpty || !copies.isEmpty,
                "hasMoments": !state.moments(for: path).moments.isEmpty
                    || copies.contains { !state.moments(for: $0).moments.isEmpty },
                "hasMark": state.mark(for: path) != .unmarked || copies.contains { state.mark(for: $0) != .unmarked },
            ]
            if let suggested = MissingMediaResolver.resolveRelocatedSample(missingPath: path, in: index) {
                item["suggestedSample"] = suggested.path
            }
            return item
        }
        return ["missing": entries, "count": entries.count]
    }

    private static func mediaMissingRelink(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let rawOld = command.arguments[0]
        let candidates = Array(allReferencedPaths(in: state)) + (state.history?.referencedPaths ?? [])
        guard let old = CanonicalPath.match(rawOld, in: candidates) else {
            throw CLIError.failed("E_MEDIA", "Missing media item not found in workspace.")
        }
        guard !FileManager.default.fileExists(atPath: old) else {
            throw CLIError.failed("E_MEDIA", "\(old) exists on disk. Use workspace relink instead.")
        }
        return try relinkAsset(from: old, to: command.arguments[1], in: &state)
    }

    /// Relinks every missing file with one clear match in a folder, as Locate Folder… does in the app.
    private static func mediaMissingRelinkFolder(
        _ command: Invocation, state: inout WorkspaceState, fingerprints: [String: UnifyFileFingerprint]
    ) throws -> (Any, WorkspaceState?) {
        let folder = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw CLIError.failed("E_MEDIA", "Folder not found: \(folder.path)")
        }
        let missing = missingPaths(in: state)
        let plan = try MissingMediaResolver.folderRelinkPlan(
            missing: missing.map { URL(fileURLWithPath: $0) }, in: folder,
            projectFiles: Set(state.files.map { URL(fileURLWithPath: $0).standardizedFileURL.path }),
            fingerprints: fingerprints
        )
        let dryRun = command["dry-run"] != nil
        var next = state
        var relinked: [[String: String]] = []
        var skipped = plan.alreadyInProject.map {
            ["old": $0.missing.path, "new": $0.replacement.path, "reason": "The replacement is already in the project."]
        }
        for match in plan.matches {
            do {
                _ = try relinkAsset(from: match.missing.path, to: match.replacement.path, in: &next)
                relinked.append(["old": match.missing.path, "new": match.replacement.path])
            } catch CLIError.failed(_, let reason) {
                skipped.append(["old": match.missing.path, "new": match.replacement.path, "reason": reason])
            }
        }
        let result: [String: Any] = [
            "dryRun": dryRun, "relinked": relinked, "skipped": skipped,
            "unclear": plan.unclear.map { ["old": $0.missing.path, "candidates": $0.candidates.map(\.path)] as [String: Any] },
            "notFound": plan.notFound.map(\.path),
        ]
        guard !dryRun, !relinked.isEmpty else { return (result, nil) }
        state = next
        return (result, state)
    }

    private static func mediaMissingDismiss(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let all = command["all"] != nil
        let rawPath = command.arguments.first
        guard (all && rawPath == nil) || (!all && rawPath != nil) else {
            throw CLIError.usage("Provide either a missing PATH or --all.")
        }
        let missing = missingPaths(in: state)
        let targets: [String]
        if all {
            targets = missing
        } else {
            if let matched = CanonicalPath.match(rawPath!, in: missing) {
                targets = [matched]
            } else {
                let normalized = WorkspaceState.mediaPath(rawPath!)
                if FileManager.default.fileExists(atPath: normalized) || FileManager.default.fileExists(atPath: rawPath!) {
                    let existingPath = FileManager.default.fileExists(atPath: normalized) ? normalized : rawPath!
                    throw CLIError.failed("E_MEDIA", "\(existingPath) still exists on disk and cannot be dismissed as missing.")
                } else {
                    throw CLIError.failed("E_MEDIA", "Missing media item not found in workspace.")
                }
            }
        }
        for target in targets {
            for copy in state.virtualCopyPaths(of: target) { forget(copy, in: &state) }
            forget(target, in: &state)
        }
        let remaining = missingPaths(in: state)
        return (["dismissed": targets, "remaining": remaining], targets.isEmpty ? nil : state)
    }

    /// Takes `target` out of the workspace with everything saved for it.
    static func forget(_ target: String, in state: inout WorkspaceState) {
        state.files.removeAll { $0 == target }
        state.dropped.removeAll { $0 == target }
        state.selected.removeAll { $0 == target }
        if state.current == target { state.current = state.pictures.first }
        state.decisions.removeValue(forKey: target)
        state.history?.removeReferences(to: target)
        state.inheritedDefaults?.removeValue(forKey: target)
        state.momentsByFile?.removeValue(forKey: target)
        state.enhanceByFile?.removeValue(forKey: target)
        state.marks?.removeValue(forKey: target)
        state.postNotes?.removeValue(forKey: target)
        state.setSnapshots([], for: target)
        state.cameraFacts?.removeValue(forKey: target)
        if var orders = state.profileGridOrder {
            for (folderKey, list) in orders {
                let filtered = list.filter { $0 != target }
                orders[folderKey] = filtered.isEmpty ? nil : filtered
            }
            state.profileGridOrder = orders.isEmpty ? nil : orders
        }
        state.cameraLogTags?.removeValue(forKey: target)
        state.virtualCopies?.removeValue(forKey: target)
        if state.virtualCopies?.isEmpty == true { state.virtualCopies = nil }
        if state.history?.isEmpty == true { state.history = nil }
        if state.inheritedDefaults?.isEmpty == true { state.inheritedDefaults = nil }
        if state.momentsByFile?.isEmpty == true { state.momentsByFile = nil }
        if state.enhanceByFile?.isEmpty == true { state.enhanceByFile = nil }
        if state.marks?.isEmpty == true { state.marks = nil }
        if state.postNotes?.isEmpty == true { state.postNotes = nil }
        if state.cameraFacts?.isEmpty == true { state.cameraFacts = nil }
        if state.cameraLogTags?.isEmpty == true { state.cameraLogTags = nil }
    }

    static func recordFolder(in state: inout WorkspaceState) {
        guard let folder = state.folder else { return }
        var paths = state.recentFolders ?? []
        paths.removeAll { $0 == folder }
        paths.insert(folder, at: 0)
        state.recentFolders = Array(paths.prefix(SettingsStore.shared.int(for: "general.recentFolders.limit")))
        recordMedia(state.files, in: &state)
    }

    static func recordMedia(_ files: [String], in state: inout WorkspaceState) {
        guard !files.isEmpty else { return }
        var defaults = state.folderDefaults?[state.folder ?? ""] ?? Defaults()
        defaults.enhance = nil
        defaults.analyzeOnOpen = nil
        if state.inheritedDefaults == nil { state.inheritedDefaults = [:] }
        for file in files where state.inheritedDefaults?[file] == nil {
            state.inheritedDefaults?[file] = defaults
        }
    }

    static func defaultDecision(_ file: String, state: WorkspaceState) -> Decision {
        var decision = Decision(file: file)
        if let defaults = state.inheritedDefaults?[file] {
            if let input = defaults.input.flatMap(InputProfile.init(rawValue:)) {
                decision.input = input.supported(for: URL(fileURLWithPath: file)).rawValue
            }
            if let auto = defaults.auto { decision.auto = auto }
        }
        return decision
    }

    /// `defaultDecision(_:state:).input` alone, for listings.
    static func defaultInput(_ file: String, state: WorkspaceState) -> String {
        let url = URL(filePath: file, directoryHint: .notDirectory)
        if let input = state.inheritedDefaults?[file]?.input.flatMap(InputProfile.init(rawValue:)) {
            return input.supported(for: url).rawValue
        }
        return PreviewMedia.defaultInput(for: url, inherited: nil).rawValue
    }

    private static func defaults(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let key = state.folder ?? ""
        var defaults = state.folderDefaults?[key] ?? Defaults()
        if let input = command["input"] {
            // A folder default applies where the media supports it: log to video, camera RAW to Sony RAW stills.
            let profile = try command.choice(input, from: InputProfile.allCases.map(\.cliName), label: "input")
            defaults.input = InputProfile(cliName: profile)?.rawValue
        }
        if let mode = command["auto"] {
            defaults.auto = try command.choice(mode, from: ["off", "default", "auto", "color", "tone"], label: "Auto mode")
        }
        if let enhance = command["enhance"] {
            guard state.folder != nil else { throw CLIError.usage("Open a folder to set Enhance on open.") }
            defaults.enhance = try command.choice(enhance, from: ["on", "off"], label: "Enhance on open") == "on" ? true : nil
        }
        if let analyze = command["analyze"] {
            guard state.folder != nil else { throw CLIError.usage("Open a folder to set Analyse on open.") }
            defaults.analyzeOnOpen = try command.choice(analyze, from: ["on", "off"], label: "Analyse on open") == "on" ? true : nil
        }
        let result = try json(defaults)
        guard !command.options.isEmpty else { return (result, nil) }
        recordMedia(state.files, in: &state)
        if state.folderDefaults == nil { state.folderDefaults = [:] }
        state.folderDefaults?[key] = defaults
        return (result, state)
    }

    private static func relink(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let old = try state.item(command.arguments[0])
        return try relinkAsset(from: old, to: command.arguments[1], in: &state)
    }

    private static func relinkAsset(from old: String, to rawNew: String, in state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        if VirtualCopyKey.isCopy(old) {
            throw CLIError.failed("E_MEDIA", "A virtual copy can’t be relinked on its own. Relink its file instead.")
        }
        let new = WorkspaceState.mediaPath(rawNew)
        let url = URL(fileURLWithPath: new)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: new), MediaFiles.isMedia(url),
              GradeEngine.isVideo(url) == GradeEngine.isVideo(URL(fileURLWithPath: old)) else {
            throw CLIError.failed("E_MEDIA", "Use a readable replacement of the same media kind.")
        }
        let result = ["old": old, "new": new]
        guard !CanonicalPath.matches(old, new) else { return (result, nil) }
        var taken = Set(state.files)
        taken.formUnion(state.decisions.keys)
        if let inherited = state.inheritedDefaults { taken.formUnion(inherited.keys) }
        if let moments = state.momentsByFile { taken.formUnion(moments.keys) }
        if let enhance = state.enhanceByFile { taken.formUnion(enhance.keys) }
        if let marks = state.marks { taken.formUnion(marks.keys) }
        if let notes = state.postNotes { taken.formUnion(notes.keys) }
        if let snapshots = state.editSnapshots { taken.formUnion(snapshots.keys) }
        if let historyPaths = state.history?.referencedPaths { taken.formUnion(historyPaths) }
        guard CanonicalPath.match(new, in: taken) == nil, !state.hasReference(to: new),
              state.history?.references(new) != true else {
            throw CLIError.failed("E_MEDIA", "The replacement already has a workspace reference.")
        }
        moveAsset(from: old, to: new, in: &state)
        return (result, state)
    }

    /// Gives `new` everything the workspace holds for `old`, and its place in the list of files.
    static func moveAsset(from old: String, to new: String, in state: inout WorkspaceState) {
        let url = URL(fileURLWithPath: new)
        var defaults = state.inheritedDefaults?.removeValue(forKey: old) ?? Defaults()
        if GradeEngine.isVideo(url), defaults.input == nil {
            // Keep the input the old file defaulted to (its camera tag, stored even while it is missing).
            defaults.input = PreviewMedia.defaultInput(for: URL(fileURLWithPath: old), inherited: nil).rawValue
        }
        if state.inheritedDefaults == nil { state.inheritedDefaults = [:] }
        state.inheritedDefaults?[new] = defaults
        if let decision = state.decisions.removeValue(forKey: old) { state.decisions[new] = decision }
        for (fileKey, var d) in state.decisions {
            let (p, a) = (WorkspaceHistory.relinkPictureReplacements(d.pictureReplacements, from: old, to: new),
                          WorkspaceHistory.relinkAudio(d.audio, from: old, to: new))
            if p != d.pictureReplacements || a != d.audio { d.pictureReplacements = p; d.audio = a; state.decisions[fileKey] = d }
        }
        state.history?.relink(from: old, to: new)
        if let moments = state.momentsByFile?.removeValue(forKey: old) { state.momentsByFile?[new] = moments }
        if let record = state.enhanceByFile?.removeValue(forKey: old) { state.enhanceByFile?[new] = record }
        if let mark = state.marks?.removeValue(forKey: old) { state.marks?[new] = mark }
        if let notes = state.postNotes?.removeValue(forKey: old) { state.postNotes?[new] = notes }
        if let snapshots = state.editSnapshots?.removeValue(forKey: old) { state.editSnapshots?[new] = snapshots }
        state.editSnapshots = state.editSnapshots?.mapValues { WorkspaceHistory.relinkSnapshots($0, from: old, to: new) }
        if let copy = state.virtualCopies?.removeValue(forKey: old) { state.virtualCopies?[new] = copy }
        // With its stars known, the file is not new, so a mark that was cleared stays cleared.
        if let facts = state.cameraFacts?.removeValue(forKey: old) { state.cameraFacts?[new] = facts }
        if var orders = state.profileGridOrder {
            for (folderKey, list) in orders {
                orders[folderKey] = list.map { $0 == old ? new : $0 }
            }
            state.profileGridOrder = orders
        }
        state.files = state.files.map { $0 == old ? new : $0 }
        if !state.files.contains(new) { state.files.append(new) }
        state.dropped = state.dropped.map { $0 == old ? new : $0 }
        state.selected = state.selected.map { $0 == old ? new : $0 }
        if state.current == old { state.current = new }
        for copy in state.virtualCopyPaths(of: old) {
            guard let id = VirtualCopyKey.parts(of: copy)?.id else { continue }
            moveAsset(from: copy, to: VirtualCopyKey.path(copying: new, id: id), in: &state)
        }
    }

    private static func debugInfo(_ command: Invocation, state: WorkspaceState) throws -> [String: String] {
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        try Render.requireNewFile(output)
        let manager = FileManager.default
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let report: [String: Any] = [
            "version": 1,
            "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "workspace": [
                "mediaCount": state.pictures.count,
                "missingMediaCount": state.files.count { !VirtualCopyKey.isCopy($0) && !manager.fileExists(atPath: $0) },
                "selectionCount": state.selected.count,
                "lookCount": state.looks.count,
                "decisionCount": state.decisions.count,
                "exportJobCount": state.jobs.count,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let folder = try ExportStaging(beside: output, prefix: ".lutty-debug-")
        defer { folder.finish() }
        let staging = folder.url.appending(path: "debug.json")
        try data.write(to: staging, options: .withoutOverwriting)
        try folder.recordWritten(staging)
        try Render.withNewOutput(output) { try folder.publish(staging, to: output) }
        return ["output": output.path]
    }
}
