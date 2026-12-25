import Foundation

/// Pure rules for linked looks: files sharing `Grade.lookLink` keep their whole-frame look in step while each
/// keeps its own adjustments, Auto, Shot Match, crop, retouching and local masked or timed layers.
public enum LinkedLooks {
    /// True when a style layer is tied to one file — by a mask, brush strokes, a motion track, a smart mask or a
    /// clip time range — so linking never copies or removes it.
    public static func isLocal(_ layer: StyleLayerDecision) -> Bool {
        layer.isLocalMask
            || !layer.strokes.isEmpty
            || layer.brushTrack != nil
            || layer.smartMask != nil
            || layer.isTimeRanged
    }

    /// Whole-frame, untimed style layers that belong to the shared look.
    public static func sharedLayers(in grade: Grade) -> [StyleLayerDecision] {
        grade.styleLayers.filter { !isLocal($0) }
    }

    /// True when `before` and `after` differ in their shared look.
    public static func changed(from before: Grade, to after: Grade) -> Bool {
        !sameLook(before.look, after.look)
            || before.unresolvedCreativeStyle != after.unresolvedCreativeStyle
            || before.strength != after.strength
            || sharedLayers(in: before) != sharedLayers(in: after)
    }

    /// Replaces `target`'s shared look with `source`'s, keeping `target`'s `lookLink`, local layers and all
    /// per-file adjustments intact.
    public static func applying(from source: Grade, to target: Grade) -> Grade {
        var result = target
        // `Grade.look`'s didSet clears `unresolvedCreativeStyle`, so set the token afterwards.
        result.look = source.look
        result.unresolvedCreativeStyle = source.unresolvedCreativeStyle
        result.strength = source.strength
        let shared = sharedLayers(in: source)
        let local = target.styleLayers.filter { isLocal($0) }
        result.styleLayers = shared + local
        for key in shared.compactMap(\.styleKey) {
            if let cube = source.layerStyles[key] {
                result.layerStyles[key] = cube
            }
        }
        if let lookID = source.look?.id,
           let entry = source.layerStyles.first(where: { $0.value.id == lookID }) {
            result.layerStyles[entry.key] = entry.value
        }
        return result
    }

    /// Extra history changes for linked neighbours outside `changes`. When a batch changes several members of one
    /// group, the first changed member decides. Changes that only set or clear `lookLink` spread nothing.
    public static func following(
        _ changes: [EditHistoryChange],
        members: (UUID) -> [URL: Grade]
    ) -> [EditHistoryChange] {
        let deciders = groupDeciders(in: changes)
        guard !deciders.isEmpty else { return [] }
        let existing = Set(changes.map(\.media))
        return extraChanges(deciders: deciders, excluding: existing, members: members)
    }

    /// Aligns any other in-batch members of a changed group to that group's first changed member, appends extra
    /// changes for linked neighbours outside `changes`, and returns those newly added changes.
    @discardableResult
    public static func propagating(
        _ changes: inout [EditHistoryChange],
        members: (UUID) -> [URL: Grade]
    ) -> [EditHistoryChange] {
        let deciders = groupDeciders(in: changes)
        guard !deciders.isEmpty else { return [] }
        let deciderByID = Dictionary(uniqueKeysWithValues: deciders)
        for index in changes.indices {
            let change = changes[index]
            guard let id = change.after.lookLink,
                  change.before.lookLink == id,
                  let source = deciderByID[id] else { continue }
            let aligned = applying(from: source, to: change.after)
            if changed(from: change.after, to: aligned) {
                changes[index] = EditHistoryChange(
                    media: change.media,
                    before: change.before,
                    after: aligned,
                    beforeMoments: change.beforeMoments,
                    afterMoments: change.afterMoments
                )
            }
        }
        let existing = Set(changes.map(\.media))
        let added = extraChanges(deciders: deciders, excluding: existing, members: members)
        changes.append(contentsOf: added)
        return added
    }

