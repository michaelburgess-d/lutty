import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// File representations returned by the Photos picker are valid only during the transfer callback.
public struct PhotosImportStore: Sendable {
    public final class StagedFile: Sendable {
        fileprivate let folder: URL
        fileprivate let file: URL
        fileprivate let originalName: String

        fileprivate init(folder: URL, file: URL, originalName: String) {
            self.folder = folder
            self.file = file
            self.originalName = originalName
        }

        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    public let directory: URL

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "Lutty/Photos Imports",
                                                                            directoryHint: .isDirectory)) {
        self.directory = directory
    }

    public func stage(_ source: URL) throws -> StagedFile {
        try Task.checkCancellation()
        guard source.isFileURL else { throw LuttyError.message("Photos did not supply a local media file.") }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let metadata = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let length = metadata.fileSize, length > 0 else {
            throw LuttyError.message("Photos did not supply a readable media file.")
        }
        let manager = FileManager.default
        let transfers = directory.appending(path: ".incoming", directoryHint: .isDirectory)
        try manager.createDirectory(at: transfers, withIntermediateDirectories: true)
        let folder = transfers.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(path: "media")
        let staged = StagedFile(folder: folder, file: file, originalName: source.lastPathComponent)
        guard manager.createFile(atPath: file.path, contents: nil) else {
            throw LuttyError.message("Could not stage the Photos import.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var written = 0
        while written < length {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: min(4 * 1024 * 1024, length - written)),
                  !data.isEmpty else { throw LuttyError.message("The Photos transfer was incomplete.") }
            try output.write(contentsOf: data)
            written += data.count
        }
        try Task.checkCancellation()
        try output.close()
        return staged
    }

    /// Publish the complete file without replacing an existing import.
    public func publish(_ staged: StagedFile, suggestedTypes: [String] = []) throws -> URL {
        try Task.checkCancellation()
        let original = directory.appending(path: staged.originalName)
        let destination: URL
        if MediaFiles.isMedia(original) {
            destination = original
        } else {
            let image = CGImageSourceCreateWithURL(staged.file as CFURL, nil)
            let detectedType = image.flatMap { CGImageSourceGetType($0) as String? }
            let types = detectedType.map { [$0] } ?? suggestedTypes
            let stem = original.deletingPathExtension().lastPathComponent
            guard let candidate = types.compactMap({ UTType($0)?.preferredFilenameExtension })
                .lazy.map({ directory.appending(path: stem + "." + $0) }).first(where: MediaFiles.isMedia) else {
                throw LuttyError.message("The format returned by Photos is unavailable in Lutty.")
            }
            destination = candidate
        }
        var names = ExportNames()
        while true {
            try Task.checkCancellation()
            let output = names.allocate(destination)
            let result = staged.file.withUnsafeFileSystemRepresentation { source in
                output.withUnsafeFileSystemRepresentation { target in
                    renamex_np(source, target, UInt32(RENAME_EXCL))
                }
            }
            if result == 0 { return output }
            let code = errno
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
    }
}
