import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyWorkflow

/// A local hand-off after inspecting proofs. The editable project itself is the replay input.
/// No shell commands, arbitrary workflows, destinations or delivery actions are accepted.
struct ShootDraft: Sendable {
    private static let sourcePrefix = "source-for:"
    var name: String
    var metadata: ProjectDraftMetadata
    var picks: [String]
    var alternatives: [String]
    // Original frame -> developed still. Project IDs keep the association across relinks.
    var sources: [String: String] = [:]
    var recipes: [String: RawBurstRecipe] = [:]
    var missing: [String] = []
    var recovered: [String: String] = [:]
    var library = LibrarySnapshot()

    static func run(_ command: Invocation) async throws -> [String: Any] {
        var draft: Self
        if command.command.id == "draft replay" {
            draft = try await load(command.arguments[0], recovering: command["recover-missing"] != nil)
            draft.name = command["name"] ?? draft.name + " Replay"
            if let reason = command["decided"] { draft.metadata.decided = reason }
            if command["replace"] != nil || command["with"] != nil {
                guard let old = command["replace"].map(path), let new = command["with"].map(path),
                      let slot = draft.picks.firstIndex(of: old), let other = draft.alternatives.firstIndex(of: new) else {
                    throw CLIError.usage("Pass --replace PICK --with ALTERNATIVE using paths from the draft.")
                }
                draft.picks[slot] = new
                draft.alternatives[other] = old
                draft.metadata.decided += " Replaced pick \(slot + 1) with \(URL(fileURLWithPath: new).lastPathComponent)."
            }
        } else {
            let picks = command.values("pick").map(path)
            guard !picks.isEmpty else { throw CLIError.usage("Provide --pick PATH for each slide in order.") }
            draft = Self(name: command.arguments[0],
                         metadata: .init(asked: command["asked"] ?? "", decided: command["decided"] ?? ""),
                         picks: picks, alternatives: command.values("alternative").map(path))
            for raw in command.values("source") {
                let pair = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let slot = Int(pair[0]), (1...picks.count).contains(slot), !pair[1].isEmpty, !picks.contains(path(String(pair[1]))),
                      draft.sources.updateValue(picks[slot - 1], forKey: path(String(pair[1]))) == nil else {
                    throw CLIError.usage("Use --source PICK_NUMBER=PATH once per contributing frame, starting at pick 1.")
                }
            }
            for raw in command.values("recipe") {
                let pair = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let slot = Int(pair[0]), (1...picks.count).contains(slot),
                      !pair[1].isEmpty, draft.recipes[picks[slot - 1]] == nil else {
                    throw CLIError.usage("Use --recipe PICK_NUMBER=JSON once per developed pick.")
                }
                let pick = picks[slot - 1]
                do {
                    let recipe = try RawBurstRecipe.load(from: URL(fileURLWithPath: path(String(pair[1]))))
                    _ = try draft.verifiedSources(for: pick, recipe: recipe)
                    draft.recipes[pick] = recipe
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw CLIError.failed("E_MEDIA", "Cannot attach recipe for \(pick). \(error.localizedDescription)")
                }
            }
        }
        guard [draft.name, draft.metadata.asked, draft.metadata.decided].allSatisfy({
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw CLIError.usage("Provide a name, --asked request and --decided reasons.") }
        draft.metadata.ready = false
        if let value = command["warmth"] {
            try draft.setWarmth(command.number(value, in: -1...1, label: "warmth"))
        }
        if let folder = command["recover-missing"], !draft.missing.isEmpty {
            try await draft.recover(in: URL(fileURLWithPath: path(folder), isDirectory: true))
        }
        return try await draft.publish()
    }

    static func path(_ raw: String) -> String {
        LibraryPathKey.normalizedFilePath(WorkspaceState.path(raw))
    }

    private static func load(_ target: String, recovering: Bool) async throws -> Self {
        let url = try ProjectDraftStore.resolveDraftURL(target)
        return try await ProjectWorkspaceBridge.withLockedProject(at: url.path, exclusive: false) { opened in
            guard opened.manifest.kind == .mediaEdit, opened.manifest.mediaStorageMode == .referenced else {
                throw CLIError.usage("Replay requires a referenced photo draft.")
            }
            let media = opened.resolvedMedia
            let missing = media.filter { $0.resolvedURL == nil }.map { path($0.updatedRef.absolutePath) }
            if !recovering { try requireInputs(missing) }
            var metadata = try ProjectDraftStore.readMetadata(in: url)
            var recipes: [String: RawBurstRecipe] = [:]
            var paths: [UUID: String] = [:]
            for item in media {
                let file = path(item.resolvedURL?.path ?? item.updatedRef.absolutePath)
                paths[item.ref.id] = file
                recipes[file] = metadata.burstRecipes?[item.ref.id.uuidString]
            }
            guard Set(paths.values).count == media.count else {
                throw CLIError.failed("E_MEDIA", "Relink each draft input to a distinct file before replay.")
            }
            metadata.burstRecipes = nil
            let picks = try await ProjectCommands.resolveScopedURLs(scope: "picked", in: opened).map { path($0.path) }
            guard !picks.isEmpty else { throw CLIError.usage("The draft has no picks to replay.") }
            let selected = Set(picks)
            var sources: [String: String] = [:]
            var alternatives: [String] = []
            for item in media {
                guard let file = paths[item.ref.id] else { continue }
                if let role = item.ref.roleHint, role.hasPrefix(sourcePrefix) {
                    guard let id = UUID(uuidString: String(role.dropFirst(sourcePrefix.count))), let still = paths[id] else {
                        throw CLIError.failed("E_MEDIA", "Missing developed picture for \(file).")
                    }
                    sources[file] = still
                } else if !selected.contains(file) {
                    alternatives.append(file)
                }
            }
            return Self(name: opened.manifest.name, metadata: metadata,
                        picks: picks, alternatives: alternatives, sources: sources, recipes: recipes, missing: missing,
                        library: try await opened.libraryStore.loadSnapshot())
        }
    }

    static func requireInputs(_ missing: [String]) throws {
        if !missing.isEmpty {
            throw CLIError.failed("E_MEDIA", "Missing or unreadable draft inputs: " + missing.joined(separator: ", "))
        }
    }

    private mutating func setWarmth(_ value: Double) throws {
        for file in picks + alternatives {
            let url = URL(fileURLWithPath: file)
            var edit = library.edits[file] ?? LibrarySnapshot.Edit(input: PreviewMedia.defaultInput(for: url, inherited: nil).rawValue)
            var grade = Grade()
            if let picture = edit.picture { grade.picture = picture }
            var adjusted = grade
            adjusted.picture.warmth = value
            guard let step = try AutomationStep.capture(before: grade, after: adjusted, title: "Warmth") else { continue }
            let prepared = try AutomationWorkflow(name: "Draft warmth", steps: [step]).prepared(availableStyles: [:])
            edit.picture = try prepared.apply(to: grade, isVideo: false).picture
            library.edits[file] = edit
        }
        metadata.decided += " Set warmth to \(value) on picks and alternatives."
    }

    private func publish() async throws -> [String: Any] {
        let selected = Set(picks)
        let files = picks + alternatives + sources.keys.filter { !selected.contains($0) }.sorted()
        guard Set(files).count == files.count else { throw CLIError.usage("Use each photo only once.") }
        try Self.requireInputs(files.filter { !FileManager.default.isReadableFile(atPath: $0) })
        let urls = files.map { URL(fileURLWithPath: $0) }
        for url in urls {
            guard MediaFormats.isStill(url), try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CLIError.failed("E_MEDIA", "Expected a still photo at \(url.path).")
            }
        }
        let package = try await ProjectDraftStore.create(name: name, media: urls, metadata: metadata) { opened in
            let visible = try await ProjectWorkspaceBridge.readNewCameraFacts(of: urls, in: opened.libraryStore)
            let pictures = Set(visible.map { Self.path($0.path) })
            guard Set(self.picks + self.alternatives).isSubset(of: pictures) else {
                throw CLIError.usage("Choose the visible picture of each RAW and JPEG pair.")
            }
            let snapshot = self.library
            var batch = LibraryMutationBatch(
                upsertEdits: snapshot.edits, upsertEnhance: snapshot.enhanceByFile ?? [:],
                upsertInheritedDefaults: snapshot.inheritedDefaults ?? [:], upsertPostNotes: snapshot.postNotes ?? [:],
                upsertFolderDefaults: snapshot.defaults, styles: snapshot.styles,
                profileGridOrder: [CameraClocks.finishOrderKey: self.picks]
            )
            batch = try ProjectPathRemap(files: self.recovered).updated(batch)
            let previous = Dictionary(uniqueKeysWithValues: self.recovered.map { ($0.value, $0.key) })
            for file in files {
                let other: MediaMark = snapshot.marks?[previous[file] ?? file] == .reject ? .reject : .unmarked
                batch.setMark(selected.contains(file) ? .pick : other, forFilePath: file)
            }
            try await opened.libraryStore.saveMutations(batch)
            if !self.sources.isEmpty {
                var refs = opened.manifest.mediaItems
                let ids = Dictionary(uniqueKeysWithValues: refs.map { (Self.path($0.absolutePath), $0.id) })
                for i in refs.indices {
                    guard let parent = self.sources[Self.path(refs[i].absolutePath)] else { continue }
                    guard let id = ids[parent] else { throw CLIError.failed("E_MEDIA", "Missing developed picture: \(parent).") }
                    refs[i].roleHint = Self.sourcePrefix + id.uuidString
                }
                if !self.recipes.isEmpty {
                    var stored = self.metadata
                    var byID: [String: RawBurstRecipe] = [:]
                    for (file, recipe) in self.recipes {
                        guard let id = ids[file] else { throw CLIError.failed("E_MEDIA", "Missing recipe target: \(file).") }
                        byID[id.uuidString] = recipe
                    }
                    stored.burstRecipes = byID
                    try ProjectDraftStore.writeMetadata(stored, in: opened.packageURL)
                }
                opened.manifest.mediaItems = refs
                try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
            }
        }
        return ["name": name, "path": package.path, "asked": metadata.asked, "decided": metadata.decided,
                "ready": metadata.ready, "picks": picks, "alternatives": alternatives, "sources": sources,
                "recovered": recovered, "replayCommand": ["draft", "replay", package.path]]
    }
}
