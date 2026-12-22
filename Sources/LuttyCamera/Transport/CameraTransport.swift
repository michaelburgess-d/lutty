import Foundation

public enum CameraTransportEvent: Equatable, Sendable {
    case camera(PTPEvent)
    case disconnected
}

/// One open link to a camera. The session sends one command at a time and never assumes it can cancel one.
public protocol CameraTransport: Sendable {
    /// Finishes after `.disconnected` or `close()`. Has a single consumer.
    var events: AsyncStream<CameraTransportEvent> { get }
    /// Throws `CameraError.disconnected` or `.timedOut`. A refusal by the camera is a reply, not an error.
    func transact(_ command: PTPCommand, data: Data?) async throws -> PTPReply
    func close() async
}

/// Finds a camera and opens links to it, again after each unplug.
public protocol CameraConnector: Sendable {
    /// Waits up to `timeout` for a camera, or until one appears when it is nil.
    func connect(timeout: Duration?) async throws -> any CameraTransport
}
