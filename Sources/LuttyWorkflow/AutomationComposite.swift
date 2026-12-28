import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One recorded Composite project change stored in a version 12 `AutomationWorkflow`.
///
/// Each step holds one committed Composite setting or scene action (`layout`, `output`, `audio`, `titleCard`,
/// `layoutStudio`, `partStyle`, `applyRegions`, `cleanupPreset`, `scenes`, `titleCardLength`, `annotations`, `marks`, `improveDraft`, `turnOffDraft`, or `lessonTheme`) so the App and CLI replay identical deterministic project states.
public struct AutomationCompositeStep: Codable, Equatable, Identifiable, Sendable {
    /// Whether this step needs a version 20 workflow.
    var changesScenes: Bool {
        switch change {
        case .scenes, .removePassage, .titleCardLength, .annotations, .covers, .marks, .improveDraft, .turnOffDraft, .lessonTheme: true
        default: false
        }
    }

    public enum Change: Codable, Equatable, Sendable {
        case layout(layoutID: String, atSeconds: Double?)
        case output(CompositeOutputSettings)
        case audio(CompositeAudioSettings)
        case titleCard(CompositeTitleCard, atSeconds: Double, durationSeconds: Double, shiftTimeline: Bool = false)
        case layoutStudio(CompositeLayout, sceneID: String? = nil)
        case partStyle(targetID: String, style: RecordPartStyle, sceneID: String? = nil)
        case applyRegions(
            recordingPath: String,
            stretches: [CompositeRegionStretch],
            hideIgnoredRegions: Bool = false,
            fileRevision: String? = nil
        )
        case cleanupPreset(
            CompositeCleanupPreset,
            silenceTrimStart: Double? = nil,
            silenceTrimEnd: Double? = nil,
            hideIgnoredRegionsOverride: Bool? = nil
        )
        /// Every scene as an edit left it, with the project's own layouts they use.
        /// When the recorded project began with an opening title card ahead of its recordings, `openingShiftSeconds`
        /// records how far those recordings sat after 0 so replay moves the target's recordings instead of covering them.
        case scenes([CompositeScene], layouts: [CompositeLayout], openingShiftSeconds: Double? = nil)
        /// How long the title card that starts at `atSeconds` shows. What follows it moves too.
        case titleCardLength(seconds: Double, atSeconds: Double)
        /// Cuts a passage out of every recording of a take at once, in Composite timeline seconds.
        case removePassage(startSeconds: Double, endSeconds: Double)
        /// Every timed teaching annotation as an edit left it.
        case annotations([CompositeAnnotation])
        case covers([CompositeCover])
        /// Every chapter mark as an edit left it.
        case marks([CompositeMark])
        /// The improved draft of a recording, with what was measured in it. Another recording keeps its own length.
        case improveDraft(CompositeDraftProposal)
        /// The draft's own changes to take back.
        case turnOffDraft([CompositeDraftChange.Kind])
        /// A saved lesson theme (with store-relative image paths and chosen fonts already set).
        case lessonTheme(CompositeLessonTheme)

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
            case recordingPath
            case fileRevision
            case stretches
            case hideIgnoredRegions
            case preset
            case silenceTrimStart
            case silenceTrimEnd
            case hideIgnoredRegionsOverride
            case scenes
            case layouts
            case startSeconds
            case endSeconds
            case openingShiftSeconds
            case annotations
            case covers
            case marks
            case draft
            case draftChanges
            case theme
        }

