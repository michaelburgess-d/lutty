import Foundation

/// One recorded Composite project change stored in a version 12 `AutomationWorkflow`.
///
/// Each step holds one committed Composite setting or scene action (`layout`, `output`, `audio`, `titleCard`,
/// `layoutStudio`, or `partStyle`) so the App and CLI replay identical deterministic project states.
public struct AutomationCompositeStep: Codable, Equatable, Identifiable, Sendable {
    public enum Change: Codable, Equatable, Sendable {
        case layout(layoutID: String, atSeconds: Double?)
        case output(CompositeOutputSettings)
        case audio(CompositeAudioSettings)
        case titleCard(CompositeTitleCard, atSeconds: Double, durationSeconds: Double, shiftTimeline: Bool = false)
        case layoutStudio(CompositeLayout, sceneID: String? = nil)
        case partStyle(targetID: String, style: RecordPartStyle, sceneID: String? = nil)

        private enum CodingKeys: String, CodingKey {
            case kind
            case layoutID
            case atSeconds
            case output
            case audio
            case titleCard
            case durationSeconds
            case shiftTimeline
            case layout
            case targetID
            case style
            case sceneID
        }

        private enum Kind: String, Codable {
            case layout
            case output
            case audio
            case titleCard
            case layoutStudio
            case partStyle
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try container.decode(Kind.self, forKey: .kind)
            switch kind {
            case .layout:
                let layoutID = try container.decode(String.self, forKey: .layoutID)
                let atSeconds = try container.decodeIfPresent(Double.self, forKey: .atSeconds)
                self = .layout(layoutID: layoutID, atSeconds: atSeconds)
            case .output:
                let settings = try container.decode(CompositeOutputSettings.self, forKey: .output)
                self = .output(settings)
            case .audio:
                let settings = try container.decode(CompositeAudioSettings.self, forKey: .audio)
                self = .audio(settings)
            case .titleCard:
                let card = try container.decode(CompositeTitleCard.self, forKey: .titleCard)
                let atSeconds = try container.decode(Double.self, forKey: .atSeconds)
                let durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
                let shiftTimeline = try container.decodeIfPresent(Bool.self, forKey: .shiftTimeline) ?? false
                self = .titleCard(
                    card,
                    atSeconds: atSeconds,
                    durationSeconds: durationSeconds,
                    shiftTimeline: shiftTimeline
                )
            case .layoutStudio:
                let layout = try container.decode(CompositeLayout.self, forKey: .layout)
                let sceneID = try container.decodeIfPresent(String.self, forKey: .sceneID)
                self = .layoutStudio(layout, sceneID: sceneID)
            case .partStyle:
                let targetID = try container.decode(String.self, forKey: .targetID)
                let style = try container.decode(RecordPartStyle.self, forKey: .style)
                let sceneID = try container.decodeIfPresent(String.self, forKey: .sceneID)
                self = .partStyle(targetID: targetID, style: style, sceneID: sceneID)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .layout(layoutID, atSeconds):
                try container.encode(Kind.layout, forKey: .kind)
                try container.encode(layoutID, forKey: .layoutID)
                try container.encodeIfPresent(atSeconds, forKey: .atSeconds)
            case let .output(settings):
                try container.encode(Kind.output, forKey: .kind)
                try container.encode(settings, forKey: .output)
            case let .audio(settings):
                try container.encode(Kind.audio, forKey: .kind)
                try container.encode(settings, forKey: .audio)
            case let .titleCard(card, atSeconds, durationSeconds, shiftTimeline):
                try container.encode(Kind.titleCard, forKey: .kind)
                try container.encode(card, forKey: .titleCard)
                try container.encode(atSeconds, forKey: .atSeconds)
                try container.encode(durationSeconds, forKey: .durationSeconds)
                try container.encode(shiftTimeline, forKey: .shiftTimeline)
            case let .layoutStudio(layout, sceneID):
                try container.encode(Kind.layoutStudio, forKey: .kind)
                try container.encode(layout, forKey: .layout)
                try container.encodeIfPresent(sceneID, forKey: .sceneID)
            case let .partStyle(targetID, style, sceneID):
                try container.encode(Kind.partStyle, forKey: .kind)
                try container.encode(targetID, forKey: .targetID)
                try container.encode(style, forKey: .style)
                try container.encodeIfPresent(sceneID, forKey: .sceneID)
            }
        }
    }

    public let id: UUID
    public var title: String
    public let change: Change

    public init(id: UUID = UUID(), title: String, change: Change) {
        self.id = id
        self.title = title
        self.change = change
    }

