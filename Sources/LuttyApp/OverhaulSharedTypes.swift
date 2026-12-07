import Foundation
import LuttyCore

/// Target scope used by Batch's inline Target Scope strip (Plan 116).
enum BatchTargetScope: String, CaseIterable, Identifiable {
    case selected = "Selected files"
    case picked = "Picked files"
    case shown = "Shown files"

    var id: Self { self }
}

/// Active sub-mode inside `Batch › Apply › Match` (Plan 116).
enum BatchMatchSubMode: String, CaseIterable, Identifiable {
    case colour = "Colour"
    case audio = "Audio"

    var id: Self { self }
}

/// Adaptive Carousel deliverable sub-mode under `Export › Carousel` (Plan 117).
enum CarouselDeliveryMode: String, CaseIterable, Identifiable {
    case splitPanorama = "Split Panorama"
    case multiSlide = "Multi-Slide"

    var id: Self { self }
}

/// Source frame for the `poster-frame` video export preset when a Reel Cover is set (Plan 117).
enum PosterFrameSource: String, CaseIterable, Identifiable {
    case playhead = "Playhead"
    case reelCover = "Reel Cover"

    var id: Self { self }
}
