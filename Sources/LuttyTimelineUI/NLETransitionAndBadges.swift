import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLETransitionJoinView

/// Interactive transition bowtie/bridge or healable cut join (`UX-080`, `UX-081`, `UX-090`).
package struct NLETransitionJoinView: View {
    package let join: NLETransitionItem
    package let pixelsPerSecond: Double
    package let laneHeight: CGFloat
    package var hitHeight: CGFloat? = nil
    package var compact: Bool = false
    package let canEdit: Bool
    package var canRemoveCut: Bool = false
    package let isSelected: Bool
    /// Marks the cut that the open Transitions controls act on, when it isn't selected.
    package var isHighlighted: Bool = false
    /// Shows a + on a plain cut beside the selected shot.
    package var showsAddTransition: Bool = false
    /// The shots on either side, so each join has its own spoken name.
    package var shotTitles: (before: String, after: String)? = nil
    /// The timeline's drag, so Escape cancels a new length.
    package var drag: NLELiveDrag? = nil
    package let onSelect: () -> Void
    package let onResize: (Double) -> Void
    package var onRemoveCut: (() -> Void)? = nil
    package var onRemoveTransition: (() -> Void)? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var joinState = JoinState()
    @GestureState private var isLengthPressed = false

    private static let durationRange: ClosedRange<Double> = 0.05...5
    /// One arrow key press or VoiceOver step, in seconds.
    private static let durationStep = 0.1

    @MainActor
    private final class JoinState: ObservableObject {
        @Published var isHovered = false
        /// The length being dragged to, shown before it is applied.
        @Published var draggedDuration: Double?
        var isDragging = false
        var token: Int?
        private var cursorPushed = false

        func setCursorPushed(_ pushed: Bool) {
            if pushed && !cursorPushed {
                NSCursor.resizeLeftRight.push()
                cursorPushed = true
            } else if !pushed && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
    }

    /// "Dissolve between Lavender and Pacific Ocean". The length is the value.
    private func spokenName(isCut: Bool) -> String {
        let kind = isCut ? "Cut" : join.kindTitle
        guard let shotTitles else { return isCut ? kind : "\(kind) transition" }
        return "\(kind) between \(shotTitles.before) and \(shotTitles.after)"
    }

    private var effectiveHitHeight: CGFloat {
        min(laneHeight, max(8, hitHeight ?? laneHeight))
    }

    package var body: some View {
        let scale = Double(max(1, displayScale))
        let joinX = CGFloat(NLETimelineGeometry.x(forTime: join.joinTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let isCut = join.kind == .cut && join.duration <= 0

        Group {
            if isCut {
                cutJoinView(joinX: joinX)
            } else {
                durationJoinView(joinX: joinX, emphasise: emphasise)
            }
        }
        .onHover { inside in
            if canEdit || canRemoveCut || !isCut {
                joinState.isHovered = inside
            }
        }
        .onDisappear {
            joinState.isHovered = false
            joinState.setCursorPushed(false)
            if joinState.isDragging { stopLengthDrag() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(isCut: isCut))
        .accessibilityValue(join.duration > 0 ? NLETimelineView.formatDurationShort(join.duration) : "Cut at \(NLETimelineView.formatTimecode(join.joinTime))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { if canEdit || canRemoveCut { onSelect() } }
        .accessibilityActions {
            if !isCut, let onRemoveTransition { Button("Remove Transition", action: onRemoveTransition) }
            if canRemoveCut, let onRemoveCut { Button("Remove Cut", action: onRemoveCut) }
            if !isCut, canEdit {
                Button("Lengthen Transition") { changeLength(by: Self.durationStep) }
                Button("Shorten Transition") { changeLength(by: -Self.durationStep) }
            }
        }
        .optionTooltip(
            join.duration > 0 ? "\(join.kindTitle), \(NLETimelineView.formatDurationShort(join.duration))" : "Cut",
            detail: canEdit
                ? (isCut ? "Click to add a transition to this cut." : "Click to change this transition, or drag an edge for its length.")
                : (canRemoveCut ? "Click to select this cut, or right-click to remove it." : "Where one shot meets the next."))
    }

    @ViewBuilder
    private func cutJoinView(joinX: CGFloat) -> some View {
        if !canEdit && !canRemoveCut {
            Rectangle()
                .fill(LuttyTheme.primary.opacity(0.45))
                .frame(width: 1, height: laneHeight)
                .offset(x: joinX - 0.5)
                .allowsHitTesting(false)
        } else {
            let hovered = joinState.isHovered
            // UX-090: >= 8 pt invisible hit padding on each side while keeping the visual cut line 1 pt.
            let hitWidth: CGFloat = 16
            let addsTransition = showsAddTransition && canEdit && !isSelected
            let lineColor = isSelected || isHighlighted ? LuttyTheme.accent : LuttyTheme.primary.opacity(hovered ? 0.9 : 0.5)
            Button(action: onSelect) {
                ZStack {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: isSelected ? 2 : 1, height: effectiveHitHeight)
                    if hovered || isSelected || isHighlighted || addsTransition {
                        Image(systemName: addsTransition ? "plus" : join.icon)
                            .font(LuttyTheme.captionFont.weight(.bold))
                            .foregroundStyle(LuttyTheme.primary)
                            .frame(width: 15, height: 15)
                            .background(LuttyTheme.raised.opacity(0.95), in: Circle())
                            .overlay {
                                Circle().strokeBorder(isSelected || isHighlighted ? LuttyTheme.accent : LuttyTheme.primary.opacity(0.6), lineWidth: 1)
                            }
                    }
                }
                .frame(width: hitWidth, height: effectiveHitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spokenName(isCut: true))
            .luttyContextMenu(isEnabled: canRemoveCut && onRemoveCut != nil) {
                guard let onRemoveCut, canRemoveCut else { return nil }
                let menu = LuttyNativeMenu.menu(title: "Cut")
                LuttyNativeMenu.addItem(to: menu, title: "Remove Cut", symbol: "scissors") {
                    onRemoveCut()
                }
                return menu
            }
            .offset(x: joinX - hitWidth * 0.5)
        }
    }

    private func durationJoinView(joinX: CGFloat, emphasise: Bool) -> some View {
        let hovered = joinState.isHovered
        let shownDuration = joinState.draggedDuration ?? join.duration
        let durationWidth = CGFloat(shownDuration * pixelsPerSecond)
        let chipWidth: CGFloat = max(compact ? 22 : 28, durationWidth)
        let boundedHeight = effectiveHitHeight
        let chipHeight: CGFloat = compact ? min(20, max(8, boundedHeight - 4)) : min(26, max(10, boundedHeight - 8))
        let yOffset = max(1, (boundedHeight - chipHeight) * 0.35)
        let strokeColor: Color = isSelected || isHighlighted ? Color.white : (emphasise ? LuttyTheme.primary : transitionTint)
        let strokeWidth: CGFloat = isSelected ? (emphasise ? 2.2 : 1.5) : 1

        return Button(action: onSelect) {
            ZStack {
                transitionShape
                    .fill(transitionTint.opacity(isSelected ? 0.88 : hovered ? 0.78 : 0.62))
                transitionShape
                    .stroke(strokeColor, lineWidth: strokeWidth)
                HStack(spacing: 2) {
                    Image(systemName: join.icon)
                        .font(LuttyTheme.captionFont.weight(.bold))
                        .foregroundStyle(LuttyTheme.primary)
                    if shownDuration > 0, chipWidth >= 42 {
                        Text(NLETimelineView.formatDurationShort(shownDuration))
                            .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
                            .monospacedDigit()
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 3)
            }
            .frame(width: chipWidth, height: chipHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenName(isCut: false))
        .luttyContextMenu(isEnabled: canEdit && onRemoveTransition != nil) {
            guard let onRemoveTransition else { return nil }
            let menu = LuttyNativeMenu.menu(title: "Transition")
            LuttyNativeMenu.addItem(to: menu, title: "Edit Transition…", symbol: "slider.horizontal.3") { onSelect() }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(to: menu, title: "Remove Transition", symbol: "trash") { onRemoveTransition() }
            return menu
        }
        .overlay(alignment: .trailing) {
            // The strip grows inward, leaving the rest of the chip to click.
            if canEdit { lengthHandle(width: min(24, max(8, chipWidth - 24)), height: chipHeight) }
        }
        .offset(x: joinX - chipWidth * 0.5, y: yOffset)
    }

    private func lengthHandle(width: CGFloat, height: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onHover { joinState.setCursorPushed($0) }
            .onDisappear { joinState.setCursorPushed(false) }
            .gesture(lengthGesture)
            .onChange(of: isLengthPressed) { _, pressed in
                if !pressed, joinState.isDragging { stopLengthDrag() }
            }
            .luttyDragHandle(
                name: "Length of \(spokenName(isCut: false))",
                value: NLETimelineView.formatDurationShort(join.duration),
                step: Self.durationStep,
                focusable: isSelected,
                onEditingChanged: { drag?.stepsEditing($0) },
                onStep: changeLength(by:)
            )
    }

    private func changeLength(by change: Double) {
        let next = Self.clampedDuration(join.duration + change)
        if next != join.duration { onResize(next) }
    }

    private static func clampedDuration(_ seconds: Double) -> Double {
        min(durationRange.upperBound, max(durationRange.lowerBound, seconds))
    }

    private var lengthGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($isLengthPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if !joinState.isDragging {
                    joinState.isDragging = true
                    joinState.token = drag?.begin { [joinState] in joinState.draggedDuration = nil }
                }
                guard isLengthDragLive, let next = draggedLength(value) else { return }
                joinState.draggedDuration = next
            }
            .onEnded { value in
                guard joinState.isDragging else { return }
                let next = isLengthDragLive ? draggedLength(value) : nil
                stopLengthDrag()
                if let next, abs(next - join.duration) > 1e-4 { onResize(next) }
            }
    }

    private var isLengthDragLive: Bool { drag.map { $0.isLive(joinState.token) } ?? true }

    /// The chip is centred on the cut, so its end moves half as far as its length changes.
    private func draggedLength(_ value: DragGesture.Value) -> Double? {
        guard pixelsPerSecond > 0 else { return nil }
        return Self.clampedDuration(join.duration + 2 * Double(value.translation.width) / pixelsPerSecond)
    }

    private func stopLengthDrag() {
        if let drag, drag.isLive(joinState.token) { drag.finish() }
        joinState.isDragging = false
        joinState.token = nil
        joinState.draggedDuration = nil
    }

    private var transitionShape: AnyShape {
        switch join.kind {
        case .dipToBlack, .dipToWhite, .flash, .filmBurn:
            AnyShape(NLEDiamondTransitionShape())
        case .crossfade, .dissolve, .whipBlur, .zoomCut:
            AnyShape(NLEBowtieTransitionShape())
        case .cut, .slide, .wipe, .beatCut:
            AnyShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        }
    }

    private var transitionTint: Color {
        switch join.kind {
        case .cut: .secondary
        case .crossfade, .dissolve: LuttyTheme.accent
        case .dipToBlack: LuttyTheme.looksRailAccent
        case .dipToWhite: LuttyTheme.primary
        case .slide, .wipe: LuttyTheme.guide
        case .whipBlur, .zoomCut: LuttyTheme.looksRailAccent
        case .flash, .filmBurn: LuttyTheme.warning
        case .beatCut: LuttyTheme.success
        }
    }

    package init(
        join: NLETransitionItem,
        pixelsPerSecond: Double,
        laneHeight: CGFloat,
        hitHeight: CGFloat? = nil,
        compact: Bool = false,
        canEdit: Bool,
        canRemoveCut: Bool = false,
        isSelected: Bool,
        isHighlighted: Bool = false,
        showsAddTransition: Bool = false,
        shotTitles: (before: String, after: String)? = nil,
        drag: NLELiveDrag? = nil,
        onSelect: @escaping () -> Void,
        onResize: @escaping (Double) -> Void,
        onRemoveCut: (() -> Void)? = nil,
        onRemoveTransition: (() -> Void)? = nil
    ) {
        self.join = join
        self.pixelsPerSecond = pixelsPerSecond
        self.laneHeight = laneHeight
        self.hitHeight = hitHeight
        self.compact = compact
        self.canEdit = canEdit
        self.canRemoveCut = canRemoveCut
        self.isSelected = isSelected
        self.isHighlighted = isHighlighted
        self.showsAddTransition = showsAddTransition
        self.shotTitles = shotTitles
        self.drag = drag
        self.onSelect = onSelect
        self.onResize = onResize
        self.onRemoveCut = onRemoveCut
        self.onRemoveTransition = onRemoveTransition
    }
}

private struct NLEBowtieTransitionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let pinch = rect.height * 0.22
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.minY + pinch))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - pinch))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

package struct NLEDiamondTransitionShape: Shape {
    package func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }

    package init() {}
}

// MARK: - NLEEffectBadgeStrip

/// Scannable bottom strip of active-only effect pills on a video or audio bar (`UX-084`).
/// Never renders bare 3-letter codes (`STY`, `ADJ`, `MSK`): shows icon + readable label, or groups
/// by category with counts (`"Styles 2 · Mask · Crop"`) when tight. Plain click jumps to the owning
/// inspector section; right-click offers **Bypass** / **Enable**; `⌥`-click remains an accelerator.
package struct NLEEffectBadgeStrip: View {
    /// "Show 1 Effect" or "Show All 3 Effects".
    package static func showEffectsTitle(count: Int) -> String {
        count == 1 ? "Show 1 Effect" : "Show All \(count) Effects"
    }

    package let badges: [NLEEffectBadge]
    package let availableWidth: CGFloat
    package var compact: Bool = false
    package var canToggleBypass: Bool = true
    package var preserveTimeBadges: Bool = false
    /// Collapses badges to the calm category-summary chip by default (`A1-13`), expanding to full pills on selected segments.
    package var preferCategorySummary: Bool = false
    package var styleIndices: [String: Int] = [:]
    package let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var showingOverflowPopover = BoolBox(false)

    package var body: some View {
        let layout = visibleLayout()
        let emphasise = differentiateWithoutColor || contrast == .increased

        HStack(spacing: compact ? 2 : 3) {
            if layout.useCategorySummary {
                Button {
                    showingOverflowPopover.value.toggle()
                } label: {
                    Text(Self.categorySummaryText(for: badges))
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .frame(height: compact ? 13 : 16)
                        .background(LuttyTheme.raised.opacity(0.92), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.showEffectsTitle(count: badges.count))
                .optionTooltip(Self.showEffectsTitle(count: badges.count), detail: "Open an effect, or turn it off and on.")
                .popover(isPresented: $showingOverflowPopover.value, arrowEdge: .bottom) {
                    NLEEffectOverflowPopover(
                        title: "Applied Effects (\(badges.count))",
                        badges: badges,
                        styleIndices: styleIndices,
                        canToggleBypass: canToggleBypass
                    ) { badge, optionHeld in
                        showingOverflowPopover.value = false
                        onSelectBadge(badge, optionHeld)
                    }
                }
            } else {
                ForEach(layout.visible) { badge in
                    NLEEffectBadgePill(
                        badge: badge,
                        styleIndex: styleIndices[badge.id],
                        compact: compact,
                        emphasise: emphasise,
                        canToggleBypass: canToggleBypass,
                        onSelectBadge: onSelectBadge
                    )
                }
                if layout.overflowCount > 0 {
                    Button {
                        showingOverflowPopover.value.toggle()
                    } label: {
                        Text("+\(layout.overflowCount)")
                            .font(LuttyTheme.captionFont.weight(.bold).monospaced())
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(.horizontal, compact ? 3 : 4)
                            .frame(height: compact ? 13 : 16)
                            .background(LuttyTheme.raised.opacity(0.95), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .overlay {
                                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                    .strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.showEffectsTitle(count: badges.count))
                    .optionTooltip(Self.showEffectsTitle(count: badges.count), detail: "Open an effect, or turn it off and on.")
                    .popover(isPresented: $showingOverflowPopover.value, arrowEdge: .bottom) {
                        NLEEffectOverflowPopover(
                            title: "Applied Effects (\(badges.count))",
                            badges: badges,
                            styleIndices: styleIndices,
                            canToggleBypass: canToggleBypass
                        ) { badge, optionHeld in
                            showingOverflowPopover.value = false
                            onSelectBadge(badge, optionHeld)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: availableWidth, alignment: .leading)
        .clipped()
    }

    private struct LayoutResult {
        let visible: [NLEEffectBadge]
        let overflowCount: Int
        let useCategorySummary: Bool
    }

    private func visibleLayout() -> LayoutResult {
        guard !badges.isEmpty, availableWidth >= 20 else {
            return LayoutResult(visible: [], overflowCount: badges.count, useCategorySummary: !badges.isEmpty)
        }
        if preferCategorySummary {
            return LayoutResult(visible: [], overflowCount: 0, useCategorySummary: true)
        }
        let estimatedPillWidth: CGFloat = compact ? 58 : 74
        let overflowReserve: CGFloat = compact ? 24 : 28
        let maxWithoutOverflow = max(1, Int(floor(availableWidth / estimatedPillWidth)))
        if badges.count <= maxWithoutOverflow {
            return LayoutResult(visible: badges, overflowCount: 0, useCategorySummary: false)
        }
        let maxWithOverflow = max(0, Int(floor((availableWidth - overflowReserve) / estimatedPillWidth)))
        if maxWithOverflow == 0 && !preserveTimeBadges {
            return LayoutResult(visible: [], overflowCount: 0, useCategorySummary: true)
        }
        let shownCount = max(preserveTimeBadges ? 1 : 0, min(badges.count, maxWithOverflow))
        return LayoutResult(
            visible: Array(badges.prefix(shownCount)),
            overflowCount: max(0, badges.count - shownCount),
            useCategorySummary: false
        )
    }

    package static func categorySummaryText(for badges: [NLEEffectBadge]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for badge in badges {
            let group: String = switch badge.category {
            case .style: "Styles"
            case .colour: "Colour"
            case .retouch: "Retouch"
            case .mask: "Mask"
            case .depth: "Depth"
            case .framing: "Crop"
            case .stabilise: "Stabilise"
            case .retime: "Speed"
            case .audio: "Audio"
            case .motion: "Motion"
            case .transition: "Transition"
            }
            if counts[group] == nil { order.append(group) }
            counts[group, default: 0] += 1
        }
        return order.prefix(3).map { group in
            let count = counts[group] ?? 1
            return count > 1 ? "\(group) \(count)" : group
        }.joined(separator: " · ")
    }

    package static func color(for category: NLEEffectBadge.Category) -> Color {
        NLETimelinePalette.badgeColor(for: category)
    }

    package static func symbol(for category: NLEEffectBadge.Category) -> String {
        switch category {
        case .style: "paintpalette.fill"
        case .colour: "slider.horizontal.3"
        case .retouch: "bandage.fill"
        case .mask: "theatermasks.fill"
        case .depth: "camera.aperture"
        case .framing: "crop"
        case .stabilise: "gyroscope"
        case .retime: "gauge.with.needle"
        case .audio: "waveform"
        case .motion: "move.3d"
        case .transition: "arrow.left.arrow.right"
        }
    }

    package static func tooltip(for badge: NLEEffectBadge, canToggleBypass: Bool) -> String {
        let section = sectionDisplayName(badge.targetInspectorSection)
        if badge.canToggleBypass && canToggleBypass {
            let toggleVerb = badge.isBypassed ? "enable" : "bypass"
            return "\(badge.detail) — Click to open \(section); right-click or ⌥-click to \(toggleVerb)."
        }
        return "\(badge.detail) — Click to open \(section)."
    }

    package static func sectionDisplayName(_ sectionID: String) -> String {
        switch sectionID {
        case "styles.layers": "Local Masks"
        case "styles.controls": "Adjustments"
        case "styles.source": "Input Profile"
        case "picture.crop": "Crop & Framing"
        case "picture.geometry": "Crop & Framing"
        case "picture.perspective": "Perspective & Lens"
        case "picture.stabilisation": "Stabilisation"
        case "picture.retouch": "Retouch"
        case "picture.depth": "Depth Effects"
        case "video.transitions": "Transitions"
        case "video.motion": "Clip Motion"
        case "video.fx": "Video FX"
        case "video.frameProcessing", "styles.controls.motion": "Motion & Noise"
        case "timeline.retime": "Shot Speed"
        case "audio.track": "Audio Track"
        case "audio.level": "Loudness"
        case "audio.cleanup": "Cleanup"
        case "audio.equalizer": "Equaliser"
        case "audio.match": "Match Audio"
        case "unify.transitions": "Transitions and Motion"
        case "unify.look": "Grading"
        case "unify.audio", "record.composite.audio": "Audio"
        case "record.composite.scenes": "Scenes"
        default: sectionID
        }
    }

    package init(
        badges: [NLEEffectBadge],
        availableWidth: CGFloat,
        compact: Bool = false,
        canToggleBypass: Bool = true,
        preserveTimeBadges: Bool = false,
        preferCategorySummary: Bool = false,
        styleIndices: [String: Int] = [:],
        onSelectBadge: @escaping (NLEEffectBadge, Bool) -> Void
    ) {
        self.badges = badges
        self.availableWidth = availableWidth
        self.compact = compact
        self.canToggleBypass = canToggleBypass
        self.preserveTimeBadges = preserveTimeBadges
        self.preferCategorySummary = preferCategorySummary
        self.styleIndices = styleIndices
        self.onSelectBadge = onSelectBadge
    }
}

/// Interactive effect badge pill with hover highlight and right-click Bypass/Open context menu (`UX-084`).
private struct NLEEffectBadgePill: View {
    let badge: NLEEffectBadge
    let styleIndex: Int?
    let compact: Bool
    let emphasise: Bool
    let canToggleBypass: Bool
    let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let color = NLEEffectBadgeStrip.color(for: badge.category)
        let title = styleIndex.map { "\($0) \(badge.label)" } ?? badge.label
        let tooltip = NLEEffectBadgeStrip.tooltip(for: badge, canToggleBypass: canToggleBypass)
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)

        Button {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            onSelectBadge(badge, optionHeld)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: NLEEffectBadgeStrip.symbol(for: badge.category))
                    .font(LuttyTheme.captionFont.weight(.bold))
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .strikethrough(badge.isBypassed, color: LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : LuttyTheme.primary)
            .padding(.horizontal, compact ? 4 : 5)
            .frame(height: compact ? 13 : 16)
            .background {
                shape.fill(color.opacity(badge.isBypassed ? 0.16 : (hover.isHovered ? 0.88 : 0.72)))
            }
            .overlay {
                if badge.isBypassed {
                    shape.strokeBorder(
                        color.opacity(emphasise || hover.isHovered ? 0.95 : 0.65),
                        style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                    )
                } else if hover.isHovered || emphasise {
                    shape.strokeBorder(LuttyTheme.primary.opacity(0.95), lineWidth: 1)
                } else {
                    shape.strokeBorder(color.opacity(0.95), lineWidth: 0.75)
                }
            }
            .opacity((badge.isBypassed || !badge.isActive) ? 0.65 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hover.isHovered != hovering { hover.isHovered = hovering }
        }
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: badge.label)
            let section = NLEEffectBadgeStrip.sectionDisplayName(badge.targetInspectorSection)
            LuttyNativeMenu.addItem(to: menu, title: "Open \(section)") {
                onSelectBadge(badge, false)
            }
            if badge.canToggleBypass && canToggleBypass {
                LuttyNativeMenu.addSeparator(to: menu)
                LuttyNativeMenu.addItem(to: menu, title: badge.isBypassed ? "Enable \(badge.label)" : "Bypass \(badge.label)") {
                    onSelectBadge(badge, true)
                }
            }
            return menu
        }
        .accessibilityLabel("\(badge.label), \(badge.category.rawValue) effect")
        .accessibilityValue(badge.isBypassed ? "Bypassed" : badge.detail)
        .optionTooltip(badge.label, detail: tooltip)
    }
}

/// Shared overflow popover listing all applied effects with Open & Bypass actions (`UX-084`).
package struct NLEEffectOverflowPopover: View {
    package let title: String
    package let badges: [NLEEffectBadge]
    package let styleIndices: [String: Int]
    package let canToggleBypass: Bool
    package let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(LuttyTheme.bodyFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(badges) { badge in
                    let displayLabel = styleIndices[badge.id].map { "\($0) · \(badge.label)" } ?? badge.label
                    HStack(spacing: 8) {
                        Button {
                            let optionHeld = NSEvent.modifierFlags.contains(.option)
                            onSelectBadge(badge, optionHeld)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(NLEEffectBadgeStrip.color(for: badge.category))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(displayLabel)
                                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                                        .strikethrough(badge.isBypassed)
                                        .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : LuttyTheme.primary)
                                    Text(badge.detail)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                                Spacer(minLength: 6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if badge.canToggleBypass && canToggleBypass {
                            Button(badge.isBypassed ? "Enable" : "Bypass") {
                                onSelectBadge(badge, true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 230, maxWidth: 290)
        .background(LuttyTheme.inspector)
    }

    package init(
        title: String,
        badges: [NLEEffectBadge],
        styleIndices: [String: Int],
        canToggleBypass: Bool,
        onSelectBadge: @escaping (NLEEffectBadge, Bool) -> Void
    ) {
        self.title = title
        self.badges = badges
        self.styleIndices = styleIndices
        self.canToggleBypass = canToggleBypass
        self.onSelectBadge = onSelectBadge
    }
}
