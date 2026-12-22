import AppKit
import CoreMedia
import LuttyCore
import SwiftUI

// MARK: - Input

/// One moment as the lane draws it. All times are edited seconds on the same scale as the video time bar.
/// Build entries from `Moment.projection(timeline:sourceDuration:)`; the lane never maps source time itself.
struct MomentsLaneEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let label: String
    let state: Moment.State
    let origin: Moment.Origin
    let reasons: [Moment.Reason]
    /// Shown in the hover text. `nil` for hand-added moments, whose score carries no information.
    let score: Double?
    /// The edited point, or `nil` when a cut removed it.
    let time: Double?
    /// Visible pieces in edited time, sorted. More than one means removed footage splits the range.
    let fragments: [Range<Double>]
    /// The contiguous visible footage the range may grow into. `nil` makes the moment read-only on the lane.
    let editableBounds: ClosedRange<Double>?
    /// Part of the source range, or the point, is cut away.
    let clipped: Bool

    init(id: UUID, label: String, state: Moment.State = .kept, origin: Moment.Origin = .user,
         reasons: [Moment.Reason] = [.manual], score: Double? = nil, time: Double?,
         fragments: [Range<Double>], editableBounds: ClosedRange<Double>? = nil, clipped: Bool = false) {
        self.id = id
        self.label = label
        self.state = state
        self.origin = origin
        self.reasons = reasons
        self.score = score
        self.time = time.flatMap { $0.isFinite ? $0 : nil }
        self.fragments = fragments
            .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }
        self.editableBounds = editableBounds
        self.clipped = clipped
    }

    /// Converts a committed moment and its projection. The label falls back to the source point, which is
    /// stable across cuts. Pass `editableBounds` as the edited range of the contiguous footage around the point.
    init(moment: Moment, projection: Moment.Projection, editableBounds: ClosedRange<Double>? = nil) {
        let fragments = projection.fragments.map { $0.lowerBound.seconds..<$0.upperBound.seconds }
        let visible = fragments.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        let source = (moment.sourceEnd - moment.sourceStart).seconds
        let name = moment.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(id: moment.id,
                  label: name.isEmpty ? "Moment at \(MomentsLaneFormat.timecode(moment.sourceTime.seconds))" : name,
                  state: moment.state, origin: moment.origin, reasons: moment.reasons,
                  score: moment.origin == .auto ? moment.score : nil,
                  time: projection.time?.seconds, fragments: fragments, editableBounds: editableBounds,
                  clipped: projection.time == nil || visible + 0.0005 < source)
    }

    var isVisible: Bool { state != .dismissed && anchor != nil }

    /// Where a jump lands: the start of the first visible piece.
    var navigationTime: Double? { fragments.first?.lowerBound ?? time }

    /// Where a point marker is drawn.
    var anchor: Double? { time ?? fragments.first?.lowerBound }

    var span: Range<Double>? {
        guard let first = fragments.first, let last = fragments.last else { return nil }
        return first.lowerBound..<last.upperBound
    }

    /// The range when its ends can be moved unambiguously: one visible piece holding the point, inside the
    /// editable bounds. Split, point-hidden and dismissed moments are not resizable.
    var editableRange: Range<Double>? {
        guard state != .dismissed, fragments.count == 1, let range = fragments.first, let time,
              let bounds = editableBounds, range.lowerBound <= time, time < range.upperBound,
              bounds.lowerBound <= range.lowerBound, range.upperBound <= bounds.upperBound else { return nil }
        return range
    }

    var rangeText: String {
        guard let span else { return time.map { "at \(MomentsLaneFormat.timecode($0))" } ?? "" }
        return "\(MomentsLaneFormat.timecode(span.lowerBound))–\(MomentsLaneFormat.timecode(span.upperBound))"
    }

    /// Hover text, such as `Moment at 0:42.0 · 0:40.0–0:45.0 · manual`.
    var summary: String {
        var parts = [label, rangeText]
        if !reasons.isEmpty { parts.append(reasons.map(\.rawValue).joined(separator: ", ")) }
        if let score { parts.append(score.formatted(.number.precision(.fractionLength(2)))) }
        if let note = clippingNote { parts.append(note) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var accessibilityValue: String {
        var parts = [stateName]
        if let span {
            parts.append("from \(MomentsLaneFormat.timecode(span.lowerBound)) to \(MomentsLaneFormat.timecode(span.upperBound))")
        }
        if fragments.count > 1 { parts.append("in \(fragments.count) parts") }
        if let note = clippingNote { parts.append(note) }
        return parts.joined(separator: ", ")
    }

    private var stateName: String {
        let name = switch state {
        case .kept: "Kept"
        case .suggested: "Suggested"
        case .dismissed: "Dismissed"
        }
        return origin == .user ? "\(name), added by hand" : name
    }

    private var clippingNote: String? {
        if time == nil { return "point cut" }
        if fragments.count > 1 { return "split by cuts" }
        return clipped ? "partly cut" : nil
    }
}

/// What the lane asks its owner to do. Optional actions hide their controls and menu items when `nil`.
struct MomentsLaneActions {
    /// Selects a moment, or clears the selection with `nil`.
    var select: (UUID?) -> Void
    /// Moves the playhead to an edited time.
    var seek: (Double) -> Void
    /// Adds a manual moment around an edited time. The lane passes the playhead.
    var add: ((Double) -> Void)? = nil
    /// Sets edited start and end. Called once per drag release, menu choice or key press.
    /// The values satisfy `editableBounds.lower <= start <= time < end <= editableBounds.upper`.
    var setBounds: ((UUID, Double, Double) -> Void)? = nil
    /// Deletes a committed moment.
    var remove: ((UUID) -> Void)? = nil
    /// Dismisses a moment so a later analysis does not suggest it again.
    var dismiss: ((UUID) -> Void)? = nil
    /// Keeps a suggestion.
    var keep: ((UUID) -> Void)? = nil
    /// Cuts the timeline down to just this moment.
    var cutToMoment: ((UUID) -> Void)? = nil
}

enum MomentsLaneLayout {
    /// The row height. Add it to the video lane height when the lane is mounted.
    static let height = PreviewLayout.momentLaneHeight
    static let trackHeight: CGFloat = 16
    static let markerWidth: CGFloat = 10
    static let clusterSpacing: CGFloat = 12
    static let clusterWidth: CGFloat = 16
    static let handleWidth: CGFloat = 8
    /// A range narrower than this on screen has no drag handles; use the menu or the keyboard.
    static let minimumHandleRange: CGFloat = 16
    fileprivate static let space = "lutty.momentsLane"
}

enum MomentsLaneEditing {
    /// How far the end must stay after the point when dragging.
    static let minimumTail = 0.1
    static let keyboardStep = 0.1
    static let accessibilityStep = 0.5

    /// A start within the editable bounds and no later than the point.
    static func start(_ proposed: Double, for entry: MomentsLaneEntry) -> Double? {
        guard entry.editableRange != nil, let bounds = entry.editableBounds, let time = entry.time,
              proposed.isFinite else { return nil }
        return min(time, max(bounds.lowerBound, proposed))
    }

    /// An end within the editable bounds and after the point.
    static func end(_ proposed: Double, for entry: MomentsLaneEntry) -> Double? {
        guard entry.editableRange != nil, let bounds = entry.editableBounds, let time = entry.time,
              proposed.isFinite else { return nil }
        let floor = min(bounds.upperBound, time + minimumTail)
        return min(bounds.upperBound, max(floor, proposed))
    }
}

/// Previous and next targets for the lane buttons and, once bound, the moment shortcuts.
enum MomentsLaneNavigation {
    /// Ignore a target this close to the playhead, so a jump to a moment's start moves on to the next one.
    static let tolerance = 0.05

    static func next(after playhead: Double, in entries: [MomentsLaneEntry]) -> MomentsLaneEntry? {
        entries.filter { $0.isVisible && ($0.navigationTime ?? -.infinity) > playhead + tolerance }
            .min { ($0.navigationTime ?? 0) < ($1.navigationTime ?? 0) }
    }

    static func previous(before playhead: Double, in entries: [MomentsLaneEntry]) -> MomentsLaneEntry? {
        entries.filter { $0.isVisible && ($0.navigationTime ?? .infinity) < playhead - tolerance }
            .max { ($0.navigationTime ?? 0) < ($1.navigationTime ?? 0) }
    }
}

enum MomentsLaneFormat {
    /// Matches the transport clock: `m:ss.t`.
    static func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

// MARK: - Lane

/// A compact row of moments above the section strip, aligned with `TimelineEditor` through `TimelineLaneLayout`.
struct MomentsLane: View {
    let entries: [MomentsLaneEntry]
    let selectedID: UUID?
    /// Edited duration in seconds.
    let duration: Double
    /// Edited playhead in seconds.
    let playhead: Double
    let actions: MomentsLaneActions
    var addShortcut: ShortcutAction? = nil
    var previousShortcut: ShortcutAction? = nil
    var nextShortcut: ShortcutAction? = nil
    var allowsAdd = true
    var trailingWidth: CGFloat = TimelineLaneLayout.trailing

    var body: some View {
        HStack(spacing: 8) {
            MomentsLaneLeadingControls(
                duration: duration,
                playhead: playhead,
                actions: actions,
                addShortcut: addShortcut,
                allowsAdd: allowsAdd
            )
            .frame(width: TimelineLaneLayout.leading, alignment: .leading)
            GeometryReader { proxy in
                MomentsLaneTrack(
                    entries: entries,
                    selectedID: selectedID,
                    duration: duration,
                    playhead: playhead,
                    actions: actions,
                    allowsAdd: allowsAdd,
                    width: proxy.size.width,
                    height: proxy.size.height,
                    showsPlayhead: true
                )
            }
            .frame(height: MomentsLaneLayout.trackHeight)
            MomentsLaneTrailingControls(
                entries: entries,
                playhead: playhead,
                actions: actions,
                previousShortcut: previousShortcut,
                nextShortcut: nextShortcut
            )
            .frame(width: trailingWidth, alignment: .trailing)
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: MomentsLaneLayout.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Moments")
        .accessibilityIdentifier("lutty.tray.moments")
    }
}

/// Leading side controls (`+` Add Moment and `"Moments"` label) shared by `MomentsLane` and `WorkspaceTray`.
struct MomentsLaneLeadingControls: View {
    let duration: Double
    let playhead: Double
    let actions: MomentsLaneActions
    var addShortcut: ShortcutAction? = nil
    var allowsAdd = true

    private var canAdd: Bool {
        allowsAdd && actions.add != nil && duration > 0 && playhead >= 0 && playhead < duration
    }

    var body: some View {
        HStack(spacing: 4) {
            MomentsLaneButton(title: "Add Moment at Playhead", systemImage: "plus",
                              detail: "Mark a moment from 2 seconds before to 3 seconds after the playhead, within the footage around it.",
                              shortcut: addShortcut) {
                actions.add?(playhead)
            }
            .disabled(!canAdd)
            Text("Moments")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .allowsTightening(true)
                .accessibilityHidden(true)
        }
    }
}

/// Trailing side controls (count with noun + Previous / Next moment buttons) shared by `MomentsLane` and `WorkspaceTray`
/// (`UX-089`).
struct MomentsLaneTrailingControls: View {
    let entries: [MomentsLaneEntry]
    let playhead: Double
    let actions: MomentsLaneActions
    var previousShortcut: ShortcutAction? = nil
    var nextShortcut: ShortcutAction? = nil

    private var visible: [MomentsLaneEntry] { entries.filter(\.isVisible) }

    var body: some View {
        let previous = MomentsLaneNavigation.previous(before: playhead, in: entries)
        let next = MomentsLaneNavigation.next(after: playhead, in: entries)
        let count = visible.count
        let countText = count == 1 ? "1 moment" : "\(count) moments"
        HStack(spacing: 4) {
            if count > 0 {
                Text(countText)
                    .font(LuttyTheme.captionFont)
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(countText)
            }
            MomentsLaneButton(title: "Previous Moment", systemImage: "chevron.left",
                              detail: "Select the previous moment and jump to its start.",
                              shortcut: previousShortcut) {
                if let previous { activate(previous) }
            }
            .disabled(previous == nil)
            MomentsLaneButton(title: "Next Moment", systemImage: "chevron.right",
                              detail: "Select the next moment and jump to its start.",
                              shortcut: nextShortcut) {
                if let next { activate(next) }
            }
            .disabled(next == nil)
        }
    }

    private func activate(_ entry: MomentsLaneEntry) {
        actions.select(entry.id)
        if let time = entry.navigationTime { actions.seek(time) }
    }
}

/// Interactive moments track rendered either inside standalone `MomentsLane` or inside `WorkspaceTray`'s
/// synchronized horizontal scroll container.
struct MomentsLaneTrack: View {
    let entries: [MomentsLaneEntry]
    let selectedID: UUID?
    let duration: Double
    let playhead: Double
    let actions: MomentsLaneActions
    var allowsAdd = true
    let width: CGFloat
    let height: CGFloat
    var showsPlayhead = true
    var pixelsPerSecond: Double? = nil
    var accessibilityIdentifier: String? = "lutty.tray.moments.track"

    /// Range bounds while an end is being dragged. Committed once on release.
    @StateObject private var dragState = DragState()
    @FocusState private var focusedMomentID: UUID?

    private final class DragState: ObservableObject {
        @Published var draft: Draft?
    }

    private struct Draft: Equatable {
        let id: UUID
        var start: Double
        var end: Double
    }

    private enum RangeEnd { case start, end }

    private var visible: [MomentsLaneEntry] { entries.filter(\.isVisible) }

    private var canAdd: Bool {
        allowsAdd && actions.add != nil && duration > 0 && playhead >= 0 && playhead < duration
    }

    var body: some View {
        let base = track(width: width, height: height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Moments")
            .luttyOwnsKeys([.space, .returnKey, .modifiedArrows, .delete], focused: focusedMomentID != nil)
        if let accessibilityIdentifier {
            base.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            base
        }
    }

    // MARK: Track

    private func track(width: CGFloat, height: CGFloat) -> some View {
        let scale: CGFloat = pixelsPerSecond.map { CGFloat($0) }
            ?? (duration > 0 && width > 0 ? width / CGFloat(duration) : 0)
        let placement = MomentsLanePlacement(entries: visible, selectedID: selectedID, scale: scale,
                                             fragments: displayedFragments)
        return ZStack(alignment: .topLeading) {
            laneBackground
            if visible.isEmpty {
                Text("Moments mark the parts to keep. Find Moments suggests them; M adds one around the playhead (2 s before, 3 s after).")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .frame(width: width, height: height, alignment: .leading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if scale > 0 {
                ForEach(placement.ranges) { entry in
                    rangeMark(entry, scale: scale, height: height)
                }
                ForEach(placement.groups) { group in
                    if group.members.count == 1, let entry = group.members.first {
                        pointMark(entry, x: group.x, width: width, height: height)
                    } else {
                        clusterMark(group, width: width, height: height)
                    }
                }
                if let selected = placement.selectedPoint {
                    pointMark(selected.entry, x: selected.x, width: width, height: height)
                }
                if showsPlayhead {
                    Rectangle().fill(Color.white.opacity(0.85))
                        .frame(width: 1, height: height)
                        .offset(x: min(width - 1, max(0, scale * CGFloat(playhead))))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(name: MomentsLaneLayout.space)
    }

    private var laneBackground: some View {
        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas.opacity(0.6))
            .contentShape(Rectangle())
            .onTapGesture {
                if selectedID != nil { actions.select(nil) }
            }
            .contextMenu { laneMenu }
            .help(visible.isEmpty
                  ? "Moments mark the parts to keep. Find Moments suggests them; M adds one around the playhead (2 s before, 3 s after)."
                  : "Click a moment to jump to it, drag an end to resize it, or right-click for more.")
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var laneMenu: some View {
        if actions.add != nil {
            Button("Add Moment at Playhead") { actions.add?(playhead) }
                .disabled(!canAdd)
        }
        let previous = MomentsLaneNavigation.previous(before: playhead, in: entries)
        let next = MomentsLaneNavigation.next(after: playhead, in: entries)
        Button("Previous Moment") { if let previous { activate(previous) } }
            .disabled(previous == nil)
        Button("Next Moment") { if let next { activate(next) } }
            .disabled(next == nil)
    }

    // MARK: Ranges

    @ViewBuilder
    private func rangeMark(_ entry: MomentsLaneEntry, scale: CGFloat, height: CGFloat) -> some View {
        let fragments = displayedFragments(entry)
        let selected = entry.id == selectedID
        let primary = fragments.firstIndex { fragment in entry.time.map { fragment.contains($0) } ?? false } ?? 0
        ForEach(fragments.indices, id: \.self) { index in
            let fragment = fragments[index]
            let width = max(2, CGFloat(fragment.upperBound - fragment.lowerBound) * scale)
            interactive(MomentFragmentShape(state: entry.state, selected: selected, clipped: entry.clipped)
                            .frame(width: width, height: height),
                        entry: entry, primary: index == primary)
                .offset(x: CGFloat(fragment.lowerBound) * scale)
        }
        if fragments.count > 1 {
            Path { path in
                for index in fragments.indices.dropFirst() {
                    path.move(to: CGPoint(x: CGFloat(fragments[index - 1].upperBound) * scale, y: height / 2))
                    path.addLine(to: CGPoint(x: CGFloat(fragments[index].lowerBound) * scale, y: height / 2))
                }
            }
            .stroke(LuttyTheme.accent.opacity(selected ? 0.95 : 0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        if let time = entry.time {
            let x = CGFloat(time) * scale
            Rectangle().fill(selected ? Color.white : LuttyTheme.primary.opacity(0.75))
                .frame(width: 1.5, height: height)
                .offset(x: x - 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if entry.origin == .user, let span = entry.span, CGFloat(span.upperBound - time) * scale >= 12 {
                Image(systemName: "flag.fill")
                    .font(LuttyTheme.captionFont.weight(.bold))
                    .scaleEffect(0.75)
                    .foregroundStyle(LuttyTheme.primary.opacity(selected ? 1 : 0.8))
                    .offset(x: x + 2, y: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        if actions.setBounds != nil, entry.editableRange != nil, fragments.count == 1, let range = fragments.first,
           CGFloat(range.upperBound - range.lowerBound) * scale >= MomentsLaneLayout.minimumHandleRange {
            handle(.start, entry: entry, range: range, scale: scale, height: height, selected: selected)
            handle(.end, entry: entry, range: range, scale: scale, height: height, selected: selected)
        }
    }

    private func handle(_ edge: RangeEnd, entry: MomentsLaneEntry, range: Range<Double>, scale: CGFloat,
                        height: CGFloat, selected: Bool) -> some View {
        let x = CGFloat(edge == .start ? range.lowerBound : range.upperBound) * scale
        let active = selected || dragState.draft?.id == entry.id
        return Color.clear
            .frame(width: MomentsLaneLayout.handleWidth, height: height)
            .contentShape(Rectangle())
            .overlay {
                Capsule().fill(Color.white.opacity(active ? 0.95 : 0.4))
                    .frame(width: 2, height: max(4, height - 6))
            }
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onTapGesture { activate(entry) }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(MomentsLaneLayout.space))
                .onChanged { value in drag(edge, entry: entry, x: value.location.x, scale: scale) }
                .onEnded { _ in commitDraft(for: entry) })
            .optionTooltip(edge == .start ? "Start of \(entry.label)" : "End of \(entry.label)",
                           detail: edge == .start ? "Drag to change where it starts." : "Drag to change where it ends.")
            .accessibilityHidden(true)
            .offset(x: x - MomentsLaneLayout.handleWidth / 2)
    }

    // MARK: Points and clusters

    private func pointMark(_ entry: MomentsLaneEntry, x: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let markerWidth = MomentsLaneLayout.markerWidth
        return interactive(MomentPointGlyph(entry: entry, selected: entry.id == selectedID)
                               .frame(width: markerWidth, height: height),
                           entry: entry, primary: true)
            .offset(x: min(max(0, width - markerWidth), max(0, x - markerWidth / 2)))
    }

    private func clusterMark(_ group: MomentsLanePlacement.Group, width: CGFloat, height: CGFloat) -> some View {
        let clusterWidth = MomentsLaneLayout.clusterWidth
        let count = group.members.count
        let near = group.members.first?.anchor.map(MomentsLaneFormat.timecode) ?? ""
        return Menu {
            ForEach(group.members) { entry in
                Button("\(entry.label) · \(entry.rangeText)") { activate(entry) }
            }
        } label: {
            Text("\(count)")
                .font(LuttyTheme.captionFont.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: clusterWidth, height: height)
                .background {
                    Capsule().fill(LuttyTheme.accent.opacity(0.45))
                    Capsule().strokeBorder(LuttyTheme.accent)
                }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(count) moments near \(near)")
        .optionTooltip("\(count) Moments", detail: "They sit close together near \(near). Click to choose one.")
        .offset(x: min(max(0, width - clusterWidth), max(0, group.x - clusterWidth / 2)))
    }

    // MARK: Interaction

    @ViewBuilder
    private func interactive<Content: View>(_ content: Content, entry: MomentsLaneEntry, primary: Bool) -> some View {
        let base = content
            .contentShape(Rectangle())
            .overlay {
                StyleTilePointer(single: { _ in activate(entry) }, double: nil, target: entry.id)
                    .accessibilityHidden(true)
            }
            .contextMenu { menuItems(for: entry) }
            .optionTooltip(entry.summary, detail: "Click to go to it. Right-click to keep, cut to or remove it.")
        if primary {
            base
                .focusable()
                .focused($focusedMomentID, equals: entry.id)
                .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press, entry: entry) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.label)
                .accessibilityValue(entry.accessibilityValue)
                .accessibilityAddTraits(entry.id == selectedID ? [.isButton, .isSelected] : [.isButton])
                .accessibilityAction { activate(entry) }
                .accessibilityActions { accessibilityActions(for: entry) }
                .accessibilityIdentifier("lutty.moments.\(entry.id.uuidString)")
        } else {
            base.accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func menuItems(for entry: MomentsLaneEntry) -> some View {
        Button("Jump to Moment") { activate(entry) }
        if let setBounds = actions.setBounds, let range = entry.editableRange,
           let bounds = entry.editableBounds, let time = entry.time {
            Divider()
            Button("Set Start to Playhead") { setBounds(entry.id, playhead, range.upperBound) }
                .disabled(!(bounds.lowerBound <= playhead && playhead <= time))
            Button("Set End to Playhead") { setBounds(entry.id, range.lowerBound, playhead) }
                .disabled(!(time < playhead && playhead <= bounds.upperBound))
        }
        let keep = entry.state == .suggested ? actions.keep : nil
        let dismiss = entry.state != .dismissed ? actions.dismiss : nil
        let remove = entry.state != .suggested ? actions.remove : nil
        if keep != nil || dismiss != nil || actions.cutToMoment != nil || remove != nil {
            Divider()
        }
        if let keep { Button("Keep Moment") { keep(entry.id) } }
        if let dismiss { Button("Dismiss Moment") { dismiss(entry.id) } }
        if let cutToMoment = actions.cutToMoment {
            Button("Cut to This Moment") { cutToMoment(entry.id) }
        }
        if let remove {
            Button("Delete Moment", role: .destructive) { remove(entry.id) }
        }
    }

    @ViewBuilder
    private func accessibilityActions(for entry: MomentsLaneEntry) -> some View {
        if actions.setBounds != nil, entry.editableRange != nil {
            let step = MomentsLaneEditing.accessibilityStep
            Button("Move Start Earlier") { nudge(entry, start: -step) }
            Button("Move Start Later") { nudge(entry, start: step) }
            Button("Move End Earlier") { nudge(entry, end: -step) }
            Button("Move End Later") { nudge(entry, end: step) }
        }
        if let keep = actions.keep, entry.state == .suggested {
            Button("Keep Moment") { keep(entry.id) }
        }
        if let dismiss = actions.dismiss, entry.state != .dismissed {
            Button("Dismiss Moment") { dismiss(entry.id) }
        }
        if let remove = actions.remove, entry.state != .suggested {
            Button("Delete Moment") { remove(entry.id) }
        }
    }

    /// Return keeps a focused suggestion (or jumps when already kept). Space selects and jumps. Delete dismisses.
    /// Option-arrows move the start; Shift-arrows move the end.
    private func handleKey(_ press: KeyPress, entry: MomentsLaneEntry) -> KeyPress.Result {
        switch press.key {
        case .return:
            guard press.phase == .down, press.modifiers.isEmpty else { return .ignored }
            if entry.state == .suggested, let keep = actions.keep {
                keep(entry.id)
            } else {
                activate(entry)
            }
            return .handled
        case .space:
            guard press.phase == .down else { return .ignored }
            activate(entry)
            return .handled
        case .delete, .deleteForward:
            guard press.phase == .down, let dismiss = actions.dismiss else { return .ignored }
            dismiss(entry.id)
            return .handled
        case .leftArrow, .rightArrow:
            let step = press.key == .leftArrow ? -MomentsLaneEditing.keyboardStep : MomentsLaneEditing.keyboardStep
            guard actions.setBounds != nil, entry.editableRange != nil else { return .ignored }
            // Arrow keys also carry the numeric-pad and function flags, so test only Option and Shift.
            let option = press.modifiers.contains(.option), shift = press.modifiers.contains(.shift)
            if option, !shift, !press.modifiers.contains(.command) {
                nudge(entry, start: step)
                return .handled
            }
            if shift, !option, !press.modifiers.contains(.command) {
                nudge(entry, end: step)
                return .handled
            }
            return .ignored
        default:
            return .ignored
        }
    }

    private func nudge(_ entry: MomentsLaneEntry, start startDelta: Double = 0, end endDelta: Double = 0) {
        guard let setBounds = actions.setBounds, let range = entry.editableRange,
              let start = MomentsLaneEditing.start(range.lowerBound + startDelta, for: entry),
              let end = MomentsLaneEditing.end(range.upperBound + endDelta, for: entry),
              abs(start - range.lowerBound) > 1e-9 || abs(end - range.upperBound) > 1e-9 else { return }
        setBounds(entry.id, start, end)
    }

    private func activate(_ entry: MomentsLaneEntry) {
        actions.select(entry.id)
        if let time = entry.navigationTime { actions.seek(time) }
    }

    // MARK: Range dragging

    private func displayedFragments(_ entry: MomentsLaneEntry) -> [Range<Double>] {
        if let draft = dragState.draft, draft.id == entry.id, draft.start < draft.end {
            return [draft.start..<draft.end]
        }
        return entry.fragments
    }

    private func drag(_ edge: RangeEnd, entry: MomentsLaneEntry, x: CGFloat, scale: CGFloat) {
        guard scale > 0, let original = entry.editableRange else { return }
        var next: Draft
        if let current = dragState.draft, current.id == entry.id {
            next = current
        } else {
            next = Draft(id: entry.id, start: original.lowerBound, end: original.upperBound)
        }
        let proposed = Double(x / scale)
        switch edge {
        case .start:
            guard let start = MomentsLaneEditing.start(proposed, for: entry) else { return }
            next.start = start
        case .end:
            guard let end = MomentsLaneEditing.end(proposed, for: entry) else { return }
            next.end = end
        }
        if next != dragState.draft { dragState.draft = next }
    }

    private func commitDraft(for entry: MomentsLaneEntry) {
        guard let committed = dragState.draft, committed.id == entry.id else { return }
        dragState.draft = nil
        guard let original = entry.editableRange, let setBounds = actions.setBounds else { return }
        if entry.id != selectedID { actions.select(entry.id) }
        if abs(committed.start - original.lowerBound) > 1e-6 || abs(committed.end - original.upperBound) > 1e-6 {
            setBounds(entry.id, committed.start, committed.end)
        }
    }
}

// MARK: - Placement

/// Splits visible moments into ranges wide enough to draw and points that cluster when they crowd together.
/// The selected point is never clustered, so it stays clickable and visibly selected.
private struct MomentsLanePlacement {
    struct Group: Identifiable {
        let id: UUID
        let x: CGFloat
        let members: [MomentsLaneEntry]
    }

    struct Point {
        let entry: MomentsLaneEntry
        let x: CGFloat
    }

    private(set) var ranges: [MomentsLaneEntry] = []
    private(set) var groups: [Group] = []
    private(set) var selectedPoint: Point?

    init(entries: [MomentsLaneEntry], selectedID: UUID?, scale: CGFloat,
         fragments: (MomentsLaneEntry) -> [Range<Double>]) {
        guard scale > 0 else { return }
        var points: [Point] = []
        for entry in entries {
            let pixels = fragments(entry).reduce(CGFloat(0)) { $0 + CGFloat($1.upperBound - $1.lowerBound) * scale }
            if pixels >= MomentsLaneLayout.markerWidth {
                ranges.append(entry)
                continue
            }
            guard let anchor = entry.anchor else { continue }
            let point = Point(entry: entry, x: CGFloat(anchor) * scale)
            if entry.id == selectedID { selectedPoint = point } else { points.append(point) }
        }
        // The selected range draws last, over any overlapping range.
        ranges.sort { $1.id == selectedID && $0.id != selectedID }
        points.sort { $0.x < $1.x }

        var clusters: [[Point]] = []
        for point in points {
            if let first = clusters.last?.first, point.x - first.x < MomentsLaneLayout.clusterSpacing {
                clusters[clusters.count - 1].append(point)
            } else {
                clusters.append([point])
            }
        }
        groups = clusters.compactMap { cluster in
            guard let first = cluster.first, let last = cluster.last else { return nil }
            return Group(id: first.entry.id, x: (first.x + last.x) / 2, members: cluster.map(\.entry))
        }
    }
}

// MARK: - Marks

private struct MomentFragmentShape: View {
    let state: Moment.State
    let selected: Bool
    let clipped: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
        ZStack {
            shape.fill(LuttyTheme.accent.opacity(fillOpacity))
            shape.strokeBorder(selected ? LuttyTheme.primary : LuttyTheme.accent.opacity(0.9),
                               style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: clipped ? [3, 2] : []))
        }
    }

    /// Hollow for suggestions, filled when kept.
    private var fillOpacity: Double {
        state == .suggested ? (selected ? 0.25 : 0.08) : (selected ? 0.75 : 0.42)
    }
}

private struct MomentPointGlyph: View {
    let entry: MomentsLaneEntry
    let selected: Bool

    var body: some View {
        ZStack {
            if selected {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.accent.opacity(0.4))
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).strokeBorder(LuttyTheme.primary, lineWidth: 1)
            }
            Image(systemName: symbol)
                .font(LuttyTheme.captionFont.weight(.bold))
                .scaleEffect(0.8)
                .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.accent)
                .opacity(entry.time == nil ? 0.6 : 1)
        }
    }

    /// A flag marks a hand-added moment; filled means kept, hollow means suggested.
    private var symbol: String {
        let filled = entry.state != .suggested
        return entry.origin == .user ? (filled ? "flag.fill" : "flag") : (filled ? "diamond.fill" : "diamond")
    }
}

/// A 24-point icon button for the compact row, with the shared surface and tooltip.
private struct MomentsLaneButton: View {
    let title: String
    let systemImage: String
    let detail: String
    var shortcut: ShortcutAction?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 24, height: 24)
                .background { LuttyTheme.optionSurface(selected: false) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.42)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}