        private enum Kind: String, Codable {
            case layout
            case output
            case audio
            case titleCard
            case layoutStudio
            case partStyle
            case applyRegions
            case cleanupPreset
            case scenes
            case titleCardLength
            case removePassage
            case annotations
            case covers
            case marks
            case improveDraft
            case turnOffDraft
            case lessonTheme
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
            case .applyRegions:
                let recordingPath = try container.decode(String.self, forKey: .recordingPath)
                let stretches = try container.decode([CompositeRegionStretch].self, forKey: .stretches)
                let hideIgnoredRegions = try container.decodeIfPresent(Bool.self, forKey: .hideIgnoredRegions) ?? false
                self = .applyRegions(
                    recordingPath: recordingPath,
                    stretches: stretches,
                    hideIgnoredRegions: hideIgnoredRegions,
                    fileRevision: try container.decodeIfPresent(String.self, forKey: .fileRevision)
                )
            case .cleanupPreset:
                let preset = try container.decode(CompositeCleanupPreset.self, forKey: .preset)
                let silenceTrimStart = try container.decodeIfPresent(Double.self, forKey: .silenceTrimStart)
                let silenceTrimEnd = try container.decodeIfPresent(Double.self, forKey: .silenceTrimEnd)
                let hideOverride = try container.decodeIfPresent(Bool.self, forKey: .hideIgnoredRegionsOverride)
                self = .cleanupPreset(
                    preset,
                    silenceTrimStart: silenceTrimStart,
                    silenceTrimEnd: silenceTrimEnd,
                    hideIgnoredRegionsOverride: hideOverride
                )
            case .scenes:
                self = .scenes(
                    try container.decode([CompositeScene].self, forKey: .scenes),
                    layouts: try container.decodeIfPresent([CompositeLayout].self, forKey: .layouts) ?? [],
                    openingShiftSeconds: try container.decodeIfPresent(Double.self, forKey: .openingShiftSeconds)
                )
            case .titleCardLength:
                self = .titleCardLength(
                    seconds: try container.decode(Double.self, forKey: .durationSeconds),
                    atSeconds: try container.decode(Double.self, forKey: .atSeconds)
                )
            case .removePassage:
                self = .removePassage(
                    startSeconds: try container.decode(Double.self, forKey: .startSeconds),
                    endSeconds: try container.decode(Double.self, forKey: .endSeconds)
                )
            case .annotations:
                self = .annotations(try container.decode([CompositeAnnotation].self, forKey: .annotations))
            case .covers:
                self = .covers(try container.decode([CompositeCover].self, forKey: .covers))
            case .marks:
                self = .marks(try container.decode([CompositeMark].self, forKey: .marks))
            case .improveDraft:
                self = .improveDraft(try container.decode(CompositeDraftProposal.self, forKey: .draft))
            case .turnOffDraft:
                self = .turnOffDraft(try container.decode([CompositeDraftChange.Kind].self, forKey: .draftChanges))
            case .lessonTheme:
                self = .lessonTheme(try container.decode(CompositeLessonTheme.self, forKey: .theme))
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
            case let .applyRegions(recordingPath, stretches, hideIgnoredRegions, fileRevision):
                try container.encode(Kind.applyRegions, forKey: .kind)
                try container.encode(recordingPath, forKey: .recordingPath)
                try container.encode(stretches, forKey: .stretches)
                try container.encode(hideIgnoredRegions, forKey: .hideIgnoredRegions)
                try container.encodeIfPresent(fileRevision, forKey: .fileRevision)
            case let .cleanupPreset(preset, silenceTrimStart, silenceTrimEnd, hideIgnoredRegionsOverride):
                try container.encode(Kind.cleanupPreset, forKey: .kind)
                try container.encode(preset, forKey: .preset)
                try container.encodeIfPresent(silenceTrimStart, forKey: .silenceTrimStart)
                try container.encodeIfPresent(silenceTrimEnd, forKey: .silenceTrimEnd)
                try container.encodeIfPresent(hideIgnoredRegionsOverride, forKey: .hideIgnoredRegionsOverride)
            case let .scenes(scenes, layouts, openingShiftSeconds):
                try container.encode(Kind.scenes, forKey: .kind)
                try container.encode(scenes, forKey: .scenes)
                if !layouts.isEmpty { try container.encode(layouts, forKey: .layouts) }
                try container.encodeIfPresent(openingShiftSeconds, forKey: .openingShiftSeconds)
            case let .titleCardLength(seconds, atSeconds):
                try container.encode(Kind.titleCardLength, forKey: .kind)
                try container.encode(seconds, forKey: .durationSeconds)
                try container.encode(atSeconds, forKey: .atSeconds)
            case let .removePassage(startSeconds, endSeconds):
                try container.encode(Kind.removePassage, forKey: .kind)
                try container.encode(startSeconds, forKey: .startSeconds)
                try container.encode(endSeconds, forKey: .endSeconds)
            case let .annotations(annotations):
                try container.encode(Kind.annotations, forKey: .kind)
                try container.encode(annotations, forKey: .annotations)
            case let .covers(covers):
                try container.encode(Kind.covers, forKey: .kind)
                try container.encode(covers, forKey: .covers)
            case let .marks(marks):
                try container.encode(Kind.marks, forKey: .kind)
                try container.encode(marks, forKey: .marks)
            case let .improveDraft(proposal):
                try container.encode(Kind.improveDraft, forKey: .kind)
                try container.encode(proposal, forKey: .draft)
            case let .turnOffDraft(kinds):
                try container.encode(Kind.turnOffDraft, forKey: .kind)
                try container.encode(kinds, forKey: .draftChanges)
            case let .lessonTheme(theme):
                try container.encode(Kind.lessonTheme, forKey: .kind)
                try container.encode(theme, forKey: .theme)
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
        case let .applyRegions(recordingPath, stretches, _, _):
            guard !recordingPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("Composite applyRegions step requires a non-empty recordingPath.")
            }
            for stretch in stretches {
                guard !stretch.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LuttyError.message("Composite applyRegions stretch id must not be empty.")
                }
                guard stretch.startSeconds.isFinite, stretch.startSeconds >= 0,
                      stretch.endSeconds.isFinite, stretch.endSeconds > stretch.startSeconds else {
                    throw LuttyError.message(
                        "Composite applyRegions stretch '\(stretch.id)' must have finite startSeconds < endSeconds."
                    )
                }
                for region in stretch.regions {
                    guard !region.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw LuttyError.message("Composite applyRegions region id must not be empty.")
                    }
                    guard CompositeProject.isValidNormalizedRect(region.rect) else {
                        throw LuttyError.message(
                            "Composite applyRegions region '\(region.id)' rect must be a non-empty normalised rectangle within 0...1."
                        )
                    }
                    guard region.confidence.isFinite, (0.0...1.0).contains(region.confidence) else {
                        throw LuttyError.message(
                            "Composite applyRegions region '\(region.id)' confidence must be finite and within 0...1."
                        )
                    }
                }
            }
        case let .cleanupPreset(_, silenceTrimStart, silenceTrimEnd, _):
            if let s = silenceTrimStart {
                guard s.isFinite, s >= 0 else {
                    throw LuttyError.message("Composite cleanupPreset silenceTrimStart must be finite and non-negative.")
                }
            }
            if let e = silenceTrimEnd {
                guard e.isFinite, e > 0 else {
                    throw LuttyError.message("Composite cleanupPreset silenceTrimEnd must be finite and positive.")
                }
            }
            if let s = silenceTrimStart, let e = silenceTrimEnd {
                guard s < e else {
                    throw LuttyError.message("Composite cleanupPreset silenceTrimStart (\(s)) must be less than silenceTrimEnd (\(e)).")
                }
            }
        case let .scenes(scenes, layouts, openingShiftSeconds):
            guard !scenes.isEmpty, Set(scenes.map(\.id)).count == scenes.count,
                  scenes.allSatisfy({ $0.startSeconds.isFinite && $0.startSeconds >= 0 }) else {
                throw LuttyError.message("A Composite scenes step needs scenes with different ids and valid start times.")
            }
            if let openingShiftSeconds {
                guard openingShiftSeconds.isFinite, openingShiftSeconds >= 0 else {
                    throw LuttyError.message("A Composite scenes step opening shift must be finite and non-negative.")
                }
            }
            for layout in layouts { try layout.validate() }
        case let .titleCardLength(seconds, atSeconds):
            guard seconds.isFinite, seconds > 0, atSeconds.isFinite, atSeconds >= 0 else {
                throw LuttyError.message("A Composite title card length step needs a positive length and a valid start time.")
            }
        case let .removePassage(startSeconds, endSeconds):
            guard startSeconds.isFinite, startSeconds >= 0,
                  endSeconds.isFinite, endSeconds > startSeconds else {
                throw LuttyError.message("A Composite remove passage step needs a valid start and end time.")
            }
        case let .annotations(annotations):
            try CompositeProject.validateAnnotations(annotations)
        case let .covers(covers):
            try CompositeCover.validate(covers)
        case let .marks(marks):
            try CompositeProject.validateMarks(marks)
        case let .improveDraft(proposal):
            if let region = proposal.framing?.region, !CompositeProject.isValidNormalizedRect(region) {
                throw LuttyError.message("The draft's framing must stay inside the picture.")
            }
        case .turnOffDraft:
            break
        case let .lessonTheme(theme):
            _ = try theme.validated(requireStoreRelativeAssets: true)
        }
    }

    /// Replays this single step deterministically onto `project`.
    /// `sourceEdits` are the recordings' own edits from Video, which cuts and the improved draft work around.
    public func applying(
        to project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) throws -> CompositeProject {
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

        case let .applyRegions(recordingPath, stretches, hideIgnoredRegions, fileRevision):
            let sessionDirURL = project.sourceSessionDirectory
                .flatMap { dir -> URL? in
                    let trimmed = dir.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
                }
            let workflowPathIsAbsolute = recordingPath.hasPrefix("/")
            let canonicalWorkflowPath = CompositeSource.resolveFilePath(recordingPath).standardizedFileURL.path
            let existingPrimary = project.sources.first(where: { $0.region != nil })
                ?? project.sources.first(where: { $0.role.isVisual && !$0.isStillImage })
            let existingPrimaryCanonical = existingPrimary.map {
                $0.resolvedURL(relativeTo: sessionDirURL).standardizedFileURL.path
            }
            let isDifferentFile: Bool = {
                guard let existingPrimaryCanonical else { return false }
                guard workflowPathIsAbsolute else { return true }
                return existingPrimaryCanonical != canonicalWorkflowPath
            }()
            let targetRecordingPath = isDifferentFile ? (existingPrimary?.path ?? recordingPath) : recordingPath

            // The answers were given about one file. Another one, even at the same path, is asked about again.
            let answersHold = !isDifferentFile
                && fileRevision == CompositeRegions.fileRevision(at: targetRecordingPath, relativeTo: sessionDirURL)
            // A workflow can turn Hide Participants on, never off.
            let hideIgnoredRegions = project.hideIgnoredRegions || hideIgnoredRegions

            let effectiveStretches: [CompositeRegionStretch]
            if !answersHold {
                effectiveStretches = stretches.map { stretch in
                    var copy = stretch
                    copy.review = .notChecked
                    copy.confirmedCameraID = nil
                    copy.shownScreenID = nil
                    copy.regions = stretch.regions.map { reg in
                        var r = reg
                        r.isPresenter = false
                        return r
                    }
                    return copy
                }
            } else {
                effectiveStretches = stretches
            }

            let existingDuration = project.sources
                .first(where: { $0.path == targetRecordingPath })?.durationSeconds
                ?? effectiveStretches.map(\.endSeconds).max()
            let existingHasAudio = project.sources
                .first(where: { $0.path == targetRecordingPath })?.hasAudio ?? true
            var rebuilt = CompositeProject.fromSingleRecording(
                name: project.name,
                recordingPath: targetRecordingPath,
                stretches: effectiveStretches,
                durationSeconds: existingDuration,
                hasAudio: existingHasAudio,
                hideIgnoredRegions: hideIgnoredRegions,
                output: project.output
            )
            rebuilt.id = project.id
            rebuilt.customLayouts = project.customLayouts
            rebuilt.marks = project.marks
            rebuilt.retainCovers(from: project, baseDirectory: sessionDirURL)
            rebuilt.redoMarkers = project.redoMarkers
            rebuilt.sourceSessionDirectory = project.sourceSessionDirectory
            // The recording keeps its trims and removed passages, and its scenes their place, as in the app.
            if let existing = project.sources.first(where: { $0.path == targetRecordingPath }) {
                for index in rebuilt.sources.indices where rebuilt.sources[index].path == targetRecordingPath {
                    rebuilt.sources[index].offsetSeconds = existing.offsetSeconds
                    rebuilt.sources[index].trimStartSeconds = existing.trimStartSeconds
                    rebuilt.sources[index].trimEndSeconds = existing.trimEndSeconds
                    rebuilt.sources[index].removedRanges = existing.removedRanges
                }
                let start = max(0, existing.offsetSeconds)
                for index in rebuilt.scenes.indices {
                    let native = rebuilt.scenes[index].startSeconds
                    rebuilt.scenes[index].startSeconds = native <= 1e-6
                        ? start : max(start, CompositeProject.masterTime(for: existing, atNativeSeconds: native))
                }
                // Scenes that a trim or cut left no time for.
                let starts = rebuilt.scenes.map(\.startSeconds)
                rebuilt.scenes = rebuilt.scenes.indices.filter { index in
                    index + 1 >= starts.count || starts[index + 1] > starts[index] + 1e-6
                }.map { rebuilt.scenes[$0] }
            }
            if isDifferentFile {
                rebuilt = CompositeRegions.resettingPrivacyChecks(
                    in: rebuilt,
                    forSourcePaths: [targetRecordingPath],
                    baseDirectory: sessionDirURL
                )
            } else {
                rebuilt.checkedRanges = project.checkedRanges
            }
            return rebuilt.takingAnnotations(project.annotations)

        case let .cleanupPreset(preset, silenceTrimStart, silenceTrimEnd, hideIgnoredRegionsOverride):
            let silenceTrim: (start: Double?, end: Double?)? = (silenceTrimStart != nil || silenceTrimEnd != nil)
                ? (silenceTrimStart, silenceTrimEnd)
                : nil
            var updated = CompositeRegions.applyCleanupPreset(preset, to: project, silenceTrim: silenceTrim)
            if let hideOverride = hideIgnoredRegionsOverride {
                updated.hideIgnoredRegions = project.hideIgnoredRegions || hideOverride
            }
            return updated

        case let .scenes(scenes, layouts, openingShiftSeconds):
            var updated = project
            for layout in layouts {
                if let index = updated.customLayouts.firstIndex(where: { $0.id == layout.id }) {
                    updated.customLayouts[index] = layout
                } else {
                    updated.customLayouts.append(layout)
                }
            }
            if let targetShift = openingShiftSeconds, targetShift > 0 {
                let existingShift = Self.openingTitleCardOffset(in: updated)
                let delta = targetShift - existingShift
                if abs(delta) > 1e-6 {
                    let epsilon = 1e-6
                    for idx in updated.sources.indices {
                        updated.sources[idx].offsetSeconds += delta
                    }
                    for idx in updated.marks.indices where updated.marks[idx].timeSeconds >= existingShift - epsilon {
                        updated.marks[idx].timeSeconds = max(0, updated.marks[idx].timeSeconds + delta)
                    }
                    for idx in updated.redoMarkers.indices where updated.redoMarkers[idx].timeSeconds >= existingShift - epsilon {
                        updated.redoMarkers[idx].timeSeconds = max(0, updated.redoMarkers[idx].timeSeconds + delta)
                    }
                    for idx in updated.annotations.indices
                        where updated.annotations[idx].anchor.isCanvas
                            && updated.annotations[idx].startSeconds >= existingShift - epsilon {
                        let start = max(0, updated.annotations[idx].startSeconds + delta)
                        updated.annotations[idx].startSeconds = start
                        updated.annotations[idx].endSeconds = max(start + CompositeAnnotation.minimumDurationSeconds,
                                                                  updated.annotations[idx].endSeconds + delta)
                    }
                }
            }
            // Another project may not have these sources. Its own defaults take their place.
            func known(_ id: String?) -> String? { id.flatMap { project.source(forID: $0) == nil ? nil : $0 } }
            updated.scenes = scenes.map { scene in
                var scene = scene
                scene.focusSourceID = known(scene.focusSourceID)
                scene.secondarySourceID = known(scene.secondarySourceID)
                scene.cameraSourceID = known(scene.cameraSourceID)
                if case let .blurredSource(sourceID) = scene.titleCard?.background, known(sourceID) == nil {
                    scene.titleCard?.background = .solid(hex: "#111318")
                }
                if scene.customLayout == nil, updated.layout(forID: scene.layoutID) == nil {
                    scene.layoutID = scene.titleCard == nil ? "presenter" : "title-card"
                }
                return scene
            }
            return updated

        case let .titleCardLength(seconds, atSeconds):
            guard let scene = project.scenes.first(where: { $0.titleCard != nil && abs($0.startSeconds - atSeconds) <= 0.01 })
            else { return project }
            return project.settingTitleCardSeconds(seconds, sceneID: scene.id)

        case let .removePassage(startSeconds, endSeconds):
            return try CompositePlanner.removing(
                [startSeconds..<endSeconds],
                from: project,
                sourceDurations: sourceDurations,
                sourceEdits: sourceEdits
            )
        case let .annotations(annotations):
            // Another project may not have these sources. Its main picture takes their place.
            let main = project.defaultFocusSourceID(at: 0) ?? project.sources.first(where: \.role.isVisual)?.id
            return project.takingAnnotations(annotations) { _ in main }
        case let .covers(covers):
            try CompositeCover.validate(covers, sources: project.sources)
            var updated = project
            updated.covers = covers
            return updated
        case let .marks(marks):
            var updated = project
            updated.marks = marks
            return updated

        case let .improveDraft(proposal):
            return CompositeDraft.apply(proposal, to: project, sourceEdits: sourceEdits)
        case let .turnOffDraft(kinds):
            return CompositeDraft.turningOff(kinds, in: project)
        case let .lessonTheme(theme):
            let missingFonts = theme.missingFonts()
            if !missingFonts.isEmpty {
                let names = missingFonts.map { "“\($0)”" }.joined(separator: ", ")
                let verb = missingFonts.count == 1 ? "is" : "are"
                throw LuttyError.message("Font \(names) \(verb) not installed on this Mac.")
            }
            return try CompositeLessonThemeStore.shared.apply(theme, to: project).project
        }
    }

    /// How far leading opening title card(s) starting at 0 push the recordings in `project`, or 0 when there is
    /// no opening title card ahead of the recordings.
    public static func openingTitleCardOffset(in project: CompositeProject) -> Double {
        let ordered = project.scenes.sorted { $0.startSeconds < $1.startSeconds }
        guard let first = ordered.first, first.titleCard != nil, first.startSeconds <= 1e-6 else { return 0 }
        var end = 0.0
        for (index, scene) in ordered.enumerated() {
            guard scene.titleCard != nil, abs(scene.startSeconds - end) <= 0.01 else { break }
            if let own = scene.durationSeconds {
                end = scene.startSeconds + own
            } else if ordered.indices.contains(index + 1) {
                end = ordered[index + 1].startSeconds
            } else {
                end = scene.startSeconds + 3.0
            }
        }
        guard end > 0 else { return 0 }
        // Same rule as `settingTitleCardSeconds`: sound sync can nudge a source slightly earlier than the card's end.
        let middle = end / 2
        guard !project.sources.contains(where: { $0.offsetSeconds < middle }) else { return 0 }
        return end
    }
}

public extension CompositeProject {
    /// Replays `steps` sequentially onto this Composite project, returning the resulting project.
    func applying(
        _ steps: [AutomationCompositeStep],
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) throws -> CompositeProject {
        try steps.reduce(self) { current, step in
            // A step may give a recording's sources new IDs. What is known about the file still holds.
            func known<Value>(_ values: [String: Value]) -> [String: Value] {
                current.sources.reduce(into: values) { result, source in
                    guard result[source.id] == nil else { return }
                    result[source.id] = sources.first { $0.path == source.path && values[$0.id] != nil }.flatMap { values[$0.id] }
                }
            }
            return try step.applying(to: current, sourceDurations: known(sourceDurations), sourceEdits: known(sourceEdits))
        }
    }
}

public extension AutomationWorkflow {
    var hasCompositeSteps: Bool { !composite.isEmpty }

    /// Validates this workflow and replays its Composite steps sequentially onto `project`.
    func applyingComposite(
        to project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) throws -> CompositeProject {
        try validate()
        try project.validate()
        let result = try project.applying(composite, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
        try result.validate()
        return result
    }
}
