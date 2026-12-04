import Compression
import CoreImage
import Foundation
import simd

struct StyleSliders: Sendable {
    var exposure: Float = 0
    var contrast: Float = 0
    var saturation: Float = 0
    var vibrance: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var whites: Float = 0
    var blacks: Float = 0
    var brightness: Float = 0
    var blackPoint: Float = 0
    var hueShift: Float = 0
    var gains: SIMD3<Float> = .one

    var isIdentity: Bool {
        abs(exposure) < 1e-5 && abs(contrast) < 1e-5 && abs(saturation) < 1e-5 && abs(vibrance) < 1e-5
            && abs(highlights) < 1e-5 && abs(shadows) < 1e-5 && abs(whites) < 1e-5 && abs(blacks) < 1e-5
            && abs(brightness) < 1e-5 && abs(blackPoint) < 1e-5 && abs(hueShift) < 1e-5
            && simd_reduce_max(simd_abs(gains - .one)) < 1e-5
    }

    func apply(to image: CIImage) -> CIImage {
        let primary = CIVector(x: CGFloat(exp2(exposure)), y: CGFloat(1 + contrast * 0.8),
                               z: CGFloat(1 + saturation), w: CGFloat(brightness))
        let ranges = CIVector(x: CGFloat(shadows), y: CGFloat(highlights), z: CGFloat(blacks), w: CGFloat(whites))
        let color = CIVector(x: CGFloat(gains.x), y: CGFloat(gains.y), z: CGFloat(gains.z), w: CGFloat(vibrance))
        return StyleKernels.apply(StyleKernels.sliders, to: image,
                                  arguments: [primary, ranges, color, NSNumber(value: blackPoint),
                                              NSNumber(value: hueShift)])
    }
}

enum StylePresets {
    fileprivate static let cameraRaw = "http://ns.adobe.com/camera-raw-settings/1.0/"
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    private static let colorBands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    private static let bandAnchors: [Float] = [0, 30, 60, 120, 180, 240, 275, 315]

    private static let xmpMetadataKeys: Set<String> = [
        "Version", "ProcessVersion", "HasSettings", "HasCrop", "AlreadyApplied", "UUID",
        "SupportsAmount", "SupportsColor", "SupportsMonochrome", "SupportsHighDynamicRange",
        "SupportsNormalDynamicRange", "SupportsSceneReferred", "SupportsOutputReferred",
        "CameraModelRestriction", "Copyright", "ContactInfo", "PresetType", "Cluster",
        "Name", "ShortName", "SortName", "Group", "Description", "ToneCurveName", "ToneCurveName2012",
        "AutoLateralCA", "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit",
        "SharpenRadius", "SharpenDetail", "SharpenEdgeMasking",
        "ColorNoiseReductionDetail", "ColorNoiseReductionSmoothness",
        "LuminanceNoiseReductionDetail", "LuminanceNoiseReductionContrast",
        "PostCropVignetteMidpoint", "PostCropVignetteFeather", "PostCropVignetteRoundness",
        "PostCropVignetteStyle", "PostCropVignetteHighlightContrast",
        "GrainSize", "GrainFrequency", "ColorGradeBlending", "ColorGradeBalance",
        "SplitToningBalance", "ColorGradeGlobalHue", "ColorGradeHighlightHue",
        "ColorGradeMidtoneHue", "ColorGradeShadowHue", "SplitToningHighlightHue", "SplitToningShadowHue",
        "ToneMapStrength", "RawFileName", "ProfileName", "CameraProfileDigest",
        "HDREditMode", "SDRBrightness", "SDRContrast", "SDRClarity",
        "SDRHighlights", "SDRShadows", "SDRWhites", "SDRBlend",
    ]

