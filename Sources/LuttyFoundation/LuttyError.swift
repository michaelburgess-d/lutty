import Foundation

/// Standard user-facing domain error shared across Lutty's foundation, core kernel, and feature plugins.
public enum LuttyError: LocalizedError, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}