    /// Validates step metadata and change payload invariants.
    public func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512 else {
            throw LuttyError.message("The workflow contains an invalid Composite step.")
        }
        switch change {
        case let .layout(layoutID, atSeconds):
            guard !layoutID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("A Composite layout step requires a non-empty layout identifier.")
            }
            if let atSeconds {
                guard atSeconds.isFinite, atSeconds >= 0 else {
                    throw LuttyError.message("A Composite layout step timestamp must be finite and non-negative.")
                }
            }
        case let .output(output):
            guard output.width >= 2, output.height >= 2,
                  output.width.isMultiple(of: 2), output.height.isMultiple(of: 2) else {
                throw LuttyError.message("Composite output dimensions must be positive even integers.")
            }
            guard output.container == .mp4 || output.container == .mov else {
                throw LuttyError.message("Composite output container must be mp4 or mov.")
            }
            guard output.codec.supports(output.container) else {
                throw LuttyError.message("Composite output codec '\(output.codec.rawValue)' is not supported in '\(output.container.rawValue)'.")
            }
            guard output.dynamicRange == .sdr || output.codec.isTenBit else {
                throw LuttyError.message("HLG Composite output requires HEVC 10-bit or ProRes.")
            }
            guard output.audioCodec != .pcm24 || output.container == .mov else {
                throw LuttyError.message("24-bit PCM audio requires the mov container.")
            }
            guard output.videoBitrate > 0, output.audioBitrate > 0 else {
                throw LuttyError.message("Composite output video and audio bitrates must be positive.")
            }
        case let .audio(audio):
            guard audio.musicDuckDB.isFinite, audio.musicDuckDB <= 0 else {
                throw LuttyError.message("Composite music ducking must be finite and <= 0 dB.")
            }
            guard audio.fadeInSeconds.isFinite, audio.fadeInSeconds >= 0,
                  audio.fadeOutSeconds.isFinite, audio.fadeOutSeconds >= 0 else {
                throw LuttyError.message("Composite audio fades must be finite and non-negative.")
            }
            guard audio.ceilingDB.isFinite, audio.ceilingDB <= 0 else {
                throw LuttyError.message("Composite audio limiter ceiling must be finite and <= 0 dB.")
            }
            for level in audio.sourceLevels.values {
                guard level.isFinite, level >= 0 else {
                    throw LuttyError.message("Composite audio source levels must be finite and non-negative.")
                }
            }
        case let .titleCard(_, atSeconds, durationSeconds, _):
            guard atSeconds.isFinite, atSeconds >= 0 else {
                throw LuttyError.message("Composite title card start time must be finite and non-negative.")
            }
            guard durationSeconds.isFinite, durationSeconds > 0 else {
                throw LuttyError.message("Composite title card duration must be finite and positive.")
            }
        case let .layoutStudio(layout, sceneID):
            if let sceneID, sceneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LuttyError.message("Composite layout studio step sceneID must not be empty when specified.")
            }
            do {
                try layout.validate()
            } catch {
                throw LuttyError.message("Composite layout studio step is invalid: \(error.localizedDescription)")
            }
        case let .partStyle(targetID, style, sceneID):
            if let sceneID, sceneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LuttyError.message("Composite part style step sceneID must not be empty when specified.")
            }
            guard !targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("Composite part style step requires a non-empty target identifier.")
            }
            try style.validate()
        }
    }

    /// Replays this single step deterministically onto `project`.
    public func applying(to project: CompositeProject) -> CompositeProject {
        switch change {
        case let .layout(layoutID, atSeconds):
            guard project.layout(forID: layoutID) != nil else { return project }
            if let atSeconds {
                let t = atSeconds.isFinite ? max(0, atSeconds) : 0
                var updated = project.switchingLayout(at: t, layoutID: layoutID)
                if layoutID == "title-card",
                   let idx = updated.scenes.firstIndex(where: { abs($0.startSeconds - t) <= 1e-6 }),
                   updated.scenes[idx].titleCard == nil {
                    updated.scenes[idx].titleCard = CompositeTitleCard(title: updated.name)
                }
                return updated
            }
            if project.scenes.isEmpty {
                var updated = project.switchingLayout(at: 0, layoutID: layoutID)
                if layoutID == "title-card", !updated.scenes.isEmpty, updated.scenes[0].titleCard == nil {
                    updated.scenes[0].titleCard = CompositeTitleCard(title: updated.name)
                }
                return updated
            }
            var updated = project
            updated.scenes[0].layoutID = layoutID
            updated.scenes[0].customLayout = nil
            if layoutID == "title-card" {
                if updated.scenes[0].titleCard == nil {
                    updated.scenes[0].titleCard = CompositeTitleCard(title: updated.name)
                }
            } else {
                updated.scenes[0].titleCard = nil
            }
            return updated

        case let .output(settings):
            var updated = project
            updated.output = settings
            return updated

        case let .audio(settings):
            var updated = project
            var resolved = settings
            if let primary = resolved.primaryVoiceSourceID, updated.source(forID: primary) == nil {
                resolved.primaryVoiceSourceID = nil
            }
            updated.audio = resolved
            return updated

        case let .titleCard(card, atSeconds, durationSeconds, shiftTimeline):
            var sanitized = card
            if case let .blurredSource(sourceID) = sanitized.background,
               project.source(forID: sourceID) == nil {
                sanitized.background = .solid(hex: "#111318")
            }
            return project.insertingTitleCard(
                sanitized,
                at: atSeconds,
                durationSeconds: durationSeconds,
                transitionIn: .cut,
                shiftTimeline: shiftTimeline
            )

        case let .layoutStudio(layout, sceneID):
            var updated = project
            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == layout.id }) {
                updated.customLayouts[existingIdx] = layout
            } else if CompositeLayout.builtIn(id: layout.id) == nil {
                updated.customLayouts.append(layout)
            }
            if updated.scenes.isEmpty {
                let defaultFocus = updated.defaultFocusSourceID()
                let defaultSecondary = updated.defaultSecondarySourceID(excluding: defaultFocus)
                updated.scenes.append(CompositeScene(
                    id: sceneID ?? "scene-1",
                    startSeconds: 0,
                    layoutID: layout.id,
                    focusSourceID: defaultFocus,
                    secondarySourceID: defaultSecondary,
                    customLayout: layout,
                    titleCard: (layout.id == "title-card" || layout.slots.contains { $0.role == .card })
                        ? CompositeTitleCard(title: updated.name)
                        : nil,
                    transitionIn: .cut
                ))
            } else {
                let targetIdx = sceneID.flatMap { id in updated.scenes.firstIndex(where: { $0.id == id }) } ?? 0
                updated.scenes[targetIdx].layoutID = layout.id
                updated.scenes[targetIdx].customLayout = layout
                if layout.id == "title-card" || layout.slots.contains(where: { $0.role == .card }) {
                    if updated.scenes[targetIdx].titleCard == nil {
                        updated.scenes[targetIdx].titleCard = CompositeTitleCard(title: updated.name)
                    }
                } else {
                    updated.scenes[targetIdx].titleCard = nil
                }
            }
            return updated

        case let .partStyle(targetID, style, sceneID):
            var updated = project
            if updated.scenes.isEmpty {
                let defaultFocus = updated.defaultFocusSourceID()
                let defaultSecondary = updated.defaultSecondarySourceID(excluding: defaultFocus)
                updated.scenes.append(CompositeScene(
                    id: sceneID ?? "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: defaultFocus,
                    secondarySourceID: defaultSecondary,
                    transitionIn: .cut
                ))
            }
            let targetIdx = sceneID.flatMap { id in updated.scenes.firstIndex(where: { $0.id == id }) } ?? 0
            let aspectClass = CompositeAspectClass.classify(
                width: Double(updated.output.width),
                height: Double(updated.output.height)
            )
            let baseLayout = updated.scenes[targetIdx].customLayout
                ?? updated.layout(forID: updated.scenes[targetIdx].layoutID)
                ?? CompositeLayout.builtIn.first
            guard let baseLayout else { return updated }
            let styledLayout = baseLayout.applyingStyle(style, to: targetID, aspectClass: aspectClass)
            updated.scenes[targetIdx].customLayout = styledLayout
            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == styledLayout.id }) {
                updated.customLayouts[existingIdx] = styledLayout
            }
            return updated
        }
    }
}

public extension CompositeProject {
    /// Replays `steps` sequentially onto this Composite project, returning the resulting project.
    func applying(_ steps: [AutomationCompositeStep]) -> CompositeProject {
        steps.reduce(self) { current, step in
            step.applying(to: current)
        }
    }
}

public extension AutomationWorkflow {
    var hasCompositeSteps: Bool { !composite.isEmpty }

    /// Validates this workflow and replays its Composite steps sequentially onto `project`.
    func applyingComposite(to project: CompositeProject) throws -> CompositeProject {
        try validate()
        try project.validate()
        let result = project.applying(composite)
        try result.validate()
        return result
    }
}
