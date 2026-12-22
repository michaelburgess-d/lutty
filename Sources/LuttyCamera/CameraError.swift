import Foundation

public enum CameraError: LocalizedError, Equatable, Sendable {
    case notFound
    case inUse
    case unsupported(String)
    case disconnected
    case timedOut(String)
    case refused(String, UInt16)
    /// The setting exists but the camera will not take a value for it now.
    case unavailable(String, String)
    case notAllowed(setting: String, value: String, allowed: [String])
    /// The camera answered OK and kept its old value.
    case ignored(setting: String, wanted: String, actual: String)
    case shutterDidNotFire(String)
    case recording(String)
    case card(String)
    case look(String)
    case slotOccupied(Int, String)
    case fileExists(String)
    case verification(String)
    case badReply(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .notFound:
            "No Sony camera found. Connect it by USB, switch it on and choose Remote Shooting (PC Remote)."
        case .inUse:
            "Another copy of Lutty is using the camera. Close it there first."
        case .unsupported(let reason): reason
        case .disconnected: "The camera was disconnected."
        case .timedOut(let step): "The camera did not answer in time (\(step))."
        case .refused(let step, let code): "The camera refused \(step) (\(String(format: "0x%04X", Int(code))))."
        case .unavailable(let setting, let hint): "The camera does not offer \(setting) now. \(hint)"
        case .notAllowed(let setting, let value, let allowed):
            "\(setting) cannot be \(value) now. "
                + (allowed.isEmpty ? "The camera lists no values." : "Choose from: \(allowed.joined(separator: ", ")).")
        case .ignored(let setting, let wanted, let actual):
            "The camera accepted \(setting) \(wanted) but stayed at \(actual)."
        case .shutterDidNotFire(let reason): "The camera did not take a photo. \(reason)"
        case .recording(let reason), .card(let reason), .look(let reason), .verification(let reason): reason
        case .slotOccupied(let slot, let name):
            "Look slot \(slot) holds \(name). Choose another slot or allow it to be replaced."
        case .fileExists(let name): "\(name) already exists."
        case .badReply(let reason): "The camera sent a reply Lutty cannot read. \(reason)"
        case .closed: "The camera session is closed."
        }
    }
}
