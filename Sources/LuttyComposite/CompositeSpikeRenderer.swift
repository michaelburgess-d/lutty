import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Stage 0 Spike Renderer for Plan 80 (Composite).
///
/// Delegates directly to `CompositeRenderer` so live Route A preview, Stage 0 playback spike tests,
/// and offline export share one identical compositor implementation.
public enum CompositeSpikeRenderer {
    /// Converts a top-left-origin rectangle (as returned by `CompositeLayout.resolvedFrames`)
    /// into Core Image's bottom-left-origin coordinate space on a canvas of `canvasHeight`.
    public static func ciRect(forTopLeft rect: CGRect, canvasHeight: CGFloat) -> CGRect {
        CompositeRenderer.ciRect(forTopLeft: rect, canvasHeight: canvasHeight)
    }

    /// Composes `sources` into `layout` on `canvas` using Core Image in `GradeEngine.rec709` working space.
    public static func compose(
        layout: CompositeLayout,
        sources: [CompositeSlotRole: CIImage],
        canvas: CGRect,
        drawShadows: Bool = true
    ) -> CIImage {
        CompositeRenderer.compose(
            layout: layout,
            sources: sources,
            canvas: canvas,
            drawShadows: drawShadows
        )
    }

    /// Applies Lutty's deterministic 8-bit TPDF export dither in `GradeEngine.rec709`.
    public static func apply8BitDither(_ image: CIImage, seed: Int = 0) -> CIImage {
        CompositeRenderer.apply8BitDither(image, seed: seed)
    }
}
