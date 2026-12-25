import Darwin
import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation

/// Exports one edited video clip as a ts-builder course clip: MP4 video, WebVTT captions,
/// Markdown transcript, PNG poster frame, and a surgical update to `media.toml`.
enum CourseClipExport {
    static let allowedKinds = [
        "demo", "screencast", "face-to-camera", "animation", "audio", "explainer", "code-animation", "terminal",
    ]

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        // 1. Validate inputs against ts-builder's rules before touching any file.
        guard let id = command["id"],
              id.range(of: #"^[A-Za-z][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else {
            throw CLIError.usage("Specify a valid --id starting with a letter and using only letters, digits, hyphens, underscores, or dots.")
        }
        guard let rawTitle = command["title"] else { throw CLIError.usage("Specify --title TITLE for the course clip.") }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CLIError.usage("The title must not be empty.") }
        let kind = try command.choice(command["kind"] ?? "demo", from: allowedKinds, label: "kind")
        let lang: String? = try command["lang"].map { raw in
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard tag.range(of: #"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*$"#, options: .regularExpression) != nil else {
                throw CLIError.usage("Language tag must be a valid BCP 47 tag such as en-GB.")
            }
            return tag
        }
        let requestedPoster = try command["poster"].map { try command.number($0, in: 0...86_400, label: "poster") }
        let explicitAlt: String? = try command["alt"].map { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("Alt text must not be empty.") }
            return trimmed
        }

        // 2. Resolve source video, destination paths, and target safety.
        let file = try state.item(command["file"])
        let sourceURL = URL(fileURLWithPath: file)
        let sourceMedia = sourceURL.mediaFile
        guard GradeEngine.isVideo(sourceMedia) else { throw CLIError.usage("Choose a video for export course.") }
        guard FileManager.default.fileExists(atPath: sourceMedia.path) else {
            throw CLIError.failed("E_MEDIA", "The media file could not be read.")
        }
        let notesAlt = state.postNotes(for: file).altText.trimmingCharacters(in: .whitespacesAndNewlines)
        let altText = explicitAlt ?? (notesAlt.isEmpty ? title : notesAlt)

        let mediaFolder = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]), isDirectory: true)
        let folderExisted = try checkDestinationFolder(mediaFolder)
        let layout = CourseLayout.resolve(mediaFolder: mediaFolder, id: id)
        try ensureSafeTargets(layout.allTargets, source: sourceMedia, state: state)

        // 3. Read existing media.toml (if present) and verify ownership before exporting.
        let originalTOML = try OriginalTOML.load(at: layout.tomlURL)
        let replacing = try verifyOwnership(layout: layout, id: id, catalogue: originalTOML?.catalogue)

        // 4. Require sound and a current transcript via TranscriptFile before encoding anything.
        let decision = state.decision(file)
        let (vttText, markdownText) = try await generateTranscriptFiles(sourceURL: sourceURL, decision: decision)
        let lastCaptionEnd = try lastWebVTTCaptionEnd(vttText)
        guard !markdownText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.failed("E_OPERATION", "The generated transcript was empty, so nothing was exported.")
        }

        // 5. Stage every output file in private staging folder(s) first.
        var grade = try decision.grade(library: state.styleURLs)
        grade.textTokenContext = await TextCommands.tokenContext(for: file, in: state, overlays: grade.textOverlays)

        var createdFolder = false
        if !folderExisted {
            do { try FileManager.default.createDirectory(at: mediaFolder, withIntermediateDirectories: true); createdFolder = true }
            catch { throw CLIError.failed("E_IO", FailureText(doing: "create \(mediaFolder.path)", unaffected: "No file was changed.", error: error).text) }
        }
        var succeeded = false
        defer { if !succeeded && createdFolder { _ = rmdir(mediaFolder.path) } }

        let mediaStaging = try makeStagingDirectory(in: mediaFolder, prefix: ".lutty-course-")
        defer { try? FileManager.default.removeItem(at: mediaStaging) }
        let tomlParent = layout.tomlURL.deletingLastPathComponent()
        let sameTOMLFolder = CanonicalPath.standardized(tomlParent.path) == CanonicalPath.standardized(mediaFolder.path)
        let tomlStaging = sameTOMLFolder ? mediaStaging : try makeStagingDirectory(in: tomlParent, prefix: ".lutty-course-toml-")
        defer { if !sameTOMLFolder { try? FileManager.default.removeItem(at: tomlStaging) } }

        let stagedVideo = mediaStaging.appending(path: "\(id).mp4")
        let stagedVTT = mediaStaging.appending(path: "\(id).vtt")
        let stagedMD = mediaStaging.appending(path: "\(id).md")
        let stagedPoster = mediaStaging.appending(path: "\(id).png")
        let stagedTOML = tomlStaging.appending(path: "media.toml")

        // 5a. Export MP4 through ProductionExport.runVerified (never .mov; no location or serial number).
        let videoPublished = try await runExport(
            source: sourceURL, grade: grade, destination: stagedVideo,
            preset: ExportPresetCatalog.originalID, settings: ["stripGPS": "true"], label: "\(id).mp4"
        )
        let exportedDuration: Double
        do { exportedDuration = try await GradeEngine.videoInfo(stagedVideo).duration } catch {
            throw CLIError.failed("E_EXPORT", "Could not read the duration of exported \(id).mp4: \(error.localizedDescription)")
        }
        guard exportedDuration.isFinite, exportedDuration > 0 else {
            throw CLIError.failed("E_EXPORT", "The exported clip \(id).mp4 has no valid duration.")
        }

        // 5b. Export PNG poster via poster-frame preset (default midpoint; no metadata or location).
        let effectivePosterTime = requestedPoster.map { min(max(0, $0), max(0, exportedDuration - 1e-6)) } ?? (exportedDuration * 0.5)
        var posterSettings = ["format": "png", "includeMetadata": "false", "stripGPS": "true"]
        if let requestedPoster { posterSettings["time"] = String(requestedPoster) }
        let posterPublished = try await runExport(
            source: sourceURL, grade: grade, destination: stagedPoster,
            preset: "poster-frame", settings: posterSettings, label: "\(id).png"
        )

        // 5c. Stage VTT, Markdown, and updated media.toml.
        let minutes = courseMinutes(forSeconds: max(exportedDuration, lastCaptionEnd))
        var pairs = [
            ("id", MediaCatalogue.encodeString(id)), ("kind", MediaCatalogue.encodeString(kind)),
            ("title", MediaCatalogue.encodeString(title)), ("file", MediaCatalogue.encodeString(layout.rel(layout.videoURL))),
            ("captions", MediaCatalogue.encodeString(layout.rel(layout.vttURL))),
            ("transcript", MediaCatalogue.encodeString(layout.rel(layout.mdURL))),
            ("poster", MediaCatalogue.encodeString(layout.rel(layout.posterURL))), ("minutes", formatMinutes(minutes)),
        ]
        if let lang { pairs.append(("lang", MediaCatalogue.encodeString(lang))) }
        let updatedTOML = try originalTOML?.catalogue.applying(id: id, pairs: pairs)
            ?? MediaCatalogue.renderNewTable(pairs: pairs, lineEnding: "\n")

        do {
            try Data(vttText.utf8).write(to: stagedVTT, options: .withoutOverwriting)
            try Data(markdownText.utf8).write(to: stagedMD, options: .withoutOverwriting)
            try Data(updatedTOML.utf8).write(to: stagedTOML, options: .withoutOverwriting)
        } catch {
            throw CLIError.failed("E_IO", FailureText(doing: "write staged files", unaffected: "No existing file was changed.", error: error).text)
        }
        for (url, label) in [(stagedVTT, "\(id).vtt"), (stagedMD, "\(id).md"), (stagedTOML, "media.toml")] {
            try requireNonEmptyFile(url, label: label)
        }

        // 6. Commit all 5 files with rollback and media.toml LAST, then verify every file exists.
        try ensureSafeTargets(layout.allTargets, source: sourceMedia, state: state)
        try OriginalTOML.verifyUnchanged(originalTOML, at: layout.tomlURL)
        let placements: [(staged: URL, destination: URL, label: String)] = [
            (stagedVideo, layout.videoURL, "\(id).mp4"), (stagedVTT, layout.vttURL, "\(id).vtt"),
            (stagedMD, layout.mdURL, "\(id).md"), (stagedPoster, layout.posterURL, "\(id).png"),
            (stagedTOML, layout.tomlURL, "media.toml"),
        ]
        try commitWithRollback(placements, mediaStaging: mediaStaging, tomlStaging: tomlStaging)
        for item in placements { try requireNonEmptyFile(item.destination, label: item.label) }
        succeeded = true

        var result: [String: Any] = [
            "id": id, "kind": kind, "title": title, "alt": altText,
            "minutes": minutes, "durationSeconds": exportedDuration, "posterTime": effectivePosterTime,
            "replaced": replacing, "source": sourceMedia.path, "mediaFolder": mediaFolder.path,
            "files": [
                "video": layout.videoURL.path, "captions": layout.vttURL.path,
                "transcript": layout.mdURL.path, "poster": layout.posterURL.path, "mediaToml": layout.tomlURL.path,
            ],
            "outputs": placements.map(\.destination.path),
            "lessonLine": "![\(escapeMarkdownAlt(altText))](media/\(id).mp4){media=\(id)}",
        ]
        if let lang { result["lang"] = lang }
        let warnings = videoPublished.warnings + posterPublished.warnings
        if !warnings.isEmpty { result["warnings"] = warnings }
        return result
    }

    // MARK: - Single TranscriptFile & ProductionExport Wrappers

    private static func generateTranscriptFiles(sourceURL: URL, decision: Decision) async throws -> (vtt: String, markdown: String) {
        let audio = decision.audio ?? AudioEdits()
        do { try TranscriptFile.requireSound(audio) } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", "\(error.localizedDescription) Nothing was exported.")
        }
        guard let document = TranscriptAnalyzer.cachedDocument(for: sourceURL) else {
            throw CLIError.failed(
                "E_OPERATION",
                "There is no transcript for this version of the video, so nothing was exported. Run `lutty-cli transcript analyze` first, and again whenever the file changes."
            )
        }
        let timeline = decision.timeline ?? TimelineEdits()
        do {
            return (
                try await TranscriptFile.vtt.text(for: sourceURL, document: document, timeline: timeline, audio: audio),
                try await TranscriptFile.markdown.text(for: sourceURL, document: document, timeline: timeline, audio: audio)
            )
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", "\(error.localizedDescription) Nothing was exported.")
        } catch let error as CLIError { throw error } catch {
            throw CLIError.failed("E_MEDIA", "The media file could not be read.")
        }
    }

    private static func runExport(
        source: URL, grade: Grade, destination: URL, preset: String, settings: [String: String], label: String
    ) async throws -> ProductionExport.Published {
        let published: ProductionExport.Published
        do {
            published = try await ProductionExport.runVerified(
                source: source, grade: grade, destination: destination,
                preset: preset, aspect: "keep", includeLocation: false, settings: settings
            )
        } catch let error as CLIError { throw error } catch {
            throw CLIError.failed("E_EXPORT", "Could not export \(label): \(error.localizedDescription)")
        }
        try requireNonEmptyFile(destination, label: label)
        return published
    }

    // MARK: - Layout, Ownership & Safe Publication

    private struct CourseLayout {
        let videoURL, vttURL, mdURL, posterURL, tomlURL: URL
        let relativePrefix: String
        func rel(_ url: URL) -> String { relativePrefix + url.lastPathComponent }
        var mediaTargets: [(field: String, url: URL)] {
            [("file", videoURL), ("captions", vttURL), ("transcript", mdURL), ("poster", posterURL)]
        }
        var allTargets: [URL] { [videoURL, vttURL, mdURL, posterURL, tomlURL] }

        static func resolve(mediaFolder: URL, id: String) -> CourseLayout {
            let inside = mediaFolder.appending(path: "media.toml")
            let parent = mediaFolder.deletingLastPathComponent().appending(path: "media.toml")
            let useParent = !pathExists(inside) && mediaFolder.lastPathComponent == "media" && pathExists(parent)
            return CourseLayout(
                videoURL: mediaFolder.appending(path: "\(id).mp4"), vttURL: mediaFolder.appending(path: "\(id).vtt"),
                mdURL: mediaFolder.appending(path: "\(id).md"), posterURL: mediaFolder.appending(path: "\(id).png"),
                tomlURL: useParent ? parent : inside, relativePrefix: useParent ? "media/" : ""
            )
        }
    }

    private struct OriginalTOML {
        let data: Data
        let identity: UnifyFileIdentity?
        let catalogue: MediaCatalogue

        static func load(at url: URL) throws -> OriginalTOML? {
            guard pathExists(url) else { return nil }
            let identity = UnifyFileIdentity.regularFile(at: url), data: Data
            do { data = try Data(contentsOf: url) } catch {
                throw CLIError.failed("E_IO", FailureText(doing: "read \(url.lastPathComponent)", unaffected: "No file was changed.", error: error).text)
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw CLIError.failed("E_EXPORT", "\(url.path) is not valid UTF-8, so nothing was changed.")
            }
            return OriginalTOML(data: data, identity: identity, catalogue: try MediaCatalogue.parse(text, path: url.path))
        }

        static func verifyUnchanged(_ original: OriginalTOML?, at url: URL) throws {
            if let original {
                guard let currentID = UnifyFileIdentity.regularFile(at: url), let currentData = try? Data(contentsOf: url),
                      currentData == original.data, original.identity.map({ $0 == currentID }) ?? true else {
                    throw CLIError.failed("E_EXPORT", "\(url.lastPathComponent) changed while exporting, so nothing was replaced.")
                }
            } else if pathExists(url) {
                throw CLIError.failed("E_EXPORT", "\(url.lastPathComponent) was created while exporting, so nothing was replaced.")
            }
        }
    }

    private static func pathExists(_ url: URL) -> Bool {
        if case .present = UnifyPathState.at(url) { return true }
        return false
    }

    private static func checkDestinationFolder(_ folder: URL) throws -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw CLIError.failed("E_EXPORT", "The destination path is a file, not a folder: \(folder.path).") }
            return true
        }
        guard !pathExists(folder) else { throw CLIError.failed("E_EXPORT", "The destination path is not a folder: \(folder.path).") }
        return false
    }

    private static func ensureSafeTargets(_ targets: [URL], source: URL, state: WorkspaceState) throws {
        var protectedPaths: Set<String> = [], protectedIDs: [(Int64, UInt64)] = []
        let sources = [source.path] + state.files + state.looks.map(\.path) + (state.compositeProject?.sources.map(\.path) ?? [])
        for raw in sources where !raw.isEmpty {
            let url = URL(fileURLWithPath: VirtualCopyKey.sourcePath(of: raw))
            protectedPaths.insert(CanonicalPath.standardized(url.path))
            protectedPaths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
            if let id = UnifyFileIdentity.resolved(url) { protectedIDs.append((id.device, id.inode)) }
        }
        for target in targets {
            switch UnifyDestination.check(target) {
            case .missing, .regularFile: break
            case .otherItem: throw CLIError.failed("E_EXPORT", "Refusing to overwrite a folder, link, or special item at \(target.path).")
            case let .unreadable(reason): throw CLIError.failed("E_IO", reason)
            }
            let std = CanonicalPath.standardized(target.path), real = target.resolvingSymlinksInPath().standardizedFileURL.path
            let fileID = UnifyFileIdentity.regularFile(at: target)
            if protectedPaths.contains(std) || protectedPaths.contains(real)
                || fileID.map({ id in protectedIDs.contains { $0.0 == id.device && $0.1 == id.inode } }) == true {
                throw CLIError.failed("E_EXPORT", "Refusing to overwrite a source file being edited: \(target.lastPathComponent).")
            }
        }
    }

    private static func verifyOwnership(layout: CourseLayout, id: String, catalogue: MediaCatalogue?) throws -> Bool {
        let tomlDir = layout.tomlURL.deletingLastPathComponent(), name = layout.tomlURL.lastPathComponent
        func resolvePath(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty, !raw.hasPrefix("/") else { return nil }
            return CanonicalPath.standardized(tomlDir.appending(path: raw).path)
        }
        let entries = catalogue?.entries ?? [], matches = entries.filter { $0.id == id }
        guard matches.count <= 1 else { throw CLIError.failed("E_EXPORT", "\(name) has more than one entry for '\(id)', so nothing was changed.") }
        let own = matches.first
        if let own, own.hasUnsupportedOwnership {
            throw CLIError.failed("E_EXPORT", "The existing entry for '\(id)' in \(name) cannot be replaced safely.")
        }
        for other in entries where other.id != id {
            let owned = Set(["file", "captions", "transcript", "poster"].compactMap { resolvePath(other.value($0)) })
            for target in layout.mediaTargets where owned.contains(CanonicalPath.standardized(target.url.path)) {
                throw CLIError.failed("E_EXISTS", "\(target.url.lastPathComponent) belongs to '\(other.id ?? "another entry")' in \(name), so nothing was changed.")
            }
        }
        for target in layout.mediaTargets where pathExists(target.url) {
            guard let own else {
                throw CLIError.failed("E_EXISTS", "\(target.url.lastPathComponent) already exists, and \(name) has no entry for '\(id)' pointing at it. Nothing was changed.")
            }
            guard resolvePath(own.value(target.field)) == CanonicalPath.standardized(target.url.path) else {
                throw CLIError.failed("E_EXISTS", "\(target.url.lastPathComponent) already exists, and the '\(id)' entry in \(name) does not point at it. Nothing was changed.")
            }
        }
        return own != nil
    }

    private static func makeStagingDirectory(in parent: URL, prefix: String) throws -> URL {
        let dir = parent.appending(path: "\(prefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); return dir }
        catch { throw CLIError.failed("E_IO", FailureText(doing: "create staging folder", unaffected: "No existing file was changed.", error: error).text) }
    }

    private static func requireNonEmptyFile(_ url: URL, label: String) throws {
        guard let observed = UnifyObservedFile.regularFile(at: url), observed.size > 0 else {
            throw CLIError.failed("E_EXPORT", "The exported file \(label) is missing or empty.")
        }
    }

    private static func commitWithRollback(_ placements: [(staged: URL, destination: URL, label: String)], mediaStaging: URL, tomlStaging: URL) throws {
        let mediaBackup = mediaStaging.appending(path: "backup", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mediaBackup, withIntermediateDirectories: false)
        let tomlBackup = tomlStaging == mediaStaging ? mediaBackup : tomlStaging.appending(path: "backup", directoryHint: .isDirectory)
        if tomlBackup != mediaBackup { try FileManager.default.createDirectory(at: tomlBackup, withIntermediateDirectories: false) }

        var backups: [Int: URL] = [:]
        for (i, item) in placements.enumerated() where pathExists(item.destination) {
            let backup = (item.label == "media.toml" ? tomlBackup : mediaBackup).appending(path: "\(i)-\(item.destination.lastPathComponent)")
            if Darwin.link(item.destination.path, backup.path) != 0 {
                do { try FileManager.default.copyItem(at: item.destination, to: backup) } catch {
                    throw CLIError.failed("E_IO", FailureText(doing: "back up \(item.label)", unaffected: "No existing file was changed.", error: error).text)
                }
            }
            backups[i] = backup
        }
        var done: [Int] = []
        for (i, item) in placements.enumerated() {
            do { try atomicReplace(staged: item.staged, destination: item.destination); done.append(i) } catch {
                var failed: [String] = []
                for idx in done.reversed() {
                    let placed = placements[idx]
                    if let backup = backups[idx] {
                        do { try atomicReplace(staged: backup, destination: placed.destination) } catch { failed.append(placed.label) }
                    } else if Darwin.unlink(placed.destination.path) != 0 && errno != ENOENT { failed.append(placed.label) }
                }
                let detail = failed.isEmpty ? "The previous files were left intact." : "Could not restore: \(failed.joined(separator: ", "))."
                throw CLIError.failed("E_IO", "Could not place \(item.label): \(error.localizedDescription) \(detail)")
            }
        }
    }

    private static func atomicReplace(staged: URL, destination: URL) throws {
        if Darwin.rename(staged.path, destination.path) == 0 { return }
        let code = errno
        if code == EXDEV { _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged); return }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
    }

    // MARK: - Formatting & WebVTT Check

    private static func courseMinutes(forSeconds seconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0.01 }
        var rounded = max(0.01, ceil((seconds / 60.0) * 100.0 - 1e-9) / 100.0)
        if rounded * 60.0 + 1e-6 < seconds { rounded = ((rounded * 100.0).rounded() + 1.0) / 100.0 }
        return (rounded * 100.0).rounded() / 100.0
    }

    private static func formatMinutes(_ minutes: Double) -> String {
        let s = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), minutes)
        return (s.hasSuffix("0") && !s.hasSuffix(".0")) ? String(s.dropLast()) : s
    }

    private static func escapeMarkdownAlt(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").reduce(into: "") { out, ch in
            if ch == "\\" || ch == "[" || ch == "]" { out.append("\\") }
            out.append(ch)
        }
    }

    private static func lastWebVTTCaptionEnd(_ raw: String) throws -> Double {
        let text = (raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw).replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("WEBVTT\n") || text.hasPrefix("WEBVTT ") || text.hasPrefix("WEBVTT\t") else {
            throw CLIError.failed("E_OPERATION", "Generated captions must begin with WEBVTT. Nothing was exported.")
        }
        func seconds(_ token: String) -> Double? {
            guard token.range(of: #"^(?:\d{2,}:)?\d{2}:\d{2}\.\d{3}$"#, options: .regularExpression) != nil else { return nil }
            let p = token.split(separator: ":").compactMap { Double($0) }
            guard (2...3).contains(p.count), p[p.count - 1] < 60, p[p.count - 2] < 60 else { return nil }
            return p.reversed().enumerated().reduce(0.0) { $0 + $1.element * pow(60.0, Double($1.offset)) }
        }
        var cues = 0, prev = 0.0, lastEnd = 0.0
        for rawBlock in text.components(separatedBy: "\n\n").dropFirst() {
            let lines = rawBlock.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let first = lines.first, !first.hasPrefix("NOTE"), !first.hasPrefix("STYLE"), !first.hasPrefix("REGION") else { continue }
            guard let idx = lines.firstIndex(where: { $0.contains("-->") }) else {
                throw CLIError.failed("E_OPERATION", "Generated captions contain a cue without timing. Nothing was exported.")
            }
            let halves = lines[idx].components(separatedBy: "-->")
            guard halves.count == 2,
                  let s = seconds(halves[0].trimmingCharacters(in: .whitespaces)),
                  let e = seconds(String(halves[1].trimmingCharacters(in: .whitespaces).prefix(while: { !$0.isWhitespace }))),
                  e > s, s >= prev,
                  !lines[(idx + 1)...].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.failed("E_OPERATION", "Generated captions are invalid or empty. Nothing was exported.")
            }
            cues += 1; prev = s; lastEnd = max(lastEnd, e)
        }
        guard cues > 0 else { throw CLIError.failed("E_OPERATION", "No captions could be produced for this clip, so nothing was exported.") }
        return lastEnd
    }
}

