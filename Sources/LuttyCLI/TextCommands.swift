import CoreGraphics
import Foundation
import LuttyCore

enum TextCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        var decision = state.decision(file)
        let before = decision.textOverlays ?? []
        var overlays = before
        var changedOverlay: TextOverlay?

        switch command.command.id {
        case "text list":
            break
        case "text add":
            var overlay: TextOverlay
            if let name = command["preset"] {
                guard let preset = TextPreset(rawValue: name) else {
                    throw CLIError.usage("Unknown text preset. Run text presets to list them.")
                }
                overlay = preset.overlay()
            } else {
                overlay = TextOverlay()
            }
            if let content = command["content"] { overlay.content = content }
            if let x = command["x"] { overlay.position.x = try command.number(x, in: 0...1, label: "x") }
            if let y = command["y"] { overlay.position.y = try command.number(y, in: 0...1, label: "y") }
            if let start = command["start"] { overlay.start = try command.number(start, in: 0...Double.greatestFiniteMagnitude, label: "start") }
            if let end = command["end"] { overlay.end = try command.number(end, in: 0...Double.greatestFiniteMagnitude, label: "end") }
            let source = URL(fileURLWithPath: file)
            if overlay.kind == .title, overlay.start == nil, overlay.end == nil, GradeEngine.isVideo(source) {
                let duration = try await GradeEngine.videoDuration(source)
                let editedEnd = decision.timeline?.segments(sourceDuration: duration).last?.end ?? duration.seconds
                if editedEnd > 0 {
                    let playhead = file == state.current ? state.transport.time : 0
                    let start = max(0, min(playhead, editedEnd - 0.05))
                    overlay.start = start
                    overlay.end = min(editedEnd, start + 3)
                }
            }
            try validate(overlay, file: file)
            overlays.append(overlay)
            changedOverlay = overlay
        case "text set":
            let index = try overlayIndex(command.arguments[0], in: overlays)
            let data = Data(command.arguments[1].utf8)
            guard let changes = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  changes["id"] == nil else {
                throw CLIError.usage("Provide a JSON object of text settings without an id.")
            }
            let original = overlays[index]
            let overlay = try EditRecipe.updatingOverlay(original, with: changes)
            try validate(overlay, previous: original, file: file)
            overlays[index] = overlay
            changedOverlay = overlay
        case "text remove":
            overlays.remove(at: try overlayIndex(command.arguments[0], in: overlays))
        default:
            throw CLIError.usage("Choose a text overlay command.")
        }

        var result: [String: Any] = ["file": file, "overlays": try json(overlays)]
        if command.command.id == "text list" {
            let context = await tokenContext(for: file, in: state, overlays: overlays, readOnly: true)
            result["resolved"] = try overlays.map { overlay -> [String: Any] in
                let resolution = TextTokens.resolve(overlay.content, in: context)
                return [
                    "id": overlay.id.uuidString,
                    "text": resolution.text,
                    "issues": try json(resolution.issues),
                ]
            }
        }
        if let changedOverlay { result["overlay"] = try json(changedOverlay) }
        guard overlays != before else { return (result, nil) }
        decision.textOverlays = overlays.isEmpty ? nil : overlays
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    private static func overlayIndex(_ raw: String, in overlays: [TextOverlay]) throws -> Int {
        guard let id = UUID(uuidString: raw), let index = overlays.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_TEXT", "Choose an existing text overlay ID.")
        }
        return index
    }

    private static func validate(_ overlay: TextOverlay, previous: TextOverlay? = nil, file: String) throws {
        let position = overlay.position
        guard previous?.position == position || ((0...1).contains(position.x) && (0...1).contains(position.y)),
              previous?.opacity == overlay.opacity || (0...1).contains(overlay.opacity),
              previous?.fontScale == overlay.fontScale || (overlay.fontScale.isFinite && overlay.fontScale > 0) else {
            throw CLIError.usage("Text position and opacity must be in 0...1, with a positive font scale.")
        }
        guard previous?.content == overlay.content || overlay.content.utf8.count <= 16_384,
              previous?.fontName == overlay.fontName || overlay.fontName.utf8.count <= 512 else {
            throw CLIError.usage("Text and font name must fit in 16,384 and 512 bytes respectively.")
        }
        if previous?.start != overlay.start || previous?.end != overlay.end {
            guard overlay.start != nil || overlay.end != nil else { return }
            guard GradeEngine.isVideo(URL(fileURLWithPath: file)) else {
                throw CLIError.usage("Time ranges require video.")
            }
            let start = overlay.start ?? 0
            guard start.isFinite, start >= 0, overlay.end.map({ $0.isFinite && $0 > start }) ?? true else {
                throw CLIError.usage("Use a nonnegative start and an end after the start.")
            }
        }
    }

    static func tokenIndex(for file: String, in state: WorkspaceState, fallbackOrder: [String]? = nil) -> Int? {
        if let index = state.filtered().firstIndex(of: file) { return index + 1 }
        if let index = state.files.firstIndex(of: file) { return index + 1 }
        if let index = fallbackOrder?.firstIndex(of: file) { return index + 1 }
        return nil
    }

    static func tokenContext(
        for file: String,
        in state: WorkspaceState,
        overlays: [TextOverlay],
        fallbackOrder: [String]? = nil,
        readOnly: Bool = false
    ) async -> TextTokenContext? {
        guard overlays.contains(where: { TextTokens.containsTokens($0.content) }) else { return nil }
        let url = URL(fileURLWithPath: file)
        let metadata: MediaMetadata?
        if let catalog = try? await MediaMetadataReader.readCatalog([url], cache: readOnly ? nil : .shared),
           let entry = catalog[url] {
            metadata = entry
        } else {
            metadata = try? await MediaMetadataReader.read(url)
        }
        return TextTokenContext(
            source: url,
            metadata: metadata,
            savedPlaces: state.savedPlaceNames,
            index: tokenIndex(for: file, in: state, fallbackOrder: fallbackOrder)
        )
    }

    static func tokenContexts(
        for files: [String],
        in state: WorkspaceState,
        fallbackOrder: [String]? = nil,
        readOnly: Bool = false
    ) async -> [String: TextTokenContext] {
        guard !files.isEmpty else { return [:] }
        var seen = Set<String>()
        let unique = files.filter { seen.insert($0).inserted }
        let urls = unique.map { URL(fileURLWithPath: $0) }
        var catalog: [URL: MediaMetadata] = [:]
        if let loaded = try? await MediaMetadataReader.readCatalog(urls, cache: readOnly ? nil : .shared) {
            catalog = loaded
        } else {
            for url in urls {
                if let entry = try? await MediaMetadataReader.read(url) {
                    catalog[url] = entry
                }
            }
        }
        let filteredMap = Dictionary(uniqueKeysWithValues: state.filtered().enumerated().map { ($0.element, $0.offset + 1) })
        let allMap = Dictionary(uniqueKeysWithValues: state.files.enumerated().map { ($0.element, $0.offset + 1) })
        let fallbackMap = fallbackOrder.map {
            Dictionary(uniqueKeysWithValues: $0.enumerated().map { ($0.element, $0.offset + 1) })
        } ?? [:]
        let savedPlaces = state.savedPlaceNames
        var contexts: [String: TextTokenContext] = [:]
        contexts.reserveCapacity(unique.count)
        for file in unique {
            let url = URL(fileURLWithPath: file)
            let index = filteredMap[file] ?? allMap[file] ?? fallbackMap[file]
            contexts[file] = TextTokenContext(
                source: url,
                metadata: catalog[url],
                savedPlaces: savedPlaces,
                index: index
            )
        }
        return contexts
    }
}
