import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

// Temporary measurement harness for the Auto Frame expert pass. Runs only when LUTTY_AUTOFRAME_PROBE is set.

struct ProbeRandom {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
}

enum ProbeScene: String, CaseIterable {
    case horizon, hazyHorizon, lowHorizon, lake, building, interior, portrait, texture, stripes
}

enum ProbeFixture {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
        CGColor(colorSpace: space, components: [r, g, b, a])!
    }

    static func gradient(_ ctx: CGContext, _ rect: CGRect, bottom: CGColor, top: CGColor) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let gradient = CGGradient(colorsSpace: space, colors: [bottom, top] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
        ctx.restoreGState()
    }

    static func blob(_ ctx: CGContext, centre: CGPoint, rx: Double, ry: Double, color c: (Double, Double, Double), alpha: Double) {
        ctx.saveGState()
        ctx.translateBy(x: centre.x, y: centre.y)
        ctx.scaleBy(x: 1, y: ry / rx)
        let gradient = CGGradient(colorsSpace: space, colors: [color(c.0, c.1, c.2, alpha), color(c.0, c.1, c.2, 0)] as CFArray,
                                  locations: [0, 1])!
        ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rx, options: [])
        ctx.restoreGState()
    }

    static func image(_ scene: ProbeScene, tilt: Double, width: Int = 600, height: Int = 400, seed: UInt64 = 7) -> CIImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var random = ProbeRandom(state: seed)
        let w = Double(width), h = Double(height)
        ctx.translateBy(x: w / 2, y: h / 2)
        ctx.rotate(by: tilt * .pi / 180)
        let reach = hypot(w, h)
        let world = CGRect(x: -reach, y: -reach, width: 2 * reach, height: 2 * reach)
        func skyAndSea(level: Double, skyLow: CGColor, skyHigh: CGColor, seaHigh: CGColor, seaLow: CGColor, waves: Int) {
            gradient(ctx, CGRect(x: world.minX, y: level, width: world.width, height: h * 0.9), bottom: skyLow, top: skyHigh)
            ctx.setFillColor(skyHigh)
            ctx.fill(CGRect(x: world.minX, y: level + h * 0.9 - 1, width: world.width, height: reach))
            gradient(ctx, CGRect(x: world.minX, y: level - h * 0.9, width: world.width, height: h * 0.9), bottom: seaLow, top: seaHigh)
            ctx.setFillColor(seaLow)
            ctx.fill(CGRect(x: world.minX, y: world.minY, width: world.width, height: level - h * 0.9 - world.minY + 1))
            for _ in 0..<waves {
                let y = level - 4 - random.range(0, 1) * random.range(0, 1) * h
                let x = random.range(-reach, reach)
                ctx.setFillColor(color(1, 1, 1, random.range(0.05, 0.22)))
                ctx.fill(CGRect(x: x, y: y, width: random.range(8, 46), height: random.range(1, 2.4)))
            }
            for _ in 0..<9 {
                blob(ctx, centre: CGPoint(x: random.range(-reach * 0.7, reach * 0.7), y: level + random.range(0.12, 0.7) * h),
                     rx: random.range(40, 130), ry: random.range(14, 38), color: (1, 1, 1), alpha: random.range(0.35, 0.8))
            }
        }
        switch scene {
        case .horizon:
            skyAndSea(level: h * 0.08, skyLow: color(0.80, 0.88, 0.95), skyHigh: color(0.30, 0.52, 0.88),
                      seaHigh: color(0.10, 0.27, 0.42), seaLow: color(0.04, 0.13, 0.22), waves: 500)
        case .hazyHorizon:
            skyAndSea(level: h * 0.12, skyLow: color(0.74, 0.77, 0.80), skyHigh: color(0.55, 0.66, 0.82),
                      seaHigh: color(0.60, 0.66, 0.71), seaLow: color(0.30, 0.40, 0.48), waves: 350)
        case .lowHorizon:
            skyAndSea(level: -h * 0.22, skyLow: color(0.96, 0.80, 0.62), skyHigh: color(0.35, 0.42, 0.70),
                      seaHigh: color(0.22, 0.24, 0.36), seaLow: color(0.08, 0.09, 0.16), waves: 300)
        case .lake:
            skyAndSea(level: -h * 0.05, skyLow: color(0.78, 0.86, 0.93), skyHigh: color(0.36, 0.56, 0.86),
                      seaHigh: color(0.16, 0.33, 0.40), seaLow: color(0.06, 0.16, 0.22), waves: 260)
            for index in 0..<7 {
                let x = -reach * 0.8 + Double(index) * reach * 0.27 + random.range(-30, 30)
                let peak = random.range(0.14, 0.34) * h, half = random.range(80, 190)
                ctx.setFillColor(color(0.20 + random.range(0, 0.1), 0.26 + random.range(0, 0.08), 0.24, 1))
                ctx.move(to: CGPoint(x: x - half, y: -h * 0.05))
                ctx.addLine(to: CGPoint(x: x + random.range(-30, 30), y: -h * 0.05 + peak))
                ctx.addLine(to: CGPoint(x: x + half, y: -h * 0.05))
                ctx.closePath()
                ctx.fillPath()
            }
        case .building:
            gradient(ctx, world, bottom: color(0.82, 0.88, 0.94), top: color(0.82, 0.88, 0.94))
            gradient(ctx, CGRect(x: world.minX, y: -h * 0.36, width: world.width, height: h), bottom: color(0.80, 0.87, 0.94),
                     top: color(0.40, 0.58, 0.86))
            ctx.setFillColor(color(0.33, 0.33, 0.34))
            ctx.fill(CGRect(x: world.minX, y: world.minY, width: world.width, height: -h * 0.36 - world.minY))
            func facade(_ rect: CGRect, wall: CGColor, columns: Int, rows: Int) {
                ctx.setFillColor(wall)
                ctx.fill(rect)
                let cellW = rect.width / Double(columns), cellH = rect.height / Double(rows)
                for row in 0..<rows {
                    for column in 0..<columns {
                        let window = CGRect(x: rect.minX + (Double(column) + 0.22) * cellW, y: rect.minY + (Double(row) + 0.2) * cellH,
                                            width: cellW * 0.56, height: cellH * 0.6)
                        ctx.setFillColor(color(0.92, 0.92, 0.88))
                        ctx.fill(window.insetBy(dx: -2, dy: -2))
                        let shade = random.range(0.08, 0.3)
                        ctx.setFillColor(color(shade, shade + 0.05, shade + 0.12))
                        ctx.fill(window)
                    }
                }
            }
            facade(CGRect(x: -w * 0.62, y: -h * 0.36, width: w * 0.36, height: h * 0.52), wall: color(0.62, 0.42, 0.33), columns: 4, rows: 4)
            facade(CGRect(x: -w * 0.22, y: -h * 0.36, width: w * 0.5, height: h * 0.78), wall: color(0.78, 0.72, 0.60), columns: 6, rows: 7)
            facade(CGRect(x: w * 0.32, y: -h * 0.36, width: w * 0.4, height: h * 0.6), wall: color(0.52, 0.55, 0.60), columns: 5, rows: 5)
        case .interior:
            ctx.setFillColor(color(0.84, 0.82, 0.76))
            ctx.fill(world)
            ctx.setFillColor(color(0.42, 0.30, 0.20))
            ctx.fill(CGRect(x: world.minX, y: world.minY, width: world.width, height: -h * 0.30 - world.minY))
            ctx.setFillColor(color(0.95, 0.95, 0.93))
            ctx.fill(CGRect(x: world.minX, y: -h * 0.30, width: world.width, height: 9))
            ctx.setFillColor(color(0.93, 0.93, 0.90))
            ctx.fill(CGRect(x: -w * 0.40, y: -h * 0.30, width: w * 0.20, height: h * 0.66))
            ctx.setFillColor(color(0.50, 0.36, 0.25))
            ctx.fill(CGRect(x: -w * 0.385, y: -h * 0.30, width: w * 0.17, height: h * 0.64))
            for (x, y, fw, fh) in [(0.0, 0.05, 0.16, 0.22), (0.22, 0.10, 0.12, 0.16)] {
                ctx.setFillColor(color(0.12, 0.12, 0.12))
                ctx.fill(CGRect(x: w * x, y: h * y, width: w * fw, height: h * fh))
                ctx.setFillColor(color(0.70, 0.76, 0.80))
                ctx.fill(CGRect(x: w * x, y: h * y, width: w * fw, height: h * fh).insetBy(dx: 7, dy: 7))
            }
            ctx.setFillColor(color(0.30, 0.22, 0.16))
            ctx.fill(CGRect(x: w * 0.02, y: -h * 0.22, width: w * 0.36, height: 10))
        case .portrait:
            ctx.setFillColor(color(0.30, 0.36, 0.30))
            ctx.fill(world)
            for _ in 0..<26 {
                blob(ctx, centre: CGPoint(x: random.range(-w, w), y: random.range(-h, h)), rx: random.range(30, 90), ry: random.range(30, 90),
                     color: (random.range(0.3, 0.9), random.range(0.4, 0.9), random.range(0.2, 0.6)), alpha: random.range(0.2, 0.6))
            }
            ctx.setFillColor(color(0.22, 0.24, 0.36))
            ctx.fillEllipse(in: CGRect(x: -w * 0.24, y: -h * 0.95, width: w * 0.48, height: h * 0.9))
            ctx.setFillColor(color(0.86, 0.68, 0.56))
            ctx.fillEllipse(in: CGRect(x: -w * 0.10, y: -h * 0.10, width: w * 0.20, height: h * 0.40))
            ctx.setFillColor(color(0.20, 0.13, 0.08))
            ctx.fillEllipse(in: CGRect(x: -w * 0.11, y: h * 0.14, width: w * 0.22, height: h * 0.20))
        case .texture:
            ctx.setFillColor(color(0.45, 0.45, 0.45))
            ctx.fill(world)
            for _ in 0..<700 {
                let shade = random.range(0.1, 0.9)
                blob(ctx, centre: CGPoint(x: random.range(-reach, reach), y: random.range(-reach, reach)), rx: random.range(5, 22),
                     ry: random.range(5, 22), color: (shade, shade, shade), alpha: random.range(0.4, 0.9))
            }
        case .stripes:
            ctx.rotate(by: 30 * .pi / 180)
            for index in -40...40 {
                ctx.setFillColor(index % 2 == 0 ? color(0.85, 0.85, 0.80) : color(0.20, 0.25, 0.35))
                ctx.fill(CGRect(x: world.minX * 2, y: Double(index) * 34, width: world.width * 2, height: 34))
            }
        }
        // Sensor-like noise so flat areas are not perfectly uniform.
        let data = ctx.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
        for index in 0..<(width * height) {
            let noise = Int((random.next() - 0.5) * 7)
            for channel in 0..<3 { data[index * 4 + channel] = UInt8(max(0, min(255, Int(data[index * 4 + channel]) + noise))) }
        }
        return CIImage(cgImage: ctx.makeImage()!).clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 0.6])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// Rotate a real photograph about its centre and keep the largest upright rectangle of the same shape.
    static func rotated(_ image: CIImage, degrees: Double) -> CIImage {
        let extent = image.extent
        let angle = degrees * .pi / 180
        let rotated = image.transformed(by: CGAffineTransform(translationX: -extent.midX, y: -extent.midY))
            .transformed(by: CGAffineTransform(rotationAngle: angle))
        let c = abs(cos(angle)), s = abs(sin(angle))
        let scale = min(extent.width / (extent.width * c + extent.height * s), extent.height / (extent.width * s + extent.height * c))
        let crop = CGRect(x: -extent.width * scale / 2, y: -extent.height * scale / 2, width: extent.width * scale,
                          height: extent.height * scale).integral.insetBy(dx: 1, dy: 1)
        return rotated.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }
}

