import Foundation

/// What is selected on a clip's timeline. The app keeps this to the one thing last clicked; a keyframe keeps the
/// effect it belongs to, because the inspector shows that effect.
public struct TimelineSelection: Equatable, Sendable {
    /// A shot, freeze frame or gap, by its segment's `id`.
    public var shot: UUID?
    /// A cut, by the section that starts there.
    public var cut: UUID?
    public var title: UUID?
    public var effect: UUID?
    /// A keyframe, by its timeline item's `id`.
    public var keyframe: String?

    public init(shot: UUID? = nil, cut: UUID? = nil, title: UUID? = nil, effect: UUID? = nil, keyframe: String? = nil) {
        self.shot = shot
        self.cut = cut
        self.title = title
        self.effect = effect
        self.keyframe = keyframe
    }

    public var isEmpty: Bool { self == TimelineSelection() }
}

/// What Delete acts on: the selected thing and nothing else. One rule for the Delete key, the timeline's Delete
/// button, the menus and the Command Palette.
public enum TimelineDeleteTarget: Equatable, Sendable {
    case title(UUID)
    case keyframe(String)
    case effect(UUID)
    /// The transition or audio split on the cut before this section. Its cut stays.
    case transition(UUID)
    /// The plain cut before this section, which joins the two shots.
    case cut(UUID)
    case shot(UUID)
    case freeze(UUID)
    case gap(UUID)

    /// Nil when nothing can be deleted: nothing is selected, the selected thing has gone, it is the clip's only shot,
    /// or two things are selected. It never guesses between two.
    public static func resolve(
        _ selection: TimelineSelection,
        segments: [TimelineSegment],
        transitions: [TimelineTransition] = [],
        titles: some Sequence<UUID> = [UUID](),
        effects: some Sequence<UUID> = [UUID]()
    ) -> TimelineDeleteTarget? {
        let effect = selection.keyframe == nil ? selection.effect : nil
        let selected = [selection.shot != nil, selection.cut != nil, selection.title != nil,
                        effect != nil, selection.keyframe != nil]
        guard selected.count(where: { $0 }) == 1 else { return nil }

        if let keyframe = selection.keyframe { return .keyframe(keyframe) }
        if let title = selection.title { return titles.contains(title) ? .title(title) : nil }
        if let effect { return effects.contains(effect) ? .effect(effect) : nil }
        if let cut = selection.cut {
            guard let index = segments.firstIndex(where: { $0.sectionID == cut }), index > 0 else { return nil }
            return transitions.contains { $0.incomingSectionID == cut && $0.isActive } ? .transition(cut) : .cut(cut)
        }
        guard let shot = segments.first(where: { $0.id == selection.shot }) else { return nil }
        switch shot.kind {
        case .freeze: return .freeze(shot.id)
        case .gap: return .gap(shot.id)
        case .clip: return segments.count(where: { $0.kind == .clip }) > 1 ? .shot(shot.id) : nil
        }
    }

    /// The command's name in menus.
    public var commandTitle: String {
        switch self {
        case .title: "Delete Title"
        case .keyframe: "Delete Keyframe"
        case .effect: "Remove Effect"
        case .transition: "Remove Transition"
        case .cut: "Remove Cut"
        case .shot: "Delete Shot"
        case .freeze: "Remove Freeze Frame"
        case .gap: "Close Gap"
        }
    }

    /// Why Delete can't act on `selection`, and what to do about it.
    public static func unavailableReason(for selection: TimelineSelection, segments: [TimelineSegment]) -> String {
        if let shot = selection.shot, segments.contains(where: { $0.id == shot && $0.kind == .clip }) {
            return "Split the clip before deleting a shot."
        }
        return "Select a shot, cut, title or effect on the timeline first."
    }
}
