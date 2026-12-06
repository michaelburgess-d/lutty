import Foundation

/// Single-source-of-truth availability state for a control, menu item, or command (`UX-010`, `UXP-9`).
///
/// Both `isEnabled` and `disabledReason` are derived from the same predicate so buttons, inline captions,
/// menu help tags, tooltips, and Command Palette disabled rows cannot drift. When disabled,
/// `disabledReason` is always a non-empty plain-English explanation (following `"<Item> — <what to do first>"`
/// where applicable).
public struct ActionAvailability: Equatable, Hashable, Sendable {
    /// Em-dash separator used by `"<Item> — <what to do first>"` and group headers.
    public static let reasonSeparator = " — "

    /// Fallback reason used only when a caller supplies an empty disabled reason.
    public static let fallbackReason = "Unavailable"

    /// Whether the action can currently run.
    public let isEnabled: Bool

    /// Plain-English explanation of why the action is unavailable, or `nil` when `isEnabled` is `true`.
    /// Guaranteed non-empty whenever `isEnabled` is `false`.
    public let disabledReason: String?

    /// Convenience inverse of `isEnabled`.
    public var isDisabled: Bool { !isEnabled }

    private init(isEnabled: Bool, disabledReason: String?) {
        self.isEnabled = isEnabled
        self.disabledReason = disabledReason
    }

    /// An enabled action with no disabled reason.
    public static let enabled = ActionAvailability(isEnabled: true, disabledReason: nil)

    /// A disabled action with a guaranteed non-empty reason.
    public static func disabled(_ reason: String) -> ActionAvailability {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return ActionAvailability(
            isEnabled: false,
            disabledReason: trimmed.isEmpty ? Self.fallbackReason : trimmed
        )
    }

    /// A disabled action formatted with the canonical `"<Item> — <what to do first>"` wording (`UX-010`).
    public static func disabled(item: String, requirement: String) -> ActionAvailability {
        .disabled(Self.reason(item: item, requirement: requirement))
    }

    /// Evaluates one boolean predicate into `(isEnabled, disabledReason)`.
    public static func when(
        _ condition: Bool,
        disabledReason: @autoclosure () -> String
    ) -> ActionAvailability {
        condition ? .enabled : .disabled(disabledReason())
    }

    /// Evaluates one boolean predicate into `(isEnabled, disabledReason)` using `"<Item> — <what to do first>"`.
    public static func when(
        _ condition: Bool,
        item: String,
        requirement: @autoclosure () -> String
    ) -> ActionAvailability {
        condition ? .enabled : .disabled(item: item, requirement: requirement())
    }

    /// Bridges an optional blocker string (`nil` = enabled, non-empty = disabled) into `ActionAvailability`.
    public static func from(disabledReason: String?) -> ActionAvailability {
        guard let reason = disabledReason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else {
            return .enabled
        }
        return ActionAvailability(isEnabled: false, disabledReason: reason)
    }

    /// Returns the first disabled check in priority order, or `.enabled` when all checks pass.
    public static func firstBlocker(_ checks: [ActionAvailability]) -> ActionAvailability {
        checks.first(where: \.isDisabled) ?? .enabled
    }

    // MARK: - Pure string helpers (`UXP-9`, `UX-010`)

    /// Formats the canonical disabled-reason grammar: `"<Item> — <what to do first>"`.
    ///
    /// Example: `ActionAvailability.reason(item: "Paste Edits", requirement: "copy edits first")`
    /// returns `"Paste Edits — copy edits first"`.
    public static func reason(item: String, requirement: String) -> String {
        let trimmedItem = item.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRequirement = requirement.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (trimmedItem.isEmpty, trimmedRequirement.isEmpty) {
        case (false, false):
            return "\(trimmedItem)\(reasonSeparator)\(trimmedRequirement)"
        case (false, true):
            return trimmedItem
        case (true, false):
            return trimmedRequirement
        case (true, true):
            return fallbackReason
        }
    }

