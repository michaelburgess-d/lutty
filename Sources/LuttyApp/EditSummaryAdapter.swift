import LuttyCore
import SwiftUI

/// Workspace adapter for Plan 65's What's-applied read-outs (`UX-004`, `UXP-3`).
///
/// Builds the pure `EditSummaryInput` snapshot `EditSummaryGenerator` (LuttyCore) reads, from the
/// workspace's committed edit state: the current file's `Grade`, its committed `ClipMoments`, the
/// loaded source's pixel size and duration, and the equaliser curve's nearest named preset.
/// Nothing here is stored or persisted: every value is derived on each render from `@Published`
/// state (`grade`, `selection`, `sourceSize`, `sourceDuration`), so header summaries, the Edits
/// line and rail edited dots refresh on undo, redo and file switch by construction — the same
/// projection `StatusTrayModel` already consumes for its Applied slot.
@MainActor
extension Workspace {
    /// The derived summary input for one file. Source size and duration are only known for the
    /// loaded preview file, so other files get `nil` and the generator falls back to ratio-free
    /// crop wording and duration-free timeline wording rather than guessing.
    func editSummaryInput(for file: URL) -> EditSummaryInput {
        let fileGrade = resolvedGrade(for: file)
        let isLoadedPreview = file == selection
        let size: CGSize? = isLoadedPreview && sourceSize.width > 0 && sourceSize.height > 0 ? sourceSize : nil
        let duration: Double? = isLoadedPreview && isVideo && sourceDuration.isFinite && sourceDuration > 0
            ? sourceDuration : nil
        return EditSummaryInput(
            grade: fileGrade,
            moments: clipMoments(for: file),
            sourceSize: size,
            sourceDuration: duration,
            selectedEQPreset: Self.equaliserOriginPreset(for: fileGrade.audio)
        )
    }

    /// The current file's derived summary input, or an empty snapshot when no file is open.
    var editSummaryInput: EditSummaryInput {
        selection.map { editSummaryInput(for: $0) } ?? EditSummaryInput()
    }

    /// Collapsed-header summary for one edit section of the current file (`nil` at its default),
    /// for the owning panel's `LuttyDisclosure(detail:)` slot.
    func headerSummary(for section: EditSummarySection) -> String? {
        guard selection != nil else { return nil }
        return EditSummaryGenerator.sectionSummary(for: section, in: editSummaryInput)
    }

    /// Full (compact + tooltip) collapsed-header summary for one edit section of the current file.
    func headerFormattedSummary(for section: EditSummarySection) -> FormattedSummary? {
        guard selection != nil else { return nil }
        return EditSummaryGenerator.formattedSectionSummary(for: section, in: editSummaryInput)
    }

    /// The compact Edits summary line for one file: ordered clickable segments plus the
    /// `≤ 40`-character string. Empty when the file carries no committed edits.
    func editsLineSummary(
        for file: URL,
        maxLength: Int = EditSummaryGenerator.defaultMaxLength
    ) -> EditsLineSummary {
        EditSummaryGenerator.editsLine(for: editSummaryInput(for: file), maxLength: maxLength)
    }

    /// The current file's Edits summary line (see `EditsSummaryLine` for the rendered control).
    func editsLineSummary(maxLength: Int = EditSummaryGenerator.defaultMaxLength) -> EditsLineSummary {
        guard let selection else {
            return EditsLineSummary(segments: [], visibleSegments: [], overflowCount: 0, text: "", fullText: "")
        }
        return editsLineSummary(for: selection, maxLength: maxLength)
    }

    /// Owning tabs with non-default committed edits on the current file (rail edited dots).
    var editedScopesForCurrentFile: Set<EditScope> {
        guard selection != nil else { return [] }
        return EditSummaryGenerator.editedScopes(for: editSummaryInput)
    }

    /// Whether the rail tab `page` owns non-default committed edits on the current file.
    func railPageEdited(_ page: Page) -> Bool {
        let scopes = editedScopesForCurrentFile
        guard !scopes.isEmpty else { return false }
        return scopes.contains { Page.railPage(for: $0) == page.railPage }
    }

