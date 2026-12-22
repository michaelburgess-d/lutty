import CryptoKit
import Foundation

/// What cameras still hold of Lutty's settings, and the values they had before. Give it to the next session with
/// `CameraSession.adopt`. It cannot be saved, because the cameras are only told apart within this process.
public struct UnrestoredSettings: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    private var journals: [CameraMark: SettingsJournal] = [:]

    public init() {}

    public var isEmpty: Bool { journals.isEmpty }

    /// Each setting with the value it had, such as "ISO: auto".
    public var descriptions: [String] { journals.values.flatMap(\.descriptions).sorted() }

    public var description: String { descriptions.joined(separator: ", ") }
    public var customMirror: Mirror { Mirror(self, unlabeledChildren: descriptions) }

    /// What is here already is older, so its values win.
    mutating func add(_ journal: SettingsJournal, of camera: CameraMark) {
        guard !journal.isEmpty else { return }
        journals[camera, default: SettingsJournal()].append(journal)
    }

    mutating func add(_ other: UnrestoredSettings) { other.journals.forEach { add($0.value, of: $0.key) } }

    mutating func take(_ camera: CameraMark) -> SettingsJournal { journals.removeValue(forKey: camera) ?? SettingsJournal() }
}

/// Tells two cameras apart while Lutty runs. It is a digest with a key that is made anew for each process, so the
/// serial number behind it cannot be read from it, and it means nothing anywhere else.
struct CameraMark: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    private static let key = SymmetricKey(size: .bits256)
    private let digest: Data

    init(model: String, serial: String) {
        digest = Data(HMAC<SHA256>.authenticationCode(for: Data("\(model)\n\(serial)".utf8), using: Self.key))
    }

    var description: String { "a camera" }
    var customMirror: Mirror { Mirror(self, children: []) }
}
