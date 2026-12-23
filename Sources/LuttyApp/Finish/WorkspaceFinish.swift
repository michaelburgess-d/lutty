import Foundation

/// The finishing screen (plan 188): every five-star picture with one look, Auto and crop, and one button to send them.
@MainActor
extension Workspace {
    /// Opens it for the open project's five-star pictures. The camera and Cull both end here.
    func openFinish() {
        exportPicks()
    }
}
