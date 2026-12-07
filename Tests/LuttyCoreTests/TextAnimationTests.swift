import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TextAnimationTests {
    private static func renderRGBA8(_ image: CIImage, extent: CGRect, engine: GradeEngine) -> [UInt8] {
        let w = Int(extent.width)
        let h = Int(extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { bytes in
            engine.context.render(
                image,
                toBitmap: bytes.baseAddress!,
                rowBytes: w * 4,
                bounds: extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
        return pixels
    }

    @Test func legacyTextOverlayCodableCompatibilityAndDefaultOmission() throws {
        // Legacy JSON without any Plan 112 keys decodes cleanly with documented defaults.
        let legacyJSON = Data("""
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "kind": "text",
          "content": "Legacy Caption",
          "enabled": true,
          "fontName": "Helvetica Neue",
          "fontScale": 0.075,
          "color": {"red": 1, "green": 1, "blue": 1, "alpha": 1},
          "position": [0.5, 0.5],
          "alignment": "center",
          "opacity": 0.9
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(TextOverlay.self, from: legacyJSON)
        #expect(decoded.content == "Legacy Caption")
        #expect(decoded.backingStyle == .none)
        #expect(decoded.backingColor == nil)
        #expect(decoded.backingOpacity == 0.78)
        #expect(decoded.accentColor == nil)
        #expect(decoded.strokeColor == nil)
        #expect(decoded.strokeWidth == 0)
        #expect(decoded.shadowOpacity == 0)
        #expect(decoded.enterAnimation == .none)
        #expect(decoded.exitAnimation == .none)
        #expect(decoded.enterDuration == 0.35)
        #expect(decoded.exitDuration == 0.30)
        #expect(!decoded.hasAnimation)

        // Encoding a default overlay omits all 11 new keys.
        let reencoded = try JSONEncoder().encode(decoded)
        let dict = try #require(try JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        #expect(dict["backingStyle"] == nil)
        #expect(dict["backingColor"] == nil)
        #expect(dict["backingOpacity"] == nil)
        #expect(dict["accentColor"] == nil)
        #expect(dict["strokeColor"] == nil)
        #expect(dict["strokeWidth"] == nil)
        #expect(dict["shadowOpacity"] == nil)
        #expect(dict["enterAnimation"] == nil)
        #expect(dict["exitAnimation"] == nil)
        #expect(dict["enterDuration"] == nil)
        #expect(dict["exitDuration"] == nil)

        // Non-default Plan 112 fields round-trip cleanly.
        var rich = TextOverlay(kind: .text)
        rich.backingStyle = .lowerThirdBar
        rich.backingColor = "#112233"
        rich.backingOpacity = 0.85
        rich.accentColor = "#FF8800"
        rich.strokeColor = "#000000"
        rich.strokeWidth = 2.5
        rich.shadowOpacity = 0.65
        rich.enterAnimation = .slideUp
        rich.exitAnimation = .blurReveal
        rich.enterDuration = 0.5
        rich.exitDuration = 0.4
        #expect(rich.hasAnimation)
        #expect([rich].hasAnimation)

        let richData = try JSONEncoder().encode(rich)
        let richDecoded = try JSONDecoder().decode(TextOverlay.self, from: richData)
        #expect(richDecoded == rich)
    }

    @Test func overlayGlyphCacheIsInvariantAcrossOpacityChanges() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        var full = TextOverlay(kind: .text)
        full.content = "Cache Invariance Check"
        full.opacity = 1.0

        var faded = full
        faded.opacity = 0.35

        let imgFull = try #require(OverlayGlyphs.image(full, text: full.content, bounds: bounds))
        let imgFaded = try #require(OverlayGlyphs.image(faded, text: faded.content, bounds: bounds))

        // Exact same cached CGImage object proves opacity is no longer in OverlayGlyphs.RasterKey!
        #expect(imgFull === imgFaded)
    }

    @Test func animationEvaluatorCurvesCoverStartEnterHoldExitAndEnd() {
        var overlay = TextOverlay(kind: .text)
        overlay.start = 1.0
        overlay.end = 4.0
        overlay.enterDuration = 0.4
        overlay.exitDuration = 0.4

        // Fade
        overlay.enterAnimation = .fade
        overlay.exitAnimation = .fade
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: nil) == .identity)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.0).opacity == 0.0)
        #expect(abs(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.2).opacity - 0.5) < 1e-6)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 2.5) == .identity)
        #expect(abs(TextAnimationEvaluator.evaluate(overlay: overlay, at: 3.8).opacity - 0.5) < 1e-6)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 4.0).opacity == 0.0)

        // Slide Up: starts below resting y (negative offsetY in y-up), reaches 0 at hold.
        overlay.enterAnimation = .slideUp
        overlay.exitAnimation = .slideUp
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.0).offsetY < -0.04)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 2.5).offsetY == 0.0)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 3.9).offsetY > 0.01)

        // Pop: starts scaled down, overshoots slightly above 1.0 near end of enter, rests at 1.0.
        overlay.enterAnimation = .pop
        overlay.exitAnimation = .pop
        let popStart = TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.0)
        let popOvershoot = TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.28)
        let popHold = TextAnimationEvaluator.evaluate(overlay: overlay, at: 2.5)
        let popExit = TextAnimationEvaluator.evaluate(overlay: overlay, at: 3.95)
        #expect(popStart.scale < 0.75)
        #expect(popOvershoot.scale > 1.0)
        #expect(popHold.scale == 1.0)
        #expect(popExit.scale < 0.9)

        // Blur Reveal: high blur at start, 0 at hold, high blur on exit.
        overlay.enterAnimation = .blurReveal
        overlay.exitAnimation = .blurReveal
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.0).blurRadius > 15.0)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 2.5).blurRadius == 0.0)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 3.9).blurRadius > 5.0)

        // Typewriter: monotonic visible character fraction 0 -> 1.
        overlay.enterAnimation = .typewriter
        overlay.exitAnimation = .none
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.0).visibleCharacterFraction == 0.0)
        #expect(abs(TextAnimationEvaluator.evaluate(overlay: overlay, at: 1.2).visibleCharacterFraction - 0.5) < 1e-6)
        #expect(TextAnimationEvaluator.evaluate(overlay: overlay, at: 2.5).visibleCharacterFraction == 1.0)
        #expect(TextAnimationEvaluator.visibleText("HelloWorld", fraction: 0.0) == "")
        #expect(TextAnimationEvaluator.visibleText("HelloWorld", fraction: 0.5) == "Hello")
        #expect(TextAnimationEvaluator.visibleText("HelloWorld", fraction: 1.0) == "HelloWorld")
    }

    @Test func backingsAndAnimationsRenderExpectedPixels() {
        let extent = CGRect(x: 0, y: 0, width: 200, height: 112)
        let engine = GradeEngine()
        let black = CIImage(color: .black).cropped(to: extent)

        // 1. Pill backing paints coloured pixels behind white text.
        var pill = TextOverlay(kind: .text)
        pill.content = "PILL"
        pill.fontScale = 0.14
        pill.backingStyle = .pill
        pill.backingColor = "#2040C0"
        pill.backingOpacity = 0.95
        let pillImg = GradeEngine.compositeText(over: black, overlays: [pill], at: 1.0)
        let pillPx = Self.renderRGBA8(pillImg, extent: extent, engine: engine)
        let blueBackingPixels = stride(from: 0, to: pillPx.count, by: 4).filter {
            Int(pillPx[$0 + 2]) > Int(pillPx[$0]) + 40
        }.count
        #expect(blueBackingPixels > 80, "Pill backing must paint blue capsule pixels behind text")

        // 2. Lower Third Bar paints a leading accent stripe in accent colour.
        var lt = TextOverlay(kind: .text)
        lt.content = "SPEAKER"
        lt.fontScale = 0.12
        lt.position = CGPoint(x: 0.5, y: 0.5)
        lt.backingStyle = .lowerThirdBar
        lt.backingColor = "#141418"
        lt.backingOpacity = 0.92
        lt.accentColor = "#FF3010"
        let ltImg = GradeEngine.compositeText(over: black, overlays: [lt], at: 1.0)
        let ltPx = Self.renderRGBA8(ltImg, extent: extent, engine: engine)
        let accentPixels = stride(from: 0, to: ltPx.count, by: 4).filter {
            Int(ltPx[$0]) > 180 && Int(ltPx[$0 + 1]) < 90 && Int(ltPx[$0 + 2]) < 70
        }.count
        #expect(accentPixels > 15, "Lower Third Bar must render visible leading accent stripe")

        // 3. Frosted backing blurs a sharp checkerboard backdrop inside its rounded box.
        let checker = CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputColor0": CIColor.white,
            "inputColor1": CIColor.black,
            "inputWidth": 4.0,
        ])!.outputImage!.cropped(to: extent)
        var frosted = TextOverlay(kind: .text)
        frosted.content = "FROST"
        frosted.fontScale = 0.14
        frosted.backingStyle = .frosted
        frosted.backingColor = "#202838"
        frosted.backingOpacity = 0.5
        let frostedImg = GradeEngine.compositeText(over: checker, overlays: [frosted], at: 1.0)
        let frostedPx = Self.renderRGBA8(frostedImg, extent: extent, engine: engine)
        // Blurred frosted interior creates mid-tone pixels (checkerboard alone only has 0 and 255).
        let midTonePixels = stride(from: 0, to: frostedPx.count, by: 4).filter {
            frostedPx[$0] > 20 && frostedPx[$0] < 235
        }.count
        #expect(midTonePixels > 150, "Frosted backing must blur and tint the backdrop")

        // 4. Fade animation renders dimmer at mid-enter than at hold.
        var fade = TextOverlay(kind: .text)
        fade.content = "FADE"
        fade.fontScale = 0.16
        fade.start = 0.0
        fade.end = 3.0
        fade.enterAnimation = .fade
        fade.enterDuration = 1.0
        let fadeMid = Self.renderRGBA8(GradeEngine.compositeText(over: black, overlays: [fade], at: 0.5), extent: extent, engine: engine)
        let fadeHold = Self.renderRGBA8(GradeEngine.compositeText(over: black, overlays: [fade], at: 1.5), extent: extent, engine: engine)
        let midSum = stride(from: 0, to: fadeMid.count, by: 4).reduce(0) { $0 + Int(fadeMid[$1]) }
        let holdSum = stride(from: 0, to: fadeHold.count, by: 4).reduce(0) { $0 + Int(fadeHold[$1]) }
        #expect(midSum > 0 && midSum < Int(Double(holdSum) * 0.7))

        // 5. SlideUp, Pop, BlurReveal, and Typewriter all render finite altered pixels.
        for kind in [TextAnimationKind.slideUp, .pop, .blurReveal, .typewriter] {
            var anim = TextOverlay(kind: .text)
            anim.content = "ANIMATION"
            anim.fontScale = 0.14
            anim.start = 0.0
            anim.end = 3.0
            anim.enterAnimation = kind
            anim.enterDuration = 1.0
            let early = Self.renderRGBA8(GradeEngine.compositeText(over: black, overlays: [anim], at: 0.35), extent: extent, engine: engine)
            let hold = Self.renderRGBA8(GradeEngine.compositeText(over: black, overlays: [anim], at: 1.5), extent: extent, engine: engine)
            let earlyLit = stride(from: 0, to: early.count, by: 4).reduce(0) { $0 + Int(early[$1]) }
            let holdLit = stride(from: 0, to: hold.count, by: 4).reduce(0) { $0 + Int(hold[$1]) }
            #expect(earlyLit > 0 && holdLit > 0)
            if kind == .typewriter {
                #expect(earlyLit < holdLit, "Typewriter must reveal fewer lit pixels early in enter than at hold")
            }
        }
    }

    @Test func upgradedTextPresetsConfigureBackingsAnimationsAndVideoTimingDefaults() {
        let lt = TextPreset.lowerThird.overlay()
        #expect(lt.backingStyle == .lowerThirdBar)
        #expect(lt.enterAnimation == .slideUp)
        #expect(lt.exitAnimation == .fade)
        #expect(lt.hasAnimation)
        #expect(TextPreset.lowerThird.defaultsToTimedOnVideo)

        let sub = TextPreset.subtitle.overlay()
        #expect(sub.backingStyle == .pill)
        #expect(TextPreset.subtitle.defaultsToTimedOnVideo)

        let social = TextPreset.socialCaption.overlay()
        #expect(TextPreset.socialCaption.title == "Social Caption")
        #expect(social.backingStyle == .pill)
        #expect(social.enterAnimation == .pop)
        #expect(social.exitAnimation == .fade)
        #expect(social.hasAnimation)
        #expect(TextPreset.socialCaption.defaultsToTimedOnVideo)

        #expect(TextPreset.openingTitle.defaultsToTimedOnVideo)
        #expect(!TextPreset.signature.defaultsToTimedOnVideo)
        #expect(!TextPreset.copyright.defaultsToTimedOnVideo)
        #expect(!TextPreset.dateStamp.defaultsToTimedOnVideo)
    }
}
