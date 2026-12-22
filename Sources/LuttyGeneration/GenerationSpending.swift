import Foundation

/// Dollar amounts as a person reads them: two decimals, never a long fraction, and never rounded in a way that
/// understates what something can cost.
public enum GenerationMoney {
    public enum Rounding: Sendable {
        case nearest
        /// For a maximum: "up to $0.42" must never be less than the real maximum.
        case up
        /// For money left: "$1.23 left" must never be more than is really there.
        case down
    }

    public static let cent = Decimal(sign: .plus, exponent: -2, significand: 1)

    /// "$3.20", or "less than $0.01" for a smaller amount. A rounded-up maximum below one cent reads "$0.01".
    public static func text(_ amount: Decimal, rounding: Rounding = .nearest, locale: Locale = .autoupdatingCurrent) -> String {
        if amount > 0, amount < cent, rounding != .up { return "less than \(plain(cent, locale: locale))" }
        return plain(rounded(amount, rounding), locale: locale)
    }

    /// Every published decimal, for Details and tooltips.
    public static func exact(_ amount: Decimal, locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2 ... 8)).locale(locale))
    }

    static func rounded(_ amount: Decimal, _ rounding: Rounding) -> Decimal {
        var source = amount, result = Decimal.zero
        let mode: NSDecimalNumber.RoundingMode = switch rounding {
        case .nearest: .plain
        case .up: .up
        case .down: .down
        }
        NSDecimalRound(&result, &source, 2, mode)
        return result
    }

    private static func plain(_ amount: Decimal, locale: Locale) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2)).locale(locale))
    }
}

extension GenerationBudget {
    /// The monthly limit Cloud AI starts with when someone connects a key for the first time. They can change it or
    /// choose No limit (DECISIONS §5).
    public static let suggestedMonthlyUSD: Decimal = 20

    /// "in the last 30 days": the limit counts a rolling period, not a calendar month.
    public var periodText: String { periodDays == 1 ? "in the last day" : "in the last \(periodDays) days" }

    /// "Spent in the last 30 days from Lutty: $3.20 of $20.00", or without a limit just what was spent.
    public func spentText(_ spent: Decimal, locale: Locale = .autoupdatingCurrent) -> String {
        let amount = GenerationMoney.text(spent, rounding: .up, locale: locale)
        guard let periodUSD else { return "\(amount) \(periodText)" }
        return "\(amount) of \(GenerationMoney.text(periodUSD, rounding: .down, locale: locale)) \(periodText)"
    }

    /// What is left before the limit stops a new request. Nil without a limit.
    public func remainingUSD(afterSpending spent: Decimal) -> Decimal? { periodUSD.map { max(0, $0 - spent) } }

    /// Which limit a request would go over, if any. The ledger enforces the same rule when a request is sent.
    public func blocks(_ maximum: Decimal, spent: Decimal) -> LimitReached? {
        if let perJobUSD, maximum > perJobUSD { return .perRequest(perJobUSD) }
        if let periodUSD, spent + maximum > periodUSD { return .period(remaining: max(0, periodUSD - spent)) }
        return nil
    }

    public enum LimitReached: Equatable, Sendable {
        case perRequest(Decimal)
        case period(remaining: Decimal)

        public func message(locale: Locale = .autoupdatingCurrent) -> String {
            switch self {
            case let .perRequest(limit):
                "This could cost more than your limit of \(GenerationMoney.text(limit, rounding: .down, locale: locale)) for one request."
            case let .period(remaining):
                "This could cost more than the \(GenerationMoney.text(remaining, rounding: .down, locale: locale)) left in your spending limit."
            }
        }
    }
}

/// The spending limit as the key sheet shows it: a limit with an amount, or No limit.
public struct GenerationLimitChoice: Equatable, Sendable {
    public var limited: Bool
    public var amount: String

    /// Connecting for the first time starts with the suggested limit. An existing setup keeps exactly what it has: a
    /// person who connected without a limit still has none until they choose one.
    public init(budget: GenerationBudget, alreadyConnected: Bool) {
        limited = budget.periodUSD != nil || !alreadyConnected
        let start = budget.periodUSD ?? GenerationBudget.suggestedMonthlyUSD
        amount = start.formatted(Self.style)
    }

