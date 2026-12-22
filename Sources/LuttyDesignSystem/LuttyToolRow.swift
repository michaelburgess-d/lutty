import LuttyCore
import SwiftUI

// The one pattern for a row of timeline tools: clip, reel and composite timelines all use it.
//
//     LuttyToolRow {
//         LuttyToolGroup("Cutting") {
//             LuttyToolButton("Split", title: "Split at Playhead", systemImage: "scissors",
//                             detail: "Add a cut at the playhead.", shortcut: .split,
//                             unavailable: canSplit ? nil : "Move the playhead inside the clip to add a cut.",
//                             action: split)
//         }
//         LuttyToolGroup("Adding") { … }
//     }
//
// Buttons are 28 pt high. Labels go when the row is narrow, `.extra` tools first, and the icons, spoken names and
// tooltips stay. A tool that can't run says why, instead of only looking grey.

/// How many of a row's tools show their name.
package enum LuttyToolLabels: Int, CaseIterable, Comparable, Sendable {
    case none, main, all

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Whether a tool keeps its label when the row can't show them all.
package enum LuttyToolRank: Sendable {
    /// Used all the time: the label goes last.
    case main
    /// The label goes first.
    case extra
    /// An icon everyone knows, such as zoom: no label at any width.
    case never

    package func showsLabel(at labels: LuttyToolLabels) -> Bool {
        switch self {
        case .main: labels >= .main
        case .extra: labels == .all
        case .never: false
        }
    }
}

private struct LuttyToolLabelsKey: EnvironmentKey {
    static let defaultValue = LuttyToolLabels.all
}

extension EnvironmentValues {
    package var luttyToolLabels: LuttyToolLabels {
        get { self[LuttyToolLabelsKey.self] }
        set { self[LuttyToolLabelsKey.self] = newValue }
    }
}

extension View {
    /// Sets the labels for a tool row that sits inside another row's `ViewThatFits`. `LuttyToolRow` picks them itself.
    package func luttyToolLabels(_ labels: LuttyToolLabels) -> some View {
        environment(\.luttyToolLabels, labels)
    }
}

/// Groups of tools that show as many labels as there is room for.
package struct LuttyToolRow<Content: View>: View {
    private let content: Content

    package init(@ViewBuilder _ content: () -> Content) {
        self.content = content()
    }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            row(.all)
            row(.main)
            row(.none)
        }
    }

    private func row(_ labels: LuttyToolLabels) -> some View {
        HStack(spacing: LuttyToolMetrics.groupSpacing) { content }
            .fixedSize()
            .luttyToolLabels(labels)
    }
}

package enum LuttyToolMetrics {
    package nonisolated static let height: CGFloat = 28
    package nonisolated static let groupSpacing: CGFloat = 10
}

/// Tools that belong together, on one quiet surface so the groups read apart without divider lines.
package struct LuttyToolGroup<Content: View>: View {
    private let label: String
    private let content: Content

    /// `label` is the group's spoken name, such as "Cutting".
    package init(_ label: String, @ViewBuilder _ content: () -> Content) {
        self.label = label
        self.content = content()
    }

    package var body: some View {
        HStack(spacing: 1) { content }
            .background(LuttyTheme.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }
}

/// One tool: an icon, and its short name while there is room.
package struct LuttyToolButton: View {
    private let name: String
    private let title: String
    private let systemImage: String
    private let detail: String
    private let shortcut: ShortcutAction?
    private let rank: LuttyToolRank
    private let isOn: Bool?
    private let unavailable: String?
    private let action: () -> Void

    @Environment(\.luttyToolLabels) private var labels
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var hover = LuttyHoverBox()

    /// - Parameters:
    ///   - name: the visible label, one word if possible: "Split".
    ///   - title: the full name, spoken and in the tooltip: "Split at Playhead". Defaults to `name`.
    ///   - isOn: for a tool that switches something on and off. Nil for one that acts once.
    ///   - unavailable: why it can't run now and what to do about it. Nil when it can.
    package init(
        _ name: String,
        title: String? = nil,
        systemImage: String,
        detail: String = "",
        shortcut: ShortcutAction? = nil,
        rank: LuttyToolRank = .main,
        isOn: Bool? = nil,
        unavailable: String? = nil,
        action: @escaping () -> Void
    ) {
        self.name = name
        self.title = title ?? name
        self.systemImage = systemImage
        self.detail = detail
        self.shortcut = shortcut
        self.rank = rank
        self.isOn = isOn
        self.unavailable = unavailable
        self.action = action
    }

    package var body: some View {
        let showsLabel = rank.showsLabel(at: labels)
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(LuttyTheme.iconSmallFont)
                    .accessibilityHidden(true)
                if showsLabel {
                    Text(name)
                        .font(LuttyTheme.secondaryFont)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isOn == true ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, showsLabel ? 8 : 0)
            .frame(minWidth: LuttyToolMetrics.height, minHeight: LuttyToolMetrics.height)
            .background {
                if isOn == true {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.accent.opacity(0.18))
                } else if hover.isHovered && isEnabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.raised)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .luttyDisabledLook(enabled: isEnabled)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(isOn.map { $0 ? "On" : "Off" } ?? "")
        .optionTooltip(title, detail: detail, action: shortcut)
        .luttyDisabled(reason: unavailable, title: title)
    }
}
