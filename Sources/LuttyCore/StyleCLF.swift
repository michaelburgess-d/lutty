import CoreImage
import Foundation
import simd

/// Academy/ASC Common LUT Format (CLF v3) and Autodesk CTF parser and baker.
public enum StyleCLF {
    public enum BitDepth: String, Sendable, Equatable {
        case uint8 = "8i"
        case uint10 = "10i"
        case uint12 = "12i"
        case uint16 = "16i"
        case float16 = "16f"
        case float32 = "32f"

        public var scale: Double {
            switch self {
            case .uint8: 255.0
            case .uint10: 1023.0
            case .uint12: 4095.0
            case .uint16: 65535.0
            case .float16, .float32: 1.0
            }
        }
    }

    public enum LUT1DInterpolation: String, Sendable, Equatable {
        case linear
        case cubic
    }

    public enum LUT3DInterpolation: String, Sendable, Equatable {
        case trilinear
        case tetrahedral
    }

    public enum LogStyle: String, Sendable, Equatable {
        case log10
        case antiLog10
        case log2
        case antiLog2
        case linToLog
        case logToLin
        case cameraLinToLog
        case cameraLogToLin
    }

    public enum ExponentStyle: String, Sendable, Equatable, CaseIterable {
        case basicFwd
        case basicRev
        case basicMirrorFwd
        case basicMirrorRev
        case basicPassThruFwd
        case basicPassThruRev
        case monCurveFwd
        case monCurveRev
        case monCurveMirrorFwd
        case monCurveMirrorRev

        var isMonCurve: Bool {
            switch self {
            case .monCurveFwd, .monCurveRev, .monCurveMirrorFwd, .monCurveMirrorRev: true
            default: false
            }
        }

        /// Mirror and pass-through styles define negative input explicitly instead of clamping it to zero.
        var definesNegativeInput: Bool {
            switch self {
            case .basicMirrorFwd, .basicMirrorRev, .basicPassThruFwd, .basicPassThruRev,
                 .monCurveMirrorFwd, .monCurveMirrorRev: true
            default: false
            }
        }
    }

    public enum CDLStyle: String, Sendable, Equatable {
        case fwd = "Fwd"
        case rev = "Rev"
        case fwdNoClamp = "FwdNoClamp"
        case revNoClamp = "RevNoClamp"

        init?(caseInsensitive raw: String) {
            switch raw.lowercased() {
            case "fwd": self = .fwd
            case "rev": self = .rev
            case "fwdnoclamp": self = .fwdNoClamp
            case "revnoclamp": self = .revNoClamp
            default: return nil
            }
        }
    }

    public struct IndexMapEntry: Sendable, Equatable {
        public let input: Double
        public let index: Double
    }

