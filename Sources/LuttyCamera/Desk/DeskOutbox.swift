import AppKit
import Foundation

/// Private folders for finished pictures on their way to another app.
///
/// A chat reads a pasted file when it is sent, not when it is pasted, so a file stays for a day and old folders
/// go the next time the desk opens.
public struct DeskOutbox: Sendable {
    public static let lifetime: TimeInterval = 24 * 3600

    public let root: URL

    public init(root: URL) { self.root = root }

    /// The app's own folder in Caches.
    public static var standard: DeskOutbox {
        DeskOutbox(root: URL.cachesDirectory.appending(path: "Lutty/Camera Desk/Outbox", directoryHint: .isDirectory))
    }

    /// A new, empty folder only this user can read.
    public func makeFolder() throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Removes this outbox's own folders once they are older than a day. Anything else there is left alone.
    public func removeOld(now: Date = Date()) {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            let made = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let made, now.timeIntervalSince(made) > Self.lifetime { try? files.removeItem(at: folder) }
        }
    }
}

public enum DeskClipboard {
    /// Puts each file on the pasteboard as a file and, for a picture, as image data as well. Chats and Finder take
    /// the file. Editors and web pages that only accept images take the data.
    @discardableResult
    public static func copy(_ files: [URL], to pasteboard: NSPasteboard = .general) -> Bool {
        guard !files.isEmpty,
              files.allSatisfy({ url in
                  guard url.isFileURL else { return false }
                  var isDirectory: ObjCBool = false
                  return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
              }) else {
            return false
        }
        let items = files.map { file in
            let item = NSPasteboardItem()
            item.setString(file.absoluteURL.absoluteString, forType: .fileURL)
            if ["jpg", "jpeg"].contains(file.pathExtension.lowercased()), let data = try? Data(contentsOf: file) {
                item.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg"))
            }
            return item
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects(items)
    }
}
