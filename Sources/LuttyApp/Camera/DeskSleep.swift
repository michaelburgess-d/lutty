import Foundation
import IOKit.pwr_mgt

/// Holds the Mac's sleep back until some work is done. macOS allows 30 seconds and then sleeps anyway.
///
/// `NSWorkspace.willSleepNotification` only holds sleep back while its observer blocks the main thread, which this work
/// needs.
@MainActor
final class DeskSleep {
    // The C macros for these are not visible to Swift.
    private static let canSleep: UInt32 = 0xE000_0270, willSleep: UInt32 = 0xE000_0280

    private let work: @MainActor () async -> Void
    private var root: io_connect_t = 0
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    /// Lives as long as the app, so it never unregisters.
    init(_ work: @escaping @MainActor () async -> Void) {
        self.work = work
        root = IORegisterForSystemPower(Unmanaged.passRetained(self).toOpaque(), &port, { context, _, message, argument in
            guard let context else { return }
            let id = Int(bitPattern: argument)
            MainActor.assumeIsolated { Unmanaged<DeskSleep>.fromOpaque(context).takeUnretainedValue().received(message, id) }
        }, &notifier)
        if let port { IONotificationPortSetDispatchQueue(port, .main) }
    }

    private func received(_ message: UInt32, _ id: Int) {
        switch message {
        case Self.canSleep: IOAllowPowerChange(root, id)
        case Self.willSleep:
            Task {
                await work()
                IOAllowPowerChange(root, id)
            }
        default: break
        }
    }
}
