import Foundation
import LuttyCore

extension WorkspaceOperation {
    func mediaInfo(_ file: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: file)
        return ["path": file, "name": url.lastPathComponent, "kind": GradeEngine.isVideo(url) ? "video" : "still",
                "selected": state.selected.contains(file), "dropped": state.dropped.contains(file),
                "missing": !FileManager.default.fileExists(atPath: file),
                "input": state.decision(file).input, "edited": state.decisions[file] != nil, "mark": state.mark(for: file).rawValue]
    }

    private func listing(_ filter: WorkspaceState.Filter? = nil) throws -> [String: Any] {
        try listing(files: state.filtered(using: filter))
    }

    private func listing(files: [String]) throws -> [String: Any] {
        ["folder": state.folder.map { $0 as Any } ?? NSNull(), "count": files.count,
         "current": state.current.map { $0 as Any } ?? NSNull(), "items": try files.map(mediaInfo)]
    }

    func mediaList() async throws -> [String: Any] {
        let order: MediaGrouping.Sort
        if let value = command["sort"] {
            let name = try command.choice(value, from: MediaGrouping.Sort.allCases.map(\.rawValue), label: "sort")
            order = MediaGrouping.Sort(rawValue: name) ?? .name
        } else {
            order = MediaGrouping.Sort(rawValue: state.filter.sort) ?? .name
        }
        let groupChoice = try command["group"].map { value in
            try command.choice(value, from: ["day", "event", "place", "camera", "orientation"], label: "group")
        }
        let groupByPlace = groupChoice == "place"
        let grouping = groupChoice.flatMap(MediaGrouping.Mode.init(rawValue:))
        var filter = state.filter
        try filter.update(command, includeSort: false)
        let metadataFilter = try mediaListMetadataFilter()
        let savedNames = state.savedPlaceNames
        let searchByPlace = !filter.search.isEmpty && !savedNames.isEmpty
        if metadataFilter.isEmpty, grouping == nil, !groupByPlace, !searchByPlace, order == .name || order == .modified {
            filter.sort = order.rawValue
            return try listing(filter)
        }

        let searchQuery = filter.search
        if searchByPlace {
            filter.search = ""
        }
        filter.sort = "name"
        let files = state.filtered(using: filter).map { URL(fileURLWithPath: $0) }
        let metadata = try await MediaMetadataReader.readCatalog(files)
        let items = files.map { file in
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return MediaGrouping.Item(url: file, modificationDate: modified, metadata: metadata[file])
        }.filter { item in
            guard metadataFilter.matches(item) else { return false }
            guard searchByPlace else { return true }
            if item.url.lastPathComponent.localizedCaseInsensitiveContains(searchQuery) { return true }
            return MediaPlaces.Coordinate(item.metadata)
                .flatMap { savedNames.nearestName(for: $0) }?
                .localizedCaseInsensitiveContains(searchQuery) == true
        }
        if groupByPlace {
            let placeGroups = MediaGrouping.placeGroups(items, sortedBy: order)
            var listing = try listing(files: placeGroups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try placeGroups.map { group -> [String: Any] in
                let title = group.center.map {
                    savedNames.nearestName(for: $0) ?? MediaPlaces.coordinateFallback($0)
                } ?? MediaPlaces.noLocationTitle
                var entry: [String: Any] = [
                    "title": title,
                    "count": group.count,
                    "seconds": group.seconds,
                    "items": try group.items.map { try mediaInfo($0.url.path) },
                ]
                if let center = group.center {
                    entry["key"] = center.storageKey
                    entry["latitude"] = center.latitude
                    entry["longitude"] = center.longitude
                }
                return entry
            }
            return listing
        }
        if let grouping {
            let groups = MediaGrouping.group(items, by: grouping, sortedBy: order, fallbackTimeZone: .current)
            var listing = try listing(files: groups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try groups.map { group -> [String: Any] in
                ["title": groupTitle(group.key), "count": group.count, "seconds": group.seconds,
                 "items": try group.items.map { try mediaInfo($0.url.path) }]
            }
            return listing
        }
        return try listing(files: MediaGrouping.sort(items, by: order).map(\.url.path))
    }

    private func mediaListMetadataFilter() throws -> MediaGrouping.Filter {
        let orientation = try command["orientation"].map { value in
            guard let orientation = MediaMetadata.Orientation(rawValue: value) else {
                throw CLIError.usage("orientation must be one of landscape, portrait, square.")
            }
            return orientation
        }
        let flag = try command["flag"].map { value in
            guard let flag = MediaMetadata.Flag(rawValue: value) else {
                throw CLIError.usage("Use too-short with --flag.")
            }
            return flag
        }
        func durationBound(_ option: String) throws -> Double? {
            guard let value = command[option] else { return nil }
            guard let seconds = Double(value) else {
                throw CLIError.usage("--\(option) must be a number of seconds.")
            }
            return seconds
        }

        let minimum = try durationBound("min-seconds")
        let maximum = try durationBound("max-seconds")
        do {
            return try MediaGrouping.Filter(orientation: orientation, minSeconds: minimum, maxSeconds: maximum,
                                            hasAudio: command["has-audio"] != nil, hdr: command["hdr"] != nil,
                                            hasLocation: command["has-location"] != nil, flag: flag)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private func groupTitle(_ key: MediaGrouping.Group.Key) -> String {
        switch key {
        case .all: "All"
        case .undated: "Undated"
        case .day(let day): String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        case .event(let first): "From \(first.lastPathComponent)"
        case .camera(let make, let model):
            make == nil && model == nil ? "Unknown camera" : [make, model].compactMap { $0 }.joined(separator: " ")
        case .orientation(let value): value?.rawValue.capitalized ?? "Unknown orientation"
        }
    }

    mutating func changeMedia() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "media open": try state.open(args[0], recursive: command["recursive"] != nil)
        case "media add", "media drop": try state.add(args, drop: id == "media drop")
        case "media filter": try state.filter.update(command)
        case "media select": try state.select(args.map { try state.item($0) }, extend: command["extend"] != nil)
        case "media move":
            let direction = try command.choice(args[0], from: ["previous", "next"], label: "direction")
            let files = state.filtered()
            guard !files.isEmpty else { throw CLIError.failed("E_MEDIA", "The filter contains no media.") }
            let current = state.current.flatMap { files.firstIndex(of: $0) }
            let index = current.map { min(files.count - 1, max(0, $0 + (direction == "next" ? 1 : -1))) } ?? 0
            state.select([files[index]], extend: command["extend"] != nil)
        default: break
        }
        // New media lists the input the app would open it with.
        if ["media open", "media add", "media drop"].contains(id) { await state.refreshCameraLogTags() }
        if id == "media open", let folder = state.folder, state.folderDefaults?[folder]?.enhance == true {
            let (_, updated) = try await runEnhance(state.files, steps: EnhanceStep.defaultSteps, unedited: true, dryRun: false)
            if let updated { state = updated }
        }
        return (try listing(), state)
    }
}