// MARK: - Plain Line-Based media.toml Editor

private struct MediaCatalogue {
    struct Line { let content, ending: String; var full: String { content + ending } }
    struct Field { let key: String; let lineIndex: Int; let prefix, suffix: String; let stringValue: String? }
    struct Entry {
        var lastFieldLine: Int
        var fields: [String: Field] = [:]
        var id: String? { fields["id"]?.stringValue }
        var hasUnsupportedOwnership: Bool { fields["manifest"] != nil || fields["url"] != nil || fields["voices"] != nil }
        func value(_ key: String) -> String? { fields[key]?.stringValue }
    }

    let lines: [Line], entries: [Entry], eol: String

    static func parse(_ text: String, path: String) throws -> MediaCatalogue {
        let lines = splitLines(text), eol = lines.first(where: { !$0.ending.isEmpty })?.ending ?? "\n"
        var entries: [Entry] = []
        for (index, line) in lines.enumerated() {
            let raw = (index == 0 && line.content.hasPrefix("\u{FEFF}")) ? String(line.content.dropFirst()) : line.content
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("[") {
                guard trimmed.range(of: #"^\[\[\s*media\s*\]\](?:\s*(?:#.*)?)?$"#, options: .regularExpression) != nil else {
                    throw CLIError.failed("E_EXPORT", "\(path): line \(index + 1): unsupported table header in media.toml, so nothing was changed.")
                }
                entries.append(Entry(lastFieldLine: index)); continue
            }
            guard !entries.isEmpty else {
                throw CLIError.failed("E_EXPORT", "\(path): line \(index + 1): media.toml only supports [[media]] entries, so nothing was changed.")
            }
            let field = try parseLine(line.content, lineIndex: index, path: path), last = entries.count - 1
            guard entries[last].fields[field.key] == nil else {
                throw CLIError.failed("E_EXPORT", "\(path): line \(index + 1): duplicate key '\(field.key)' in media.toml, so nothing was changed.")
            }
            entries[last].fields[field.key] = field; entries[last].lastFieldLine = index
        }
        return MediaCatalogue(lines: lines, entries: entries, eol: eol)
    }

