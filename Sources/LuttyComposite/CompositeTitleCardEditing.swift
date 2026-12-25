import Foundation

extension CompositeTitleCardBackground {
    /// The colours offered for a title card, darkest first.
    public static let suggestedHexes = ["#111318", "#1A2233", "#1E293B", "#2D1B4E", "#0F2A24", "#FFFFFF"]
    /// What a new card starts with, and the top of a new gradient.
    public static let standardHex = "#111318"
    /// The bottom of a new gradient.
    public static let standardBottomHex = "#07090E"
}

/// One session of typing on a title card's picture: what the scene said when it began, and how many undo steps were
/// added since. Every keystroke changes the project, so a session that ends where it began must take its step back.
package struct TitleCardTypingUndo: Equatable, Sendable {
    private let sceneID: String
    private let sceneName: String?
    private let card: CompositeTitleCard
    package var steps = 0

    /// Nil when the scene has no title card.
    package init?(_ scene: CompositeScene) {
        guard let card = scene.titleCard else { return nil }
        sceneID = scene.id
        sceneName = scene.name
        self.card = card
    }

    /// `project` as if nobody had typed, or nil when the session left something to undo: other words, or a step that
    /// may belong to another change. Typing also names the scene after its title, so the name goes back too.
    package func restored(in project: CompositeProject) -> CompositeProject? {
        guard steps == 1, let index = project.scenes.firstIndex(where: { $0.id == sceneID }),
              project.scenes[index].titleCard == card else { return nil }
        var restored = project
        restored.scenes[index].name = sceneName
        return restored
    }
}

extension CompositeProject {
    /// How long a title card can last.
    public static let titleCardSeconds: ClosedRange<Double> = 0.5...30

    /// How long the scene with `sceneID` lasts: its own length, or up to the next scene.
    public func shownSeconds(ofScene sceneID: String) -> Double? {
        let ordered = scenes.sorted { $0.startSeconds < $1.startSeconds }
        guard let index = ordered.firstIndex(where: { $0.id == sceneID }) else { return nil }
        if let own = ordered[index].durationSeconds { return own }
        guard ordered.indices.contains(index + 1) else { return nil }
        return ordered[index + 1].startSeconds - ordered[index].startSeconds
    }

    /// Changes how long a title card lasts.
    ///
    /// A card before the recordings, such as an opening title, pushes everything after it along, so nothing is lost
    /// and nothing goes out of time. A card laid over a recording covers more or less of it instead: the recording
    /// and the later scenes stay where they are, and only the next scene starts earlier or later.
    public func settingTitleCardSeconds(_ seconds: Double, sceneID: String) -> CompositeProject {
        guard seconds.isFinite else { return self }
        // The last card on the timeline with no length of its own lasts as long as a new one.
        let old = shownSeconds(ofScene: sceneID) ?? 3
        var copy = self
        copy.scenes.sort { $0.startSeconds < $1.startSeconds }
        guard let index = copy.scenes.firstIndex(where: { $0.id == sceneID }), copy.scenes[index].titleCard != nil else { return self }

        let epsilon = 1e-6
        let start = copy.scenes[index].startSeconds
        let oldEnd = start + old
        var length = min(Self.titleCardSeconds.upperBound, max(Self.titleCardSeconds.lowerBound, seconds))

        // Lining recordings up by sound moves some a little earlier than the card's end, so the card's middle decides.
        let middle = start + old / 2
        if copy.sources.contains(where: { $0.offsetSeconds < middle }) {
            let next = index + 1
            if copy.scenes.indices.contains(next), abs(copy.scenes[next].startSeconds - oldEnd) <= 0.01 {
                // Leave the next scene at least half a second.
                let nextEnd = copy.scenes[next].durationSeconds.map { copy.scenes[next].startSeconds + $0 }
                    ?? (copy.scenes.indices.contains(next + 1) ? copy.scenes[next + 1].startSeconds : .infinity)
                length = min(length, max(old, nextEnd - 0.5 - start))
                let newStart = start + length
                if let own = copy.scenes[next].durationSeconds {
                    copy.scenes[next].durationSeconds = copy.scenes[next].startSeconds + own - newStart
                }
                copy.scenes[next].startSeconds = newStart
            } else if copy.scenes.indices.contains(next) {
                length = min(length, max(old, copy.scenes[next].startSeconds - start))
            }
        } else {
            let shift = length - old
            for idx in copy.sources.indices {
                copy.sources[idx].offsetSeconds += shift
            }
            for idx in copy.scenes.indices where idx != index && copy.scenes[idx].startSeconds >= oldEnd - epsilon {
                copy.scenes[idx].startSeconds += shift
            }
            for idx in copy.marks.indices where copy.marks[idx].timeSeconds >= oldEnd - epsilon {
                copy.marks[idx].timeSeconds += shift
            }
            for idx in copy.redoMarkers.indices where copy.redoMarkers[idx].timeSeconds >= oldEnd - epsilon {
                copy.redoMarkers[idx].timeSeconds += shift
            }
            for idx in copy.annotations.indices
                where copy.annotations[idx].anchor.isCanvas && copy.annotations[idx].startSeconds >= oldEnd - epsilon {
                copy.annotations[idx].startSeconds = max(0, copy.annotations[idx].startSeconds + shift)
                copy.annotations[idx].endSeconds = max(
                    copy.annotations[idx].startSeconds + CompositeAnnotation.minimumDurationSeconds,
                    copy.annotations[idx].endSeconds + shift
                )
            }
            copy = copy.renumberingStepAnnotations()
        }
        copy.scenes[index].durationSeconds = length
        return copy
    }
}
