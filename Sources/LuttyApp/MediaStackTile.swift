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

/// A stack of media shown as one tile: any tile view with stacked-card edges behind it while collapsed, and a pill
/// with the keeper's badge, the member count and an expand or collapse chevron. Cull mode uses it for burst
/// groups; plan 53's version stacks (duplicates and trimmed copies) can use it with their own badge.
struct MediaStackTile<Content: View>: View {
    /// Members the stack holds.
    let count: Int
    let badge: MediaStackBadge?
    let expanded: Bool
    /// What VoiceOver says for the stack, such as "Burst of 5, best shot, picked".
    let summary: String
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content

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
        RoundedRectangle(cornerRadius: 6)
            .fill(LuttyTheme.canvas)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.divider) }
    }

    private var pill: some View {
        Button(action: toggle) {
            HStack(spacing: 3) {
                if let badge {
                    Image(systemName: badge.systemImage).foregroundStyle(badge.color)
                }
                Text("\(count)").monospacedDigit()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.72), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Collapse stack" : "Expand stack")
        .accessibilityValue("\(count) items" + (badge.map { ", top: \($0.title)" } ?? ""))
        .optionTooltip(expanded ? "Collapse Stack" : "Expand Stack",
                       detail: expanded ? "Show this stack as one tile again."
                           : "Show all \(count) shots in this stack.")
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
                    badge(symbol: "star.fill", text: compact ? nil : "Best", color: .yellow)
                }
                if analysis.analysisFailed {
                    badge(symbol: "exclamationmark.triangle", text: nil, color: LuttyTheme.secondary)
                        .help(analysis.failureReason ?? "This file couldn't be analyzed.")
                } else if let first = analysis.issues.first {
                    let extra = analysis.issues.count - 1
                    badge(symbol: "exclamationmark.triangle.fill",
                          text: compact ? nil : first.title + (extra > 0 ? " +\(extra)" : ""), color: .orange)
                        .help(analysis.issues.map(\.title).joined(separator: ", "))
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
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(.black.opacity(0.7), in: Capsule())
    }

    static func description(_ analysis: CullAnalysis, isBest: Bool) -> String {
        if analysis.analysisFailed { return "Couldn't be analyzed" }
        var parts = ["Score \(CullBrowsing.displayScore(analysis))"]
        if isBest { parts.append("best in group") }
        parts += analysis.issues.map(\.title)
        return parts.joined(separator: ", ")
    }
}