    /// Links `files` into a new group with `id`. All files take the shared look of the first (lead) file; any file
    /// previously in another group moves into this one.
    public static func linking(
        _ files: [URL],
        grades: (URL) -> Grade,
        id: UUID = UUID()
    ) -> [EditHistoryChange] {
        var seen: Set<URL> = []
        let ordered = files.filter { seen.insert($0).inserted }
        guard ordered.count >= 2 else { return [] }
        let lead = grades(ordered[0])
        var changes: [EditHistoryChange] = []
        for (index, file) in ordered.enumerated() {
            let before = grades(file)
            var after = index == 0 ? before : applying(from: lead, to: before)
            after.lookLink = id
            if before.lookLink != after.lookLink || changed(from: before, to: after) {
                changes.append(EditHistoryChange(media: file, before: before, after: after))
            }
        }
        return changes
    }

    /// Removes `files` from their linked look groups while keeping each file's current look unchanged.
    public static func unlinking(
        _ files: [URL],
        grades: (URL) -> Grade
    ) -> [EditHistoryChange] {
        var seen: Set<URL> = []
        var changes: [EditHistoryChange] = []
        for file in files where seen.insert(file).inserted {
            let before = grades(file)
            guard before.lookLink != nil else { continue }
            var after = before
            after.lookLink = nil
            changes.append(EditHistoryChange(media: file, before: before, after: after))
        }
        return changes
    }

    /// Active linked groups in `files` (groups with at least two members), ordered by first appearance.
    public static func groups(
        in files: [URL],
        grades: (URL) -> Grade
    ) -> [(id: UUID, files: [URL])] {
        var order: [UUID] = []
        var byID: [UUID: [URL]] = [:]
        var seen: Set<URL> = []
        for file in files where seen.insert(file).inserted {
            guard let id = grades(file).lookLink else { continue }
            if byID[id] == nil { order.append(id) }
            byID[id, default: []].append(file)
        }
        return order.compactMap { id in
            guard let members = byID[id], members.count >= 2 else { return nil }
            return (id: id, files: members)
        }
    }

    /// Plain description of the shared look on `grade`, for listing linked groups without a registry or name.
    public static func lookName(
        of grade: Grade,
        styleTitle: (String) -> String? = { StockLook(rawValue: $0)?.title }
    ) -> String {
        var names: [String] = []
        if let look = grade.look {
            names.append(look.title)
        } else if let token = grade.unresolvedCreativeStyle, !token.isEmpty {
            names.append(styleTitle(token) ?? URL(fileURLWithPath: token).deletingPathExtension().lastPathComponent)
        }
        for layer in sharedLayers(in: grade) where layer.enabled && layer.hasActiveContent {
            let title = layer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                names.append(title)
            } else if let key = layer.styleKey {
                names.append(styleTitle(key) ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent)
            }
        }
        return names.isEmpty ? "Original" : names.joined(separator: " + ")
    }

    private static func sameLook(_ lhs: Cube?, _ rhs: Cube?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?): left.matchesHistoryValue(right)
        default: false
        }
    }

    private static func groupDeciders(in changes: [EditHistoryChange]) -> [(id: UUID, grade: Grade)] {
        var seen: Set<UUID> = []
        var result: [(id: UUID, grade: Grade)] = []
        for change in changes {
            // Changing membership (link, unlink, move or revert) never spreads to neighbours.
            guard let id = change.after.lookLink,
                  change.before.lookLink == id,
                  changed(from: change.before, to: change.after) else { continue }
            if seen.insert(id).inserted {
                result.append((id, change.after))
            }
        }
        return result
    }

    private static func extraChanges(
        deciders: [(id: UUID, grade: Grade)],
        excluding existing: Set<URL>,
        members: (UUID) -> [URL: Grade]
    ) -> [EditHistoryChange] {
        var added: [EditHistoryChange] = []
        var visited = existing
        for (id, source) in deciders {
            let group = members(id)
            // Deterministic path order so slider-drag coalescing zips matching patches on every tick.
            for url in group.keys.sorted(by: { $0.path < $1.path }) {
                guard visited.insert(url).inserted,
                      let current = group[url],
                      current.lookLink == id else { continue }
                let updated = applying(from: source, to: current)
                guard changed(from: current, to: updated) else { continue }
                added.append(EditHistoryChange(media: url, before: current, after: updated))
            }
        }
        return added
    }
}
