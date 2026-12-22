import CoreGraphics
import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ViewerZoomScaleTests {
    private func scale(_ width: Double, _ height: Double, rule: ViewerFitRule = .standard,
                       backing: Double = 2) throws -> ViewerZoomScale {
        try #require(ViewerZoomScale(picturePixels: CGSize(width: width, height: height),
                                     viewportPixels: CGSize(width: 2000, height: 1000),
                                     backingScale: backing, rule: rule))
    }

    @Test func fitEnlargesSmallMediaToOnePointPerPixelAndNoFurther() throws {
        let small = try scale(400, 200)
        #expect(abs(small.percent(atZoom: small.fitZoom) - 200) < 1e-9)
        #expect(small.readout(zoom: small.fitZoom, mode: .fit) == "Fit · 200%")

        // 1500 px wide would pass the viewer's edges at 200%, so it stops at the viewer.
        let medium = try scale(1500, 750)
        #expect(medium.fitZoom == 1)
        let large = try scale(8000, 4000)
        #expect(large.fitZoom == 1)
        #expect(large.readout(zoom: 1, mode: .fit) == "Fit · 25%")

        let standardDisplay = try scale(400, 200, backing: 1)
        #expect(standardDisplay.readout(zoom: standardDisplay.fitZoom, mode: .fit) == "Fit · 100%")
    }

    @Test func fitRuleIsTheOneSwitchForTheOpeningZoom() throws {
        #expect(ViewerFitRule.standard == .onePointPerPixel)
        let plan131 = try scale(400, 200, rule: .neverEnlarge)
        #expect(abs(plan131.percent(atZoom: plan131.fitZoom) - 100) < 1e-9)
        #expect(try scale(400, 200, rule: .fillViewer).fitZoom == 1)
    }

    @Test func theSettingChoosesTheOpeningZoom() throws {
        #expect(ViewerFitRule(opening: .fit) == .standard)
        let small = try scale(400, 200, rule: ViewerFitRule(opening: .actualSize))
        #expect(abs(small.percent(atZoom: small.fitZoom) - 100) < 1e-9)
        // A picture larger than the preview still fits it.
        #expect(try scale(8000, 4000, rule: ViewerFitRule(opening: .actualSize)).fitZoom == 1)
    }

    @Test func fullScreenIgnoresTheEnlargementCap() throws {
        let subject = try scale(400, 200, rule: .fullScreen)
        #expect(subject.fitZoom == 1)
        #expect(subject.readout(zoom: subject.fitZoom, mode: .fit) == "Fit · 500%")
    }

    @Test func fitGrowsWithTheViewerUntilTheCap() throws {
        // Hiding the timeline and expanding the preview each give a 960 × 540 clip more room.
        let clip = CGSize(width: 960, height: 540)
        let widths = try [(1600.0, 700.0), (1600, 900), (2600, 1600)].map { size in
            let subject = try #require(ViewerZoomScale(
                picturePixels: clip, viewportPixels: CGSize(width: size.0, height: size.1), backingScale: 2))
            return subject.percent(atZoom: subject.fitZoom)
        }
        #expect(widths[0] < widths[1] && widths[1] < widths[2])
        #expect(abs(widths[2] - 200) < 1e-9)
    }

    @Test func percentagesAlwaysMeanActualPixels() throws {
        for size in [(40.0, 20.0), (1500, 750), (12000, 9000)] {
            let subject = try scale(size.0, size.1)
            for percent in [100.0, 200, 400] {
                let zoom = subject.zoom(forPercent: percent)
                #expect(abs(subject.percent(atZoom: zoom) - percent) < 1e-6)
                #expect(subject.readout(zoom: zoom, mode: .custom) == "\(Int(percent))%")
            }
        }
    }

    @Test func toggleAlternatesFitWithActualPixels() throws {
        let large = try scale(8000, 4000)
        #expect(large.toggledPercent(from: .fit) == 100)
        #expect(large.toggledPercent(from: .actualPixels) == nil)
        #expect(large.toggledPercent(from: .custom) == nil)
        // When Fit already shows actual pixels, 100% would do nothing.
        #expect(try scale(2000, 1000).toggledPercent(from: .fit) == 200)
    }

    @Test(arguments: [PictureAnchor.center, .bottom])
    func zoomHoldsThePictureUnderThePointer(anchor: PictureAnchor) throws {
        let subject = try scale(8000, 3000)
        let pointer = CGPoint(x: 700, y: 260)
        let start = try #require(fraction(at: pointer, subject, zoom: 2, pan: .zero, anchor: anchor))
        let pan = subject.pan(.zero, from: 2, to: 3.5, keeping: pointer, anchor: anchor)
        let end = try #require(fraction(at: pointer, subject, zoom: 3.5, pan: pan, anchor: anchor))
        #expect(abs(start.x - end.x) < 0.002)
        #expect(abs(start.y - end.y) < 0.002)
    }

    @Test func panStopsAtThePictureEdgesAndResetsAtFit() throws {
        let subject = try scale(8000, 4000)
        // At zoom 2 the picture is 2000 × 1000 points in a 1000 × 500 point viewer.
        #expect(subject.clampedPan(CGSize(width: 9000, height: -9000), zoom: 2) == CGSize(width: 500, height: -250))
        #expect(subject.clampedPan(CGSize(width: 40, height: 40), zoom: 1) == .zero)
        #expect(subject.pan(CGSize(width: 500, height: 0), from: 2, to: 1, keeping: .zero, anchor: .center) == .zero)
    }

    @Test func refusesEmptySizes() {
        #expect(ViewerZoomScale(picturePixels: .zero, viewportPixels: CGSize(width: 10, height: 10), backingScale: 2) == nil)
        #expect(ViewerZoomScale(picturePixels: CGSize(width: 10, height: 10), viewportPixels: .zero, backingScale: 2) == nil)
    }

    /// Where `pointer` lands in the picture, 0…1, through the fit the viewer draws with.
    private func fraction(at pointer: CGPoint, _ scale: ViewerZoomScale, zoom: Double, pan: CGSize,
                          anchor: PictureAnchor) -> CGPoint? {
        PictureFit(extent: CGRect(origin: .zero, size: scale.picturePixels), in: scale.viewportPixels, zoom: zoom,
                   pan: CGSize(width: pan.width * scale.backingScale, height: pan.height * scale.backingScale),
                   anchor: anchor).map {
            CGPoint(x: (pointer.x * scale.backingScale - $0.frame.minX) / $0.frame.width,
                    y: (pointer.y * scale.backingScale - $0.frame.minY) / $0.frame.height)
        }
    }
}
