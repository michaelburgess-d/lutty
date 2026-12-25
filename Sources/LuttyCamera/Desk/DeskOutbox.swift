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
    /// A file and, for a JPEG, its data.
    public struct Contents: Sendable {
        let file: URL
        let jpeg: Data?
    }

    /// Reads what `write` puts on the pasteboard, or nil when a file is missing. A JPEG can be large and its disk slow,
    /// so the app calls this off the main thread.
    public static func read(_ files: [URL]) -> [Contents]? {
        guard !files.isEmpty,
              files.allSatisfy({ url in
                  guard url.isFileURL else { return false }
                  var isDirectory: ObjCBool = false
                  return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
              }) else {
            return nil
        }
        return files.map { file in
            let isJPEG = ["jpg", "jpeg"].contains(file.pathExtension.lowercased())
            return Contents(file: file, jpeg: isJPEG ? try? Data(contentsOf: file) : nil)
        }
    }

    /// Puts each file on the pasteboard as a file and, for a picture, as image data as well. Chats and Finder take
    /// the file. Editors and web pages that only accept images take the data.
    @discardableResult
    public static func write(_ contents: [Contents], to pasteboard: NSPasteboard = .general) -> Bool {
        let items = contents.map { content in
            let item = NSPasteboardItem()
            item.setString(content.file.absoluteURL.absoluteString, forType: .fileURL)
            if let data = content.jpeg { item.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg")) }
            return item
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects(items)
    }

    /// Reads and writes in one go, for the command line.
    @discardableResult
    public static func copy(_ files: [URL], to pasteboard: NSPasteboard = .general) -> Bool {
        read(files).map { write($0, to: pasteboard) } ?? false
    }
}