    public struct LUT1DNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let halfDomain: Bool
        public let rawHalfs: Bool
        public let interpolation: LUT1DInterpolation
        /// `hueAdjust="dw3"`: after the per-channel lookup, the middle channel is restored to its original
        /// relative position between the new minimum and maximum, so the LUT is not separable.
        public let hueAdjust: Bool
        public let length: Int
        public let channels: Int
        /// Table entries in `outBitDepth` units (already decoded from half bits if `rawHalfs`).
        public let values: [Double]
        public let indexMap: [IndexMapEntry]?
    }

    public struct LUT3DNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let interpolation: LUT3DInterpolation
        public let dimR: Int
        public let dimG: Int
        public let dimB: Int
        /// Entries in CLF native order (Blue fastest, Red slowest), in `outBitDepth` units.
        public let values: [SIMD3<Double>]
        public let indexMap: [IndexMapEntry]?
    }

    public struct MatrixNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let row0: SIMD3<Double>
        public let row1: SIMD3<Double>
        public let row2: SIMD3<Double>
        public let offset: SIMD3<Double>
    }

    public struct RangeNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let clamp: Bool
        public let minInValue: Double?
        public let maxInValue: Double?
        public let minOutValue: Double?
        public let maxOutValue: Double?
    }

    public struct LogParams: Sendable, Equatable {
        public var base: Double = 2.0
        public var logSideSlope: Double = 1.0
        public var logSideOffset: Double = 0.0
        public var linSideSlope: Double = 1.0
        public var linSideOffset: Double = 0.0
        public var linSideBreak: Double?
        public var linearSlope: Double?
    }

    public struct LogNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let style: LogStyle
        public let paramsR: LogParams
        public let paramsG: LogParams
        public let paramsB: LogParams
    }

    public struct ExponentParams: Sendable, Equatable {
        public var exponent: Double
        public var offset: Double = 0.0
    }

    public struct ExponentNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let style: ExponentStyle
        public let paramsR: ExponentParams
        public let paramsG: ExponentParams
        public let paramsB: ExponentParams
    }

    public struct ASCCDLNode: Sendable {
        public let id: String?
        public let name: String?
        public let inBitDepth: BitDepth
        public let outBitDepth: BitDepth
        public let style: CDLStyle
        public let slope: SIMD3<Double>
        public let offset: SIMD3<Double>
        public let power: SIMD3<Double>
        public let saturation: Double
    }

    public enum ProcessNode: Sendable {
        case lut1D(LUT1DNode)
        case lut3D(LUT3DNode)
        case matrix(MatrixNode)
        case range(RangeNode)
        case log(LogNode)
        case exponent(ExponentNode)
        case ascCDL(ASCCDLNode)

        var isSeparable1D: Bool {
            switch self {
            case .lut1D(let lut): !lut.hueAdjust
            case .range, .log, .exponent: true
            case .lut3D, .matrix, .ascCDL: false
            }
        }
    }

    public struct ProcessList: Sendable {
        public let id: String?
        public let name: String?
        public let compCLFVersion: String?
        public let inputDescriptor: String?
        public let outputDescriptor: String?
        public let descriptions: [String]
        public let nodes: [ProcessNode]

        /// Effective normalized input domain `[low, high]`, which the baked tables clamp to.
        /// Extends beyond `[0, 1]` when the leading `Range` node declares an extended input domain, and to
        /// `[-1, 1]` when the list opens with a mirror or pass-through Exponent, whose definition covers
        /// negative input. Input outside the domain is clamped to it, as `Cube.Metadata` reports.
        public var inputDomain: (low: Double, high: Double) {
            guard case .range(let first) = nodes.first else {
                if case .exponent(let exponent) = nodes.first, exponent.style.definesNegativeInput { return (-1, 1) }
                return (0, 1)
            }
            let scale = first.inBitDepth.scale
            return (min(0, (first.minInValue ?? 0) / scale), max(1, (first.maxInValue ?? scale) / scale))
        }

        /// Evaluates the full process list on a normalized RGB triplet.
        public func evaluate(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
            StyleCLF.evaluate(nodes[...], rgb)
        }
    }

    // MARK: - Public Entry Points

    public static func parse(_ data: Data) throws -> ProcessList {
        let root = try CLFXMLReader.parse(data)
        guard root.name == "ProcessList" else {
            throw LuttyError.message("Expected CLF root element <ProcessList>, found <\(root.name)>.")
        }

        let listID = nonEmpty(root.attributes["id"])
        let listName = nonEmpty(root.attributes["name"])
        let clfVersion = nonEmpty(root.attributes["compCLFversion"])
        let ctfVersion = nonEmpty(root.attributes["version"])
        let isCTF = clfVersion == nil && ctfVersion != nil
        let version = clfVersion ?? ctfVersion

        var inputDescriptor: String?
        var outputDescriptor: String?
        var descriptions: [String] = []
        var nodes: [ProcessNode] = []
        var previousOutBitDepth: BitDepth = .float32

        for child in root.children {
            switch child.name {
            case "Description":
                let text = child.trimmedText
                if !text.isEmpty { descriptions.append(text) }
            case "InputDescriptor":
                let text = child.trimmedText
                if !text.isEmpty { inputDescriptor = text }
            case "OutputDescriptor":
                let text = child.trimmedText
                if !text.isEmpty { outputDescriptor = text }
            case "Info":
                // Informational metadata block (e.g. AppRelease, Copyright, ACEStransformID).
                continue
            case "LUT1D":
                let node = try parseLUT1D(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.lut1D(node))
            case "LUT3D":
                let node = try parseLUT3D(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.lut3D(node))
            case "Matrix":
                let node = try parseMatrix(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.matrix(node))
            case "Range":
                let node = try parseRange(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.range(node))
            case "Log":
                let node = try parseLog(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.log(node))
            case "Exponent", "Gamma":
                guard child.name == "Exponent" || isCTF else {
                    throw LuttyError.message("Unsupported CLF process node: \(child.name).")
                }
                let node = try parseExponent(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.exponent(node))
            case "ASC_CDL":
                let node = try parseASCCDL(child, defaultBitDepth: previousOutBitDepth)
                previousOutBitDepth = node.outBitDepth
                nodes.append(.ascCDL(node))
            default:
                throw LuttyError.message("Unsupported CLF process node: \(child.name).")
            }
        }

        return ProcessList(
            id: listID,
            name: listName,
            compCLFVersion: version,
            inputDescriptor: inputDescriptor,
            outputDescriptor: outputDescriptor,
            descriptions: descriptions,
            nodes: nodes
        )
    }

    static func cube(_ data: Data, name: String, cubeSize: Int = 33) throws -> Cube {
        let processList = try parse(data)
        let title = processList.name ?? name
        let tables = try bake(processList, cubeSize: cubeSize)
        let domain = processList.inputDomain
        var comments = processList.descriptions
        if let input = processList.inputDescriptor {
            comments.append("InputDescriptor: \(input)")
        }
        if let output = processList.outputDescriptor {
            comments.append("OutputDescriptor: \(output)")
        }
        if let id = processList.id {
            comments.append("CLF ID: \(id)")
        }
        let shaperDim = tables.first(where: { $0.isCurve })?.dimension
        let cubeDim = tables.first(where: { !$0.isCurve })?.dimension
        let metadata = Cube.Metadata(
            comments: comments,
            domainMin: SIMD3(repeating: Float(domain.low)),
            domainMax: SIMD3(repeating: Float(domain.high)),
            shaperSize: shaperDim,
            cubeSize: cubeDim,
            inputEncoding: Cube.Encoding.descriptor(processList.inputDescriptor) ?? .unknown,
            outputEncoding: Cube.Encoding.descriptor(processList.outputDescriptor) ?? .unknown
        )
        return Cube(title: title, kind: .clf, operations: tables.map { .table($0) }, metadata: metadata)
    }

    // MARK: - Baking to StyleTable

    static func bake(_ processList: ProcessList, cubeSize: Int = 33) throws -> [StyleTable] {
        let clampedCubeSize = min(max(cubeSize, 2), 128)
        let domain = processList.inputDomain
        let nodes = processList.nodes

        if nodes.isEmpty {
            let identity: [Float] = [0, 0, 0, 1, 1, 1, 1, 1]
            return [StyleTable(dimension: 2, isCurve: true, values: identity)]
        }

        guard let first3D = nodes.firstIndex(where: { !$0.isSeparable1D }),
              let last3D = nodes.lastIndex(where: { !$0.isSeparable1D }) else {
            // Purely 1D process chain: bake directly into a 1D curve StyleTable.
            let table = try bake1D(
                nodes[...],
                low: SIMD3(repeating: Float(domain.low)),
                high: SIMD3(repeating: Float(domain.high))
            )
            return [table]
        }

        var result: [StyleTable] = []
        let leading1D = nodes[..<first3D]
        var middleSlice = nodes[first3D...last3D]
        let trailing1D = nodes[(last3D + 1)...]

        var midLow = SIMD3<Float>(repeating: Float(domain.low))
        var midHigh = SIMD3<Float>(repeating: Float(domain.high))

        // Preserve leading 1D nodes as a high-resolution 1D shaper when non-empty.
        if !leading1D.isEmpty {
            let shaperLow = SIMD3<Float>(repeating: Float(domain.low))
            let shaperHigh = SIMD3<Float>(repeating: Float(domain.high))
            let (shaperTable, outMin, outMax) = try bake1DWithBounds(leading1D, low: shaperLow, high: shaperHigh)

            if outMax.x > outMin.x && outMax.y > outMin.y && outMax.z > outMin.z {
                result.append(shaperTable)
                if middleSlice.count == 1,
                   case .lut3D(let lut) = middleSlice.first!,
                   lut.indexMap == nil,
                   outMin.x >= -1e-6 && outMin.y >= -1e-6 && outMin.z >= -1e-6,
                   outMax.x <= 1.0 + 1e-6 && outMax.y <= 1.0 + 1e-6 && outMax.z <= 1.0 + 1e-6 {
                    // Keep the 3D LUT on its exact native [0, 1] lattice.
                    midLow = .zero
                    midHigh = .one
                } else {
                    midLow = outMin
                    midHigh = outMax
                }
            } else {
                // Degenerate constant shaper: keep merged into the 3D bake.
                middleSlice = nodes[...last3D]
            }
        }

        // Bake middle 3D core.
        let (cubeTable, midOutMin, midOutMax) = try bake3DWithBounds(
            middleSlice,
            low: midLow,
            high: midHigh,
            defaultCubeSize: clampedCubeSize
        )
        result.append(cubeTable)

        // Preserve trailing 1D nodes as a high-resolution 1D table so nonlinear curves
        // after a Matrix or LUT3D retain full precision.
        if !trailing1D.isEmpty {
            var tailLow = midOutMin
            var tailHigh = midOutMax

            // Standard (non-halfDomain) LUT1D clamps its normalized input to [0, 1].
            if case .lut1D(let firstTail) = trailing1D.first!,
               !firstTail.halfDomain,
               firstTail.indexMap == nil {
                for c in 0..<3 {
                    let lo = max(tailLow[c], 0)
                    let hi = min(tailHigh[c], 1)
                    if hi > lo {
                        tailLow[c] = lo
                        tailHigh[c] = hi
                    } else {
                        tailLow[c] = 0
                        tailHigh[c] = 1
                    }
                }
            }

            // Place a constant channel at an endpoint and use the next representable
            // value when a half-unit step would round back to the constant.
            for c in 0..<3 where !(tailHigh[c] > tailLow[c]) {
                let center = tailLow[c]
                let upper = max(center + 0.5, center.nextUp)
                if upper.isFinite {
                    tailHigh[c] = upper
                } else {
                    tailLow[c] = center.nextDown
                }
            }

            let tailTable = try bake1D(trailing1D, low: tailLow, high: tailHigh)
            result.append(tailTable)
        }

        return result
    }

    private static func validateBakeDomain(low: SIMD3<Float>, high: SIMD3<Float>) throws {
        let span = high - low
        guard (0..<3).allSatisfy({ span[$0].isFinite && span[$0] > 0 }) else {
            throw LuttyError.message("CLF bake input domain must have finite, positive spans in the LUT renderer.")
        }
    }

    private static func bake1D(_ nodes: ArraySlice<ProcessNode>, low: SIMD3<Float>, high: SIMD3<Float>) throws -> StyleTable {
        try bake1DWithBounds(nodes, low: low, high: high).table
    }

    private static func bake1DWithBounds(
        _ nodes: ArraySlice<ProcessNode>,
        low: SIMD3<Float>,
        high: SIMD3<Float>
    ) throws -> (table: StyleTable, outMin: SIMD3<Float>, outMax: SIMD3<Float>) {
        try validateBakeDomain(low: low, high: high)
        // Exact copy when the slice is a single linear standard LUT1D over [0, 1].
        if nodes.count == 1,
           case .lut1D(let lut) = nodes.first!,
           !lut.halfDomain,
           lut.indexMap == nil,
           lut.interpolation == .linear,
           low == .zero,
           high == .one,
           lut.length <= 65_536 {
            let invOut = 1.0 / lut.outBitDepth.scale
            var values = [Float]()
            values.reserveCapacity(lut.length * 4)
            var outMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var outMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            if lut.channels == 1 {
                for i in 0..<lut.length {
                    let v = finiteFloat(lut.values[i] * invOut)
                    values.append(contentsOf: [v, v, v, 1])
                    let rgb = SIMD3(repeating: v)
                    outMin = simd_min(outMin, rgb)
                    outMax = simd_max(outMax, rgb)
                }
            } else {
                for i in 0..<lut.length {
                    let r = finiteFloat(lut.values[i * 3] * invOut)
                    let g = finiteFloat(lut.values[i * 3 + 1] * invOut)
                    let b = finiteFloat(lut.values[i * 3 + 2] * invOut)
                    values.append(contentsOf: [r, g, b, 1])
                    let rgb = SIMD3(r, g, b)
                    outMin = simd_min(outMin, rgb)
                    outMax = simd_max(outMax, rgb)
                }
            }
            return (StyleTable(dimension: lut.length, isCurve: true, values: values, low: low, high: high),
                    outMin, outMax)
        }

        let maxSpan = max(high.x - low.x, max(high.y - low.y, high.z - low.z))
        let count: Int
        if nodes.count == 1, case .lut1D(let lut) = nodes.first, !lut.halfDomain {
            count = min(65_536, max(4_096, lut.length))
        } else {
            count = maxSpan > 4.0 ? 16_384 : (maxSpan > 1.0 ? 8_192 : 4_096)
        }
        var values = [Float]()
        values.reserveCapacity(count * 4)
        var outMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var outMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        let denom = Double(count - 1)

        for i in 0..<count {
            let t = Double(i) / denom
            let input = SIMD3<Double>(
                Double(low.x) + t * Double(high.x - low.x),
                Double(low.y) + t * Double(high.y - low.y),
                Double(low.z) + t * Double(high.z - low.z)
            )
            let out = evaluate(nodes, input)
            let rgb = SIMD3<Float>(finiteFloat(out.x), finiteFloat(out.y), finiteFloat(out.z))
            values.append(contentsOf: [rgb.x, rgb.y, rgb.z, 1])
            outMin = simd_min(outMin, rgb)
            outMax = simd_max(outMax, rgb)
        }

        return (StyleTable(dimension: count, isCurve: true, values: values, low: low, high: high),
                outMin, outMax)
    }

    private static func bake3DWithBounds(
        _ nodes: ArraySlice<ProcessNode>,
        low: SIMD3<Float>,
        high: SIMD3<Float>,
        defaultCubeSize: Int
    ) throws -> (table: StyleTable, outMin: SIMD3<Float>, outMax: SIMD3<Float>) {
        try validateBakeDomain(low: low, high: high)
        // The renderer uses tetrahedral interpolation, so only a tetrahedral LUT can be copied exactly.
        if nodes.count == 1,
           case .lut3D(let lut) = nodes.first!,
           lut.dimR == lut.dimG,
           lut.dimG == lut.dimB,
           (2...128).contains(lut.dimR),
           lut.indexMap == nil,
           lut.interpolation == .tetrahedral,
           low == .zero,
           high == .one {
            let size = lut.dimR
            let invOut = 1.0 / lut.outBitDepth.scale
            var values = [Float]()
            values.reserveCapacity(size * size * size * 4)
            var outMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var outMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)

            // StyleTable expects Red fastest, Blue slowest; CLF LUT3D stores Blue fastest, Red slowest.
            for b in 0..<size {
                for g in 0..<size {
                    for r in 0..<size {
                        let sample = lut.values[(r * size + g) * size + b] * invOut
                        let rgb = SIMD3<Float>(finiteFloat(sample.x), finiteFloat(sample.y), finiteFloat(sample.z))
                        values.append(contentsOf: [rgb.x, rgb.y, rgb.z, 1])
                        outMin = simd_min(outMin, rgb)
                        outMax = simd_max(outMax, rgb)
                    }
                }
            }
            return (StyleTable(dimension: size, isCurve: false, values: values, low: low, high: high),
                    outMin, outMax)
        }

        // Determine sampling cube size.
        var maxLUT3DDim = 0
        for node in nodes {
            if case .lut3D(let lut) = node {
                maxLUT3DDim = max(maxLUT3DDim, max(lut.dimR, max(lut.dimG, lut.dimB)))
            }
        }
        let size: Int
        if nodes.count == 1, case .lut3D(let lut) = nodes.first,
           lut.interpolation == .trilinear, lut.indexMap == nil,
           lut.dimR == lut.dimG, lut.dimG == lut.dimB, low == .zero, high == .one {
            // Subdivide each native interval so the bake keeps the original knots.
            let intervals = lut.dimR - 1
            let subdivisions = max(1, min(127 / intervals, (max(defaultCubeSize, 65) - 2) / intervals + 1))
            size = min(128, intervals * subdivisions + 1)
        } else if nodes.contains(where: { node in
            if case .lut1D(let lut) = node { return lut.hueAdjust }
            return false
        }) {
            // A hue-adjusted LUT1D is sampled on a finer lattice: it is exact at the knots and smooth between.
            size = max(defaultCubeSize, 65)
        } else {
            size = max(defaultCubeSize, min(maxLUT3DDim, 65))
        }
        let denom = Double(size - 1)

        var values = [Float]()
        values.reserveCapacity(size * size * size * 4)
        var outMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var outMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)

        for b in 0..<size {
            let tb = Double(b) / denom
            let zb = Double(low.z) + tb * Double(high.z - low.z)
            for g in 0..<size {
                let tg = Double(g) / denom
                let yg = Double(low.y) + tg * Double(high.y - low.y)
                for r in 0..<size {
                    let tr = Double(r) / denom
                    let xr = Double(low.x) + tr * Double(high.x - low.x)
                    let out = evaluate(nodes, SIMD3(xr, yg, zb))
                    let rgb = SIMD3<Float>(finiteFloat(out.x), finiteFloat(out.y), finiteFloat(out.z))
                    values.append(contentsOf: [rgb.x, rgb.y, rgb.z, 1])
                    outMin = simd_min(outMin, rgb)
                    outMax = simd_max(outMax, rgb)
                }
            }
        }

        return (StyleTable(dimension: size, isCurve: false, values: values, low: low, high: high),
                outMin, outMax)
    }

    private static func finiteFloat(_ value: Double) -> Float {
        guard value.isFinite else {
            if value.isNaN { return 0 }
            return value > 0 ? 65504.0 : -65504.0
        }
        let f = Float(value)
        if f.isFinite { return f }
        return value > 0 ? Float.greatestFiniteMagnitude : -Float.greatestFiniteMagnitude
    }

    // MARK: - CPU Evaluation

    static func evaluate(_ nodes: ArraySlice<ProcessNode>, _ input: SIMD3<Double>) -> SIMD3<Double> {
        var rgb = input
        for node in nodes {
            rgb = evaluate(node, rgb)
        }
        return rgb
    }

    static func evaluate(_ node: ProcessNode, _ normalizedInput: SIMD3<Double>) -> SIMD3<Double> {
        switch node {
        case .lut1D(let lut):
            return evaluateLUT1D(lut, normalizedInput)
        case .lut3D(let lut):
            return evaluateLUT3D(lut, normalizedInput)
        case .matrix(let matrix):
            let vIn = normalizedInput * matrix.inBitDepth.scale
            let vOut = SIMD3<Double>(
                simd_dot(matrix.row0, vIn) + matrix.offset.x,
                simd_dot(matrix.row1, vIn) + matrix.offset.y,
                simd_dot(matrix.row2, vIn) + matrix.offset.z
            )
            return vOut / matrix.outBitDepth.scale
        case .range(let range):
            return evaluateRange(range, normalizedInput)
        case .log(let logNode):
            return SIMD3<Double>(
                evaluateLogChannel(logNode.style, logNode.paramsR, normalizedInput.x),
                evaluateLogChannel(logNode.style, logNode.paramsG, normalizedInput.y),
                evaluateLogChannel(logNode.style, logNode.paramsB, normalizedInput.z)
            )
        case .exponent(let expNode):
            return SIMD3<Double>(
                evaluateExponentChannel(expNode.style, expNode.paramsR, normalizedInput.x),
                evaluateExponentChannel(expNode.style, expNode.paramsG, normalizedInput.y),
                evaluateExponentChannel(expNode.style, expNode.paramsB, normalizedInput.z)
            )
        case .ascCDL(let cdl):
            return evaluateCDL(cdl, normalizedInput)
        }
    }

    private static func evaluateLUT1D(_ lut: LUT1DNode, _ normalizedInput: SIMD3<Double>) -> SIMD3<Double> {
        let mapped = evaluateLUT1DChannels(lut, normalizedInput)
        return lut.hueAdjust ? hueAdjustDW3(original: normalizedInput, mapped: mapped) : mapped
    }

    /// CLF `hueAdjust="dw3"` (S-2014-006 LUT1D; OCIO `Lut1DRendererHueAdjust`): the channels that held the
    /// original maximum and minimum keep their looked-up values, and the middle channel is placed between
    /// them at the original hue factor `(mid - min) / (max - min)`, or at the new minimum for a neutral.
    static func hueAdjustDW3(original: SIMD3<Double>, mapped: SIMD3<Double>) -> SIMD3<Double> {
        let order = [0, 1, 2].sorted { original[$0] > original[$1] || (original[$0] == original[$1] && $0 < $1) }
        let high = order[0], middle = order[1], low = order[2]
        let chroma = original[high] - original[low]
        let factor = chroma > 0 ? (original[middle] - original[low]) / chroma : 0
        var result = mapped
        result[middle] = mapped[low] + factor * (mapped[high] - mapped[low])
        return result
    }

    private static func evaluateLUT1DChannels(_ lut: LUT1DNode, _ normalizedInput: SIMD3<Double>) -> SIMD3<Double> {
        let invOut = 1.0 / lut.outBitDepth.scale
        if lut.halfDomain {
            func lookupHalf(_ x: Double, channel: Int) -> Double {
                guard !x.isNaN else { return x }
                let sign: UInt16 = x.sign == .minus ? 0x8000 : 0
                let magnitude = min(abs(x), 65_504)
                let nearest = floatToHalfBits(Float(magnitude))
                let knot = Double(halfBitsToFloat(nearest))
                func entry(_ bits: UInt16) -> Double {
                    let index = Int(bits | sign)
                    return lut.values[lut.channels == 1 ? index : index * 3 + channel]
                }
                if magnitude == knot { return entry(nearest) * invOut }

                // Half-domain knots are ordered by magnitude within each sign.
                let lower = magnitude < knot ? nearest - 1 : nearest
                let upper = lower + 1
                let low = Double(halfBitsToFloat(lower))
                let high = Double(halfBitsToFloat(upper))
                let fraction = (magnitude - low) / (high - low)
                return (entry(lower) * (1 - fraction) + entry(upper) * fraction) * invOut
            }
            return SIMD3(
                lookupHalf(normalizedInput.x, channel: 0),
                lookupHalf(normalizedInput.y, channel: 1),
                lookupHalf(normalizedInput.z, channel: 2)
            )
        }

        func lookup(_ xNorm: Double, channel: Int) -> Double {
            let pos: Double
            if let map = lut.indexMap {
                pos = applyIndexMap(map, xNorm * lut.inBitDepth.scale, maxIndex: Double(lut.length - 1))
            } else {
                pos = min(max(xNorm, 0.0), 1.0) * Double(lut.length - 1)
            }
            let safePosition = pos.isNaN ? 0 : pos
            let outVal: Double
            if lut.interpolation == .cubic && lut.length >= 4 {
                outVal = sample1DCubic(lut.values, length: lut.length, channels: lut.channels, channel: channel, pos: safePosition)
            } else {
                outVal = sample1DLinear(lut.values, length: lut.length, channels: lut.channels, channel: channel, pos: safePosition)
            }
            return outVal * invOut
        }

        return SIMD3(
            lookup(normalizedInput.x, channel: 0),
            lookup(normalizedInput.y, channel: 1),
            lookup(normalizedInput.z, channel: 2)
        )
    }

    private static func sample1DLinear(
        _ values: [Double],
        length: Int,
        channels: Int,
        channel: Int,
        pos: Double
    ) -> Double {
        let clampedPos = min(max(pos, 0.0), Double(length - 1))
        let lo = min(Int(floor(clampedPos)), length - 2)
        let hi = lo + 1
        let t = clampedPos - Double(lo)
        let a = channels == 1 ? values[lo] : values[lo * 3 + channel]
        let b = channels == 1 ? values[hi] : values[hi * 3 + channel]
        return a + t * (b - a)
    }

    private static func sample1DCubic(
        _ values: [Double],
        length: Int,
        channels: Int,
        channel: Int,
        pos: Double
    ) -> Double {
        let clampedPos = min(max(pos, 0.0), Double(length - 1))
        let i1 = min(Int(floor(clampedPos)), length - 2)
        let i0 = max(i1 - 1, 0)
        let i2 = i1 + 1
        let i3 = min(i1 + 2, length - 1)
        let t = clampedPos - Double(i1)
        func at(_ idx: Int) -> Double { channels == 1 ? values[idx] : values[idx * 3 + channel] }
        let p0 = at(i0), p1 = at(i1), p2 = at(i2), p3 = at(i3)
        // Catmull-Rom cubic interpolation.
        let t2 = t * t
        let t3 = t2 * t
        return 0.5 * (
            (2.0 * p1) +
            (-p0 + p2) * t +
            (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 +
            (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
        )
    }

    private static func evaluateLUT3D(_ lut: LUT3DNode, _ normalizedInput: SIMD3<Double>) -> SIMD3<Double> {
        let posR: Double
        let posG: Double
        let posB: Double
        if let map = lut.indexMap {
            let scale = lut.inBitDepth.scale
            posR = applyIndexMap(map, normalizedInput.x * scale, maxIndex: Double(lut.dimR - 1))
            posG = applyIndexMap(map, normalizedInput.y * scale, maxIndex: Double(lut.dimG - 1))
            posB = applyIndexMap(map, normalizedInput.z * scale, maxIndex: Double(lut.dimB - 1))
        } else {
            posR = min(max(normalizedInput.x, 0.0), 1.0) * Double(lut.dimR - 1)
            posG = min(max(normalizedInput.y, 0.0), 1.0) * Double(lut.dimG - 1)
            posB = min(max(normalizedInput.z, 0.0), 1.0) * Double(lut.dimB - 1)
        }

        func interval(_ position: Double, dimension: Int) -> (index: Int, fraction: Double) {
            let position = position.isNaN ? 0 : position
            let index = min(Int(position), dimension - 2)
            return (index, position - Double(index))
        }
        let (r0, dr) = interval(posR, dimension: lut.dimR)
        let (g0, dg) = interval(posG, dimension: lut.dimG)
        let (b0, db) = interval(posB, dimension: lut.dimB)

        func entry(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Double> {
            lut.values[(r * lut.dimG + g) * lut.dimB + b]
        }

        let outVal: SIMD3<Double>
        switch lut.interpolation {
        case .trilinear:
            let c000 = entry(r0, g0, b0)
            let c100 = entry(r0 + 1, g0, b0)
            let c010 = entry(r0, g0 + 1, b0)
            let c110 = entry(r0 + 1, g0 + 1, b0)
            let c001 = entry(r0, g0, b0 + 1)
            let c101 = entry(r0 + 1, g0, b0 + 1)
            let c011 = entry(r0, g0 + 1, b0 + 1)
            let c111 = entry(r0 + 1, g0 + 1, b0 + 1)

            let c00 = c000 + dr * (c100 - c000)
            let c10 = c010 + dr * (c110 - c010)
            let c01 = c001 + dr * (c101 - c001)
            let c11 = c011 + dr * (c111 - c011)

            let c0 = c00 + dg * (c10 - c00)
            let c1 = c01 + dg * (c11 - c01)

            outVal = c0 + db * (c1 - c0)

        case .tetrahedral:
            let c000 = entry(r0, g0, b0)
            let c111 = entry(r0 + 1, g0 + 1, b0 + 1)
            let bVert: SIMD3<Double>
            let cVert: SIMD3<Double>
            let w1: Double
            let w2: Double
            let w3: Double

            if dr >= dg && dg >= db {
                bVert = entry(r0 + 1, g0, b0)
                cVert = entry(r0 + 1, g0 + 1, b0)
                w1 = dr; w2 = dg; w3 = db
            } else if dr >= db && db >= dg {
                bVert = entry(r0 + 1, g0, b0)
                cVert = entry(r0 + 1, g0, b0 + 1)
                w1 = dr; w2 = db; w3 = dg
            } else if dg >= dr && dr >= db {
                bVert = entry(r0, g0 + 1, b0)
                cVert = entry(r0 + 1, g0 + 1, b0)
                w1 = dg; w2 = dr; w3 = db
            } else if dg >= db && db >= dr {
                bVert = entry(r0, g0 + 1, b0)
                cVert = entry(r0, g0 + 1, b0 + 1)
                w1 = dg; w2 = db; w3 = dr
            } else if db >= dr && dr >= dg {
                bVert = entry(r0, g0, b0 + 1)
                cVert = entry(r0 + 1, g0, b0 + 1)
                w1 = db; w2 = dr; w3 = dg
            } else {
                bVert = entry(r0, g0, b0 + 1)
                cVert = entry(r0, g0 + 1, b0 + 1)
                w1 = db; w2 = dg; w3 = dr
            }

            outVal = c000 + w1 * (bVert - c000) + w2 * (cVert - bVert) + w3 * (c111 - cVert)
        }

        return outVal / lut.outBitDepth.scale
    }

    private static func applyIndexMap(_ map: [IndexMapEntry], _ value: Double, maxIndex: Double) -> Double {
        if value <= map[0].input { return min(max(map[0].index, 0.0), maxIndex) }
        if value >= map[map.count - 1].input { return min(max(map[map.count - 1].index, 0.0), maxIndex) }
        var lo = 0
        var hi = map.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if map[mid].input <= value { lo = mid } else { hi = mid }
        }
        let a = map[lo]
        let b = map[hi]
        let t = (value - a.input) / (b.input - a.input)
        return min(max(a.index + t * (b.index - a.index), 0.0), maxIndex)
    }

    private static func evaluateRange(_ range: RangeNode, _ normalizedInput: SIMD3<Double>) -> SIMD3<Double> {
        let vIn = normalizedInput * range.inBitDepth.scale
        let invOut = 1.0 / range.outBitDepth.scale

        if let minI = range.minInValue, let maxI = range.maxInValue,
           let minO = range.minOutValue, let maxO = range.maxOutValue {
            let scale = (maxO - minO) / (maxI - minI)
            let offset = minO - minI * scale
            var vOut = vIn * scale + SIMD3(repeating: offset)
            if range.clamp {
                vOut = simd_clamp(vOut, SIMD3(repeating: minO), SIMD3(repeating: maxO))
            }
            return vOut * invOut
        }

        let bdScale = range.outBitDepth.scale / range.inBitDepth.scale
        var vOut = vIn * bdScale
        if range.clamp {
            if let minO = range.minOutValue {
                vOut = simd_max(vOut, SIMD3(repeating: minO))
            }
            if let maxO = range.maxOutValue {
                vOut = simd_min(vOut, SIMD3(repeating: maxO))
            }
        }
        return vOut * invOut
    }

    private static func evaluateLogChannel(_ style: LogStyle, _ p: LogParams, _ x: Double) -> Double {
        let minPositive = Double(Float.leastNormalMagnitude)
        switch style {
        case .log10:
            return Foundation.log10(max(x, minPositive))
        case .antiLog10:
            return Foundation.pow(10.0, x)
        case .log2:
            return Foundation.log2(max(x, minPositive))
        case .antiLog2:
            return Foundation.pow(2.0, x)
        case .linToLog:
            let arg = max(p.linSideSlope * x + p.linSideOffset, minPositive)
            return p.logSideSlope * (Foundation.log(arg) / Foundation.log(p.base)) + p.logSideOffset
        case .logToLin:
            return (Foundation.pow(p.base, (x - p.logSideOffset) / p.logSideSlope) - p.linSideOffset) / p.linSideSlope
        case .cameraLinToLog:
            let linBreak = p.linSideBreak!
            let lnBase = Foundation.log(p.base)
            let breakArg = p.linSideSlope * linBreak + p.linSideOffset
            let logBreak = p.logSideSlope * (Foundation.log(breakArg) / lnBase) + p.logSideOffset
            let slope = p.linearSlope ?? (p.logSideSlope * p.linSideSlope) / (breakArg * lnBase)
            let linearOffset = logBreak - slope * linBreak
            if x <= linBreak {
                return slope * x + linearOffset
            } else {
                let arg = max(p.linSideSlope * x + p.linSideOffset, minPositive)
                return p.logSideSlope * (Foundation.log(arg) / lnBase) + p.logSideOffset
            }
        case .cameraLogToLin:
            let linBreak = p.linSideBreak!
            let lnBase = Foundation.log(p.base)
            let breakArg = p.linSideSlope * linBreak + p.linSideOffset
            let logBreak = p.logSideSlope * (Foundation.log(breakArg) / lnBase) + p.logSideOffset
            let slope = p.linearSlope ?? (p.logSideSlope * p.linSideSlope) / (breakArg * lnBase)
            let linearOffset = logBreak - slope * linBreak
            if x <= logBreak {
                return (x - linearOffset) / slope
            } else {
                return (Foundation.pow(p.base, (x - p.logSideOffset) / p.logSideSlope) - p.linSideOffset) / p.linSideSlope
            }
        }
    }

    private static func evaluateExponentChannel(_ style: ExponentStyle, _ p: ExponentParams, _ x: Double) -> Double {
        let g = p.exponent
        let k = p.offset

        func monCurveFwd(_ v: Double) -> Double {
            if k == 0 {
                return v >= 0 ? Foundation.pow(v, g) : 0.0
            }
            let xBreak = k / (g - 1.0)
            let slope = ((g - 1.0) / k) * Foundation.pow((g * k) / ((g - 1.0) * (1.0 + k)), g)
            if v >= xBreak {
                return Foundation.pow((v + k) / (1.0 + k), g)
            } else {
                return v * slope
            }
        }

        func monCurveRev(_ v: Double) -> Double {
            if k == 0 {
                return v >= 0 ? Foundation.pow(v, 1.0 / g) : 0.0
            }
            let yBreak = Foundation.pow((g * k) / ((g - 1.0) * (1.0 + k)), g)
            let slope = ((g - 1.0) / k) * yBreak
            if v >= yBreak {
                return (1.0 + k) * Foundation.pow(v, 1.0 / g) - k
            } else {
                return v / slope
            }
        }

        switch style {
        case .basicFwd:
            return x >= 0 ? Foundation.pow(x, g) : 0.0
        case .basicRev:
            return x >= 0 ? Foundation.pow(x, 1.0 / g) : 0.0
        case .basicMirrorFwd:
            return x >= 0 ? Foundation.pow(x, g) : -Foundation.pow(-x, g)
        case .basicMirrorRev:
            return x >= 0 ? Foundation.pow(x, 1.0 / g) : -Foundation.pow(-x, 1.0 / g)
        case .basicPassThruFwd:
            return x >= 0 ? Foundation.pow(x, g) : x
        case .basicPassThruRev:
            return x >= 0 ? Foundation.pow(x, 1.0 / g) : x
        case .monCurveFwd:
            return monCurveFwd(x)
        case .monCurveRev:
            return monCurveRev(x)
        case .monCurveMirrorFwd:
            return x >= 0 ? monCurveFwd(x) : -monCurveFwd(-x)
        case .monCurveMirrorRev:
            return x >= 0 ? monCurveRev(x) : -monCurveRev(-x)
        }
    }

    private static func evaluateCDL(_ cdl: ASCCDLNode, _ x: SIMD3<Double>) -> SIMD3<Double> {
        let lumaWeights = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        switch cdl.style {
        case .fwd:
            let sop = simd_clamp(x * cdl.slope + cdl.offset, .zero, .one)
            let powered = SIMD3<Double>(
                Foundation.pow(sop.x, cdl.power.x),
                Foundation.pow(sop.y, cdl.power.y),
                Foundation.pow(sop.z, cdl.power.z)
            )
            let luma = simd_dot(powered, lumaWeights)
            let sat = SIMD3(repeating: luma) + cdl.saturation * (powered - SIMD3(repeating: luma))
            return simd_clamp(sat, .zero, .one)

        case .fwdNoClamp:
            let sop = x * cdl.slope + cdl.offset
            let powered = SIMD3<Double>(
                sop.x >= 0 ? Foundation.pow(sop.x, cdl.power.x) : sop.x,
                sop.y >= 0 ? Foundation.pow(sop.y, cdl.power.y) : sop.y,
                sop.z >= 0 ? Foundation.pow(sop.z, cdl.power.z) : sop.z
            )
            let luma = simd_dot(powered, lumaWeights)
            return SIMD3(repeating: luma) + cdl.saturation * (powered - SIMD3(repeating: luma))

        case .rev:
            let clamped = simd_clamp(x, .zero, .one)
            let luma = simd_dot(clamped, lumaWeights)
            let unsat = simd_clamp(
                SIMD3(repeating: luma) + (clamped - SIMD3(repeating: luma)) / cdl.saturation,
                .zero,
                .one
            )
            let unpow = SIMD3<Double>(
                Foundation.pow(unsat.x, 1.0 / cdl.power.x),
                Foundation.pow(unsat.y, 1.0 / cdl.power.y),
                Foundation.pow(unsat.z, 1.0 / cdl.power.z)
            )
            return simd_clamp((unpow - cdl.offset) / cdl.slope, .zero, .one)

        case .revNoClamp:
            let luma = simd_dot(x, lumaWeights)
            let unsat = SIMD3(repeating: luma) + (x - SIMD3(repeating: luma)) / cdl.saturation
            let unpow = SIMD3<Double>(
                unsat.x >= 0 ? Foundation.pow(unsat.x, 1.0 / cdl.power.x) : unsat.x,
                unsat.y >= 0 ? Foundation.pow(unsat.y, 1.0 / cdl.power.y) : unsat.y,
                unsat.z >= 0 ? Foundation.pow(unsat.z, 1.0 / cdl.power.z) : unsat.z
            )
            return (unpow - cdl.offset) / cdl.slope
        }
    }

    // MARK: - IEEE 754 Half-Float Conversion

    static func halfBitsToFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = UInt32((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 { return Float(bitPattern: sign) }
            var m = mant
            var e: UInt32 = 113 // 127 - 14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            return Float(bitPattern: sign | (e << 23) | (m << 13))
        } else if exp == 31 {
            return Float(bitPattern: sign | 0x7F80_0000 | (mant << 13))
        } else {
            return Float(bitPattern: sign | ((exp + 112) << 23) | (mant << 13))
        }
    }

    static func floatToHalfBits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127
        let mant = bits & 0x007F_FFFF

        if exp == 128 {
            if mant == 0 { return sign | 0x7C00 }
            return sign | 0x7E00 | UInt16(mant >> 13)
        }
        if exp > 15 {
            return sign | 0x7C00
        }
        if exp >= -14 {
            var halfExp = UInt32(exp + 15)
            let roundBit = (mant >> 12) & 1
            let sticky: UInt32 = (mant & 0x0FFF) != 0 ? 1 : 0
            let lsb = (mant >> 13) & 1
            var rounded = (mant >> 13) + ((roundBit != 0 && (sticky != 0 || lsb != 0)) ? 1 : 0)
            if rounded == 0x0400 {
                halfExp += 1
                rounded = 0
            }
            if halfExp >= 31 {
                return sign | 0x7C00
            }
            return sign | UInt16(halfExp << 10) | UInt16(rounded)
        }
        if exp >= -25 {
            let fullMant = mant | 0x0080_0000
            let shift = -14 - exp + 13
            var half = fullMant >> shift
            let remMask = (UInt32(1) << shift) - 1
            let rem = fullMant & remMask
            let midpoint = UInt32(1) << (shift - 1)
            if rem > midpoint || (rem == midpoint && (half & 1) != 0) {
                half += 1
            }
            return sign | UInt16(half)
        }
        return sign
    }

    // MARK: - Node Parsers

    private static func parseBitDepths(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> (BitDepth, BitDepth) {
        let inBD: BitDepth
        if let raw = node.attributes["inBitDepth"] {
            guard let parsed = BitDepth(rawValue: raw) else {
                throw LuttyError.message("Invalid CLF inBitDepth '\(raw)' on <\(node.name)>.")
            }
            inBD = parsed
        } else {
            inBD = defaultBitDepth
        }

        let outBD: BitDepth
        if let raw = node.attributes["outBitDepth"] {
            guard let parsed = BitDepth(rawValue: raw) else {
                throw LuttyError.message("Invalid CLF outBitDepth '\(raw)' on <\(node.name)>.")
            }
            outBD = parsed
        } else {
            outBD = inBD
        }
        return (inBD, outBD)
    }

    private static func parseBool(_ raw: String?, defaultValue: Bool, attribute: String, element: String) throws -> Bool {
        guard let raw else { return defaultValue }
        switch raw.lowercased() {
        case "true", "1": return true
        case "false", "0": return false
        default:
            throw LuttyError.message("Invalid boolean '\(raw)' for \(attribute) on <\(element)>.")
        }
    }

    private static func parseLUT1D(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> LUT1DNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)
        let halfDomain = try parseBool(node.attributes["halfDomain"], defaultValue: false,
                                       attribute: "halfDomain", element: "LUT1D")
        let rawHalfs = try parseBool(node.attributes["rawHalfs"], defaultValue: false,
                                     attribute: "rawHalfs", element: "LUT1D")

        if halfDomain && inBD != .float16 && inBD != .float32 {
            throw LuttyError.message("CLF LUT1D with halfDomain requires a floating-point input bit depth.")
        }
        if rawHalfs && outBD != .float16 && outBD != .float32 {
            throw LuttyError.message("CLF LUT1D with rawHalfs requires a floating-point output bit depth.")
        }

        let interpolation: LUT1DInterpolation
        if let rawInterp = node.attributes["interpolation"] {
            guard let parsed = LUT1DInterpolation(rawValue: rawInterp.lowercased()) else {
                throw LuttyError.message("Unsupported CLF LUT1D interpolation '\(rawInterp)'.")
            }
            interpolation = parsed
        } else {
            interpolation = .linear
        }

        let hueAdjust: Bool
        switch node.attributes["hueAdjust"]?.lowercased() {
        case nil: hueAdjust = false
        case "dw3"?: hueAdjust = true
        case let other?:
            throw LuttyError.message("Unsupported CLF LUT1D hueAdjust '\(other)'; only \"dw3\" is supported.")
        }

        var arrayNode: CLFXMLNode?
        var indexMap: [IndexMapEntry]?
        for child in node.children {
            switch child.name {
            case "Description": continue
            case "Array":
                guard arrayNode == nil else {
                    throw LuttyError.message("CLF LUT1D must contain only one <Array>.")
                }
                arrayNode = child
            case "IndexMap":
                guard indexMap == nil else {
                    throw LuttyError.message("CLF LUT1D must contain at most one <IndexMap>.")
                }
                indexMap = try parseIndexMap(child)
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <LUT1D>.")
            }
        }

        guard let arrayNode else {
            throw LuttyError.message("CLF LUT1D is missing its <Array> element.")
        }
        let dims = try parseDims(arrayNode, expectedCount: 2, context: "LUT1D")
        let length = dims[0]
        let channels = dims[1]
        guard channels == 1 || channels == 3 else {
            throw LuttyError.message("CLF LUT1D Array channel dimension must be 1 or 3, found \(channels).")
        }
        if halfDomain {
            guard length == 65_536 else {
                throw LuttyError.message("CLF LUT1D with halfDomain=\"true\" requires 65536 entries, found \(length).")
            }
        } else {
            guard (2...1_048_576).contains(length) else {
                throw LuttyError.message("CLF LUT1D length must be between 2 and 1048576, found \(length).")
            }
        }

        let expectedCount = length * channels
        let values: [Double]
        if rawHalfs {
            let rawBits = try parseUInt16Array(arrayNode.text, expectedCount: expectedCount, context: "LUT1D rawHalfs")
            values = rawBits.map { Double(halfBitsToFloat($0)) }
        } else {
            values = try parseDoubleArray(
                arrayNode.text,
                expectedCount: expectedCount,
                allowNonFinite: halfDomain,
                context: "LUT1D"
            )
        }

        return LUT1DNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            halfDomain: halfDomain,
            rawHalfs: rawHalfs,
            interpolation: interpolation,
            hueAdjust: hueAdjust,
            length: length,
            channels: channels,
            values: values,
            indexMap: indexMap
        )
    }

    private static func parseLUT3D(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> LUT3DNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)

        let interpolation: LUT3DInterpolation
        if let rawInterp = node.attributes["interpolation"] {
            guard let parsed = LUT3DInterpolation(rawValue: rawInterp.lowercased()) else {
                throw LuttyError.message("Unsupported CLF LUT3D interpolation '\(rawInterp)'.")
            }
            interpolation = parsed
        } else {
            interpolation = .trilinear
        }

        var arrayNode: CLFXMLNode?
        var indexMap: [IndexMapEntry]?
        for child in node.children {
            switch child.name {
            case "Description": continue
            case "Array":
                guard arrayNode == nil else {
                    throw LuttyError.message("CLF LUT3D must contain only one <Array>.")
                }
                arrayNode = child
            case "IndexMap":
                guard indexMap == nil else {
                    throw LuttyError.message("CLF LUT3D must contain at most one <IndexMap>.")
                }
                indexMap = try parseIndexMap(child)
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <LUT3D>.")
            }
        }

        guard let arrayNode else {
            throw LuttyError.message("CLF LUT3D is missing its <Array> element.")
        }
        let dims = try parseDims(arrayNode, expectedCount: 4, context: "LUT3D")
        let dimR = dims[0], dimG = dims[1], dimB = dims[2], channels = dims[3]
        guard channels == 3 else {
            throw LuttyError.message("CLF LUT3D Array channel dimension must be 3, found \(channels).")
        }
        guard (2...129).contains(dimR), (2...129).contains(dimG), (2...129).contains(dimB) else {
            throw LuttyError.message("CLF LUT3D dimensions must be between 2 and 129, found \(dimR)x\(dimG)x\(dimB).")
        }

        let pointCount = dimR * dimG * dimB
        let raw = try parseDoubleArray(
            arrayNode.text,
            expectedCount: pointCount * 3,
            allowNonFinite: false,
            context: "LUT3D"
        )
        var values: [SIMD3<Double>] = []
        values.reserveCapacity(pointCount)
        for i in 0..<pointCount {
            values.append(SIMD3(raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2]))
        }

        return LUT3DNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            interpolation: interpolation,
            dimR: dimR,
            dimG: dimG,
            dimB: dimB,
            values: values,
            indexMap: indexMap
        )
    }

    private static func parseMatrix(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> MatrixNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)

        var arrayNode: CLFXMLNode?
        for child in node.children {
            switch child.name {
            case "Description": continue
            case "Array":
                guard arrayNode == nil else {
                    throw LuttyError.message("CLF Matrix must contain only one <Array>.")
                }
                arrayNode = child
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <Matrix>.")
            }
        }

        guard let arrayNode else {
            throw LuttyError.message("CLF Matrix is missing its <Array> element.")
        }
        // Older CLF and CTF files include the RGB component count as a third value.
        let dims = try parseDims(arrayNode, expectedCount: 2, context: "Matrix", legacyComponentCount: true)
        let rows = dims[0], cols = dims[1]
        guard rows == 3 && (cols == 3 || cols == 4) else {
            throw LuttyError.message("Unsupported CLF Matrix dimensions \(rows)x\(cols); expected 3x3 or 3x4.")
        }

        let values = try parseDoubleArray(
            arrayNode.text,
            expectedCount: rows * cols,
            allowNonFinite: false,
            context: "Matrix"
        )

        let row0: SIMD3<Double>
        let row1: SIMD3<Double>
        let row2: SIMD3<Double>
        let offset: SIMD3<Double>

        if cols == 3 {
            row0 = SIMD3(values[0], values[1], values[2])
            row1 = SIMD3(values[3], values[4], values[5])
            row2 = SIMD3(values[6], values[7], values[8])
            offset = .zero
        } else {
            row0 = SIMD3(values[0], values[1], values[2])
            row1 = SIMD3(values[4], values[5], values[6])
            row2 = SIMD3(values[8], values[9], values[10])
            offset = SIMD3(values[3], values[7], values[11])
        }

        return MatrixNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            row0: row0,
            row1: row1,
            row2: row2,
            offset: offset
        )
    }

    private static func parseRange(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> RangeNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)

        let clamp: Bool
        if let rawStyle = node.attributes["style"] {
            switch rawStyle.lowercased() {
            case "clamp": clamp = true
            case "noclamp": clamp = false
            default:
                throw LuttyError.message("Unsupported CLF Range style '\(rawStyle)'.")
            }
        } else {
            clamp = true
        }

        var minIn: Double?
        var maxIn: Double?
        var minOut: Double?
        var maxOut: Double?

        for child in node.children {
            switch child.name {
            case "Description": continue
            case "minInValue": minIn = try parseSingleDouble(child.trimmedText, context: "Range.minInValue")
            case "maxInValue": maxIn = try parseSingleDouble(child.trimmedText, context: "Range.maxInValue")
            case "minOutValue": minOut = try parseSingleDouble(child.trimmedText, context: "Range.minOutValue")
            case "maxOutValue": maxOut = try parseSingleDouble(child.trimmedText, context: "Range.maxOutValue")
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <Range>.")
            }
        }

        if (minIn != nil) != (minOut != nil) {
            throw LuttyError.message("CLF Range requires both <minInValue> and <minOutValue> together.")
        }
        if (maxIn != nil) != (maxOut != nil) {
            throw LuttyError.message("CLF Range requires both <maxInValue> and <maxOutValue> together.")
        }
        guard minIn != nil || maxIn != nil else {
            throw LuttyError.message("CLF Range requires at least one pair of input and output bounds.")
        }
        if !clamp && (minIn == nil || maxIn == nil) {
            throw LuttyError.message("CLF Range with noClamp requires both minimum and maximum bounds.")
        }
        if let lo = minIn, let hi = maxIn, !(hi > lo) {
            throw LuttyError.message("CLF Range requires maxInValue > minInValue.")
        }
        if let lo = minOut, let hi = maxOut, hi < lo {
            throw LuttyError.message("CLF Range requires maxOutValue >= minOutValue.")
        }
        // With one bound pair Lutty treats a Range as a pure clamp, so the pair must name the same normalized
        // value. An offset-bearing one-sided Range would otherwise lose its input bound silently, so it is
        // refused with a fix the author can apply.
        let oneSided: (input: Double, output: Double, label: String)?
        if let input = minIn, let output = minOut, maxIn == nil {
            oneSided = (input, output, "minInValue and minOutValue")
        } else if let input = maxIn, let output = maxOut, minIn == nil {
            oneSided = (input, output, "maxInValue and maxOutValue")
        } else {
            oneSided = nil
        }
        if let oneSided {
            let (input, output, label) = oneSided
            let normalizedIn = input / inBD.scale
            let normalizedOut = output / outBD.scale
            guard abs(normalizedIn - normalizedOut) <= 1e-6 * max(1, abs(normalizedIn), abs(normalizedOut)) else {
                throw LuttyError.message(
                    "CLF Range with only \(label) must give the same value after bit-depth scaling "
                        + "(\(normalizedIn) vs \(normalizedOut)). Add the other bound pair to scale between ranges.")
            }
        }

        return RangeNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            clamp: clamp,
            minInValue: minIn,
            maxInValue: maxIn,
            minOutValue: minOut,
            maxOutValue: maxOut
        )
    }

    private static func parseLog(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> LogNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)
        guard let rawStyle = node.attributes["style"], let style = LogStyle(rawValue: rawStyle) else {
            let found = node.attributes["style"] ?? "(missing)"
            throw LuttyError.message("Unsupported CLF Log style '\(found)'.")
        }

        var defaultParams = LogParams()
        var overrideR: LogParams?
        var overrideG: LogParams?
        var overrideB: LogParams?

        for child in node.children {
            switch child.name {
            case "Description": continue
            case "LogParams":
                var p = LogParams()
                if let v = child.attributes["base"] { p.base = try parseSingleDouble(v, context: "LogParams.base") }
                if let v = child.attributes["logSideSlope"] {
                    p.logSideSlope = try parseSingleDouble(v, context: "LogParams.logSideSlope")
                }
                if let v = child.attributes["logSideOffset"] {
                    p.logSideOffset = try parseSingleDouble(v, context: "LogParams.logSideOffset")
                }
                if let v = child.attributes["linSideSlope"] {
                    p.linSideSlope = try parseSingleDouble(v, context: "LogParams.linSideSlope")
                }
                if let v = child.attributes["linSideOffset"] {
                    p.linSideOffset = try parseSingleDouble(v, context: "LogParams.linSideOffset")
                }
                if let v = child.attributes["linSideBreak"] {
                    p.linSideBreak = try parseSingleDouble(v, context: "LogParams.linSideBreak")
                }
                if let v = child.attributes["linearSlope"] {
                    p.linearSlope = try parseSingleDouble(v, context: "LogParams.linearSlope")
                }

                if let channel = child.attributes["channel"] {
                    switch channel.uppercased() {
                    case "R": overrideR = p
                    case "G": overrideG = p
                    case "B": overrideB = p
                    default:
                        throw LuttyError.message("Invalid CLF LogParams channel '\(channel)'.")
                    }
                } else {
                    defaultParams = p
                }
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <Log>.")
            }
        }

        let paramsR = overrideR ?? defaultParams
        let paramsG = overrideG ?? defaultParams
        let paramsB = overrideB ?? defaultParams

        for p in [paramsR, paramsG, paramsB] {
            switch style {
            case .log10, .antiLog10, .log2, .antiLog2:
                break
            case .linToLog, .logToLin:
                guard p.base > 0 && p.base != 1.0 else {
                    throw LuttyError.message("CLF LogParams base must be positive and not 1.")
                }
                if style == .logToLin {
                    guard p.logSideSlope != 0 && p.linSideSlope != 0 else {
                        throw LuttyError.message("CLF LogParams slopes must be non-zero for logToLin.")
                    }
                }
            case .cameraLinToLog, .cameraLogToLin:
                guard p.base > 0 && p.base != 1.0 else {
                    throw LuttyError.message("CLF LogParams base must be positive and not 1.")
                }
                guard let linBreak = p.linSideBreak else {
                    throw LuttyError.message("CLF Log style '\(style.rawValue)' requires linSideBreak.")
                }
                let breakArg = p.linSideSlope * linBreak + p.linSideOffset
                guard breakArg > 0 else {
                    throw LuttyError.message("CLF LogParams linSideSlope * linSideBreak + linSideOffset must be > 0.")
                }
                if style == .cameraLogToLin {
                    let slope = p.linearSlope ?? (p.logSideSlope * p.linSideSlope) / (breakArg * Foundation.log(p.base))
                    guard p.logSideSlope != 0 && p.linSideSlope != 0 && slope != 0 else {
                        throw LuttyError.message("CLF LogParams slopes must be non-zero for cameraLogToLin.")
                    }
                }
            }
        }

        return LogNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            style: style,
            paramsR: paramsR,
            paramsG: paramsG,
            paramsB: paramsB
        )
    }

    private static func parseExponent(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> ExponentNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)
        let isGamma = node.name == "Gamma"
        let paramsName = isGamma ? "GammaParams" : "ExponentParams"
        let exponentAttribute = isGamma ? "gamma" : "exponent"
        guard let rawStyle = node.attributes["style"],
              let style = ExponentStyle.allCases.first(where: { $0.rawValue.lowercased() == rawStyle.lowercased() }) else {
            let found = node.attributes["style"] ?? "(missing)"
            throw LuttyError.message("Unsupported CLF \(node.name) style '\(found)'.")
        }

        var defaultParams: ExponentParams?
        var overrideR: ExponentParams?
        var overrideG: ExponentParams?
        var overrideB: ExponentParams?

        for child in node.children {
            switch child.name {
            case "Description": continue
            case paramsName:
                guard let rawExp = child.attributes[exponentAttribute] else {
                    throw LuttyError.message("CLF \(paramsName) is missing required attribute '\(exponentAttribute)'.")
                }
                let expVal = try parseSingleDouble(rawExp, context: "\(paramsName).\(exponentAttribute)")
                let offsetVal: Double
                if let rawOffset = child.attributes["offset"] {
                    offsetVal = try parseSingleDouble(rawOffset, context: "ExponentParams.offset")
                } else {
                    offsetVal = 0.0
                }
                guard expVal > 0 else {
                    throw LuttyError.message("CLF ExponentParams exponent must be > 0.")
                }
                guard offsetVal >= 0 else {
                    throw LuttyError.message("CLF ExponentParams offset must be >= 0.")
                }
                if !style.isMonCurve && offsetVal != 0 {
                    throw LuttyError.message("CLF Exponent offset is only valid with monCurve styles.")
                }
                if style.isMonCurve && offsetVal > 0 && !(expVal > 1.0) {
                    throw LuttyError.message("CLF monCurve Exponent with non-zero offset requires exponent > 1.")
                }
                let params = ExponentParams(exponent: expVal, offset: offsetVal)
                if let channel = child.attributes["channel"] {
                    switch channel.uppercased() {
                    case "R": overrideR = params
                    case "G": overrideG = params
                    case "B": overrideB = params
                    default:
                        throw LuttyError.message("Invalid CLF ExponentParams channel '\(channel)'.")
                    }
                } else {
                    defaultParams = params
                }
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <\(node.name)>.")
            }
        }

        guard let paramsR = overrideR ?? defaultParams,
              let paramsG = overrideG ?? defaultParams,
              let paramsB = overrideB ?? defaultParams else {
            throw LuttyError.message("CLF \(node.name) is missing <\(paramsName)>.")
        }

        return ExponentNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            style: style,
            paramsR: paramsR,
            paramsG: paramsG,
            paramsB: paramsB
        )
    }

    private static func parseASCCDL(_ node: CLFXMLNode, defaultBitDepth: BitDepth) throws -> ASCCDLNode {
        let (inBD, outBD) = try parseBitDepths(node, defaultBitDepth: defaultBitDepth)

        let style: CDLStyle
        if let rawStyle = node.attributes["style"] {
            guard let parsed = CDLStyle(caseInsensitive: rawStyle) else {
                throw LuttyError.message("Unsupported CLF ASC_CDL style '\(rawStyle)'.")
            }
            style = parsed
        } else {
            style = .fwd
        }

        var slope = SIMD3<Double>.one
        var offset = SIMD3<Double>.zero
        var power = SIMD3<Double>.one
        var saturation = 1.0

        for child in node.children {
            switch child.name {
            case "Description", "ViewingDescription": continue
            case "SOPNode":
                for sopChild in child.children {
                    switch sopChild.name {
                    case "Description": continue
                    case "Slope":
                        let v = try parseDoubleArray(sopChild.text, expectedCount: 3, allowNonFinite: false, context: "ASC_CDL.Slope")
                        slope = SIMD3(v[0], v[1], v[2])
                    case "Offset":
                        let v = try parseDoubleArray(sopChild.text, expectedCount: 3, allowNonFinite: false, context: "ASC_CDL.Offset")
                        offset = SIMD3(v[0], v[1], v[2])
                    case "Power":
                        let v = try parseDoubleArray(sopChild.text, expectedCount: 3, allowNonFinite: false, context: "ASC_CDL.Power")
                        power = SIMD3(v[0], v[1], v[2])
                    default:
                        throw LuttyError.message("Unsupported child element <\(sopChild.name)> inside CLF <SOPNode>.")
                    }
                }
            case "SatNode":
                for satChild in child.children {
                    switch satChild.name {
                    case "Description": continue
                    case "Saturation":
                        saturation = try parseSingleDouble(satChild.trimmedText, context: "ASC_CDL.Saturation")
                    default:
                        throw LuttyError.message("Unsupported child element <\(satChild.name)> inside CLF <SatNode>.")
                    }
                }
            default:
                throw LuttyError.message("Unsupported child element <\(child.name)> inside CLF <ASC_CDL>.")
            }
        }

        guard power.x > 0 && power.y > 0 && power.z > 0 else {
            throw LuttyError.message("CLF ASC_CDL Power values must be > 0.")
        }
        if style == .rev || style == .revNoClamp {
            guard slope.x > 0 && slope.y > 0 && slope.z > 0 else {
                throw LuttyError.message("CLF ASC_CDL reverse style requires Slope values > 0.")
            }
            guard saturation > 0 else {
                throw LuttyError.message("CLF ASC_CDL reverse style requires Saturation > 0.")
            }
        } else {
            guard slope.x >= 0 && slope.y >= 0 && slope.z >= 0 else {
                throw LuttyError.message("CLF ASC_CDL Slope values must be >= 0.")
            }
            guard saturation >= 0 else {
                throw LuttyError.message("CLF ASC_CDL Saturation must be >= 0.")
            }
        }

        return ASCCDLNode(
            id: nonEmpty(node.attributes["id"]),
            name: nonEmpty(node.attributes["name"]),
            inBitDepth: inBD,
            outBitDepth: outBD,
            style: style,
            slope: slope,
            offset: offset,
            power: power,
            saturation: saturation
        )
    }

    private static func parseIndexMap(_ node: CLFXMLNode) throws -> [IndexMapEntry] {
        guard let rawDim = node.attributes["dim"], let dim = Int(rawDim.trimmingCharacters(in: .whitespaces)),
              dim >= 2 else {
            throw LuttyError.message("CLF IndexMap has an invalid or missing dim attribute.")
        }
        let tokens = node.text.split(whereSeparator: \.isWhitespace)
        guard tokens.count == dim else {
            throw LuttyError.message("CLF IndexMap expected \(dim) entries, found \(tokens.count).")
        }
        var entries: [IndexMapEntry] = []
        entries.reserveCapacity(dim)
        for token in tokens {
            let pair = token.split(separator: "@", maxSplits: 2, omittingEmptySubsequences: false)
            guard pair.count == 2,
                  let input = Double(pair[0]), input.isFinite,
                  let index = Double(pair[1]), index.isFinite else {
                throw LuttyError.message("Invalid CLF IndexMap entry '\(token)'.")
            }
            if let prev = entries.last, !(input > prev.input) {
                throw LuttyError.message("CLF IndexMap input values must be strictly increasing.")
            }
            entries.append(IndexMapEntry(input: input, index: index))
        }
        return entries
    }

    // MARK: - Numeric Parsing Helpers

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func parseDims(_ arrayNode: CLFXMLNode, expectedCount: Int, context: String,
                                  legacyComponentCount: Bool = false) throws -> [Int] {
        guard let rawDim = arrayNode.attributes["dim"] else {
            throw LuttyError.message("CLF \(context) <Array> is missing required 'dim' attribute.")
        }
        let parts = rawDim.split(whereSeparator: \.isWhitespace)
        var dims = parts.compactMap { Int($0) }
        if legacyComponentCount, dims.count == parts.count, dims.count == expectedCount + 1, dims.last == 3 {
            dims.removeLast()
            return dims
        }
        guard dims.count == parts.count, dims.count == expectedCount else {
            throw LuttyError.message("CLF \(context) <Array> has invalid dim=\"\(rawDim)\".")
        }
        return dims
    }

    private static func parseSingleDouble(_ raw: String, context: String) throws -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite else {
            throw LuttyError.message("Invalid CLF numeric value '\(trimmed)' in \(context).")
        }
        return value
    }

    private static func parseDoubleArray(
        _ text: String,
        expectedCount: Int,
        allowNonFinite: Bool,
        context: String
    ) throws -> [Double] {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.count == expectedCount else {
            throw LuttyError.message("CLF \(context) <Array> expected \(expectedCount) values, found \(tokens.count).")
        }
        return try tokens.map { token in
            guard let value = Double(token) else {
                throw LuttyError.message("Invalid numeric entry in CLF \(context) <Array>.")
            }
            guard allowNonFinite || value.isFinite else {
                throw LuttyError.message("Non-finite value in CLF \(context) <Array>.")
            }
            return value
        }
    }

    private static func parseUInt16Array(_ text: String, expectedCount: Int, context: String) throws -> [UInt16] {
        var result: [UInt16] = []
        result.reserveCapacity(expectedCount)

        try text.withCString { base in
            var ptr = base
            while true {
                while ptr.pointee != 0 && isASCIIWhitespace(ptr.pointee) {
                    ptr = ptr.advanced(by: 1)
                }
                if ptr.pointee == 0 { break }
                if result.count >= expectedCount {
                    throw LuttyError.message("CLF \(context) <Array> contains more than \(expectedCount) values.")
                }
                var value: UInt32 = 0
                var digits = 0
                while ptr.pointee >= 48 && ptr.pointee <= 57 { // '0'...'9'
                    value = value * 10 + UInt32(ptr.pointee - 48)
                    if value > 65_535 {
                        throw LuttyError.message("Out-of-range rawHalfs integer in CLF \(context) <Array>.")
                    }
                    digits += 1
                    ptr = ptr.advanced(by: 1)
                }
                guard digits > 0 && (ptr.pointee == 0 || isASCIIWhitespace(ptr.pointee)) else {
                    throw LuttyError.message("Invalid rawHalfs integer in CLF \(context) <Array>.")
                }
                result.append(UInt16(value))
            }
        }

        guard result.count == expectedCount else {
            throw LuttyError.message("CLF \(context) <Array> expected \(expectedCount) values, found \(result.count).")
        }
        return result
    }

    private static func isASCIIWhitespace(_ c: CChar) -> Bool {
        c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12
    }
}

