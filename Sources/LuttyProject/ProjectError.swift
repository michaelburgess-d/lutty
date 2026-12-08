import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Typed errors thrown while validating, opening, locking, or persisting a `.luttyproj` package.
public enum ProjectError: LocalizedError, Equatable, Sendable {
    case invalidPackage(String)
    case unsupportedSchemaVersion(found: Int, maxSupported: Int)
    case unsupportedCapabilities([String])
    case projectLocked(String)
    case symlinkRejected(String)
    case corruptFile(name: String, detail: String)
    case kindMismatch(expected: ProjectKind, actual: ProjectKind)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPackage(let reason):
            return "The project package is invalid: \(reason)"
        case .unsupportedSchemaVersion(let found, let maxSupported):
            if found > maxSupported {
                return "This project uses format version \(found), which requires a newer version of Lutty (this version supports up to version \(maxSupported))."
            }
            return "This project uses unsupported format version \(found) (supported up to version \(maxSupported))."
        case .unsupportedCapabilities(let capabilities):
            let list = capabilities.sorted().joined(separator: ", ")
            return "This project requires features not supported by this version of Lutty (\(list))."
        case .projectLocked(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "This project is currently open in another Lutty window or process."
            }
            return "This project is currently open in another Lutty window or process (\(trimmed))."
        case .symlinkRejected(let path):
            return "Refusing to access symbolic link at '\(path)'."
        case .corruptFile(let name, let detail):
            return "The project file '\(name)' could not be read safely: \(detail)"
        case .kindMismatch(let expected, let actual):
            return "Expected a \(expected.displayName) project, but found a \(actual.displayName) project."
        case .ioFailed(let detail):
            return "Project storage operation failed: \(detail)"
        }
    }
}
