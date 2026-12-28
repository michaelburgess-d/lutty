import CoreImage
import Foundation
import LuttyFoundation

/// One read-only pipeline for the Cull sheet and CLI. Always inspect the full
/// folder in the import, even if the current view hides a frame.
package enum RawBurstProof {
    package struct Result: Sendable {
        package let png: Data
        package let inputs: [SonyExposureBracket.Frame]
        package let reference: URL
        package let motionPixels: Int
        package let hdr: (short: BracketProof.Registration, long: BracketProof.Registration,
                          recovered: Int, clipped: Int)?
        package var mode: String { hdr != nil ? "HDR" : (Set(inputs.map(\.shutterSeconds)).count == 1 ? "Clean" : "Night") }
        package var frameCount: Int { inputs.count }
    }

    package static func groups(in urls: [URL], verifiedCapture: Bool = false) async throws
        -> (hdr: [SonyExposureBracket], clean: [[SonyExposureBracket.Frame]], night: [[SonyExposureBracket.Frame]]) {
        let metadata = try await MediaMetadataReader.readCatalog(urls, readOnly: true) { try await MediaMetadataReader.read($0, timeout: .seconds(15)) }
        try Task.checkCancellation()
        let items = urls.map { MediaGrouping.Item(url: $0, metadata: metadata[$0]) }
        return (SonyExposureBracket.suggestions(in: items, verifiedCapture: verifiedCapture), SonyExposureBracket.cleanBursts(in: items, verifiedCapture: verifiedCapture),
                SonyExposureBracket.nightBursts(in: items, verifiedCapture: verifiedCapture))
    }

    package static func make(for selected: URL, in files: [URL], verifiedCapture: Bool = false) async throws -> Result {
        let folder = selected.deletingLastPathComponent()
        let urls = files.filter {
            $0.pathExtension.lowercased() == "arw" && !VirtualCopyKey.isCopy($0.path)
                && $0.deletingLastPathComponent() == folder
        }
        let originals = urls.map(UnifyFileFingerprint.resolved)
        let groups = try await groups(in: urls, verifiedCapture: verifiedCapture)
        try Task.checkCancellation()
        let result: Result
        if let bracket = groups.hdr.first(where: { [$0.short.url, $0.reference.url, $0.long.url].contains(selected) }) {
            let proof = try BracketProof.develop(bracket)
            result = Result(png: try encode(proof.comparison), inputs: [bracket.short, bracket.reference, bracket.long],
                            reference: bracket.reference.url, motionPixels: proof.motion,
                            hdr: (proof.short, proof.long, proof.recovered, proof.clipped))
        } else if let burst = (groups.clean + groups.night).first(where: { $0.contains { $0.url == selected } }) {
            let decoded = try BracketDecoder.decode(burst.map(\.url), maxDimension: 1536)
            let merge = try CleanBurst.merge(decoded.frames, width: decoded.width, height: decoded.height,
                                             times: burst.map(\.shutterSeconds))
            let image = try BracketProof.comparisonImage(reference: decoded.frames[merge.referenceIndex],
                                                         merged: merge.pixels, width: decoded.width, height: decoded.height)
            result = Result(png: try encode(image), inputs: burst, reference: burst[merge.referenceIndex].url,
                            motionPixels: merge.motionPixels, hdr: nil)
        } else {
            throw LuttyError.message("Select a frame from an isolated Sony burst of three bracketed, equal or mixed Night exposures taken within two seconds.")
        }
        if verifiedCapture && result.frameCount != urls.count {
            throw LuttyError.message("The original files do not form one complete capture.")
        }
        try Task.checkCancellation()
        guard urls.map(UnifyFileFingerprint.resolved) == originals,
              Set(result.inputs.compactMap { UnifyFileFingerprint.resolved($0.url) }).count == result.frameCount else {
            throw LuttyError.message("The burst needs distinct, unchanged originals.")
        }
        return result
    }

    private static func encode(_ image: CIImage) throws -> Data {
        try Task.checkCancellation()
        guard let png = SharedCIContexts.working.pngRepresentation(of: image, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        else { throw LuttyError.message("Could not render the RAW comparison.") }
        return png
    }
}
