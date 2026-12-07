import LuttyCore
import SwiftUI

/// Inspector panel for `Styles › TouchUp` (`Page.touchUp`): hosts `RetouchControls` and `DepthEffectsControls`.
struct TouchUpPanel: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        RetouchControls(workspace: workspace)
        DepthEffectsControls(workspace: workspace)
    }
}
