import Combine
import Foundation

/// CLT-safe single-value `ObservableObject` box replacing `@State`
/// (Command Line Tools builds omit `SwiftUIMacros`).
@MainActor
package final class ValueBox<Value>: ObservableObject {
    @Published package var value: Value

    package init(_ value: Value) {
        self.value = value
    }
}

/// Convenience alias for single-flag `ObservableObject` view state.
package typealias BoolBox = ValueBox<Bool>

/// CLT-safe hover state replacing repeated private `@Published var isHovered = false` classes across `LuttyApp`.
@MainActor
package final class LuttyHoverBox: ObservableObject {
    @Published package var isHovered = false

    package init(isHovered: Bool = false) {
        self.isHovered = isHovered
    }
}
