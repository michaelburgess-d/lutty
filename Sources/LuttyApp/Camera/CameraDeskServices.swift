import AppKit
import CoreImage
import Foundation
import LuttyCamera
import LuttyCore

/// Everything the desk reaches outside itself. The real parts come from LuttyCamera and LuttyCore. A simulated set
/// drives the same desk for screenshots and trials without a camera.
struct CameraDeskServices: Sendable {
    var watcher: any CameraWatching
    var history: any RollHistory
    var marks: any RollMarks
    var makeSession: @Sendable () async -> CameraSession
    var remoteRoll: @Sendable (CameraSession) -> any CameraRoll
    var cardRoll: @Sendable ([URL]) -> any CameraRoll
    var write: @Sendable (URL, Grade, QuickDelivery.Target, URL, GradeEngine) async throws -> URL
    var receiving = DeskReceiving.live
    /// Apple Photos and an iPhone on a cable.
    var photos = CameraHardware.current.photos
    var demo: DeskDemo?
    /// With a pretend camera, the folder for everything the desk would otherwise keep on this Mac.
    static let pretendFolder: URL? = ProcessInfo.processInfo.environment["LUTTY_CAMERA"].map { _ in
        URL.temporaryDirectory.appending(path: "LuttyPretendCamera-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
    }
    /// Where the last look and destination are kept. A pretend camera must not change what the real one starts with.
    var defaults: UserDefaults? { Self.pretendFolder == nil ? .standard : nil }
    /// A pretend camera leaves the real clipboard alone.
    var pasteboard: NSPasteboard {
        Self.pretendFolder == nil ? .general : NSPasteboard(name: .init("LuttyPretendCamera"))
    }

    static var current: CameraDeskServices {
        let environment = ProcessInfo.processInfo.environment
        return environment["LUTTY_CAMERA"] == "simulated" ? .simulated(environment) : live(environment)
    }

    private static func live(_ environment: [String: String]) -> CameraDeskServices {
        let hardware = CameraHardware.current
        return CameraDeskServices(
            watcher: hardware.watcher, history: RollHistoryStore.standard, marks: RollMarkStore.standard,
            makeSession: { CameraSession(connector: hardware.connector) },
            remoteRoll: { RemoteRoll(session: $0) }, cardRoll: { VolumeRoll(volumes: $0) },
            write: { try await QuickDelivery.write($0, grade: $1, target: $2, into: $3, engine: $4) },
            // Any pretend camera must stay clear of the real one's setup.
            receiving: pretendFolder == nil ? .live : .pretend(environment))
    }
}