    /// Live counts for `FileScopeLabel` (`UX-007`), from the same resolvers Export and Batch act
    /// on: the current file, `batchSelection`, `visibleMedia`, Pick marks and the library total.
    var fileScopeCounts: FileScopeCounts {
        FileScopeCounts(
            hasCurrent: selection != nil,
            selected: batchSelection.count,
            shown: visibleMedia.count,
            picked: media.count(where: { workflow.mark(for: $0) == .pick }),
            total: media.count
        )
    }

    /// The named curve the current EQ most plausibly started from, so a tweaked preset reads
    /// `"Voice · Modified"` in summaries. The curve must sit strictly nearer that preset than
    /// Flat and within a tight total band distance of it (see below); anything else returns
    /// `nil` and summaries show the per-band gains instead. Split left/right curves return
    /// `nil` so the generator keeps its `"Custom · Split L/R"` wording, and a flat EQ needs
    /// no origin at all.
    private static func equaliserOriginPreset(for audio: AudioEdits) -> AudioEQPreset? {
        guard audio.hasEQAdjustments, audio.leftEQ == nil, audio.rightEQ == nil else { return nil }
        let current = AudioEdits.EQBand.allCases.map { audio.eqGain(for: $0, channel: .both) }
        guard let nearest = AudioEQPreset.allCases
            .filter({ $0 != .flat })
            .min(by: { lhs, rhs in
                Self.bandDistance(current, lhs.gains) < Self.bandDistance(current, rhs.gains)
            }) else { return nil }
        // The 2 dB cap is total (summed absolute) band distance. The closest two presets
        // (Classical and Jazz, and V and Rock) sit 3 dB apart in total, so 2 dB admits a small
        // tweak of the origin (one band by 2 dB, or two bands by 1 dB) while the curve stays
        // nearer that preset than any other preset is. Beyond it, the curve is custom.
        let nearestDistance = Self.bandDistance(current, nearest.gains)
        let flatDistance = Self.bandDistance(current, AudioEQPreset.flat.gains)
        guard nearestDistance < flatDistance, nearestDistance <= 2.0 else { return nil }
        return nearest
    }

    private static func bandDistance(_ gains: [Double], _ presetGains: [Double]) -> Double {
        zip(gains, presetGains).reduce(0) { $0 + abs($1.0 - $1.1) }
    }
}

extension Page {
    /// The rail tab that owns an `EditScope`'s committed edits, for rail edited dots (`UX-004`).
    /// Timeline and Moments edits have no rail tab of their own; they surface on Media, which
    /// hosts the Moments inspector (`media.moments`) and the library the timeline belongs to.
    /// `media` and `batch` scopes carry no per-file edit state and never light a dot.
    static func railPage(for scope: EditScope) -> Page? {
        switch scope {
        case .styles: .looks
        case .picture: .picture
        case .audio: .audio
        case .text: .text
        case .timeline: .media
        case .media, .batch: nil
        }
    }
}

/// The compact Edits summary line (`UX-004` read-out 2): the current file's applied edits as
/// `"Teal & Amber · 2 brushes · 9:16 crop"`, shown only while the file has edits. Each segment is
/// a button that jumps to its owning section through `openInspectorSection` (PaletteJump.swift) —
/// the same path the Command Palette takes — and the full untruncated string is the tooltip.
/// Hosts place it under an editing tab's title; Export prefixes it with `"Exports this file with:"`.
struct EditsSummaryLine: View {
    @ObservedObject var workspace: Workspace
    /// Leading words naming what the line describes, such as `"Exports this file with:"`.
    var prefix: String?

    var body: some View {
        let line = workspace.editsLineSummary()
        if !line.isEmpty {
            HStack(spacing: 4) {
                if let prefix {
                    Text(prefix)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                ForEach(Array(line.visibleSegments.enumerated()), id: \.element.id) { index, segment in
                    if index > 0 {
                        Text("·").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                    }
                    Button(segment.title) {
                        workspace.openInspectorSection(segment.sectionID)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .accessibilityHint("Opens the section that made this edit.")
                }
                if line.overflowCount > 0 {
                    Text("·").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                    Text("+\(line.overflowCount)").foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                }
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(line.fullText)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(prefix.map { "\($0) \(line.fullText)" } ?? "Edits: \(line.fullText)")
        }
    }
}