    func applying(id: String, pairs: [(String, String)]) throws -> String {
        guard let existing = entries.first(where: { $0.id == id }) else {
            let prefix = lines.map(\.full).joined(), block = Self.renderNewTable(pairs: pairs, lineEnding: eol)
            if prefix.isEmpty { return block }
            let sep = prefix.hasSuffix(eol + eol) ? "" : ((prefix.hasSuffix("\n") || prefix.hasSuffix("\r")) ? eol : eol + eol)
            return prefix + sep + block
        }
        var out = lines, missing: [(String, String)] = []
        let sample = existing.fields["id"] ?? existing.fields.values.first
        let eqSep = sample.map { $0.prefix.hasSuffix("=") && !$0.prefix.hasSuffix(" = ") ? "=" : " = " } ?? " = "
        let indent = sample.map { String($0.prefix.prefix(while: { $0 == " " || $0 == "\t" })) } ?? ""
        for (key, rendered) in pairs {
            if let f = existing.fields[key] { out[f.lineIndex] = Line(content: f.prefix + rendered + f.suffix, ending: out[f.lineIndex].ending) }
            else { missing.append((key, rendered)) }
        }
        if !missing.isEmpty {
            let at = existing.lastFieldLine
            if out[at].ending.isEmpty { out[at] = Line(content: out[at].content, ending: eol) }
            out.insert(contentsOf: missing.map { Line(content: "\(indent)\($0.0)\(eqSep)\($0.1)", ending: eol) }, at: at + 1)
        }
        return out.map(\.full).joined()
    }

