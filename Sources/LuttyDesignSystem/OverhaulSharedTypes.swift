import Foundation
import LuttyCore

/// Target scope used by Batch's inline Target Scope strip (Plan 116).
package enum BatchTargetScope: String, CaseIterable, Identifiable {
    case selected = "Selected files"
    case picked = "Five-star files"
    case shown = "Shown files"

    package var id: Self { self }
}

/// Active sub-mode inside `Batch › Apply › Match` (Plan 116).
package enum BatchMatchSubMode: String, CaseIterable, Identifiable {
    case colour = "Colour"
    case audio = "Audio"

    package var id: Self { self }
}

/// Adaptive Carousel deliverable sub-mode under `Export › Carousel` (Plan 117).
package enum CarouselDeliveryMode: String, CaseIterable, Identifiable {
    case splitPanorama = "Split Panorama"
    case multiSlide = "Multi-Slide"

    package var id: Self { self }
}

/// Source frame for the `poster-frame` video export preset when a Reel Cover is set (Plan 117).
package enum PosterFrameSource: String, CaseIterable, Identifiable {
    case playhead = "Playhead"
    case reelCover = "Reel Cover"

    package var id: Self { self }
}
