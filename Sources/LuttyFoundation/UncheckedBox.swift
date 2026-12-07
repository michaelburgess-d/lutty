import Foundation

/// Lightweight `@unchecked Sendable` wrapper for explicitly synchronized or ownership-transferred
/// non-`Sendable` values (e.g., `CMSampleBuffer`, `CVPixelBuffer`, `AVAssetWriter` handles).
package final class UncheckedBox<Value>: @unchecked Sendable {
    package let value: Value

    package init(_ value: Value) {
        self.value = value
    }
}
