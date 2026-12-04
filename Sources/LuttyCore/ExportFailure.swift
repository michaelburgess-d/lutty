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

    private static func isDiskFull(posixCode: Int) -> Bool {
        posixCode == Int(ENOSPC) || posixCode == Int(EDQUOT)
    }

    public static func volume(for destination: URL) -> String {
        let directory = destination.deletingLastPathComponent()
        return (try? directory.resourceValues(forKeys: [.volumeURLKey]).volume?.path) ?? directory.path
    }
}
