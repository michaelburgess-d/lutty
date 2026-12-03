import SwiftUI

extension View {
    func sliderReset<Value: Equatable>(_ title: String, value: Binding<Value>, to defaultValue: Value,
                                        isAtDefault: Bool? = nil,
                                        onReset: (() -> Void)? = nil) -> some View {
        HStack(spacing: 4) {
            self
            Button {
                value.wrappedValue = defaultValue
                onReset?()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 17, height: 19)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
            .accessibilityLabel("Reset " + title)
            .help("Reset " + title)
            .disabled(isAtDefault ?? (value.wrappedValue == defaultValue))
        }
    }
}