    static func renderNewTable(pairs: [(String, String)], lineEnding: String) -> String {
        (["[[media]]"] + pairs.map { "\($0.0) = \($0.1)" }).joined(separator: lineEnding) + lineEnding
    }

    static func encodeString(_ value: String) -> String {
        let escapes: [UInt32: String] = [0x08: "\\b", 0x09: "\\t", 0x0A: "\\n", 0x0C: "\\f", 0x0D: "\\r", 0x22: "\\\"", 0x5C: "\\\\"]
        return "\"" + value.unicodeScalars.map { s in
            if let mapped = escapes[s.value] { return mapped }
            if s.value <= 0x1F || s.value == 0x7F { return String(format: "\\u%04X", locale: Locale(identifier: "en_US_POSIX"), s.value) }
            return String(s)
        }.joined() + "\""
    }

    private static func splitLines(_ text: String) -> [Line] {
        var result: [Line] = [], start = text.startIndex, cur = start
        while cur < text.endIndex {
            if text[cur] == "\r\n" || text[cur] == "\n" || text[cur] == "\r" {
                let next = text.index(after: cur)
                result.append(Line(content: String(text[start..<cur]), ending: String(text[cur])))
                start = next; cur = next
            } else { cur = text.index(after: cur) }
        }
        if start < text.endIndex { result.append(Line(content: String(text[start..<text.endIndex]), ending: "")) }
        return result
    }

