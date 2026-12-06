import LuttyCore
import SwiftUI

/// What a stack's head is, shown in its count pill: Cull's best shot, or (plan 53) a version stack's original.
enum MediaStackBadge: Equatable {
    case best
    case custom(title: String, systemImage: String, color: Color = .accentColor)

    var title: String {
        switch self {
        case .best: "Best"
        case .custom(let title, _, _): title
        }
    }

    var systemImage: String {
        switch self {
        case .best: "star.fill"
        case .custom(_, let symbol, _): symbol
        }
    }

    var color: Color {
        switch self {
        case .best: .yellow
        case .custom(_, _, let tint): tint
        }
    }
}

/// Distinguishes Cull burst stacks (`⧉ N · ★ Best`) from Plan 53 version stacks (`Versions N`) (`UX-039`).
enum MediaStackKind: Equatable {
    case burst
    case version
}

/// A stack of media shown as one tile: any tile view with stacked-card edges behind it while collapsed, and a pill
/// with a distinct burst or version treatment, the member count and an expand or collapse chevron (`UX-039`).
struct MediaStackTile<Content: View>: View {
    /// Members the stack holds.
    let count: Int
    let badge: MediaStackBadge?
    let expanded: Bool
    /// What VoiceOver says for the stack, such as "Burst of 5, best shot, picked".
    let summary: String
    /// Explicit stack kind, or inferred from `badge`/`summary` for callers that omit it.
    var kind: MediaStackKind? = nil
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content

    private var resolvedKind: MediaStackKind {
        if let kind { return kind }
        if case .custom(let title, let symbol, _) = badge, title == "Keeper" || symbol == "film.stack" {
            return .version
        }
        if summary.localizedCaseInsensitiveContains("version") || summary.localizedCaseInsensitiveContains("keeper") {
            return .version
        }
        return .burst
    }

    var body: some View {
        content()
            .background(alignment: .topLeading) {
                if !expanded { edges }
            }
            .overlay(alignment: .bottomTrailing) { pill.padding(4) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(summary)
    }

    /// Two cards peeking out below and to the right, as a stack of prints.
    private var edges: some View {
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

    private var pill: some View {
        let isVersion = resolvedKind == .version
        let isBest = !isVersion && badge == .best
        return Button(action: toggle) {
            HStack(spacing: 3) {
                if isVersion {
                    Image(systemName: "film.stack")
                        .foregroundStyle(LuttyTheme.accent)
                    Text("Versions \(count)").monospacedDigit().lineLimit(1)
                } else {
                    Text("⧉ \(count)").monospacedDigit().lineLimit(1)
                    if isBest {
                        Text("·").foregroundStyle(LuttyTheme.secondary)
                        Image(systemName: "star.fill").foregroundStyle(LuttyTheme.warning)
                        Text("Best").lineLimit(1)
                    }
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(LuttyTheme.microFont.weight(.bold))
            }
            .font(LuttyTheme.microFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                isVersion ? LuttyTheme.raised.opacity(0.92) : Color.black.opacity(0.76),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    isVersion ? LuttyTheme.accent.opacity(0.7) : (isBest ? LuttyTheme.warning.opacity(0.55) : LuttyTheme.divider),
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded
                            ? (isVersion ? "Collapse version stack" : "Collapse burst stack")
                            : (isVersion ? "Expand version stack" : "Expand burst stack"))
        .accessibilityValue("\(count) items" + (badge.map { ", top: \($0.title)" } ?? ""))
        .optionTooltip(expanded ? "Collapse Stack" : "Expand Stack",
                       detail: expanded ? "Show this stack as one tile again."
                           : (isVersion ? "Show all \(count) versions in this stack." : "Show all \(count) shots in this burst."))
    }
}

/// Cull's quality badges on a tile: ★ Best in a burst, the first issue (with a count of more) and a failed
/// analysis. Nothing until the file has been analysed.
struct CullQualityBadges: View {
    let analysis: CullAnalysis?
    let isBest: Bool
    var compact = false

    var body: some View {
        if let analysis {
            HStack(spacing: 3) {
                if isBest && !analysis.analysisFailed {
                    badge(symbol: "star.fill", text: compact ? nil : "Best", color: LuttyTheme.warning)
                }
                if analysis.analysisFailed {
                    badge(symbol: "exclamationmark.triangle", text: nil, color: LuttyTheme.secondary)
                        .optionTooltip("Analysis Failed", detail: analysis.failureReason ?? "This file couldn't be analysed.")
                } else if let first = analysis.issues.first {
                    let extra = analysis.issues.count - 1
                    badge(symbol: "exclamationmark.triangle.fill",
                          text: compact ? nil : first.title + (extra > 0 ? " +\(extra)" : ""), color: LuttyTheme.warning)
                        .optionTooltip("Quality Issues", detail: analysis.issues.map(\.title).joined(separator: ", "))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.description(analysis, isBest: isBest))
        }
    }

    private func badge(symbol: String, text: String?, color: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).foregroundStyle(color)
            if let text { Text(text).lineLimit(1) }
        }
        .font(LuttyTheme.microFont.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(.black.opacity(0.7), in: Capsule())
    }

    static func description(_ analysis: CullAnalysis, isBest: Bool) -> String {
        if analysis.analysisFailed { return "Couldn't be analysed" }
        var parts = ["Score \(CullBrowsing.displayScore(analysis))"]
        if isBest { parts.append("best in group") }
        parts += analysis.issues.map(\.title)
        return parts.joined(separator: ", ")
    }
}
