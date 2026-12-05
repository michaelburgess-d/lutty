import Foundation
import SwiftUI

/// Share… for finished output: the system share sheet (AirDrop, Messages, Mail and other installed services) with
/// only the given output files, never the source or the library. Sharing changes no saved state, so it has no undo
/// or Automation entry; cancelling the sheet does nothing.
struct ShareButton: View {
    let urls: [URL]
    var showsTitle = true

    var body: some View {
        ShareLink(items: urls) {
            if showsTitle {
                Label("Share…", systemImage: "square.and.arrow.up")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .buttonStyle(LuttyButtonStyle())
        .accessibilityLabel("Share")
        .optionTooltip("Share…", detail: "Send the finished file with AirDrop, Messages, Mail or another service.")
    }

    /// The files a row may share: a finished export's output while it is still on disk. Waiting, rendering, failed
    /// and cancelled rows share nothing.
    static func shareableOutputs(finished: Bool, outputs: [URL],
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [URL] {
        guard finished else { return [] }
        let present = outputs.filter(exists)
        return present.count == outputs.count ? present : []
    }
}
