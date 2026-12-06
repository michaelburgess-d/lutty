import SwiftUI

// Plan 65 UX-204 / UXP-14 & Plan 100: shared empty, error, stale, notice banner and status pill forms.
// Every section that can be empty, fail, warn, or go out of date renders one of these instead of bespoke copy,
// so wording, semantic tint and remedy placement match everywhere.

/// Unified compact status pill or badge used across trays, headers, lists, and inspectors (Plan 100).
struct LuttyStatusPill: View {
    enum Style: Sendable {
        case badge
        case capsule
    }

    let text: String
    var icon: String? = nil
    var tint: Color = LuttyTheme.accent
    var count: Int? = nil
    var style: Style = .badge

    init(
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

    init(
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

    var body: some View {
        HStack(spacing: 4) {
            if let icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .accessibilityHidden(true)
            }
            if !displayText.isEmpty {
                Text(displayText)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, style == .capsule ? 8 : 6)
        .padding(.vertical, 2.5)
        .background {
            switch style {
            case .badge:
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(tint.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(tint.opacity(0.45), lineWidth: 1)
                    )
            case .capsule:
                Capsule()
                    .fill(tint.opacity(0.14))
                    .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 1))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

typealias LuttyPill = LuttyStatusPill

/// Semantic severity for inline banners (`LuttyBanner` / `LuttyInlineNotice`).
enum LuttyNoticeSeverity: Sendable {
    case info
    case warning
    case error

    @MainActor
    var tint: Color {
        switch self {
        case .info: LuttyTheme.accent
        case .warning: LuttyTheme.warning
        case .error: LuttyTheme.error
        }
    }

    var defaultSystemImage: String {
        switch self {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

/// Shared inline notice banner with semantic tint, optional action button, and optional dismiss button (Plan 100).
struct LuttyBanner: View {
    let severity: LuttyNoticeSeverity
    var title: String? = nil
    let message: String
    var systemImage: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var dismissAction: (() -> Void)? = nil

    init(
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

    var body: some View {
        let tint = severity.tint
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Image(systemName: systemImage ?? severity.defaultSystemImage)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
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

                if let dismissAction {
                    Spacer(minLength: 4)
                    Button(action: dismissAction) {
                        Image(systemName: "xmark")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                    .optionTooltip("Dismiss", detail: "Dismiss this notice.")
                }
            }

            if let actionTitle, !actionTitle.isEmpty, let action {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    Button(actionTitle, action: action)
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .font(LuttyTheme.captionFont.weight(.medium))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(tint.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                )
        }
        .accessibilityElement(children: .contain)
    }
}

typealias LuttyInlineNotice = LuttyBanner

/// What belongs here, and the first action that fills it. Use for empty lanes, lists and sections.
struct LuttyEmptyState<Actions: View>: View {
    let message: String
    var title: String?
    var systemImage: String? = "info.circle"
    @ViewBuilder var actions: () -> Actions

    init(_ message: String, title: String? = nil, systemImage: String? = "info.circle",
         @ViewBuilder actions: @escaping () -> Actions) {
        self.message = message
        self.title = title
        self.systemImage = systemImage
        self.actions = actions
    }

    var body: some View {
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
    init(_ message: String, title: String? = nil, systemImage: String? = "info.circle") {
        self.init(message, title: title, systemImage: systemImage) { EmptyView() }
    }
}

/// One consistent failure form: warning glyph, plain-language cause, and at least one remedy button.
/// Pass the remedies as `actions`; the `EmptyView` form exists only where the remedy is a neighbouring
/// control named in the message (for example an adjacent slider), never as a dead end.
struct LuttyErrorBanner<Actions: View>: View {
    let message: String
    var systemImage: String = "exclamationmark.triangle.fill"
    @ViewBuilder var actions: () -> Actions

    init(_ message: String, systemImage: String = "exclamationmark.triangle.fill",
         @ViewBuilder actions: @escaping () -> Actions) {
        self.message = message
        self.systemImage = systemImage
        self.actions = actions
    }

    var body: some View {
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

            HStack(spacing: LuttyTheme.rowSpacing) {
                actions()
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(tint.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                )
        }
        .accessibilityElement(children: .contain)
    }
}

extension LuttyErrorBanner where Actions == EmptyView {
    init(_ message: String, systemImage: String = "exclamationmark.triangle.fill") {
        self.init(message, systemImage: systemImage) { EmptyView() }
    }
}

/// The stale form: amber dot and glyph (so colour never carries the meaning alone), "Needs update",
/// what changed, and one explicit refresh action. Nothing refreshes until the person asks.
struct LuttyStaleBanner: View {
    let message: String
    let actionTitle: String
    var actionDetail: String?
    let action: () -> Void
    var secondaryTitle: String?
    var secondaryDetail: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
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

            HStack(spacing: LuttyTheme.rowSpacing) {
                Button {
                    action()
                } label: {
                    Label(actionTitle, systemImage: "arrow.clockwise")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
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
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(tint.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                )
        }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// An `optionTooltip` only when the caller has a detail worth showing.
    @ViewBuilder
    func luttyBannerTooltip(_ title: String, detail: String?) -> some View {
        if let detail {
            optionTooltip(title, detail: detail)
        } else {
            self
        }
    }
}
