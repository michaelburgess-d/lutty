import CoreGraphics
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyDesignSystem

/// Expressive miniature 16:9 visual card representing each `UnifyStyle` template's look, pacing,
/// framing and motion. Works both on an empty reel (stylised graded landscape/subject scene) and
/// over Shot 1's poster thumbnail (applying template colour/monochrome/vignette wash + structural graphics).
package struct UnifyTemplateArtwork: View {
    package let style: UnifyStyle
    package let backdrop: CGImage?
    package let isSelected: Bool

    package var body: some View {
        ZStack {
            gradedBackdrop
            structuralOverlay
            cornerBadges
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }

    // MARK: - Backdrop (Shot 1 graded wash or stylised miniature scene)

    @ViewBuilder
    private var gradedBackdrop: some View {
        if let backdrop {
            photoBackdrop(backdrop)
        } else {
            stylisedSceneBackdrop
        }
    }

    @ViewBuilder
    private func photoBackdrop(_ image: CGImage) -> some View {
        let baseImage = Color.black.overlay {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        }
        .clipped()

        switch style {
        case .slideshow:
            baseImage
                .contrast(1.06)
                .saturation(1.05)
                .overlay(Color.black.opacity(0.18))

        case .screensaver:
            baseImage
                .saturation(0.92)
                .brightness(-0.04)
                .overlay {
                    RadialGradient(
                        colors: [.clear, .black.opacity(0.56)],
                        center: .center,
                        startRadius: 16,
                        endRadius: 84
                    )
                }

        case .dayVibe:
            baseImage
                .brightness(0.08)
                .saturation(1.18)
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 1.0, green: 0.86, blue: 0.50, opacity: 0.34),
                            Color(.sRGB, red: 1.0, green: 0.74, blue: 0.36, opacity: 0.10),
                            Color.clear,
                        ],
                        startPoint: .topTrailing,
                        endPoint: .bottomLeading
                    )
                }

        case .nightVibe:
            // Unmistakable split mood on one continuous image: stark B&W upper half vs glowing neon lower half.
            GeometryReader { proxy in
                let size = proxy.size
                let halfH = size.height * 0.5
                ZStack {
                    baseImage
                        .frame(width: size.width, height: size.height)
                        .saturation(0)
                        .contrast(1.38)
                        .brightness(-0.08)
                        .mask(alignment: .top) {
                            Rectangle().frame(width: size.width, height: halfH)
                        }
                    baseImage
                        .frame(width: size.width, height: size.height)
                        .saturation(1.45)
                        .contrast(1.22)
                        .overlay {
                            LinearGradient(
                                colors: [
                                    Color(.sRGB, red: 0.08, green: 0.82, blue: 0.96, opacity: 0.42),
                                    Color(.sRGB, red: 0.90, green: 0.16, blue: 0.68, opacity: 0.44),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        }
                        .mask(alignment: .bottom) {
                            Rectangle().frame(width: size.width, height: max(0, size.height - halfH))
                        }
                }
                .clipped()
            }
            .overlay {
                RadialGradient(
                    colors: [.clear, .black.opacity(0.45)],
                    center: .center,
                    startRadius: 18,
                    endRadius: 80
                )
            }

        case .partyVibe:
            baseImage
                .saturation(1.55)
                .contrast(1.22)
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 0.92, green: 0.16, blue: 0.66, opacity: 0.34),
                            Color(.sRGB, red: 0.42, green: 0.20, blue: 0.96, opacity: 0.24),
                            Color(.sRGB, red: 0.10, green: 0.84, blue: 0.96, opacity: 0.32),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

        case .cinematic:
            baseImage
                .contrast(1.16)
                .saturation(1.06)
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 0.05, green: 0.44, blue: 0.56, opacity: 0.34),
                            Color.clear,
                            Color(.sRGB, red: 0.92, green: 0.54, blue: 0.16, opacity: 0.30),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }

        case .memories:
            baseImage
                .saturation(0.90)
                .contrast(0.95)
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 0.96, green: 0.72, blue: 0.44, opacity: 0.34),
                            Color(.sRGB, red: 0.88, green: 0.52, blue: 0.54, opacity: 0.26),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                .overlay {
                    RadialGradient(
                        colors: [.clear, Color(.sRGB, red: 0.24, green: 0.14, blue: 0.08, opacity: 0.50)],
                        center: .center,
                        startRadius: 18,
                        endRadius: 80
                    )
                }

        case .noir:
            baseImage
                .saturation(0)
                .contrast(1.52)
                .brightness(-0.08)
                .overlay {
                    RadialGradient(
                        colors: [.clear, .black.opacity(0.68)],
                        center: .center,
                        startRadius: 12,
                        endRadius: 72
                    )
                }

        case .highlights:
            baseImage
                .saturation(1.32)
                .contrast(1.18)
                .overlay {
                    LinearGradient(
                        colors: [.black.opacity(0.08), .black.opacity(0.38)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

        case .beforeAfter:
            // One continuous image split vertically: muted raw left half vs vivid graded right half.
            GeometryReader { proxy in
                let size = proxy.size
                let splitX = size.width * 0.5
                ZStack {
                    baseImage
                        .frame(width: size.width, height: size.height)
                        .saturation(0.28)
                        .contrast(0.84)
                        .brightness(-0.04)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: splitX, height: size.height)
                        }
                    baseImage
                        .frame(width: size.width, height: size.height)
                        .saturation(1.38)
                        .contrast(1.24)
                        .brightness(0.03)
                        .mask(alignment: .trailing) {
                            Rectangle().frame(width: max(0, size.width - splitX), height: size.height)
                        }
                }
                .clipped()
            }

        case .beatSync:
            baseImage
                .saturation(1.24)
                .contrast(1.22)
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 0.08, green: 0.16, blue: 0.26, opacity: 0.25),
                            Color(.sRGB, red: 0.06, green: 0.10, blue: 0.16, opacity: 0.55),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
    }

    // MARK: - Stylised Illustrated Scene (when reel is empty)

    private var stylisedSceneBackdrop: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let palette = Self.scenePalette(for: style)

            if style == .nightVibe {
                // Split mood: high-contrast monochrome sky & peaks above, neon-lit horizon reflection below.
                let splitY = size.height * 0.50
                let upperRect = CGRect(x: 0, y: 0, width: size.width, height: splitY)
                let lowerRect = CGRect(x: 0, y: splitY, width: size.width, height: size.height - splitY)
                context.fill(
                    Path(upperRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(.sRGB, red: 0.16, green: 0.17, blue: 0.19),
                            Color(.sRGB, red: 0.58, green: 0.60, blue: 0.64),
                        ]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: splitY)
                    )
                )
                drawMountains(in: &context, size: size, baselineY: splitY, peakScale: 0.42, color: Color(.sRGB, red: 0.09, green: 0.09, blue: 0.11))

                context.fill(
                    Path(lowerRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(.sRGB, red: 0.08, green: 0.10, blue: 0.22),
                            Color(.sRGB, red: 0.06, green: 0.24, blue: 0.38),
                            Color(.sRGB, red: 0.34, green: 0.08, blue: 0.34),
                        ]),
                        startPoint: CGPoint(x: 0, y: splitY),
                        endPoint: CGPoint(x: size.width, y: size.height)
                    )
                )
                // Neon cyan & magenta horizon glow bars
                var neonLine = Path()
                neonLine.move(to: CGPoint(x: 0, y: splitY))
                neonLine.addLine(to: CGPoint(x: size.width, y: splitY))
                context.stroke(
                    neonLine,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(.sRGB, red: 0.12, green: 0.90, blue: 1.0),
                            Color(.sRGB, red: 0.96, green: 0.20, blue: 0.72),
                        ]),
                        startPoint: CGPoint(x: 0, y: splitY),
                        endPoint: CGPoint(x: size.width, y: splitY)
                    ),
                    lineWidth: 1.5
                )
                return
            }

            if style == .beforeAfter {
                // Muted flat left half vs vivid contrasted right half.
                let splitX = size.width * 0.5
                let leftRect = CGRect(x: 0, y: 0, width: splitX, height: size.height)
                let rightRect = CGRect(x: splitX, y: 0, width: size.width - splitX, height: size.height)
                context.drawLayer { layer in
                    layer.clip(to: Path(leftRect))
                    drawStandardLandscape(
                        in: &layer,
                        size: size,
                        skyTop: Color(.sRGB, red: 0.30, green: 0.33, blue: 0.36),
                        skyBottom: Color(.sRGB, red: 0.45, green: 0.46, blue: 0.47),
                        sunColor: Color(.sRGB, red: 0.62, green: 0.62, blue: 0.60, opacity: 0.65),
                        farHill: Color(.sRGB, red: 0.34, green: 0.36, blue: 0.37),
                        nearHill: Color(.sRGB, red: 0.24, green: 0.26, blue: 0.27)
                    )
                }
                context.drawLayer { layer in
                    layer.clip(to: Path(rightRect))
                    drawStandardLandscape(
                        in: &layer,
                        size: size,
                        skyTop: Color(.sRGB, red: 0.14, green: 0.44, blue: 0.78),
                        skyBottom: Color(.sRGB, red: 0.98, green: 0.68, blue: 0.34),
                        sunColor: Color(.sRGB, red: 1.0, green: 0.92, blue: 0.62, opacity: 0.95),
                        farHill: Color(.sRGB, red: 0.20, green: 0.38, blue: 0.44),
                        nearHill: Color(.sRGB, red: 0.10, green: 0.22, blue: 0.24)
                    )
                }
                return
            }

            // General graded landscape silhouette tailored to each template's palette.
            drawStandardLandscape(
                in: &context,
                size: size,
                skyTop: palette.skyTop,
                skyBottom: palette.skyBottom,
                sunColor: palette.sunColor,
                farHill: palette.farHill,
                nearHill: palette.nearHill
            )

            if palette.vignette > 0 {
                context.fill(
                    Path(rect),
                    with: .radialGradient(
                        Gradient(colors: [.clear, .black.opacity(palette.vignette)]),
                        center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                        startRadius: min(size.width, size.height) * 0.24,
                        endRadius: max(size.width, size.height) * 0.66
                    )
                )
            }
        }
    }

    private struct ScenePalette {
        let skyTop: Color
        let skyBottom: Color
        let sunColor: Color
        let farHill: Color
        let nearHill: Color
        let vignette: Double
    }

    private static func scenePalette(for style: UnifyStyle) -> ScenePalette {
        switch style {
        case .slideshow:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.22, green: 0.42, blue: 0.66),
                skyBottom: Color(.sRGB, red: 0.56, green: 0.72, blue: 0.84),
                sunColor: Color(.sRGB, red: 1.0, green: 0.96, blue: 0.86, opacity: 0.85),
                farHill: Color(.sRGB, red: 0.28, green: 0.42, blue: 0.50),
                nearHill: Color(.sRGB, red: 0.16, green: 0.26, blue: 0.32),
                vignette: 0.15
            )
        case .screensaver:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.08, green: 0.14, blue: 0.26),
                skyBottom: Color(.sRGB, red: 0.20, green: 0.34, blue: 0.48),
                sunColor: Color(.sRGB, red: 0.78, green: 0.88, blue: 0.98, opacity: 0.55),
                farHill: Color(.sRGB, red: 0.14, green: 0.22, blue: 0.32),
                nearHill: Color(.sRGB, red: 0.07, green: 0.12, blue: 0.19),
                vignette: 0.52
            )
        case .dayVibe:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.38, green: 0.70, blue: 0.96),
                skyBottom: Color(.sRGB, red: 1.0, green: 0.86, blue: 0.56),
                sunColor: Color(.sRGB, red: 1.0, green: 0.96, blue: 0.72, opacity: 1.0),
                farHill: Color(.sRGB, red: 0.44, green: 0.62, blue: 0.52),
                nearHill: Color(.sRGB, red: 0.26, green: 0.44, blue: 0.34),
                vignette: 0.0
            )
        case .nightVibe:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.10, green: 0.12, blue: 0.20),
                skyBottom: Color(.sRGB, red: 0.24, green: 0.16, blue: 0.38),
                sunColor: Color(.sRGB, red: 0.85, green: 0.92, blue: 1.0, opacity: 0.7),
                farHill: Color(.sRGB, red: 0.14, green: 0.14, blue: 0.24),
                nearHill: Color(.sRGB, red: 0.06, green: 0.08, blue: 0.14),
                vignette: 0.45
            )
        case .partyVibe:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.26, green: 0.06, blue: 0.46),
                skyBottom: Color(.sRGB, red: 0.90, green: 0.16, blue: 0.64),
                sunColor: Color(.sRGB, red: 0.16, green: 0.92, blue: 1.0, opacity: 0.92),
                farHill: Color(.sRGB, red: 0.36, green: 0.10, blue: 0.56),
                nearHill: Color(.sRGB, red: 0.14, green: 0.06, blue: 0.28),
                vignette: 0.26
            )
        case .cinematic:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.07, green: 0.26, blue: 0.36),
                skyBottom: Color(.sRGB, red: 0.88, green: 0.54, blue: 0.22),
                sunColor: Color(.sRGB, red: 1.0, green: 0.80, blue: 0.44, opacity: 0.95),
                farHill: Color(.sRGB, red: 0.10, green: 0.24, blue: 0.30),
                nearHill: Color(.sRGB, red: 0.05, green: 0.12, blue: 0.16),
                vignette: 0.32
            )
        case .memories:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.68, green: 0.44, blue: 0.44),
                skyBottom: Color(.sRGB, red: 0.96, green: 0.76, blue: 0.52),
                sunColor: Color(.sRGB, red: 1.0, green: 0.92, blue: 0.74, opacity: 0.85),
                farHill: Color(.sRGB, red: 0.54, green: 0.38, blue: 0.34),
                nearHill: Color(.sRGB, red: 0.32, green: 0.22, blue: 0.18),
                vignette: 0.42
            )
        case .noir:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.12, green: 0.12, blue: 0.13),
                skyBottom: Color(.sRGB, red: 0.64, green: 0.64, blue: 0.66),
                sunColor: Color(.sRGB, red: 0.96, green: 0.96, blue: 0.96, opacity: 0.9),
                farHill: Color(.sRGB, red: 0.22, green: 0.22, blue: 0.23),
                nearHill: Color(.sRGB, red: 0.06, green: 0.06, blue: 0.07),
                vignette: 0.62
            )
        case .highlights:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.18, green: 0.48, blue: 0.84),
                skyBottom: Color(.sRGB, red: 0.98, green: 0.52, blue: 0.24),
                sunColor: Color(.sRGB, red: 1.0, green: 0.88, blue: 0.48, opacity: 0.92),
                farHill: Color(.sRGB, red: 0.22, green: 0.34, blue: 0.52),
                nearHill: Color(.sRGB, red: 0.12, green: 0.18, blue: 0.30),
                vignette: 0.22
            )
        case .beforeAfter:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.20, green: 0.44, blue: 0.74),
                skyBottom: Color(.sRGB, red: 0.92, green: 0.68, blue: 0.42),
                sunColor: Color(.sRGB, red: 1.0, green: 0.92, blue: 0.66, opacity: 0.9),
                farHill: Color(.sRGB, red: 0.22, green: 0.36, blue: 0.42),
                nearHill: Color(.sRGB, red: 0.12, green: 0.22, blue: 0.26),
                vignette: 0.12
            )
        case .beatSync:
            ScenePalette(
                skyTop: Color(.sRGB, red: 0.08, green: 0.16, blue: 0.32),
                skyBottom: Color(.sRGB, red: 0.12, green: 0.46, blue: 0.52),
                sunColor: Color(.sRGB, red: 0.34, green: 0.96, blue: 0.78, opacity: 0.88),
                farHill: Color(.sRGB, red: 0.10, green: 0.26, blue: 0.36),
                nearHill: Color(.sRGB, red: 0.06, green: 0.12, blue: 0.20),
                vignette: 0.30
            )
        }
    }

    private func drawStandardLandscape(
        in context: inout GraphicsContext,
        size: CGSize,
        skyTop: Color,
        skyBottom: Color,
        sunColor: Color,
        farHill: Color,
        nearHill: Color
    ) {
        let rect = CGRect(origin: .zero, size: size)
        context.fill(
            Path(rect),
            with: .linearGradient(
                Gradient(colors: [skyTop, skyBottom]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height * 0.78)
            )
        )

        // Sun / Moon disc
        let sunCenter = CGPoint(x: size.width * 0.72, y: size.height * 0.30)
        let sunRadius = min(size.width, size.height) * 0.14
        let sunRect = CGRect(
            x: sunCenter.x - sunRadius,
            y: sunCenter.y - sunRadius,
            width: sunRadius * 2,
            height: sunRadius * 2
        )
        context.fill(Path(ellipseIn: sunRect), with: .color(sunColor))

        // Far mountain ridge
        drawMountains(in: &context, size: size, baselineY: size.height, peakScale: 0.52, color: farHill)

        // Foreground rolling hill
        var near = Path()
        near.move(to: CGPoint(x: 0, y: size.height))
        near.addLine(to: CGPoint(x: 0, y: size.height * 0.74))
        near.addQuadCurve(
            to: CGPoint(x: size.width * 0.58, y: size.height * 0.76),
            control: CGPoint(x: size.width * 0.28, y: size.height * 0.58)
        )
        near.addQuadCurve(
            to: CGPoint(x: size.width, y: size.height * 0.70),
            control: CGPoint(x: size.width * 0.82, y: size.height * 0.86)
        )
        near.addLine(to: CGPoint(x: size.width, y: size.height))
        near.closeSubpath()
        context.fill(near, with: .color(nearHill))
    }

    private func drawMountains(
        in context: inout GraphicsContext,
        size: CGSize,
        baselineY: CGFloat,
        peakScale: CGFloat,
        color: Color
    ) {
        var ridge = Path()
        ridge.move(to: CGPoint(x: 0, y: baselineY))
        ridge.addLine(to: CGPoint(x: 0, y: baselineY - size.height * peakScale * 0.34))
        ridge.addLine(to: CGPoint(x: size.width * 0.24, y: baselineY - size.height * peakScale * 0.76))
        ridge.addLine(to: CGPoint(x: size.width * 0.44, y: baselineY - size.height * peakScale * 0.48))
        ridge.addLine(to: CGPoint(x: size.width * 0.66, y: baselineY - size.height * peakScale * 0.88))
        ridge.addLine(to: CGPoint(x: size.width * 0.86, y: baselineY - size.height * peakScale * 0.52))
        ridge.addLine(to: CGPoint(x: size.width, y: baselineY - size.height * peakScale * 0.62))
        ridge.addLine(to: CGPoint(x: size.width, y: baselineY))
        ridge.closeSubpath()
        context.fill(ridge, with: .color(color))
    }

    // MARK: - Structural Graphic Overlays (Unique per Template)

    @ViewBuilder
    private var structuralOverlay: some View {
        switch style {
        case .slideshow:
            // Overlapping cross-dissolve film cards + gentle diagonal Ken Burns pan/zoom frame cue.
            Canvas { context, size in
                let cardW = size.width * 0.32
                let cardH = size.height * 0.44
                let firstCard = CGRect(x: size.width * 0.14, y: size.height * 0.22, width: cardW, height: cardH)
                let secondCard = CGRect(x: size.width * 0.28, y: size.height * 0.32, width: cardW, height: cardH)

                context.stroke(
                    Path(roundedRect: firstCard, cornerRadius: LuttyTheme.badgeCornerRadius),
                    with: .color(.white.opacity(0.45)),
                    lineWidth: 1
                )
                context.fill(
                    Path(roundedRect: secondCard, cornerRadius: LuttyTheme.badgeCornerRadius),
                    with: .color(.white.opacity(0.14))
                )
                context.stroke(
                    Path(roundedRect: secondCard, cornerRadius: LuttyTheme.badgeCornerRadius),
                    with: .color(.white.opacity(0.88)),
                    lineWidth: 1.25
                )

                // Subtle diagonal Ken Burns zoom/drift arrow
                let start = CGPoint(x: size.width * 0.66, y: size.height * 0.64)
                let end = CGPoint(x: size.width * 0.82, y: size.height * 0.36)
                var arrow = Path()
                arrow.move(to: start)
                arrow.addLine(to: end)
                arrow.move(to: CGPoint(x: end.x - 5, y: end.y + 1))
                arrow.addLine(to: end)
                arrow.addLine(to: CGPoint(x: end.x - 1, y: end.y + 6))
                context.stroke(arrow, with: .color(.white.opacity(0.82)), lineWidth: 1.25)
            }

        case .screensaver:
            // Wide serene drift horizon line with gentle motion dots.
            Canvas { context, size in
                let y = size.height * 0.64
                var horizon = Path()
                horizon.move(to: CGPoint(x: size.width * 0.12, y: y))
                horizon.addLine(to: CGPoint(x: size.width * 0.88, y: y))
                context.stroke(
                    horizon,
                    with: .linearGradient(
                        Gradient(colors: [.clear, .white.opacity(0.55), .clear]),
                        startPoint: CGPoint(x: size.width * 0.12, y: y),
                        endPoint: CGPoint(x: size.width * 0.88, y: y)
                    ),
                    lineWidth: 1
                )
            }

        case .dayVibe:
            // Bright airy sun-flare arcs radiating from upper right.
            Canvas { context, size in
                let origin = CGPoint(x: size.width * 0.84, y: size.height * 0.18)
                for (radius, alpha) in [(CGFloat(12), 0.55), (CGFloat(22), 0.32), (CGFloat(34), 0.16)] {
                    let ring = CGRect(
                        x: origin.x - radius,
                        y: origin.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )
                    context.stroke(
                        Path(ellipseIn: ring),
                        with: .color(Color(.sRGB, red: 1.0, green: 0.94, blue: 0.72, opacity: alpha)),
                        lineWidth: 1.1
                    )
                }
                let core = CGRect(x: origin.x - 4.5, y: origin.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: core), with: .color(.white.opacity(0.92)))
            }

        case .nightVibe:
            // Crisp horizontal mood divider + neon glow dot.
            Canvas { context, size in
                let y = size.height * 0.50
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(
                    line,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(.sRGB, red: 0.14, green: 0.92, blue: 1.0, opacity: 0.9),
                            Color(.sRGB, red: 0.96, green: 0.22, blue: 0.74, opacity: 0.9),
                        ]),
                        startPoint: CGPoint(x: 0, y: y),
                        endPoint: CGPoint(x: size.width, y: y)
                    ),
                    lineWidth: 1.4
                )
            }

        case .partyVibe:
            // Punchy tilted zoom frame + rapid multi-colour flash-cut strobe bars along bottom.
            Canvas { context, size in
                // Tilted punch-zoom frame
                let frameRect = CGRect(
                    x: size.width * 0.22,
                    y: size.height * 0.14,
                    width: size.width * 0.56,
                    height: size.height * 0.54
                )
                context.drawLayer { layer in
                    layer.translateBy(x: frameRect.midX, y: frameRect.midY)
                    layer.rotate(by: .degrees(-4.5))
                    layer.translateBy(x: -frameRect.midX, y: -frameRect.midY)
                    layer.stroke(
                        Path(roundedRect: frameRect, cornerRadius: LuttyTheme.badgeCornerRadius),
                        with: .color(.white.opacity(0.86)),
                        lineWidth: 1.3
                    )
                }

                // Rapid multi-colour flash-cut strobe strip along bottom
                let strobeColors: [Color] = [
                    Color(.sRGB, red: 1.0, green: 0.22, blue: 0.68),
                    Color(.sRGB, red: 0.18, green: 0.92, blue: 1.0),
                    Color(.sRGB, red: 1.0, green: 0.86, blue: 0.22),
                    Color(.sRGB, red: 0.66, green: 0.34, blue: 1.0),
                    Color(.sRGB, red: 0.22, green: 0.96, blue: 0.62),
                    Color(.sRGB, red: 1.0, green: 0.34, blue: 0.30),
                ]
                let barH: CGFloat = 4
                let segW = (size.width - 10) / CGFloat(strobeColors.count)
                for (index, color) in strobeColors.enumerated() {
                    let barRect = CGRect(
                        x: 5 + CGFloat(index) * segW + 1,
                        y: size.height - barH - 4,
                        width: max(4, segW - 2),
                        height: barH
                    )
                    context.fill(Path(roundedRect: barRect, cornerRadius: LuttyTheme.badgeCornerRadius), with: .color(color))
                }
            }

        case .cinematic:
            // Bold 2.39:1 black letterbox bars top & bottom + anamorphic horizontal teal/amber lens flare + fade edge.
            Canvas { context, size in
                let barH = max(8, (size.height * 0.19).rounded())
                context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: barH)), with: .color(.black))
                context.fill(Path(CGRect(x: 0, y: size.height - barH, width: size.width, height: barH)), with: .color(.black))

                // Subtle fade-to-black trailing edge cue
                let fadeW = size.width * 0.22
                context.fill(
                    Path(CGRect(x: size.width - fadeW, y: barH, width: fadeW, height: size.height - barH * 2)),
                    with: .linearGradient(
                        Gradient(colors: [.clear, .black.opacity(0.65)]),
                        startPoint: CGPoint(x: size.width - fadeW, y: size.height * 0.5),
                        endPoint: CGPoint(x: size.width, y: size.height * 0.5)
                    )
                )

                // Anamorphic horizontal lens flare streak
                let flareY = size.height * 0.48
                var flare = Path()
                flare.move(to: CGPoint(x: size.width * 0.08, y: flareY))
                flare.addLine(to: CGPoint(x: size.width * 0.92, y: flareY))
                context.stroke(
                    flare,
                    with: .linearGradient(
                        Gradient(colors: [
                            .clear,
                            Color(.sRGB, red: 0.26, green: 0.88, blue: 0.96, opacity: 0.85),
                            .white.opacity(0.95),
                            Color(.sRGB, red: 1.0, green: 0.72, blue: 0.30, opacity: 0.85),
                            .clear,
                        ]),
                        startPoint: CGPoint(x: size.width * 0.08, y: flareY),
                        endPoint: CGPoint(x: size.width * 0.92, y: flareY)
                    ),
                    lineWidth: 1.8
                )
            }

        case .memories:
            // Classic warm photo-print inner border.
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(Color(.sRGB, red: 1.0, green: 0.93, blue: 0.82, opacity: 0.72), lineWidth: 2)
                .padding(4)

        case .noir:
            // Chiaroscuro diagonal shadow slash + dramatic push-in corner brackets.
            Canvas { context, size in
                var slash = Path()
                slash.move(to: CGPoint(x: size.width * 0.58, y: 0))
                slash.addLine(to: CGPoint(x: size.width, y: 0))
                slash.addLine(to: CGPoint(x: size.width, y: size.height))
                slash.addLine(to: CGPoint(x: size.width * 0.30, y: size.height))
                slash.closeSubpath()
                context.fill(slash, with: .color(.black.opacity(0.44)))

                // Dramatic push-in corner brackets
                let insetX: CGFloat = 10
                let insetY: CGFloat = 8
                let arm: CGFloat = 7
                var brackets = Path()
                // Top-left
                brackets.move(to: CGPoint(x: insetX, y: insetY + arm))
                brackets.addLine(to: CGPoint(x: insetX, y: insetY))
                brackets.addLine(to: CGPoint(x: insetX + arm, y: insetY))
                // Top-right
                brackets.move(to: CGPoint(x: size.width - insetX - arm, y: insetY))
                brackets.addLine(to: CGPoint(x: size.width - insetX, y: insetY))
                brackets.addLine(to: CGPoint(x: size.width - insetX, y: insetY + arm))
                // Bottom-left
                brackets.move(to: CGPoint(x: insetX, y: size.height - insetY - arm))
                brackets.addLine(to: CGPoint(x: insetX, y: size.height - insetY))
                brackets.addLine(to: CGPoint(x: insetX + arm, y: size.height - insetY))
                // Bottom-right
                brackets.move(to: CGPoint(x: size.width - insetX - arm, y: size.height - insetY))
                brackets.addLine(to: CGPoint(x: size.width - insetX, y: size.height - insetY))
                brackets.addLine(to: CGPoint(x: size.width - insetX, y: size.height - insetY - arm))
                context.stroke(brackets, with: .color(.white.opacity(0.75)), lineWidth: 1.2)
            }

        case .highlights:
            // Rapid short-segment mini pacing strip along bottom showing fast recap cadence.
            Canvas { context, size in
                let widths: [CGFloat] = [0.16, 0.11, 0.20, 0.13, 0.18, 0.14]
                let gap: CGFloat = 2
                let usableW = size.width - 10 - gap * CGFloat(widths.count - 1)
                var x: CGFloat = 5
                let barH: CGFloat = 5
                let y = size.height - barH - 4
                for (index, frac) in widths.enumerated() {
                    let w = max(4, usableW * frac)
                    let tint: Color = index.isMultiple(of: 2)
                        ? Color(.sRGB, red: 1.0, green: 0.78, blue: 0.24, opacity: 0.95)
                        : .white.opacity(0.82)
                    context.fill(
                        Path(roundedRect: CGRect(x: x, y: y, width: w, height: barH), cornerRadius: LuttyTheme.badgeCornerRadius),
                        with: .color(tint)
                    )
                    x += w + gap
                }
            }

        case .beforeAfter:
            // Crisp vertical split wipe divider + circular wipe handle with left/right arrows.
            Canvas { context, size in
                let midX = size.width * 0.5
                let midY = size.height * 0.5
                var divider = Path()
                divider.move(to: CGPoint(x: midX, y: 0))
                divider.addLine(to: CGPoint(x: midX, y: size.height))
                context.stroke(divider, with: .color(.white.opacity(0.95)), lineWidth: 1.6)

                let knobR: CGFloat = 8
                let knobRect = CGRect(x: midX - knobR, y: midY - knobR, width: knobR * 2, height: knobR * 2)
                context.fill(Path(ellipseIn: knobRect), with: .color(.black.opacity(0.76)))
                context.stroke(Path(ellipseIn: knobRect), with: .color(.white.opacity(0.95)), lineWidth: 1.2)

                var arrows = Path()
                // Left chevron
                arrows.move(to: CGPoint(x: midX - 2, y: midY - 2.6))
                arrows.addLine(to: CGPoint(x: midX - 4.6, y: midY))
                arrows.addLine(to: CGPoint(x: midX - 2, y: midY + 2.6))
                // Right chevron
                arrows.move(to: CGPoint(x: midX + 2, y: midY - 2.6))
                arrows.addLine(to: CGPoint(x: midX + 4.6, y: midY))
                arrows.addLine(to: CGPoint(x: midX + 2, y: midY + 2.6))
                context.stroke(arrows, with: .color(.white), lineWidth: 1.2)
            }

        case .beatSync:
            // Crisp audio waveform & beat pulse ticks aligned to vertical hard-cut markers along bottom.
            Canvas { context, size in
                let sampleCount = 24
                let marginX: CGFloat = 6
                let step = (size.width - marginX * 2) / CGFloat(sampleCount)
                let baseY = size.height - 5
                let beatIndices: Set<Int> = [2, 8, 14, 20]

                for index in 0..<sampleCount {
                    let x = marginX + CGFloat(index) * step + step * 0.5
                    let isBeat = beatIndices.contains(index)
                    let amp: CGFloat = isBeat ? 15 : (4 + CGFloat((index * 7) % 7))
                    var bar = Path()
                    bar.move(to: CGPoint(x: x, y: baseY))
                    bar.addLine(to: CGPoint(x: x, y: max(6, baseY - amp)))
                    context.stroke(
                        bar,
                        with: .color(isBeat
                                     ? Color(.sRGB, red: 0.28, green: 0.96, blue: 0.74)
                                     : .white.opacity(0.55)),
                        lineWidth: isBeat ? 2.0 : 1.2
                    )
                    if isBeat {
                        var cutTick = Path()
                        cutTick.move(to: CGPoint(x: x, y: 6))
                        cutTick.addLine(to: CGPoint(x: x, y: max(8, baseY - amp - 3)))
                        context.stroke(
                            cutTick,
                            with: .color(Color(.sRGB, red: 0.28, green: 0.96, blue: 0.74, opacity: 0.45)),
                            style: StrokeStyle(lineWidth: 1, dash: [2, 2])
                        )
                    }
                }
            }
        }
    }

    // MARK: - Crisp Micro Badges (clarify look/timing without clutter)

    @ViewBuilder
    private var cornerBadges: some View {
        switch style {
        case .cinematic:
            badgeLabel("2.39:1", alignment: .topLeading)
        case .highlights:
            badgeLabel("30s", alignment: .topLeading, highlight: true)
        case .noir:
            badgeLabel("B&W", alignment: .topLeading)
        case .beforeAfter:
            badgeLabel("B|A", alignment: .topLeading)
        case .beatSync:
            badgeLabel("BPM", alignment: .topLeading)
        case .screensaver:
            HStack(spacing: 4) {
                badgeSymbol("infinity")
                badgeSymbol("speaker.slash.fill")
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .nightVibe:
            badgeLabel("B&W · Neon", alignment: .topLeading)
        case .dayVibe:
            badgeSymbol("sun.max.fill")
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .partyVibe:
            badgeSymbol("bolt.fill")
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .memories:
            badgeSymbol("heart.fill")
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        case .slideshow:
            badgeSymbol("photo.on.rectangle.angled")
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }

        if isSelected {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
        }
    }

    private func badgeLabel(_ text: String, alignment: Alignment, highlight: Bool = false) -> some View {
        Text(text)
            .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
            .foregroundStyle(highlight ? .black : .white.opacity(0.95))
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(
                highlight ? Color(.sRGB, red: 1.0, green: 0.80, blue: 0.24) : .black.opacity(0.68),
                in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
            )
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    private func badgeSymbol(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(LuttyTheme.microFont.weight(.semibold))
            .foregroundStyle(isSelected ? LuttyTheme.accent : .white.opacity(0.92))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
    }

    package init(
        style: UnifyStyle,
        backdrop: CGImage?,
        isSelected: Bool
    ) {
        self.style = style
        self.backdrop = backdrop
        self.isSelected = isSelected
    }
}
