import CoreImage
import Foundation
import ImageIO
import LuttyFoundation

/// Export only. Keep source paths in the local receipt, never in the photograph.
package enum BurstDelivery {
    package struct Receipt: Sendable {
        package let mode: String
        package let reference: URL
        package let inputs: [URL]
        package let offsets: [SIMD2<Float>]
        package let angles: [Float]
        package let shutterSeconds: [Double]
        package let orientation: UInt32
        package let width, height: Int
    }

    package static func save(for selected: URL, in files: [URL], to output: URL,
                             expected: [URL: UnifyFileFingerprint]? = nil,
                             recipe: RawBurstRecipe? = nil, reference: URL? = nil, portrait: Bool? = nil) async throws -> Receipt {
        let originals = VirtualCopyKey.mediaFiles(of: files).filter {
            $0.pathExtension.lowercased() == "arw" && $0.deletingLastPathComponent() == selected.deletingLastPathComponent()
        }
        let before = originals.map(UnifyFileFingerprint.resolved)
        let development = try await RawBurstDevelopment.develop(for: selected, in: originals, recipe: recipe,
                                                                reference: reference, portrait: portrait)
        let inputs = development.inputs
        let extent = development.image.extent
        try write(development.image, to: output) {
            guard originals.map(UnifyFileFingerprint.resolved) == before,
                  Set(inputs.compactMap(UnifyFileFingerprint.resolved)).count == inputs.count,
                  expected.map({ snapshots in
                      snapshots.count == inputs.count && inputs.allSatisfy {
                          snapshots[$0] == UnifyFileFingerprint.resolved($0)
                      }
                  }) ?? true else {
                throw LuttyError.message("The burst changed. Compare it again before saving.")
            }
        }
        return Receipt(mode: development.mode, reference: development.reference, inputs: inputs,
                       offsets: development.offsets, angles: development.angles, shutterSeconds: development.shutterSeconds,
                       orientation: development.orientation, width: Int(extent.width), height: Int(extent.height))
    }

    // Same highlight shoulder as BracketProof, in the same linear RGB space.
    private static let shoulder = CIColorKernel(source: """
        kernel vec4 shoulder(__sample p) {
            float peak = max(p.r, max(p.g, p.b));
            if (peak <= 0.5) return p;
            return vec4(p.rgb * ((1.0 - 0.25 / peak) / peak), p.a);
        }
        """)

    static func write(_ image: CIImage, to output: URL, validate: () throws -> Void) throws {
        try Task.checkCancellation()
        let ext = output.pathExtension.lowercased()
        guard ["tif", "tiff", "heic"].contains(ext),
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw LuttyError.message("Choose a new .tiff or .heic file.")
        }
        let staging = try ExportStaging(beside: output)
        defer { staging.discardAbandoned() }
        let file = staging.url.appendingPathComponent("developed." + ext)
        try staging.requireUnused(file)
        let context = CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAh.rawValue,
                                          .cacheIntermediates: false])
        if ext == "heic" {
            guard let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else {
                throw LuttyError.message("HDR colour is unavailable.")
            }
            try context.writeHEIF10Representation(of: image.withoutFileDetails, to: file, colorSpace: pq)
        } else {
            guard let mapped = shoulder?.apply(extent: image.extent, arguments: [image]) else {
                throw LuttyError.message("Could not render the SDR burst.")
            }
            try context.writeTIFFRepresentation(of: mapped.withoutFileDetails, to: file, format: .RGBA16,
                                                colorSpace: GradeEngine.sRGB)
        }
        try staging.recordWritten(file)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == Int(image.extent.width),
              properties[kCGImagePropertyPixelHeight] as? Int == Int(image.extent.height),
              properties[kCGImagePropertyDepth] as? Int == (ext == "heic" ? 10 : 16) else {
            throw LuttyError.message("The exported photograph failed its size or bit depth check.")
        }
        try validate()
        try Task.checkCancellation()
        _ = try staging.publish(file, to: output)
    }
}
