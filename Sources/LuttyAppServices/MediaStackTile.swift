import LuttyCore
import SwiftUI
import LuttyDesignSystem

/// What a stack's head is, shown in its count pill: a version stack's keeper (plan 53). A burst's head needs no badge,
/// because it is always the best one.
package struct MediaStackBadge: Equatable {
    package let title: String
    package let systemImage: String

    package init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }
}

/// Distinguishes Cull burst stacks (`⧉ N`) from Plan 53 version stacks (`Versions N`) (`UX-039`).
package enum MediaStackKind: Equatable {
    case burst
    case version
}

/// Where the count sits: on the picture's lower left corner, above the file name, so it never covers either name.
package enum MediaStackPillPlacement {
    case strip
    case grid

    var leading: CGFloat { self == .strip ? 7 : 10 }
    /// The tile's padding, one line of name and the gap above it.
    var bottom: CGFloat { self == .strip ? 21 : 28 }
}

/// A stack of media shown as one tile: any tile view with stacked-card edges behind it while collapsed, and a pill
/// with a distinct burst or version treatment, the member count and an expand or collapse chevron (`UX-039`).
package struct MediaStackTile<Content: View>: View {
    /// Members the stack holds.
    package let count: Int
    package let badge: MediaStackBadge?
    package let expanded: Bool
    /// What VoiceOver says for the stack, such as "Burst of 5, best shot, five stars".
    package let summary: String
    /// Explicit stack kind, or inferred from `badge`/`summary` for callers that omit it.
    package var kind: MediaStackKind? = nil
    package var pill = MediaStackPillPlacement.grid
    package let toggle: () -> Void
    @ViewBuilder package let content: () -> Content

    private var resolvedKind: MediaStackKind {
        if let kind { return kind }
        if badge != nil {
            return .version
        }
        if summary.localizedCaseInsensitiveContains("version") || summary.localizedCaseInsensitiveContains("keeper") {
            return .version
        }
        return .burst
    }

    package var body: some View {
        content()
            .background(alignment: .topLeading) {
                if !expanded { MediaStackEdges() }
            }
            .overlay(alignment: .bottomLeading) {
                MediaStackPill(
                    count: count,
                    badge: badge,
                    expanded: expanded,
                    isVersion: resolvedKind == .version,
                    toggle: toggle
                )
                .padding(.leading, pill.leading)
                .padding(.bottom, pill.bottom)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(summary)
    }

    package init(
        count: Int,
        badge: MediaStackBadge?,
        expanded: Bool,
        summary: String,
        kind: MediaStackKind? = nil,
        pill: MediaStackPillPlacement = .grid,
        toggle: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.count = count
        self.badge = badge
        self.expanded = expanded
        self.summary = summary
        self.kind = kind
        self.pill = pill
        self.toggle = toggle
        self.content = content
    }
}

/// Two cards peeking out below and to the right, as a stack of prints.
private struct MediaStackEdges: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                card.offset(x: 5, y: 5)
                card.offset(x: 2.5, y: 2.5)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
            .fill(LuttyTheme.canvas)
            .overlay { RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(LuttyTheme.divider) }
    }
}

/// Non-generic count and expand/collapse pill for `MediaStackTile`.
private struct MediaStackPill: View {
    let count: Int
    let badge: MediaStackBadge?
    let expanded: Bool
    let isVersion: Bool
    let toggle: () -> Void

    var body: some View {
        let fillColor: Color = isVersion ? LuttyTheme.raised.opacity(0.92) : Color.black.opacity(0.76)
        let strokeColor: Color = isVersion
            ? LuttyTheme.accent.opacity(0.7)
            : LuttyTheme.divider
        let accessibilityLabel = expanded
            ? (isVersion ? "Collapse version stack" : "Collapse burst stack")
            : (isVersion ? "Expand version stack" : "Expand burst stack")
        let accessibilityValue = "\(count) items" + (badge.map { ", top: \($0.title)" } ?? "")
        let tooltipTitle = expanded ? "Collapse Stack" : "Expand Stack"
        let tooltipDetail = expanded
            ? "Show this stack as one tile again."
            : (isVersion ? "Show all \(count) versions in this stack." : "Show all \(count) shots in this burst.")

        Button(action: toggle) {
            HStack(spacing: 3) {
                if isVersion {
                    Image(systemName: "film.stack")
                        .foregroundStyle(LuttyTheme.accent)
                    Text("Versions \(count)").monospacedDigit().lineLimit(1)
                } else {
                    Text("⧉ \(count)").monospacedDigit().lineLimit(1)
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(LuttyTheme.microFont.weight(.bold))
            }
            .font(LuttyTheme.microFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(fillColor, in: Capsule())
            .overlay {
                Capsule().strokeBorder(strokeColor, lineWidth: 1)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .optionTooltip(tooltipTitle, detail: tooltipDetail)
    }
}