    /// Formats the inline parenthetical form: `"<Label> (<reason>)"` (`UXP-9`).
    ///
    /// Example: `ActionAvailability.inlineParenthetical(label: "Keep Only Moments", reason: "no moments yet")`
    /// returns `"Keep Only Moments (no moments yet)"`.
    public static func inlineParenthetical(label: String, reason: String) -> String {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReason.isEmpty else { return trimmedLabel }
        guard !trimmedLabel.isEmpty else { return "(\(trimmedReason))" }
        return "\(trimmedLabel) (\(trimmedReason))"
    }

    /// Formats a single unselectable group-header line when one cause blocks an entire group (`UXP-9`, `UX-010`).
    ///
    /// Examples:
    /// - `groupHeader(state: "No moments yet", guidance: "Find Moments analyses sound and motion")`
    ///   -> `"No moments yet — Find Moments analyses sound and motion"`
    /// - `groupHeader(state: "No audio track")`
    ///   -> `"No audio track"`
    public static func groupHeader(state: String, guidance: String? = nil) -> String {
        let trimmedState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGuidance = guidance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (trimmedState.isEmpty, trimmedGuidance.isEmpty) {
        case (false, false):
            return "\(trimmedState)\(reasonSeparator)\(trimmedGuidance)"
        case (false, true):
            return trimmedState
        case (true, false):
            return trimmedGuidance
        case (true, true):
            return fallbackReason
        }
    }

    /// Renders this availability inline beside `label`.
    ///
    /// When enabled, returns `label` unchanged. When disabled, appends `shortReason` (or, if omitted, the
    /// requirement clause after `" — "` when `disabledReason` follows `"<Item> — <requirement>"`, otherwise
    /// `disabledReason`) in parentheses: `"Keep Only Moments (no moments yet)"`.
    public func inlineLabel(_ label: String, shortReason: String? = nil) -> String {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reason = disabledReason else { return trimmedLabel }
        let trimmedShort = shortReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parenthetical: String
        if !trimmedShort.isEmpty {
            parenthetical = trimmedShort
        } else if let range = reason.range(of: Self.reasonSeparator) {
            let suffix = reason[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            parenthetical = suffix.isEmpty ? reason : suffix
        } else {
            parenthetical = reason
        }
        return Self.inlineParenthetical(label: trimmedLabel, reason: parenthetical)
    }

    /// Formats a group header from this availability when disabled, or `nil` when enabled.
    ///
    /// When `guidance` is given and `disabledReason` does not already include `" — "`, joins them with `" — "`.
    public func groupHeader(guidance: String? = nil) -> String? {
        guard let reason = disabledReason else { return nil }
        let trimmedGuidance = guidance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedGuidance.isEmpty else { return reason }
        if reason.contains(Self.reasonSeparator) {
            return reason
        }
        return Self.groupHeader(state: reason, guidance: trimmedGuidance)
    }

    /// Help tag for a menu item (`nil` when enabled, full `disabledReason` when disabled).
    public var menuHelpTag: String? { disabledReason }

    /// Tooltip body that prefers `disabledReason` when disabled and falls back to `enabledDetail` when enabled.
    public func tooltip(whenEnabled enabledDetail: String) -> String {
        disabledReason ?? enabledDetail
    }

    /// Hide-or-disable menu rule (`UXP-9`): never display an empty menu or a menu whose only item is disabled.
    public static func shouldShowMenu(items: [ActionAvailability]) -> Bool {
        if items.isEmpty { return false }
        if items.count == 1 && items[0].isDisabled { return false }
        return true
    }
}

/// Hide-or-disable presentation policy for unavailable controls and groups (`O-20`, `UXP-9`, `UX-010`).
public enum UnavailablePresentation: Equatable, Hashable, Sendable {
    /// Keep the control visible and disabled with its reason (e.g. Stabilisation on a still: `"Video only"`).
    case disableInPlace(reason: String)
    /// Replace an entire group whose target object does not exist with one explanatory line (e.g. `"No audio track"`).
    case replaceGroup(message: String)
}
