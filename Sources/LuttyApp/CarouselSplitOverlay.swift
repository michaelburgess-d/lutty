import LuttyCore
import SwiftUI

/// Non-interactive seam preview overlay drawn over the Export viewer when Carousel Split is active.
struct CarouselSplitOverlay: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            if let overlay = workspace.carouselSplitOverlayFrame(in: proxy.size, displayScale: displayScale) {
                CarouselSplitCanvas(frame: overlay.frame, split: overlay.split, focusSlide: overlay.focusSlide)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct CarouselSplitCanvas: View {
    let frame: CGRect
    let split: CarouselSplitPlan
    let focusSlide: Int?

    var body: some View {
        Canvas { context, canvasSize in
            draw(in: &context, canvasSize: canvasSize)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, canvasSize: CGSize) {
        let count = split.slideCount
        guard count >= 2, frame.width > 2, frame.height > 2 else { return }

        let visibleFrame = frame.intersection(CGRect(origin: .zero, size: canvasSize))
        guard !visibleFrame.isNull, !visibleFrame.isEmpty else { return }

        let tileWidth = frame.width / CGFloat(count)
        let darkHalo = Color.black.opacity(0.65)
        let lightHairline = Color.white.opacity(0.9)

        // Dim unfocused tiles when stepping through individual slides.
        if let focusSlide, (1...count).contains(focusSlide) {
            for index in 1...count where index != focusSlide {
                let tileRect = CGRect(
                    x: frame.minX + tileWidth * CGFloat(index - 1),
                    y: frame.minY,
                    width: tileWidth,
                    height: frame.height
                )
                context.fill(Path(tileRect), with: .color(.black.opacity(0.42)))
            }
        }

        // Crisp vertical seam dividers at each cut.
        var seams = Path()
        for cut in 1..<count {
            let x = frame.minX + frame.width * CGFloat(cut) / CGFloat(count)
            seams.move(to: CGPoint(x: x, y: frame.minY))
            seams.addLine(to: CGPoint(x: x, y: frame.maxY))
        }
        context.stroke(seams, with: .color(darkHalo), lineWidth: 2.2)
        context.stroke(seams, with: .color(lightHairline), lineWidth: 1.0)

        // Subtle accent border around the focused slide.
        if let focusSlide, (1...count).contains(focusSlide) {
            let focusedRect = CGRect(
                x: frame.minX + tileWidth * CGFloat(focusSlide - 1),
                y: frame.minY,
                width: tileWidth,
                height: frame.height
            ).insetBy(dx: 1, dy: 1)
            if focusedRect.width > 2, focusedRect.height > 2 {
                context.stroke(Path(focusedRect), with: .color(LuttyTheme.accent.opacity(0.92)), lineWidth: 2.0)
            }
        }

        // Numbered slide badges centred near the top of each tile, clamped inside visible bounds.
        for index in 1...count {
            let tileRect = CGRect(
                x: frame.minX + tileWidth * CGFloat(index - 1),
                y: frame.minY,
                width: tileWidth,
                height: frame.height
            )
            let visibleTile = tileRect.intersection(visibleFrame)
            guard !visibleTile.isNull, visibleTile.width >= 20, visibleTile.height >= 24 else { continue }
            let isFocused = focusSlide == index
            let resolved = context.resolve(
                Text("\(index)")
                    .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
            )
            let textSize = resolved.measure(in: CGSize(width: 40, height: 20))
            let pillWidth = max(20, textSize.width + 12)
            let pillHeight = max(18, textSize.height + 5)
            let centerX: CGFloat
            if visibleTile.width >= pillWidth + 8 {
                centerX = min(visibleTile.maxX - pillWidth / 2 - 4,
                              max(visibleTile.minX + pillWidth / 2 + 4, tileRect.midX))
            } else {
                centerX = visibleTile.midX
            }
            let badgeY: CGFloat
            if visibleFrame.height >= pillHeight + 8 {
                badgeY = min(visibleFrame.maxY - pillHeight / 2 - 4,
                             max(visibleFrame.minY + pillHeight / 2 + 4, frame.minY + 16))
            } else {
                badgeY = visibleFrame.midY
            }
            let pillRect = CGRect(
                x: centerX - pillWidth / 2,
                y: badgeY - pillHeight / 2,
                width: pillWidth,
                height: pillHeight
            )
            let pillPath = Path(roundedRect: pillRect, cornerRadius: pillHeight / 2)
            context.fill(pillPath, with: .color(isFocused ? LuttyTheme.accent.opacity(0.88) : Color.black.opacity(0.68)))
            context.stroke(pillPath, with: .color(.white.opacity(isFocused ? 0.65 : 0.32)), lineWidth: 0.85)
            context.draw(resolved, at: CGPoint(x: centerX, y: badgeY), anchor: .center)
        }
    }
}
