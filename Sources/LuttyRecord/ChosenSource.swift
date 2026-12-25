import CoreGraphics
import Foundation
import LuttyCore

/// Finds the window someone chose, even after its app or the Mac has restarted.
public enum ChosenWindow {
    /// macOS gives a window a new number each time it opens and can reuse an old one, so the number alone could point at
    /// another app's window. The number counts only for the same app. Without it, one window of that app with the same
    /// title is the same window; two could be either, so neither is.
    ///
    /// - Parameter ownerBundleIdentifier: `nil` when it wasn't noted, so only the number is known.
    public static func find(
        _ windowID: CGWindowID,
        ownerBundleIdentifier: String?,
        title: String?,
        in windows: [RecordScreenWindowDescriptor]
    ) -> CGWindowID? {
        if let window = windows.first(where: { $0.windowID == windowID }),
           ownerBundleIdentifier == nil || window.ownerBundleIdentifier == ownerBundleIdentifier {
            return windowID
        }
        guard let ownerBundleIdentifier, let title, !title.isEmpty else { return nil }
        let same = windows.filter { $0.ownerBundleIdentifier == ownerBundleIdentifier && $0.title == title }
        return same.count == 1 ? same[0].windowID : nil
    }
}

/// What to say when a source someone chose isn't there.
public enum MissingSourceText {
    /// For example "Shure MV7 isn’t connected."
    ///
    /// - Parameter requestedID: A device ID, or a screen as "display:ID", "window:ID" or an app.
    public static func message(_ stream: RecordStreamKind, requestedID: String?, name: String?) -> String {
        switch stream {
        case .camera, .microphone:
            return "\(name ?? "The \(stream.sourceTitle.lowercased()) you chose") isn’t connected."
        case .screen:
            if requestedID?.hasPrefix("window:") == true { return "\(name.map { "“\($0)”" } ?? "The window you chose") isn’t open." }
            if requestedID?.hasPrefix("display:") == true { return "\(name ?? "The display you chose") isn’t connected." }
            return "\(name ?? "The app you chose") isn’t open."
        }
    }
}
