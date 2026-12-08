import AVFoundation
import Darwin
import Foundation

public enum ExportFailure {
    public static func isDiskFull(_ error: any Error) -> Bool {
        if let partial = error as? UnifyPartialPublication {
            return isDiskFull(posixCode: Int(partial.errnoCode))
        }
        var current = error as NSError
        for _ in 0..<8 {
            switch current.domain {
            case NSPOSIXErrorDomain:
                if isDiskFull(posixCode: current.code) { return true }
            case NSCocoaErrorDomain:
                if current.code == NSFileWriteOutOfSpaceError { return true }
            case AVFoundationErrorDomain:
                if current.code == AVError.Code.diskFull.rawValue { return true }
            default: break
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return false
    }

    static func path(forDiskFull error: any Error) -> URL? {
        if let partial = error as? UnifyPartialPublication { return partial.url }
        var current = error as NSError
        for _ in 0..<8 {
            if let path = current.userInfo[NSFilePathErrorKey] as? String, path.hasPrefix("/") {
                return URL(fileURLWithPath: path)
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return nil
    }

    package static func diskFullVolume(_ error: any Error, writing file: URL) -> String? {
        guard isDiskFull(error) else { return nil }
        if let path = path(forDiskFull: error) { return volume(for: path) }
        return file.hasDirectoryPath ? volume(containing: file) : volume(for: file)
    }

    /// Keep a writer's error and actual scratch path together when the framework omits the path.
    package static func locatingDiskFull(_ error: any Error, writing file: URL) -> any Error {
        guard isDiskFull(error), path(forDiskFull: error) == nil else { return error }
        let original = error as NSError
        var info = original.userInfo
        info[NSFilePathErrorKey] = file.path
        let reason = UnifyInterruption.fileSystemReason(error) ?? original.localizedDescription
        info[NSLocalizedDescriptionKey] = "Could not write \(file.path): \(reason)"
        return NSError(domain: original.domain, code: original.code, userInfo: info)
    }

    package struct Storage: Sendable {
        let destinationVolume: String
        let scratchVolume: String
        package let scratchParent: URL

        package init(destination: URL) {
            let parent = UnifyPrivateFolder.stagingParent(beside: destination)
            self.init(destinationVolume: ExportFailure.volume(for: destination),
                      scratchVolume: ExportFailure.volume(containing: parent),
                      scratchParent: parent)
        }

        init(destinationVolume: String, scratchVolume: String, scratchParent: URL) {
            self.destinationVolume = destinationVolume
            self.scratchVolume = scratchVolume
            self.scratchParent = scratchParent
        }

        package var crossVolumeScratch: String? {
            scratchVolume == destinationVolume ? nil : scratchVolume
        }

        package func uses(_ volume: String) -> Bool {
            volume == destinationVolume || volume == scratchVolume
        }

        package func pauses(in pausedVolumes: Set<String>) -> Set<String> {
            pausedVolumes.filter { uses($0) }
        }

        package func isPaused(in pausedVolumes: Set<String>, retrying volumes: Set<String>) -> Bool {
            pausedVolumes.contains { uses($0) && !volumes.contains($0) }
        }

        /// Limit shared local scratch to one writer when a queue also publishes to another volume.
        /// A retry needs exclusive use of the failed resource until it can clear the pause.
        package func conflicts(with other: Storage, retrying volumes: Set<String>,
                               otherRetry: Set<String>) -> Bool {
            if volumes.contains(where: other.uses) || otherRetry.contains(where: uses) { return true }
            return scratchVolume == other.scratchVolume
                && (scratchVolume != destinationVolume || other.scratchVolume != other.destinationVolume)
        }
    }

    private static func isDiskFull(posixCode: Int) -> Bool {
        posixCode == Int(ENOSPC) || posixCode == Int(EDQUOT)
    }

    public static func volume(for destination: URL) -> String {
        volume(containing: destination.deletingLastPathComponent())
    }

    private static func volume(containing directory: URL) -> String {
        // Cleanup can remove the writer's private directory before the queue records the failure.
        var ancestor = directory.standardizedFileURL
        while true {
            if let volume = try? ancestor.resourceValues(forKeys: [.volumeURLKey]).volume { return volume.path }
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return directory.path }
            ancestor = parent
        }
    }
}
