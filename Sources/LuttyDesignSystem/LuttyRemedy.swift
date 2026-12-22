import SwiftUI

/// The one next step a failure offers, such as "Choose Folder…". Its button is always quiet.
package struct LuttyRemedy {
    package let title: String
    /// What pressing it does, for the tooltip and VoiceOver.
    package let detail: String
    package let action: @MainActor () -> Void

    package init(_ title: String, detail: String, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.detail = detail
        self.action = action
    }
}
