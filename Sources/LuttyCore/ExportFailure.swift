import AVFoundation
import Darwin
import Foundation

public enum ExportFailure {
    public static func isDiskFull(_ error: any Error) -> Bool {
        var current = error as NSError
        for _ in 0..<8 {
            switch current.domain {
            case NSPOSIXErrorDomain:
                if current.code == Int(ENOSPC) || current.code == Int(EDQUOT) { return true }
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

    public static func volume(for destination: URL) -> String {
        let directory = destination.deletingLastPathComponent()
        return (try? directory.resourceValues(forKeys: [.volumeURLKey]).volume?.path) ?? directory.path
    }
}