/// A bounded sweep: a handful of calls per picture, and it stops at its time limit and writes what it has.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(4)),
      .enabled(if: ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_PROBE"] != nil))
func autoFrameProbe() throws {
    guard let directory = ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_PROBE"] else { return }
    let only = ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_ONLY"]
    let requestedLimit = Int(ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_LIMIT"] ?? "") ?? 180
    let limit = min(220, max(1, requestedLimit))
    let started = ContinuousClock.now
    let deadline = started + .seconds(limit)
    let engine = GradeEngine()
    let tilts: [Double] = [0, 0.5, -2, 5, -12]
    var out = ""
    var overlays = [String]()
    func row(_ name: String, real: Bool, _ make: (Double) -> CIImage) {
        guard only.map({ name.contains($0) }) ?? true, ContinuousClock.now < deadline else { return }
        var cells = [String]()
        for tilt in tilts {
            guard ContinuousClock.now < deadline else { break }
            let level = engine.suggestFrame(for: make(tilt), grade: Grade(), mode: .level)
            cells.append(level.map { String(format: "%+5.2f", $0.geometry.straighten + tilt) } ?? "  -- ")
        }
        out += name.padding(toLength: 24, withPad: " ", startingAt: 0) + cells.joined(separator: " ") + "\n"
        func text(_ advice: FrameAdvice) -> String {
            guard let s = advice.suggestion else { return advice.summary }
            return String(format: "%@ s=%+.1f v=%+.1f h=%+.1f rect=(%.3f %.3f %.3f %.3f)", advice.summary, s.geometry.straighten,
                          s.geometry.vertical, s.geometry.horizontal, s.rectangle.minX, s.rectangle.minY, s.rectangle.width, s.rectangle.height)
        }
        guard ContinuousClock.now < deadline else { return }
        let start = Date()
        let auto = engine.frameAdvice(for: make(0), grade: Grade(), mode: .auto)
        let ms = Date().timeIntervalSince(start) * 1000
        out += "    auto@0 (\(Int(ms)) ms): \(text(auto))\n"
        guard ContinuousClock.now < deadline else { return }
        let compose = engine.frameAdvice(for: make(0), grade: Grade(), mode: .compose)
        out += "    compose@0: \(text(compose))\n"
        if real {
            func r(_ a: FrameAdvice) -> String {
                guard let s = a.suggestion else { return "null" }
                return "[\(s.rectangle.minX),\(s.rectangle.minY),\(s.rectangle.width),\(s.rectangle.height),\(s.geometry.straighten)]"
            }
            overlays.append("\"\(name)\": {\"auto\": \(r(auto)), \"compose\": \(r(compose))}")
        }
    }
    out += "level error (suggested straighten + applied tilt), tilts: \(tilts)\n"
    for scene in ProbeScene.allCases {
        row(scene.rawValue, real: false) { ProbeFixture.image(scene, tilt: $0, width: 360, height: 240) }
    }
    let files = (try? FileManager.default.contentsOfDirectory(atPath: directory))?.filter { $0.hasSuffix(".jpg") }.sorted() ?? []
    for file in files {
        guard ContinuousClock.now < deadline else { break }
        guard let image = CIImage(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(file)) else { continue }
        row(file, real: true) { ProbeFixture.rotated(image, degrees: $0) }
    }
    if ContinuousClock.now >= deadline { out += "stopped at the \(limit) s limit\n" }
    print(out)
    try out.write(toFile: directory + "/probe.txt", atomically: true, encoding: .utf8)
    try ("{" + overlays.joined(separator: ",\n") + "}").write(toFile: directory + "/overlays.json", atomically: true, encoding: .utf8)
}

/// Level accuracy at known tilts on the generated scenes, for `Scripts/autoframe-level-accuracy.sh`, which runs one
/// scene per process under its own deadline and summarises the rows. Writes one tab-separated row per analysis.
/// Runs only when LUTTY_AUTOFRAME_LEVEL names the output file. Optional settings: LUTTY_AUTOFRAME_ONLY (comma-separated
/// scenes), LUTTY_AUTOFRAME_TILTS (comma-separated degrees), LUTTY_AUTOFRAME_LIMIT (seconds, checked before every
/// analysis) and LUTTY_AUTOFRAME_CUES=none (measured lines only, without Vision).
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(4)),
      .enabled(if: ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_LEVEL"] != nil))
func autoFrameLevelAccuracy() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let output = environment["LUTTY_AUTOFRAME_LEVEL"] else { return }
    let only = environment["LUTTY_AUTOFRAME_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    let tilts = (environment["LUTTY_AUTOFRAME_TILTS"] ?? "0,0.5,-0.5,1,-2,3,5,-8,-12")
        .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    let limit = min(220, max(1, Int(environment["LUTTY_AUTOFRAME_LIMIT"] ?? "") ?? 180))
    let linesOnly = environment["LUTTY_AUTOFRAME_CUES"] == "none"
    let deadline = ContinuousClock.now + .seconds(limit)
    let engine = GradeEngine()
    var rows = ["scene\ttilt\tsuggested\terror\toutcome\tms\tsummary"]
    var stopped = false
    scenes: for scene in ProbeScene.allCases where only?.contains(scene.rawValue) ?? true {
        for tilt in tilts {
            guard ContinuousClock.now < deadline else {
                stopped = true
                break scenes
            }
            let image = ProbeFixture.image(scene, tilt: tilt, width: 360, height: 240)
            let started = ContinuousClock.now
            let advice = engine.frameAdvice(for: image, grade: Grade(), mode: .level, cues: linesOnly ? FrameCues.none : nil)
            let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
            // The scene is turned counter-clockwise by `tilt`, so a correct straighten is `-tilt`.
            let outcome: String
            let suggested: Double
            if let suggestion = advice.suggestion {
                outcome = "levelled"
                suggested = suggestion.geometry.straighten
            } else if advice.summary.contains("already level") {
                outcome = "claimedLevel"
                suggested = 0
            } else {
                outcome = "abstained"
                suggested = .nan
            }
            let error = suggested + tilt
            rows.append([scene.rawValue, String(format: "%g", tilt), String(format: "%.2f", suggested), String(format: "%.2f", error),
                         outcome, String(format: "%.0f", milliseconds), advice.summary.replacingOccurrences(of: "\t", with: " ")]
                .joined(separator: "\t"))
        }
    }
    if stopped { rows.append("# stopped at the \(limit) s limit") }
    try (rows.joined(separator: "\n") + "\n").write(toFile: output, atomically: true, encoding: .utf8)
}