    /// The amount typed, or nil when it isn't a positive number of dollars.
    public var enteredUSD: Decimal? {
        guard let value = try? Decimal(amount.trimmingCharacters(in: .whitespaces), format: .number),
              value.isFinite, value > 0, value <= 100_000 else { return nil }
        return value
    }

    public var isValid: Bool { !limited || enteredUSD != nil }

    /// The budget to save: only the period limit changes. An unreadable amount never means No limit.
    public func applied(to budget: GenerationBudget) -> GenerationBudget {
        var result = budget
        result.periodUSD = limited ? enteredUSD ?? budget.periodUSD ?? GenerationBudget.suggestedMonthlyUSD : nil
        return result
    }

    /// What a save sends for the limit. Nil leaves a setup that was already connected as it is, so an untouched limit is
    /// never rewritten. A first connection always sends what the sheet showed. `alreadyConnected` is how things stood
    /// when the sheet opened: a failed attempt since then doesn't count.
    public func toSave(openedWith original: GenerationLimitChoice?, alreadyConnected: Bool) -> GenerationLimitChoice? {
        alreadyConnected && original == self ? nil : self
    }

    private static var style: Decimal.FormatStyle { .number.grouping(.never).precision(.fractionLength(0 ... 8)) }
}

/// What a request would roughly cost, from OpenRouter's published prices, before anything is sent.
public struct GenerationPriceHint: Sendable, Equatable {
    public enum Basis: Sendable, Equatable {
        /// The published price for these settings.
        case about
        /// The lowest of several published prices; quality or size decides the rest.
        case from
        /// Only a maximum is published.
        case upTo
    }

    public enum Unit: Sendable, Equatable {
        case image
        case clip(seconds: Int)
    }

    public let amountUSD: Decimal
    public let basis: Basis
    public let unit: Unit

    public init(amountUSD: Decimal, basis: Basis, unit: Unit) {
        self.amountUSD = amountUSD
        self.basis = basis
        self.unit = unit
    }

    public static let unknownText = "Price shown before you send"

    /// "from about $0.04 per image", "about $0.35 for 5 s", "up to $0.81 for 4 s" or "Free".
    public func text(locale: Locale = .autoupdatingCurrent) -> String {
        guard amountUSD > 0 else { return "Free" }
        let small = amountUSD < GenerationMoney.cent && basis != .upTo
        let amount = GenerationMoney.text(amountUSD, rounding: basis == .upTo ? .up : .nearest, locale: locale)
        let lead = switch basis {
        case .about: small ? "" : "about "
        case .from: small ? "from " : "from about "
        case .upTo: "up to "
        }
        return lead + amount + unitText
    }

    private var unitText: String {
        switch unit {
        case .image: " per image"
        case let .clip(seconds): " for \(seconds) s"
        }
    }

    /// Cheapest first; models without a published price keep their order at the end.
    public static func sorted(_ models: [GenerationModel], by hints: [String: GenerationPriceHint]) -> [GenerationModel] {
        models.enumerated().sorted { left, right in
            switch (hints[left.element.id]?.amountUSD, hints[right.element.id]?.amountUSD) {
            case let (first?, second?): first == second ? left.offset < right.offset : first < second
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): left.offset < right.offset
            }
        }.map(\.element)
    }
}

extension GenerationModel {
    /// What a model tile shows: the whole name with its version, so two versions never look the same, then what the
    /// maker's name for it means, and who makes it.
    public var tileText: (title: String, subtitle: String) {
        let parts = name.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let maker = parts.count == 2 ? parts[0] : ""
        let label = parts.last.flatMap { $0.isEmpty ? nil : $0 } ?? id
        return (label, [Self.trait(of: label), maker].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// Plain words for the size names makers use. A name that already says "Fast" needs none.
    static func trait(of label: String) -> String? {
        let words = Set(label.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["flash", "turbo", "schnell"]) { return "Fast" }
        if !words.isDisjoint(with: ["mini", "lite", "nano", "small"]) { return "Smaller, simpler" }
        if !words.isDisjoint(with: ["pro", "max", "ultra"]) { return "More detailed" }
        return nil
    }
}
