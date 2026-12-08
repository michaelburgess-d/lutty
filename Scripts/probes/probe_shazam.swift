import AVFoundation
import Darwin
import Foundation
import ShazamKit

@main @MainActor
struct LocalSignatureProbe {
    struct Report: Encodable {
        let result: String
        var offset: Double? = nil
        var errorDomain: String? = nil
        var errorCode: Int? = nil
    }

    static func main() async {
        guard CommandLine.arguments.count == 3 else {
            FileHandle.standardError.write(Data("Usage: probe-shazam REFERENCE.wav EXCERPT.wav\n".utf8))
            exit(EXIT_FAILURE)
        }

        do {
            let reference = try await signature(CommandLine.arguments[1])
            let excerpt = try await signature(CommandLine.arguments[2])
            let catalog = SHCustomCatalog()
            try catalog.addReferenceSignature(reference, representing: [SHMediaItem(properties: [.title: "Reference"])])
            let session = SHSession(catalog: catalog)
            switch await session.result(from: excerpt) {
            case .match(let match):
                let offset = match.mediaItems.first?.matchOffset
                write(Report(result: offset == nil ? "noOffset" : "match", offset: offset))
            case .noMatch:
                write(Report(result: "noMatch"))
            case .error(let error, _):
                writeError(error)
            }
        } catch {
            writeError(error)
        }
    }

    private static func signature(_ path: String) async throws -> SHSignature {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard try await asset.loadTracks(withMediaType: .audio).count == 1 else {
            throw CocoaError(.fileReadUnknown)
        }
        // Expect an excerpt decoded from the intended audio track. ShazamKit
        // mixes tracks when creating a signature from a multi-track asset.
        return try await SHSignatureGenerator.signature(from: asset)
    }

    private static func write(_ report: Report) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(report) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }

    private static func writeError(_ error: any Error) {
        let error = error as NSError
        write(Report(result: "error", errorDomain: error.domain, errorCode: error.code))
        exit(EXIT_FAILURE)
    }
}
