import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

public extension CarouselBatchPlan {
    /// Resolves the carousel output directory from `ProjectExportConfiguration` (Plan 114 §2.5).
    static func destinationDirectory(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        firstSourceURL: URL?,
        isBundledExample: Bool = false
    ) -> URL {
        ProjectExportPlan.resolveCarouselDestinationURL(
            configuration: configuration,
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            firstSourceURL: firstSourceURL,
            isBundledExample: isBundledExample
        )
    }
}
