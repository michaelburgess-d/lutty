import AppKit
import Foundation
import LuttyCore

extension Workspace {
    /// Copies a diagnostic summary including app version/build, macOS version, workspace counts,
    /// and up to 200 recent redacted `LuttyLog` entries to the general pasteboard.
    func copyDetailedDebugInfo() {
        let info = formattedDebugInfo()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)
        status = "Copied debug info."
    }

    func formattedDebugInfo(
        bundle: Bundle = .main,
        processInfo: ProcessInfo = .processInfo,
        recentLogLines: [String]? = nil
    ) -> String {
        let shortVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
        let buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        let osVersion = processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif

        var lines: [String] = [
            "Lutty \(shortVersion) (\(buildNumber)) · macOS \(osVersion) · \(arch)",
            "Page: \(page.automationName)",
            "Media: \(media.count)",
            "Styles: \(looks.count)",
            "Export jobs: \(exportJobs.count)",
        ]
        if let folder = currentFolder {
            lines.append("Folder: \(LuttyLog.redactedPath(folder))")
        }

        let logEntries = recentLogLines ?? LuttyLog.recentEntries(limit: 200)
        if logEntries.isEmpty {
            lines.append("Recent log (\(LuttyLog.subsystem)): none available")
        } else {
            let unit = logEntries.count == 1 ? "line" : "lines"
            lines.append("Recent log (\(LuttyLog.subsystem), \(logEntries.count) \(unit)):")
            lines.append(contentsOf: logEntries)
        }
        return lines.joined(separator: "\n")
    }
}