// MARK: - Foundation XMLParser Reader

private struct CLFXMLNode {
    let name: String
    let attributes: [String: String]
    var text: String = ""
    var children: [CLFXMLNode] = []

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class CLFXMLReader: NSObject, XMLParserDelegate {
    private static let maxNodes = 100_000
    private static let maxDepth = 64
    private static let maxTextBytes = 64 * 1024 * 1024

    private var root: CLFXMLNode?
    private var stack: [CLFXMLNode] = []
    private var nodeCount = 0
    private var textBytes = 0
    private var abortMessage: String?
    private var parseError: Error?
    private var parseErrorLine: Int = 0

    static func parse(_ data: Data) throws -> CLFXMLNode {
        let reader = CLFXMLReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader

        let succeeded = parser.parse()
        if let abortMessage = reader.abortMessage {
            throw LuttyError.message(abortMessage)
        }
        guard succeeded, reader.parseError == nil, let root = reader.root else {
            if let error = reader.parseError {
                let line = reader.parseErrorLine > 0 ? " (line \(reader.parseErrorLine))" : ""
                throw LuttyError.message("Malformed CLF XML\(line): \(error.localizedDescription)")
            }
            throw LuttyError.message("Malformed or empty CLF XML.")
        }
        return root
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        nodeCount += 1
        if nodeCount > Self.maxNodes || stack.count >= Self.maxDepth {
            abortMessage = "CLF XML exceeds element count or nesting limits."
            parser.abortParsing()
            return
        }
        stack.append(CLFXMLNode(name: elementName, attributes: attributeDict))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBytes += string.utf8.count
        if textBytes > Self.maxTextBytes {
            abortMessage = "CLF XML exceeds text size limit."
            parser.abortParsing()
            return
        }
        if !stack.isEmpty {
            stack[stack.count - 1].text.append(string)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) {
            self.parser(parser, foundCharacters: string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard let node = stack.popLast() else { return }
        if stack.isEmpty {
            root = node
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        if self.parseError == nil {
            self.parseError = parseError
            self.parseErrorLine = parser.lineNumber
        }
    }
}
