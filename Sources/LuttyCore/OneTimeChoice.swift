import Foundation

/// A choice another page made for the person, for one use: "Export 12…" in Cull sets Export to five-star files, and
/// afterwards Export goes back to what the person had chosen themselves.
public struct OneTimeChoice<Value: Equatable>: Equatable {
    /// The value to go back to.
    public let previous: Value
    /// The value in use for now.
    public let temporary: Value

    /// Starts one, or keeps the first `previous` when a second hand-off follows the first. Nil when the person's own
    /// choice is already `temporary`, so there is nothing to go back to.
    public static func starting(_ temporary: Value, over current: Value, active: Self?) -> Self? {
        let previous = active.map { $0.temporary == current ? $0.previous : current } ?? current
        return previous == temporary ? nil : Self(previous: previous, temporary: temporary)
    }

    /// What to restore, or nil when the person has since chosen something else.
    public func restored(over current: Value) -> Value? {
        current == temporary ? previous : nil
    }
}

extension OneTimeChoice: Sendable where Value: Sendable {}
