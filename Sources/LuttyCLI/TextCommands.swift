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
            var selectedPreset: TextPreset?
            if let name = command["preset"] {
                guard let preset = TextPreset(rawValue: name) else {
                    throw CLIError.usage("Unknown text preset. Run text presets to list them.")
                }
                selectedPreset = preset
                overlay = preset.overlay().placed(clearOf: decision.textOverlays ?? [])
            } else {
                overlay = TextOverlay()
            }
            _ = try applyOverlayFlags(command, to: &overlay)
            let source = URL(fileURLWithPath: file)
            let defaultsToTimed = overlay.kind == .title || (selectedPreset?.defaultsToTimedOnVideo == true)
            if defaultsToTimed, overlay.start == nil, overlay.end == nil, GradeEngine.isVideo(source) {
                let duration = try await GradeEngine.videoDuration(source)
                let editedEnd = decision.timeline?.segments(sourceDuration: duration).last?.end ?? duration.seconds
                if editedEnd > 0 {
                    let playhead = file == state.current ? state.transport.time : 0
                    let start = max(0, min(playhead, editedEnd - 0.05))
                    overlay.start = start
                    overlay.end = min(editedEnd, start + SettingsStore.shared.double(for: "text.title.defaultDurationSeconds"))
                }
            }
            try validate(overlay, file: file)
            overlays.append(overlay)
            changedOverlay = overlay
        case "text set":
            let index = try overlayIndex(command.arguments[0], in: overlays)
            let original = overlays[index]
            var overlay = original
            var hadUpdate = false
            if command.arguments.count >= 2 {
                let data = Data(command.arguments[1].utf8)
                guard let changes = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      changes["id"] == nil else {
                    throw CLIError.usage("Provide a JSON object of text settings without an id.")
                }
                overlay = try EditRecipe.updatingOverlay(overlay, with: changes)
                hadUpdate = true
            }
            if try applyOverlayFlags(command, to: &overlay) {
                hadUpdate = true
            }
            guard hadUpdate else {
                throw CLIError.usage("Provide a JSON object of text settings or at least one text option flag.")
            }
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
            let safeZoneGuide = state.view.layoutPreferences.safeZoneGuide
            let exportPreset = safeZoneGuide == .followExportPreset ? state.lastExport?.preset : nil
            let resolvedGuide = safeZoneGuide.resolved(forExportPreset: exportPreset)
            let checksSafeZone = resolvedGuide == .instagramReel || resolvedGuide == .instagramStory
            let safeZoneCanvas: CGRect? = checksSafeZone
                ? await Self.safeZoneCanvas(for: file, decision: decision)
                : nil
            result["resolved"] = try overlays.map { overlay -> [String: Any] in
                let resolution = TextTokens.resolve(overlay.content, in: context)
                var item: [String: Any] = [
                    "id": overlay.id.uuidString,
                    "text": resolution.text,
                    "issues": try json(resolution.issues),
                    "placeholder": overlay.isPlaceholderText,
                ]
                if let safeZoneCanvas {
                    let overlaps = SafeZoneLayout.overlappingRegions(
                        for: overlay,
                        in: safeZoneCanvas,
                        context: context,
                        guide: safeZoneGuide,
                        exportPreset: exportPreset
                    )
                    if !overlaps.isEmpty {
                        item["safeZoneOverlaps"] = overlaps.map(\.rawValue)
                    }
                }
                return item
            }
        }
        if let changedOverlay { result["overlay"] = try json(changedOverlay) }
        guard overlays != before else { return (result, nil) }
        decision.textOverlays = overlays.isEmpty ? nil : overlays
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    private static func safeZoneCanvas(for file: String, decision: Decision) async -> CGRect {
        let fallback = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let url = URL(fileURLWithPath: file)
        guard FileManager.default.isReadableFile(atPath: url.mediaFile.path) else { return fallback }
        let rawBounds: CGRect?
        if GradeEngine.isVideo(url) {
            if let probe = try? await MediaFormats.probe(url),
               let width = probe.width, let height = probe.height, width > 0, height > 0 {
                rawBounds = CGRect(x: 0, y: 0, width: width, height: height)
            } else {
                rawBounds = nil
            }
        } else if GradeEngine.isStill(url) {
            let rawLens = decision.geometry?.rawLensCorrection ?? true
            rawBounds = try? GradeEngine(context: SharedCIContexts.working).openStill(url, lensCorrection: rawLens).extent
        } else {
            rawBounds = nil
        }
        guard let bounds = rawBounds, !bounds.isEmpty, !bounds.isInfinite else { return fallback }
        var framingGrade = Grade()
        if let named = FrameCrop(rawValue: decision.crop == "original" ? "Original" : decision.crop) {
            framingGrade.crop = named
        } else if let ratio = FrameCrop.parseRatio(decision.crop) {
            framingGrade.crop = .custom
            framingGrade.customCropRatio = ratio
        } else {
            framingGrade.crop = .original
        }
        if let customCropRatio = decision.customCropRatio {
            framingGrade.customCropRatio = customCropRatio
        }
        if let rectangle = decision.rectangle, rectangle.count == 4 {
            framingGrade.cropRectangle = CGRect(
                x: rectangle[0], y: rectangle[1], width: rectangle[2], height: rectangle[3]
            )
        }
        if let geometry = decision.geometry {
            framingGrade.geometry = geometry
        }
        let cropped = framingGrade.cropBounds(in: bounds)
        if !cropped.isEmpty, !cropped.isInfinite {
            return CGRect(origin: .zero, size: cropped.size)
        }
        return CGRect(origin: .zero, size: bounds.size)
    }

    private static func applyOverlayFlags(_ command: Invocation, to overlay: inout TextOverlay) throws -> Bool {
        var changed = false
        if let content = command["content"] { overlay.content = content; changed = true }
        if let x = command["x"] { overlay.position.x = try command.number(x, in: 0...1, label: "x"); changed = true }
        if let y = command["y"] { overlay.position.y = try command.number(y, in: 0...1, label: "y"); changed = true }
        if let start = command["start"] {
            let trimmed = start.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            overlay.start = (trimmed == "none" || trimmed == "null") ? nil : try command.number(start, in: 0...Double.greatestFiniteMagnitude, label: "start")
            changed = true
        }
        if let end = command["end"] {
            let trimmed = end.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            overlay.end = (trimmed == "none" || trimmed == "null") ? nil : try command.number(end, in: 0...Double.greatestFiniteMagnitude, label: "end")
            changed = true
        }
        if let rawBacking = command["backing"] {
            overlay.backingStyle = try parseBackingStyle(rawBacking)
            changed = true
        }
        if let rawBackingColor = command["backing-color"] {
            overlay.backingColor = try parseOptionalHexColor(rawBackingColor, label: "backing-color")
            changed = true
        }
        if let rawBackingOpacity = command["backing-opacity"] {
            overlay.backingOpacity = try command.number(rawBackingOpacity, in: 0...1, label: "backing-opacity")
            changed = true
        }
        if let rawAccentColor = command["accent-color"] {
            overlay.accentColor = try parseOptionalHexColor(rawAccentColor, label: "accent-color")
            changed = true
        }
        if let rawStrokeColor = command["stroke-color"] {
            overlay.strokeColor = try parseOptionalHexColor(rawStrokeColor, label: "stroke-color")
            changed = true
        }
        if let rawStrokeWidth = command["stroke-width"] {
            overlay.strokeWidth = try command.number(rawStrokeWidth, in: 0...50, label: "stroke-width")
            changed = true
        }
        if let rawShadowOpacity = command["shadow-opacity"] {
            overlay.shadowOpacity = try command.number(rawShadowOpacity, in: 0...1, label: "shadow-opacity")
            changed = true
        }
        if let rawEnter = command["enter-animation"] {
            overlay.enterAnimation = try parseAnimationKind(rawEnter, label: "enter-animation")
            changed = true
        }
        if let rawExit = command["exit-animation"] {
            overlay.exitAnimation = try parseAnimationKind(rawExit, label: "exit-animation")
            changed = true
        }
        if let rawEnterDur = command["enter-duration"] {
            overlay.enterDuration = try command.number(rawEnterDur, in: 0...10, label: "enter-duration")
            changed = true
        }
        if let rawExitDur = command["exit-duration"] {
            overlay.exitDuration = try command.number(rawExitDur, in: 0...10, label: "exit-duration")
            changed = true
        }
        return changed
    }

    private static func parseBackingStyle(_ raw: String) throws -> TextBackingStyle {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": return .none
        case "pill": return .pill
        case "lower-third-bar", "lowerthirdbar": return .lowerThirdBar
        case "frosted": return .frosted
        default:
            throw CLIError.usage("Backing style must be one of none, pill, lower-third-bar, frosted.")
        }
    }

    private static func parseAnimationKind(_ raw: String, label: String) throws -> TextAnimationKind {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": return .none
        case "fade": return .fade
        case "slide-up", "slideup": return .slideUp
        case "slide-down", "slidedown": return .slideDown
        case "slide-left", "slideleft": return .slideLeft
        case "slide-right", "slideright": return .slideRight
        case "pop": return .pop
        case "blur-reveal", "blurreveal": return .blurReveal
        case "typewriter": return .typewriter
        default:
            throw CLIError.usage("\(label) must be one of none, fade, slide-up, slide-down, slide-left, slide-right, pop, blur-reveal, typewriter.")
        }
    }

    private static func parseOptionalHexColor(_ raw: String, label: String) throws -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if lowered == "none" || lowered == "null" {
            return nil
        }
        guard OverlayColor(hex: trimmed) != nil else {
            throw CLIError.usage("\(label) must be a hex colour such as #14141A (or none).")
        }
        return trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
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
        guard previous?.backingOpacity == overlay.backingOpacity || (overlay.backingOpacity.isFinite && (0...1).contains(overlay.backingOpacity)),
              previous?.shadowOpacity == overlay.shadowOpacity || (overlay.shadowOpacity.isFinite && (0...1).contains(overlay.shadowOpacity)),
              previous?.strokeWidth == overlay.strokeWidth || (overlay.strokeWidth.isFinite && (0...50).contains(overlay.strokeWidth)),
              previous?.enterDuration == overlay.enterDuration || (overlay.enterDuration.isFinite && (0...10).contains(overlay.enterDuration)),
              previous?.exitDuration == overlay.exitDuration || (overlay.exitDuration.isFinite && (0...10).contains(overlay.exitDuration)) else {
            throw CLIError.usage("Backing/shadow opacity must be in 0...1, stroke width in 0...50, and animation durations in 0...10 seconds.")
        }
        if let hex = overlay.backingColor, previous?.backingColor != hex, OverlayColor(hex: hex) == nil {
            throw CLIError.usage("backingColor must be a valid hex colour.")
        }
        if let hex = overlay.accentColor, previous?.accentColor != hex, OverlayColor(hex: hex) == nil {
            throw CLIError.usage("accentColor must be a valid hex colour.")
        }
        if let hex = overlay.strokeColor, previous?.strokeColor != hex, OverlayColor(hex: hex) == nil {
            throw CLIError.usage("strokeColor must be a valid hex colour.")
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

    static func filteredOrder(
        in state: WorkspaceState,
        preloadedCatalog: [URL: MediaMetadata] = [:],
        readOnly: Bool = false
    ) async -> [String] {
        guard !state.filter.search.isEmpty, !state.savedPlaceNames.isEmpty else {
            return state.filtered()
        }
        let searchQuery = state.filter.search
        var filter = state.filter
        filter.search = ""
        let candidates = state.filtered(using: filter)
        let savedNames = state.savedPlaceNames
        var catalog = preloadedCatalog
        let missing = candidates
            .map { URL(fileURLWithPath: $0) }
            .filter { catalog[$0] == nil }
        if !missing.isEmpty {
            if let loaded = try? await MediaMetadataReader.readCatalog(missing, readOnly: readOnly) {
                for (url, metadata) in loaded {
                    catalog[url] = metadata
                }
            } else {
                for url in missing {
                    if let metadata = try? await MediaMetadataReader.read(url) {
                        catalog[url] = metadata
                    }
                }
            }
        }
        return candidates.filter { path in
            let url = URL(fileURLWithPath: path)
            if url.itemName.localizedCaseInsensitiveContains(searchQuery) { return true }
            return MediaPlaces.Coordinate(catalog[url])
                .flatMap { savedNames.nearestName(for: $0) }?
                .localizedCaseInsensitiveContains(searchQuery) == true
        }
    }

    static func tokenIndex(
        for file: String,
        in state: WorkspaceState,
        filtered: [String]? = nil,
        fallbackOrder: [String]? = nil
    ) -> Int? {
        if let index = (filtered ?? state.filtered()).firstIndex(of: file) { return index + 1 }
        if let index = state.pictures.firstIndex(of: file) { return index + 1 }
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
        var catalog: [URL: MediaMetadata] = [:]
        let metadata: MediaMetadata?
        if let loaded = try? await MediaMetadataReader.readCatalog([url], readOnly: readOnly),
           let entry = loaded[url] {
            metadata = entry
            catalog[url] = entry
        } else {
            metadata = try? await MediaMetadataReader.read(url)
            if let metadata { catalog[url] = metadata }
        }
        let filtered = await filteredOrder(in: state, preloadedCatalog: catalog, readOnly: readOnly)
        return TextTokenContext(
            source: url,
            metadata: metadata,
            savedPlaces: state.savedPlaceNames,
            index: tokenIndex(for: file, in: state, filtered: filtered, fallbackOrder: fallbackOrder)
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
        if let loaded = try? await MediaMetadataReader.readCatalog(urls, readOnly: readOnly) {
            catalog = loaded
        } else {
            for url in urls {
                if let entry = try? await MediaMetadataReader.read(url) {
                    catalog[url] = entry
                }
            }
        }
        let filtered = await filteredOrder(in: state, preloadedCatalog: catalog, readOnly: readOnly)
        let filteredMap = Dictionary(filtered.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
        let allMap = Dictionary(state.pictures.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
        let fallbackMap = fallbackOrder.map {
            Dictionary($0.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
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