    static func xmp(_ data: Data, name: String) throws -> Cube {
        let root = try StyleXML.parse(data, format: "XMP")
        let descriptions: [StyleXML.Node]
        if root.namespace == rdf && root.name == "Description" {
            descriptions = [root]
        } else {
            let rdfNode = root.namespace == rdf && root.name == "RDF" ? root : root.child("RDF", namespace: rdf)
            descriptions = rdfNode?.children.filter { $0.namespace == rdf && $0.name == "Description" } ?? []
        }
        var fields: [String: String] = [:]
        var curves: [String: StyleXML.Node] = [:]
        for description in descriptions {
            for (key, value) in description.attributes where key.hasPrefix("crs:") {
                fields[String(key.dropFirst(4))] = value
            }
            for node in description.children where node.namespace == cameraRaw {
                if node.children.isEmpty {
                    fields[node.name] = node.value
                } else {
                    curves[node.name] = node
                }
            }
        }

        var sliders = StyleSliders()
        var applied: [String] = []
        var consumed: Set<String> = []
        var skippedGroups: Set<String> = []

        func numeric(_ key: String) -> Float? {
            guard let raw = fields[key], let number = Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  number.isFinite else { return nil }
            return number
        }

        let processVersion = numeric("ProcessVersion")
        let has2012 = fields.keys.contains { $0.hasSuffix("2012") || $0.hasPrefix("ToneCurvePV2012") }
            || curves.keys.contains { $0.hasPrefix("ToneCurvePV2012") }
        let isPV2012 = processVersion.map { $0 >= 6.7 } ?? has2012

        if isPV2012 {
            consumed.formUnion([
                "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
                "Exposure", "Contrast", "Brightness", "Shadows", "FillLight", "Recovery",
            ])
            if let v = numeric("Exposure2012"), abs(v) > 1e-4 {
                sliders.exposure = bounded(v, -10, 10)
                applied.append("Exposure2012")
            }
            if let v = numeric("Contrast2012"), abs(v) > 1e-4 {
                sliders.contrast = percentage(v)
                applied.append("Contrast2012")
            }
            if let v = numeric("Highlights2012"), abs(v) > 1e-4 {
                sliders.highlights = percentage(v)
                applied.append("Highlights2012")
            }
            if let v = numeric("Shadows2012"), abs(v) > 1e-4 {
                sliders.shadows = percentage(v)
                applied.append("Shadows2012")
            }
            if let v = numeric("Whites2012"), abs(v) > 1e-4 {
                sliders.whites = percentage(v)
                applied.append("Whites2012")
            }
            if let v = numeric("Blacks2012"), abs(v) > 1e-4 {
                sliders.blacks = percentage(v)
                applied.append("Blacks2012")
            }
        } else {
            // PV2003 / PV2010 semantics: Contrast defaults to +25, Brightness to +50, Shadows (black clip) to 5.
            consumed.formUnion(["Exposure", "Contrast", "Brightness", "Shadows", "FillLight", "Recovery"])
            if let v = numeric("Exposure"), abs(v) > 1e-4 {
                sliders.exposure = bounded(v, -10, 10)
                applied.append("Exposure")
            }
            if let v = numeric("Contrast") {
                let delta = v - 25
                if abs(delta) > 1e-4 {
                    sliders.contrast = bounded(delta / 100, -1, 1)
                    applied.append("Contrast")
                }
            }
            if let v = numeric("Brightness") {
                let delta = v - 50
                if abs(delta) > 1e-4 {
                    sliders.brightness = bounded(delta / 150, -1, 1) * 0.15
                    applied.append("Brightness")
                }
            }
            if let v = numeric("Shadows") {
                let delta = v - 5
                if abs(delta) > 1e-4 {
                    sliders.blackPoint = bounded(delta * 0.002, -0.01, 0.19)
                    applied.append("Shadows (Black point)")
                }
            }
            if let v = numeric("FillLight"), abs(v) > 1e-4 {
                sliders.shadows = bounded(v / 100, 0, 1)
                applied.append("FillLight")
            }
            if let v = numeric("Recovery"), abs(v) > 1e-4 {
                sliders.highlights = bounded(-v / 100, -1, 0)
                applied.append("Recovery")
            }
        }

        // White balance: only IncrementalTemperature / IncrementalTint are relative shifts on rendered images.
        consumed.formUnion(["IncrementalTemperature", "IncrementalTint", "Temperature", "Tint", "WhiteBalance"])
        let incTemp = numeric("IncrementalTemperature") ?? 0
        let incTint = numeric("IncrementalTint") ?? 0
        if abs(incTemp) > 1e-4 || abs(incTint) > 1e-4 {
            let warmth = bounded(incTemp / 100, -1, 1)
            let tint = percentage(incTint)
            sliders.gains = SIMD3(1 + 0.24 * warmth + 0.1 * tint, 1 - 0.2 * tint, 1 - 0.28 * warmth + 0.1 * tint)
            if abs(incTemp) > 1e-4 { applied.append("IncrementalTemperature") }
            if abs(incTint) > 1e-4 { applied.append("IncrementalTint") }
        }
        let wbMode = fields["WhiteBalance"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if wbMode != "as shot" && (fields["Temperature"] != nil || fields["Tint"] != nil) {
            skippedGroups.insert("Absolute white balance (requires RAW image data)")
        }

        // Black & White and GrayMixer.
        consumed.formUnion(["ConvertToGrayscale", "Treatment", "Saturation", "Vibrance"])
        let grayscaleFlag = fields["ConvertToGrayscale"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let treatment = fields["Treatment"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isGrayscale = grayscaleFlag == "true" || grayscaleFlag == "1"
            || treatment == "black & white" || treatment == "blackandwhite"

        var grayMixer = [Float](repeating: 0, count: colorBands.count)
        var hasGrayMixer = false
        for (idx, band) in colorBands.enumerated() {
            let key = "GrayMixer" + band
            consumed.insert(key)
            if let v = numeric(key), abs(v) > 1e-4 {
                grayMixer[idx] = bounded(v / 100, -1, 1)
                hasGrayMixer = true
            }
        }

        // 8-band HSL adjustments.
        var hslHue = [Float](repeating: 0, count: colorBands.count)
        var hslSat = [Float](repeating: 0, count: colorBands.count)
        var hslLum = [Float](repeating: 0, count: colorBands.count)
        var hasHSL = false
        for (idx, band) in colorBands.enumerated() {
            let hKey = "HueAdjustment" + band
            let sKey = "SaturationAdjustment" + band
            let lKey = "LuminanceAdjustment" + band
            consumed.formUnion([hKey, sKey, lKey])
            if let v = numeric(hKey), abs(v) > 1e-4 { hslHue[idx] = bounded(v / 100, -1, 1); hasHSL = true }
            if let v = numeric(sKey), abs(v) > 1e-4 { hslSat[idx] = bounded(v / 100, -1, 1); hasHSL = true }
            if let v = numeric(lKey), abs(v) > 1e-4 { hslLum[idx] = bounded(v / 100, -1, 1); hasHSL = true }
        }

        var colorOperation: Cube.Operation?
        if isGrayscale {
            applied.append("Black & White")
            if hasGrayMixer {
                colorOperation = .table(bakeGrayMixerTable(weights: grayMixer))
                applied.append("B&W Mix")
            } else {
                colorOperation = .sliders(grayscaleSliders)
            }
        } else {
            if let v = numeric("Saturation"), abs(v) > 1e-4 {
                sliders.saturation = percentage(v)
                applied.append("Saturation")
            }
            if let v = numeric("Vibrance"), abs(v) > 1e-4 {
                sliders.vibrance = percentage(v)
                applied.append("Vibrance")
            }
            if hasHSL {
                colorOperation = .table(bakeHSLTable(hue: hslHue, saturation: hslSat, luminance: hslLum))
                applied.append("HSL")
            }
        }

        // Tone curves (master + per-channel R/G/B) using monotone cubic spline; drop identity curves.
        func parseXMPCurve(_ key: String) -> (key: String, samples: [Float])? {
            guard let curve = curves[key] else { return nil }
            let entries = curve.child("Seq", namespace: rdf)?.children ?? []
            let points: [SIMD2<Float>] = entries.compactMap { node in
                let parts = node.value.split(separator: ",", omittingEmptySubsequences: false)
                guard node.namespace == rdf, node.name == "li", parts.count == 2,
                      let x = Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                      let y = Float(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
                return SIMD2(x, y) / 255
            }
            guard points.count == entries.count, let samples = StyleTable.sampleCurve(points) else {
                skippedGroups.insert("Tone curve (invalid points)")
                return nil
            }
            return StyleTable.isIdentityCurve(samples) ? nil : (key, samples)
        }

        let curveKey = isPV2012 ? "ToneCurvePV2012" : "ToneCurve"
        let masterCurve = parseXMPCurve(curveKey)
        let redCurve = parseXMPCurve(curveKey + "Red")
        let greenCurve = parseXMPCurve(curveKey + "Green")
        let blueCurve = parseXMPCurve(curveKey + "Blue")
        consumed.formUnion([
            "ToneCurve", "ToneCurvePV2012", "ToneCurvePV2012Red", "ToneCurvePV2012Green", "ToneCurvePV2012Blue",
            "ToneCurveRed", "ToneCurveGreen", "ToneCurveBlue",
        ])

        var operations: [Cube.Operation] = []
        if !sliders.isIdentity {
            operations.append(.sliders(sliders))
        }
        if let curveTable = StyleTable.rgbToneCurve(master: masterCurve?.samples, red: redCurve?.samples,
                                                    green: greenCurve?.samples, blue: blueCurve?.samples) {
            operations.append(.table(curveTable))
            if let k = masterCurve?.key { applied.append(k) }
            if let k = redCurve?.key { applied.append(k) }
            if let k = greenCurve?.key { applied.append(k) }
            if let k = blueCurve?.key { applied.append(k) }
        }

        if let colorOperation { operations.append(colorOperation) }

        // Collect only non-default unsupported keys, grouped by feature.
        for (key, rawValue) in fields where !consumed.contains(key) && !xmpMetadataKeys.contains(key) {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let lower = trimmed.lowercased()
            if lower == "false" || lower == "none" || lower == "default" || lower == "adobe standard"
                || lower == "adobe color" { continue }
            if let number = Float(trimmed), abs(number) < 1e-4 { continue }
            skippedGroups.insert(xmpFeatureGroup(for: key))
        }
        for (key, node) in curves where !consumed.contains(key) && !xmpMetadataKeys.contains(key) {
            if key == "Look" {
                let lookDesc = node.child("Description", namespace: rdf)
                let lookName = lookDesc?.attributes["crs:Name"] ?? lookDesc?.child("Name", namespace: cameraRaw)?.value ?? ""
                let hasTable = lookDesc?.attributes["crs:Table"] != nil || lookDesc?.child("Table", namespace: cameraRaw) != nil
                if !hasTable && (lookName.isEmpty || lookName.lowercased() == "adobe color") { continue }
            }
            skippedGroups.insert(xmpFeatureGroup(for: key))
        }

        guard !operations.isEmpty else {
            if skippedGroups.isEmpty {
                throw LuttyError.message("XMP preset contains only default settings with no visible effect.")
            }
            let summary = skippedGroups.sorted().joined(separator: ", ")
            throw LuttyError.message("XMP preset has no supported non-default adjustments (unsupported: \(summary)).")
        }
        return Cube(title: name, kind: .xmpPartial, operations: operations,
                    applied: applied, skipped: Array(skippedGroups))
    }

    private static func xmpFeatureGroup(for key: String) -> String {
        if key.hasPrefix("ColorGrade") || key.hasPrefix("SplitToning") { return "Color grading" }
        if key.hasPrefix("Clarity") || key == "Texture" || key == "Dehaze" { return "Presence" }
        if key.hasPrefix("Parametric") { return "Parametric tone curve" }
        if key == "PointColors" { return "Point Color" }
        if key == "Look" || key.hasPrefix("CameraProfile") { return "Profile / Look" }
        if key.contains("Mask") || key.contains("Correction") || key == "RetouchAreas" {
            return "Masks / Local adjustments"
        }
        if key.hasPrefix("Grain") || key.contains("Vignette") { return "Effects" }
        if key.hasPrefix("Sharp") || key.hasPrefix("Luminance") || key.hasPrefix("ColorNoise") { return "Detail" }
        if key.hasPrefix("Lens") || key.hasPrefix("Defringe") || key.hasPrefix("Crop")
            || key.hasPrefix("Perspective") || key.hasPrefix("Upright") { return "Optics / Geometry" }
        if key == "ShadowTint" || key.hasSuffix("Hue") || key.hasSuffix("Saturation") || key.hasPrefix("Calibration") {
            return "Camera calibration"
        }
        return key
    }

    static func pp3(_ text: String, name: String, library: [URL] = []) throws -> Cube {
        var sections: [String: [String: String]] = [:]
        var section = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard !section.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";"),
                  let equals = line.firstIndex(of: "=") else { continue }
            let field = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            sections[section, default: [:]][field] = value
        }

        var applied: [String] = []
        var skipped: Set<String> = []
        var sliders = StyleSliders()
        var operations: [Cube.Operation] = []

        let exposureFields = sections["Exposure"] ?? [:]
        func exposureNumeric(_ names: String...) -> (String, Float)? {
            for key in names {
                if let value = exposureFields[key], let number = Float(value), number.isFinite {
                    return (key, number)
                }
            }
            return nil
        }

        let bwFields = sections["Black & White"] ?? [:]
        let bwEnabled = bwFields["Enabled"]?.lowercased() == "true"

        if let (key, v) = exposureNumeric("Compensation", "ExpComp"), abs(v) > 1e-4 {
            sliders.exposure = bounded(v, -10, 10)
            applied.append("Exposure." + key)
        }
        if let (key, v) = exposureNumeric("Contrast"), abs(v) > 1e-4 {
            sliders.contrast = percentage(v)
            applied.append("Exposure." + key)
        }
        if let (key, v) = exposureNumeric("Saturation"), abs(v) > 1e-4 {
            sliders.saturation = percentage(v)
            applied.append("Exposure." + key)
        }

        var bwTable: StyleTable?
        if bwEnabled {
            applied.append("Black & White")
            let method = bwFields["Method"] ?? "Desaturation"
            let autoMix = bwFields["Auto"]?.lowercased() == "true"
            if method.lowercased() == "channelmixer", !autoMix,
               let wr = bwFields["MixerRed"].flatMap(Float.init),
               let wg = bwFields["MixerGreen"].flatMap(Float.init),
               let wb = bwFields["MixerBlue"].flatMap(Float.init),
               wr.isFinite, wg.isFinite, wb.isFinite {
                let sum = wr + wg + wb
                if abs(sum) > 1e-4 {
                    bwTable = bakeChannelMixerGrayscale(weights: SIMD3(wr, wg, wb) / sum)
                }
            }
            if bwTable == nil {
                if method.lowercased() != "desaturation" {
                    skipped.insert("Black & White (\(method) mix)")
                }
            }
        }

        if !sliders.isIdentity {
            operations.append(.sliders(sliders))
        }
        // Exposure curves (Curve, Curve2).
        for (key, modeKey) in [("Curve", "CurveMode"), ("Curve2", "CurveMode2")] {
            guard let value = exposureFields[key] else { continue }
            switch pp3Curve(value) {
            case .identity:
                break
            case .samples(let samples):
                if let table = StyleTable.rgbToneCurve(master: samples, red: nil, green: nil, blue: nil) {
                    operations.append(.table(table))
                    applied.append("Exposure." + key)
                    if let mode = exposureFields[modeKey], !mode.isEmpty, mode.lowercased() != "standard" {
                        skipped.insert("Exposure.\(modeKey) (\(mode))")
                    }
                }
            case .unsupported(let reason):
                skipped.insert("Exposure.\(key) (\(reason))")
            }
        }

        // [RGB Curves] per-channel R/G/B curves.
        if let rgbFields = sections["RGB Curves"], rgbFields["Enabled"]?.lowercased() == "true" {
            func parseChannel(_ key: String) -> [Float]? {
                guard let raw = rgbFields[key] else { return nil }
                switch pp3Curve(raw) {
                case .identity: return nil
                case .samples(let samples): return samples
                case .unsupported(let reason):
                    skipped.insert("RGB Curves.\(key) (\(reason))")
                    return nil
                }
            }
            let r = parseChannel("rcurve")
            let g = parseChannel("gcurve")
            let b = parseChannel("bcurve")
            if let table = StyleTable.rgbToneCurve(master: nil, red: r, green: g, blue: b) {
                operations.append(.table(table))
                applied.append("RGB Curves")
            }
        }

        // [Film Simulation] Hald/cube/3dl reference resolution against library.
        if let filmFields = sections["Film Simulation"], filmFields["Enabled"]?.lowercased() == "true",
           let clutName = filmFields["ClutFilename"], !clutName.isEmpty {
            if let url = libraryLUT(clutName, in: library),
               let look = try? Cube(file: url), look.isTableLUT {
                operations.append(contentsOf: look.lutOperations)
                applied.append("Film Simulation")
            } else {
                skipped.insert("Film Simulation (referenced LUT unavailable)")
            }
        }

        if bwEnabled {
            operations.append(bwTable.map { .table($0) } ?? .sliders(grayscaleSliders))
        }

        // Record non-default unsupported Exposure fields.
        let handledExposure: Set<String> = [
            "Compensation", "ExpComp", "Contrast", "Saturation",
            "Curve", "Curve2", "CurveMode", "CurveMode2", "ClampOOG",
        ]
        for (key, value) in exposureFields where !handledExposure.contains(key) {
            if isDefaultPP3Value(value) { continue }
            skipped.insert("Exposure." + key)
        }

        // Record only enabled or non-default unsupported sections.
        let handledSections: Set<String> = [
            "Version", "General", "Common Properties for Transformations", "Output",
            "Exposure", "Black & White", "RGB Curves", "Film Simulation",
        ]
        for (sec, secFields) in sections where !handledSections.contains(sec) {
            if let enabled = secFields["Enabled"]?.lowercased() {
                if enabled == "false" { continue }
                skipped.insert(sec)
                continue
            }
            if secFields.values.contains(where: { !isDefaultPP3Value($0) }) {
                skipped.insert(sec)
            }
        }

        guard !operations.isEmpty else {
            if skipped.isEmpty {
                throw LuttyError.message("PP3 contains only default settings with no visible effect.")
            }
            let summary = skipped.sorted().joined(separator: ", ")
            throw LuttyError.message("PP3 contains no supported non-default adjustments (unsupported: \(summary)).")
        }
        return Cube(title: name, kind: .pp3Partial, operations: operations, applied: applied, skipped: Array(skipped))
    }

    private enum PP3CurveResult {
        case identity
        case samples([Float])
        case unsupported(String)
    }

    private static func pp3Curve(_ value: String) -> PP3CurveResult {
        let tokens = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let numbers = tokens.compactMap { Float($0) }
        guard tokens.count == numbers.count, numbers.allSatisfy(\.isFinite), let type = numbers.first else {
            return .unsupported("invalid format")
        }
        if type == 0 { return .identity }
        if type == 2 { return .unsupported("parametric curve") }
        if type == 3 { return .unsupported("RawTherapee control-cage curve") }
        guard type == 1 else { return .unsupported("curve type \(type)") }
        guard numbers.count >= 5, numbers.count % 2 == 1 else { return .unsupported("invalid points") }
        let points = stride(from: 1, to: numbers.count, by: 2).map { SIMD2(numbers[$0], numbers[$0 + 1]) }
        guard let samples = StyleTable.sampleCurve(points) else {
            return .unsupported("invalid points")
        }
        return StyleTable.isIdentityCurve(samples) ? .identity : .samples(samples)
    }

    private static func isDefaultPP3Value(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if lower == "false" || lower == "0;" || lower == "0" || lower == "none" || lower == "standard"
            || lower == "linear" || lower == "off" { return true }
        if let n = Float(trimmed), abs(n) < 1e-4 { return true }
        return false
    }

    static func darktable(_ data: Data, name: String, library: [URL]) throws -> Cube {
        let root = try StyleXML.parse(data, format: "darktable style")
        guard root.name == "darktable_style", let style = root.child("style") else {
            throw LuttyError.message("Invalid darktable style XML.")
        }
        let plugins = style.children.filter { $0.name == "plugin" }
        let supported: Set<String> = ["exposure", "colorbalancergb", "lut3d"]

        var enabledPlugins: [(index: Int, module: String, multiPriority: Int, node: StyleXML.Node)] = []
        var skipped: [String] = []

        // Check enabled status BEFORE the unsupported-module gate.
        for (idx, plugin) in plugins.enumerated() {
            let module = plugin.child("operation")?.value ?? "(missing operation)"
            if plugin.child("enabled")?.value == "0" {
                skipped.append(module + " (disabled)")
                continue
            }
            let priority = Int(plugin.child("multi_priority")?.value ?? "") ?? 0
            enabledPlugins.append((idx, module, priority, plugin))
        }

        let unsupported = Set(enabledPlugins.map(\.module)).subtracting(supported).sorted()
        guard unsupported.isEmpty else {
            throw LuttyError.message("Unsupported darktable modules: \(unsupported.joined(separator: ", ")).")
        }

        // Apply in darktable's pixelpipe order: exposure -> colorbalancergb -> lut3d.
        func pipelineOrder(_ module: String) -> Int {
            switch module {
            case "exposure": 0
            case "colorbalancergb": 1
            case "lut3d": 2
            default: 3
            }
        }
        let ordered = enabledPlugins.sorted { lhs, rhs in
            let lo = pipelineOrder(lhs.module), ro = pipelineOrder(rhs.module)
            if lo != ro { return lo < ro }
            if lhs.multiPriority != rhs.multiPriority { return lhs.multiPriority < rhs.multiPriority }
            return lhs.index < rhs.index
        }

        var operations: [Cube.Operation] = []
        var applied: [String] = []

        for entry in ordered {
            let plugin = entry.node
            let module = entry.module
            let version = Int(plugin.child("module")?.value ?? plugin.child("modversion")?.value ?? "")
            let params = darktableParams(plugin.child("op_params")?.value ?? "")
            switch module {
            case "exposure":
                if let version, let params, let values = darktableExposure(params, version: version) {
                    if values.black != 0 || values.scale != 1 {
                        operations.append(.darktableExposure(black: values.black, scale: values.scale))
                        applied.append("exposure")
                    }
                } else {
                    skipped.append("exposure (unsupported parameters or auto exposure)")
                }
            case "colorbalancergb":
                if let version, let params, let colorOps = darktableColor(params, version: version) {
                    if !colorOps.isEmpty {
                        operations.append(contentsOf: colorOps)
                        applied.append("colorbalancergb (global sliders)")
                        skipped.append("colorbalancergb (tonal ranges and reference points)")
                    }
                } else {
                    skipped.append("colorbalancergb (unsupported parameters)")
                }
            default:
                let bytes = params?.prefix(512).prefix { $0 != 0 }
                let path = bytes.flatMap { String(bytes: $0, encoding: .utf8) }
                let colorspace = params.flatMap { word($0, 128) }
                if colorspace != 0 && colorspace != 2 {
                    skipped.append("lut3d (requires sRGB or gamma Rec.709)")
                } else if let path, let url = libraryLUT(path, in: library),
                          let look = try? Cube(file: url), look.isTableLUT {
                    operations.append(contentsOf: look.lutOperations)
                    applied.append("lut3d")
                } else {
                    skipped.append("lut3d (referenced LUT unavailable)")
                }
            }
            if let blend = plugin.child("blendop_params")?.value, !blend.isEmpty, darktableHasActiveBlend(blend) {
                skipped.append(module + " (blending and masks)")
            }
        }
        guard !operations.isEmpty else {
            let details = skipped.isEmpty ? "" : " \(skipped.joined(separator: ", "))."
            throw LuttyError.message("darktable style contains no usable modules." + details)
        }
        let title = root.child("info")?.child("name")?.value
        return Cube(title: title.flatMap { $0.isEmpty ? nil : $0 } ?? name, kind: .dtstylePartial,
                    operations: operations, applied: applied, skipped: skipped)
    }

    private static func darktableHasActiveBlend(_ encoded: String) -> Bool {
        guard let decoded = darktableParams(encoded), let maskMode = word(decoded, 0) else { return true }
        // In darktable blendop_params, mask_mode == 0 means DEVELOP_MASK_DISABLED (no blending/masking).
        return maskMode != 0
    }

    private static func libraryLUT(_ path: String, in library: [URL]) -> URL? {
        let lutExtensions: Set<String> = ["cube", "3dl", "png"]
        let clean = path.replacingOccurrences(of: "\\", with: "/")
        let candidates = Set(library.filter { lutExtensions.contains($0.pathExtension.lowercased()) }.map(\.standardizedFileURL))
        if let exact = candidates.first(where: { $0.path == clean }) { return exact }
        let tail = (clean as NSString).lastPathComponent
        let matching = candidates.filter { $0.lastPathComponent == tail }
        if matching.count == 1 { return matching.first }
        let insensitive = candidates.filter { $0.lastPathComponent.caseInsensitiveCompare(tail) == .orderedSame }
        return insensitive.count == 1 ? insensitive.first : nil
    }

    private static func darktableExposure(_ params: Data, version: Int) -> (black: Float, scale: Float)? {
        let index: Int
        switch version {
        case 2:
            guard params.count >= 12 else { return nil }
            index = 0
        case 3:
            // v3 stores the deflicker flag after black and exposure.
            guard params.count >= 20, word(params, 2) == 0 else { return nil }
            index = 0
        case 4...7:
            let minimumSize = version == 5 ? 20 : (version == 7 ? 28 : 24)
            guard params.count >= minimumSize, word(params, 0) == 0 else { return nil }
            index = 1
        default:
            return nil
        }
        guard let black = float(params, index), var exposure = float(params, index + 1) else { return nil }
        if version == 2, exposure == 0, let gain = float(params, 2), gain > 0 {
            exposure = log2(gain)
        }
        let white = exp2(-bounded(exposure, -18, 18))
        let correctedBlack = black >= white ? white - 0.01 : max(-1, black)
        return (correctedBlack, 1 / (white - correctedBlack))
    }

    static func applyDarktableExposure(to image: CIImage, black: Float, scale: Float) -> CIImage {
        StyleKernels.apply(darktableExposureKernel, to: image, arguments: [NSNumber(value: black), NSNumber(value: scale)])
    }

    private static let darktableExposureKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 exposure(__sample pixel, float black, float scale) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = (linearRGB(p.rgb) - vec3(black)) * scale;
            return premultiply(vec4(displayRGB(rgb), p.a));
        }
        """)!

    private static var grayscaleSliders: StyleSliders {
        StyleSliders(saturation: -1)
    }

    private static func darktableColor(_ params: Data, version: Int) -> [Cube.Operation]? {
        guard (1...5).contains(version), let luminance = float(params, 9),
              let chroma = float(params, 10), let hue = float(params, 11),
              let globalChroma = float(params, 17), let saturation = float(params, 19),
              let hueShift = float(params, 23) else { return nil }
        var values = StyleSliders()
        let globalSaturation = version == 1 ? saturation / 100 : saturation
        values.saturation = bounded(globalChroma + globalSaturation, -1, 1)
        values.hueShift = bounded(hueShift, -180, 180) * .pi / 180
        if version >= 2 { values.brightness += bounded(float(params, 24) ?? 0, -1, 1) * 0.2 }
        if version >= 4 {
            values.vibrance = bounded(float(params, 29) ?? 0, -1, 1)
            values.contrast = bounded(float(params, 31) ?? 0, -1, 1)
        }
        var ops: [Cube.Operation] = []
        if !values.isIdentity {
            ops.append(.sliders(values))
        }
        // Approximate darktable's grading-space global offset in linear Rec.709.
        let clampedChroma = bounded(chroma, 0, 1)
        let clampedLuminance = bounded(luminance, -1, 1)
        if clampedChroma > 1e-4 || abs(clampedLuminance) > 1e-4 {
            let radians = bounded(hue, 0, 360) * .pi / 180
            let raw = SIMD3<Float>(cos(radians), cos(radians - 2 * .pi / 3), cos(radians + 2 * .pi / 3))
            let luma = dot(raw, SIMD3(0.2126, 0.7152, 0.0722))
            let chromaticOffset = (raw - SIMD3(repeating: luma)) * (clampedChroma * 0.15)
            let offset = chromaticOffset + SIMD3(repeating: clampedLuminance)
            ops.insert(.table(bakeLinearOffsetTable(offset: offset)), at: 0)
        }
        return ops
    }

    // MARK: - Baked 3D LUT helpers for B&W Mix, 8-band HSL, and Linear Additive Offset

    private static func hueBandWeights(_ hue: Float) -> [Float] {
        var weights = [Float](repeating: 0, count: bandAnchors.count)
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let n = bandAnchors.count
        var lower = n - 1
        for i in 0..<n {
            if h >= bandAnchors[i] { lower = i }
        }
        let upper = (lower + 1) % n
        let a0 = bandAnchors[lower]
        let a1 = upper == 0 ? 360.0 : bandAnchors[upper]
        let span = a1 - a0
        let t = span > 0 ? min(1, max(0, (h - a0) / span)) : 0
        let smooth = t * t * (3 - 2 * t)
        weights[lower] = 1 - smooth
        weights[upper] = smooth
        return weights
    }

    private static func rgbToHSL(_ r: Float, _ g: Float, _ b: Float) -> (h: Float, s: Float, l: Float) {
        let peak = max(r, max(g, b))
        let trough = min(r, min(g, b))
        let delta = peak - trough
        let l = (peak + trough) * 0.5
        guard delta > 1e-6 else { return (0, 0, l) }
        let denom = 1 - abs(2 * l - 1)
        let s = denom > 1e-6 ? min(1, delta / denom) : 0
        var h: Float
        if peak == r {
            h = 60 * ((g - b) / delta)
        } else if peak == g {
            h = 60 * ((b - r) / delta + 2)
        } else {
            h = 60 * ((r - g) / delta + 4)
        }
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    private static func hslToRGB(_ h: Float, _ s: Float, _ l: Float) -> SIMD3<Float> {
        guard s > 1e-6 else { return SIMD3(repeating: l) }
        let hue = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c * 0.5
        let rgb: SIMD3<Float>
        switch hue {
        case 0..<60: rgb = SIMD3(c, x, 0)
        case 60..<120: rgb = SIMD3(x, c, 0)
        case 120..<180: rgb = SIMD3(0, c, x)
        case 180..<240: rgb = SIMD3(0, x, c)
        case 240..<300: rgb = SIMD3(x, 0, c)
        default: rgb = SIMD3(c, 0, x)
        }
        return simd_clamp(rgb + SIMD3(repeating: m), .zero, .one)
    }

    private static func bakeHSLTable(hue: [Float], saturation: [Float], luminance: [Float],
                                     dimension: Int = 33) -> StyleTable {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let inv = 1.0 / Float(dimension - 1)
        for bi in 0..<dimension {
            let b = Float(bi) * inv
            for gi in 0..<dimension {
                let g = Float(gi) * inv
                for ri in 0..<dimension {
                    let r = Float(ri) * inv
                    let (h, s, l) = rgbToHSL(r, g, b)
                    if s < 1e-5 {
                        values.append(r); values.append(g); values.append(b); values.append(1)
                        continue
                    }
                    let w = hueBandWeights(h)
                    var dH: Float = 0, dS: Float = 0, dL: Float = 0
                    for idx in 0..<w.count where w[idx] > 0 {
                        dH += w[idx] * hue[idx]
                        dS += w[idx] * saturation[idx]
                        dL += w[idx] * luminance[idx]
                    }
                    let outH = h + dH * 30
                    let outS = min(1, max(0, s * (1 + dS)))
                    let lumScale = s * (dL >= 0 ? (1 - l) : l) * 0.5
                    let outL = min(1, max(0, l + dL * lumScale))
                    let out = hslToRGB(outH, outS, outL)
                    values.append(out.x); values.append(out.y); values.append(out.z); values.append(1)
                }
            }
        }
        return StyleTable(dimension: dimension, isCurve: false, values: values)
    }

    private static func bakeGrayMixerTable(weights: [Float], dimension: Int = 33) -> StyleTable {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let inv = 1.0 / Float(dimension - 1)
        for bi in 0..<dimension {
            let b = Float(bi) * inv
            for gi in 0..<dimension {
                let g = Float(gi) * inv
                for ri in 0..<dimension {
                    let r = Float(ri) * inv
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let chroma = max(r, max(g, b)) - min(r, min(g, b))
                    let y: Float
                    if chroma < 1e-5 {
                        y = luma
                    } else {
                        let (h, _, _) = rgbToHSL(r, g, b)
                        let w = hueBandWeights(h)
                        var shift: Float = 0
                        for idx in 0..<w.count where w[idx] > 0 { shift += w[idx] * weights[idx] }
                        y = min(1, max(0, luma + shift * chroma * 0.55))
                    }
                    values.append(y); values.append(y); values.append(y); values.append(1)
                }
            }
        }
        return StyleTable(dimension: dimension, isCurve: false, values: values)
    }

    /// Affine RGB channel mixer baked into an exact 2x2x2 3D LUT.
    private static func bakeChannelMixerGrayscale(weights: SIMD3<Float>) -> StyleTable {
        var values: [Float] = []
        values.reserveCapacity(8 * 4)
        for bi in 0...1 {
            for gi in 0...1 {
                for ri in 0...1 {
                    let y = min(1, max(0, weights.x * Float(ri) + weights.y * Float(gi) + weights.z * Float(bi)))
                    values.append(y); values.append(y); values.append(y); values.append(1)
                }
            }
        }
        return StyleTable(dimension: 2, isCurve: false, values: values)
    }

    private static func bakeLinearOffsetTable(offset: SIMD3<Float>, dimension: Int = 17) -> StyleTable {
        func from709(_ x: Float) -> Float {
            x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1.0 / 0.45)
        }
        func to709(_ x: Float) -> Float {
            let v = max(0, x)
            return v < 0.018 ? 4.5 * v : 1.099 * pow(v, 0.45) - 0.099
        }
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let inv = 1.0 / Float(dimension - 1)
        for bi in 0..<dimension {
            let b = from709(Float(bi) * inv) + offset.z
            for gi in 0..<dimension {
                let g = from709(Float(gi) * inv) + offset.y
                for ri in 0..<dimension {
                    let r = from709(Float(ri) * inv) + offset.x
                    values.append(to709(r))
                    values.append(to709(g))
                    values.append(to709(b))
                    values.append(1)
                }
            }
        }
        return StyleTable(dimension: dimension, isCurve: false, values: values)
    }

    private static func word(_ data: Data, _ index: Int) -> UInt32? {
        let offset = index * 4
        guard offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func float(_ data: Data, _ index: Int) -> Float? {
        guard let word = word(data, index) else { return nil }
        let value = Float(bitPattern: word)
        return value.isFinite ? value : nil
    }

    private static func darktableParams(_ encoded: String) -> Data? {
        // darktable prefixes zlib/base64 blobs with gz and a two-digit ratio.
        // Use a fixed bound for the known modules instead of trusting that ratio.
        let bound = 32 * 1024
        if encoded.hasPrefix("gz") {
            guard encoded.utf8.count <= bound * 2,
                  let zlib = Data(base64Encoded: String(encoded.dropFirst(4))), zlib.count > 6 else { return nil }
            var output = Data(count: bound)
            let count = output.withUnsafeMutableBytes { dst in
                zlib.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, bound,
                                              src.bindMemory(to: UInt8.self).baseAddress! + 2, zlib.count - 6,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            return count > 0 && count < bound ? Data(output.prefix(count)) : nil
        }
        let bytes = Array(encoded.utf8)
        guard !bytes.isEmpty, bytes.count <= bound * 2, bytes.count % 2 == 0 else { return nil }
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        var result = Data()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard let high = hex(bytes[index]), let low = hex(bytes[index + 1]) else { return nil }
            result.append((high << 4) | low)
        }
        return result
    }

    private static func bounded(_ value: Float, _ minimum: Float, _ maximum: Float) -> Float {
        min(maximum, max(minimum, value))
    }

    private static func percentage(_ value: Float?) -> Float { bounded((value ?? 0) / 100, -1, 1) }
}

private final class StyleXML: NSObject, XMLParserDelegate {
    struct Node {
        let name: String
        let namespace: String?
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

        func child(_ name: String, namespace: String? = nil) -> Node? {
            children.first { $0.name == name && $0.namespace == namespace }
        }
    }

    private var root: Node?
    private var stack: [Node] = []
    private var prefixes: [String: [String]] = [:]
    private var nodeCount = 0
    private var textBytes = 0

    static func parse(_ data: Data, format: String) throws -> Node {
        let reader = StyleXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else {
            throw LuttyError.message("Invalid or oversized \(format) XML.")
        }
        return root
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        nodeCount += 1
        guard nodeCount <= 50_000, stack.count < 64 else {
            parser.abortParsing()
            return
        }
        var attributes: [String: String] = [:]
        for (key, value) in attributeDict.sorted(by: { $0.key < $1.key }) {
            let parts = key.split(separator: ":", maxSplits: 1)
            if parts.count == 2, prefixes[String(parts[0])]?.last == StylePresets.cameraRaw {
                attributes["crs:" + parts[1]] = value
            }
        }
        stack.append(Node(name: elementName, namespace: namespaceURI.flatMap { $0.isEmpty ? nil : $0 },
                          attributes: attributes))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBytes += string.utf8.count
        guard textBytes <= 32 * 1024 * 1024 else {
            parser.abortParsing()
            return
        }
        if !stack.isEmpty { stack[stack.count - 1].text.append(string) }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            self.parser(parser, foundCharacters: text)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let node = stack.popLast() else { return }
        if stack.isEmpty {
            root = node
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }
}
