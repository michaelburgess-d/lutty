import SwiftUI

// Plan 65 UX-204 / UXP-14: the shared empty, error and stale forms. Every section that can be empty, fail, or
// go out of date renders one of these instead of bespoke copy, so wording, colour and remedy placement match
// everywhere. An error always offers a remedy (never a dead end); a stale notice is an amber dot plus a glyph
// plus "Needs update" plus one explicit refresh action, and never recomputes past edits silently.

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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(Color.orange)
                    .accessibilityHidden(true)
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(message)

            HStack(spacing: 8) {
                actions()
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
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
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.orange)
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

            HStack(spacing: 8) {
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
                .fill(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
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