    private static func parseLine(_ raw: String, lineIndex: Int, path: String) throws -> Field {
        func refuse(_ why: String) -> CLIError { .failed("E_EXPORT", "\(path): line \(lineIndex + 1): \(why), so nothing was changed.") }
        let bom = (lineIndex == 0 && raw.hasPrefix("\u{FEFF}")) ? "\u{FEFF}" : ""
        let body = bom.isEmpty ? raw : String(raw.dropFirst())
        guard let eqRange = body.range(of: #"^[ \t]*[A-Za-z0-9_-]+[ \t]*=[ \t]*"#, options: .regularExpression) else {
            throw refuse("media.toml cannot be understood safely")
        }
        let prefix = bom + String(body[..<eqRange.upperBound])
        let key = String(body[..<eqRange.upperBound]).split(separator: "=", maxSplits: 1)[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let i = eqRange.upperBound
        guard i < body.endIndex else { throw refuse("missing value for '\(key)' in media.toml") }
        if body[i...].hasPrefix("\"\"\"") || body[i...].hasPrefix("'''") || body[i] == "{" || body[i] == "[" {
            throw refuse("media.toml uses a multi-line or structured value for '\(key)'")
        }
        let afterValue: String.Index, stringValue: String?
        if body[i] == "\"" {
            var cur = body.index(after: i), decoded = "", closed = false
            let escapes: [Character: Character] = ["b": "\u{08}", "t": "\t", "n": "\n", "f": "\u{0C}", "r": "\r", "\"": "\"", "\\": "\\"]
            while cur < body.endIndex {
                if body[cur] == "\"" { cur = body.index(after: cur); closed = true; break }
                if body[cur] == "\\" {
                    let esc = body.index(after: cur)
                    guard esc < body.endIndex else { break }
                    if let mapped = escapes[body[esc]] { decoded.append(mapped); cur = body.index(after: esc) }
                    else if body[esc] == "u" || body[esc] == "U" {
                        let hs = body.index(after: esc)
                        guard let he = body.index(hs, offsetBy: body[esc] == "u" ? 4 : 8, limitedBy: body.endIndex),
                              let code = UInt32(body[hs..<he], radix: 16), let sc = UnicodeScalar(code) else {
                            throw refuse("invalid unicode escape in media.toml")
                        }
                        decoded.unicodeScalars.append(sc); cur = he
                    } else { throw refuse("unsupported escape in media.toml") }
                } else { decoded.append(body[cur]); cur = body.index(after: cur) }
            }
            guard closed else { throw refuse("unclosed string in media.toml") }
            afterValue = cur; stringValue = decoded
        } else if body[i] == "'" {
            let s = body.index(after: i)
            guard let end = body[s...].firstIndex(of: "'") else { throw refuse("unclosed string in media.toml") }
            afterValue = body.index(after: end); stringValue = String(body[s..<end])
        } else {
            let end = body[i...].firstIndex(where: { $0 == "#" || $0 == " " || $0 == "\t" }) ?? body.endIndex
            let token = String(body[i..<end])
            guard token == "true" || token == "false" || Double(token.replacingOccurrences(of: "_", with: ""))?.isFinite == true else {
                throw refuse("unsupported value '\(token)' in media.toml")
            }
            afterValue = end; stringValue = nil
        }
        let suffix = String(body[afterValue...])
        let trailing = suffix.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard trailing.isEmpty || trailing.hasPrefix("#") else { throw refuse("unexpected text in media.toml") }
        return Field(key: key, lineIndex: lineIndex, prefix: prefix, suffix: suffix, stringValue: stringValue)
    }
}
