import Combine
import Foundation

/// CLT-safe single-value `ObservableObject` box replacing `@State`
/// (Command Line Tools builds omit `SwiftUIMacros`).
@MainActor
final class ValueBox<Value>: ObservableObject {
    @Published var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Convenience alias for single-flag `ObservableObject` view state.
typealias BoolBox = ValueBox<Bool>

/// CLT-safe hover state replacing repeated private `@Published var isHovered = false` classes across `LuttyApp`.
@MainActor
final class LuttyHoverBox: ObservableObject {
    @Published var isHovered = false

    init(isHovered: Bool = false) {
        self.isHovered = isHovered
    }
}
