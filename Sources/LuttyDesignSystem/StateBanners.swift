import AppKit
import SwiftUI

// Plan 65 UX-204 / UXP-14 & Plan 100: shared empty, error, stale, notice banner and status pill forms.
// Every section that can be empty, fail, warn, or go out of date renders one of these instead of bespoke copy,
// so wording, semantic tint and remedy placement match everywhere.

/// Unified compact status pill or badge used across trays, headers, lists, and inspectors (Plan 100). The words are
/// `primary` and the tint is on the icon and fill, so every tint stays readable.
package struct LuttyStatusPill: View {
    package enum Style: Sendable {
        case badge
        case capsule
    }

    package let text: String
    package var icon: String? = nil
    package var tint: Color = LuttyTheme.accent
    package var count: Int? = nil
    package var style: Style = .badge

    package init(
        _ text: String,
        icon: String? = nil,
        tint: Color = LuttyTheme.accent,
        count: Int? = nil,
        style: Style = .badge
    ) {
        self.text = text
        self.icon = icon
        self.tint = tint
        self.count = count
        self.style = style
    }

    package init(
        text: String,
        icon: String? = nil,
        tint: Color = LuttyTheme.accent,
        count: Int? = nil,
        style: Style = .badge
    ) {
        self.init(text, icon: icon, tint: tint, count: count, style: style)
    }

    private var displayText: String {
        if let count {
            return text.isEmpty ? "\(count)" : "\(text) \(count)"
        }
        return text
    }

    package var body: some View {
        HStack(spacing: 4) {
            if let icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            if !displayText.isEmpty {
                Text(displayText)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, style == .capsule ? 8 : 6)
        .padding(.vertical, 2.5)
        .background {
            switch style {
            case .badge:
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(tint.opacity(0.14))
            case .capsule:
                Capsule()
                    .fill(tint.opacity(0.14))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

package typealias LuttyPill = LuttyStatusPill

/// Semantic severity for inline banners (`LuttyBanner`).
package enum LuttyNoticeSeverity: Sendable {
    case info
    case warning
    case error

    @MainActor
    package var tint: Color {
        switch self {
        case .info: LuttyTheme.accent
        case .warning: LuttyTheme.warning
        case .error: LuttyTheme.error
        }
    }

    package var defaultSystemImage: String {
        switch self {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

/// Shared inline notice banner with semantic tint, optional action button, and optional dismiss button (Plan 100).
package struct LuttyBanner: View {
    package let severity: LuttyNoticeSeverity
    package var title: String? = nil
    package let message: String
    package var systemImage: String? = nil
    package var actionTitle: String? = nil
    package var action: (() -> Void)? = nil
    package var dismissAction: (() -> Void)? = nil

    package init(
        severity: LuttyNoticeSeverity = .info,
        title: String? = nil,
        message: String,
        systemImage: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        dismissAction: (() -> Void)? = nil
    ) {
        self.severity = severity
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.action = action
        self.dismissAction = dismissAction
    }

    package var body: some View {
        let tint = severity.tint
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: systemImage ?? severity.defaultSystemImage)
                .font(LuttyTheme.iconMediumFont)
                .foregroundStyle(tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(title == nil ? LuttyTheme.primary : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 6)

            if let actionTitle, !actionTitle.isEmpty, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .fixedSize()
            }

            if let dismissAction {
                LuttyCloseButton(label: "Dismiss", detail: "Hide this notice.", action: dismissAction)
            }
        }
        .modifier(LuttyBannerSurface(tint: tint))
        .modifier(LuttyBannerAnnouncement(
            message: [title, message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". "),
            severity: severity
        ))
    }
}

/// The one banner look: a quiet surface with a 3 pt bar in the severity's colour.
private struct LuttyBannerSurface: ViewModifier {
    let tint: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius + 2)
        content
            .padding(.vertical, 10)
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack(alignment: .leading) {
                    shape.fill(LuttyTheme.surface)
                    Rectangle()
                        .fill(tint)
                        .frame(width: 3)
                }
                .clipShape(shape)
            }
            .accessibilityElement(children: .contain)
    }
}

/// Speaks a warning or failure when its banner appears. Later changes to its words stay quiet, because some banners
/// count progress in them. Information is never announced: it would talk over the person.
private struct LuttyBannerAnnouncement: ViewModifier {
    let message: String
    let severity: LuttyNoticeSeverity

    func body(content: Content) -> some View {
        content.onAppear {
            switch severity {
            case .info: break
            case .warning: luttyAnnounce("Warning: \(message)")
            case .error: luttyAnnounce("Problem: \(message)", urgent: true)
            }
        }
    }
}

/// What belongs here, and the first action that fills it. Use for empty lanes, lists and sections.
package struct LuttyEmptyState<Actions: View>: View {
    package let message: String
    package var title: String?
    package var systemImage: String? = "info.circle"
    @ViewBuilder package var actions: () -> Actions

    package init(_ message: String, title: String? = nil, systemImage: String? = "info.circle",
         @ViewBuilder actions: @escaping () -> Actions) {
        self.message = message
        self.title = title
        self.systemImage = systemImage
        self.actions = actions
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let title {
                        Text(title)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            actions()
        }
        .accessibilityElement(children: .contain)
    }
}

extension LuttyEmptyState where Actions == EmptyView {
    package init(_ message: String, title: String? = nil, systemImage: String? = "info.circle") {
        self.init(message, title: title, systemImage: systemImage) { EmptyView() }
    }
}

/// One consistent failure form: warning glyph, plain-language cause, and at least one remedy button.
/// Pass the remedies as `actions`; the `EmptyView` form exists only where the remedy is a neighbouring
/// control named in the message (for example an adjacent slider), never as a dead end.
package struct LuttyErrorBanner<Actions: View>: View {
    package let message: String
    package var systemImage: String = "exclamationmark.triangle.fill"
    /// Shows a dismiss button. Leave it out only while the problem still blocks the person and clears itself.
    package var dismissAction: (() -> Void)? = nil
    @ViewBuilder package var actions: () -> Actions

    package init(_ message: String, systemImage: String = "exclamationmark.triangle.fill",
         dismissAction: (() -> Void)? = nil,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.message = message
        self.systemImage = systemImage
        self.dismissAction = dismissAction
        self.actions = actions
    }

    package var body: some View {
        let tint = LuttyTheme.error
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(message)
            .luttyBannerDismiss(dismissAction)

            HStack(spacing: LuttyTheme.rowSpacing) {
                actions()
                Spacer(minLength: 0)
            }
        }
        .modifier(LuttyBannerSurface(tint: tint))
        .modifier(LuttyBannerAnnouncement(message: message, severity: .error))
    }
}

extension LuttyErrorBanner where Actions == EmptyView {
    package init(_ message: String, systemImage: String = "exclamationmark.triangle.fill",
                 dismissAction: (() -> Void)? = nil) {
        self.init(message, systemImage: systemImage, dismissAction: dismissAction) { EmptyView() }
    }
}

/// The stale form: amber dot and glyph (so colour never carries the meaning alone), "Needs update",
/// what changed, and one explicit refresh action. Nothing refreshes until the person asks.
package struct LuttyStaleBanner: View {
    package let message: String
    package let actionTitle: String
    package var actionDetail: String?
    package let action: () -> Void
    package var secondaryTitle: String?
    package var secondaryDetail: String?
    package var secondaryAction: (() -> Void)?
    /// Shows a dismiss button, which hides the notice without updating anything.
    package var dismissAction: (() -> Void)?

    package var body: some View {
        let tint = LuttyTheme.warning
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text("Needs update")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                }
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Needs update: \(message)")
            .luttyBannerDismiss(dismissAction)

            HStack(spacing: LuttyTheme.rowSpacing) {
                Button {
                    action()
                } label: {
                    Label(actionTitle, systemImage: "arrow.clockwise")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel(actionTitle)
                .luttyBannerTooltip(actionTitle, detail: actionDetail)

                if let secondaryTitle, let secondaryAction {
                    Button {
                        secondaryAction()
                    } label: {
                        Text(secondaryTitle)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .accessibilityLabel(secondaryTitle)
                    .luttyBannerTooltip(secondaryTitle, detail: secondaryDetail)
                }
                Spacer(minLength: 0)
            }
        }
        .modifier(LuttyBannerSurface(tint: tint))
        .modifier(LuttyBannerAnnouncement(message: "Needs update. \(message)", severity: .warning))
    }

    package init(
        message: String,
        actionTitle: String,
        actionDetail: String? = nil,
        action: @escaping () -> Void,
        secondaryTitle: String? = nil,
        secondaryDetail: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        dismissAction: (() -> Void)? = nil
    ) {
        self.message = message
        self.actionTitle = actionTitle
        self.actionDetail = actionDetail
        self.action = action
        self.secondaryTitle = secondaryTitle
        self.secondaryDetail = secondaryDetail
        self.secondaryAction = secondaryAction
        self.dismissAction = dismissAction
    }
}

extension View {
    /// Puts a dismiss button after a banner's words, when it can be dismissed.
    @ViewBuilder
    fileprivate func luttyBannerDismiss(_ action: (() -> Void)?) -> some View {
        if let action {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                self
                Spacer(minLength: 0)
                LuttyCloseButton(label: "Dismiss", detail: "Hide this notice.", action: action)
            }
        } else {
            self
        }
    }

    /// An `optionTooltip` only when the caller has a detail worth showing.
    @ViewBuilder
    package func luttyBannerTooltip(_ title: String, detail: String?) -> some View {
        if let detail {
            optionTooltip(title, detail: detail)
        } else {
            self
        }
    }
}
