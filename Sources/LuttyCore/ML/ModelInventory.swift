import CRNNoise
import CryptoKit
import Foundation

package enum ModelInventory {
    package enum VerificationFailure: Error {
        case missing(String)
        case checksum(String)
        case runtime(String)
    }

    package static func isAvailable(_ model: ModelDescriptor) -> Bool {
        switch model.delivery {
        case .bundled(let resource):
            do {
                try verify(resource)
                return true
            } catch {
                return false
            }
        case .system(.vision):
            // Auto Frame's Vision requests are available on Lutty's minimum macOS.
            return true
        case .system(.soundIsolation):
            return VoiceIsolationUnit.isAvailable(channels: 1)
        case .system(.videoToolbox):
            // 15.4 frame-rate conversion is the baseline capability; per-effect detail lives in capabilities.
            return FrameProcessingCapabilities.probe().frameRateConversion.available
        case .download:
            // Downloadable models are tracked asynchronously by ModelStore.
            return false
        }
    }

    /// The model's licence notice, verbatim: the bundled notice file for bundled weights, the manifest's notice for
    /// downloads, and nil for macOS frameworks, which have none of their own. Reads at most 64 KiB.
    package static func noticeText(for model: ModelDescriptor) -> String? {
        switch model.delivery {
        case .bundled:
            guard let url = bundledNoticeURL,
                  let data = try? BoundedInput.readRegularFile(url, limit: 64 * 1024,
                                                               limitMessage: "The bundled notice exceeds 64 KiB.")
            else { return nil }
            return String(data: data, encoding: .utf8)
        case .download(let package):
            return ModelNotices.text(for: package.license.noticeID ?? model.id)
        case .system:
            return nil
        }
    }

    static var bundledWeightsURL: URL? { lutty_rnnoise_copy_weights_url().map { $0 as URL } }
    static var bundledNoticeURL: URL? { lutty_rnnoise_copy_notice_url().map { $0 as URL } }

    package static func verify(_ resource: ModelDescriptor.BundledResource) throws(VerificationFailure) {
        try verify(resource, weightsAt: bundledWeightsURL, noticeAt: bundledNoticeURL,
                   runtimeAvailable: AudioNeuralDenoiser.isModelAvailable)
    }

    static func verify(
        _ resource: ModelDescriptor.BundledResource,
        weightsAt weightsURL: URL?,
        noticeAt noticeURL: URL?,
        runtimeAvailable: @autoclosure () -> Bool
    ) throws(VerificationFailure) {
        guard let weightsURL else {
            throw .missing("The bundled weights \(resource.fileName) are missing.")
        }
        let sizeMismatch = "The bundled weights \(resource.fileName) must be a regular file of exactly \(resource.byteCount) bytes."
        let weights: Data
        do {
            weights = try BoundedInput.readRegularFile(weightsURL, limit: resource.byteCount,
                                                       limitMessage: sizeMismatch)
        } catch is BoundedInput.Invalid {
            throw .checksum(sizeMismatch)
        } catch {
            throw .missing("Could not read the bundled weights \(resource.fileName).")
        }
        guard weights.count == resource.byteCount else { throw .checksum(sizeMismatch) }
        let digest = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        guard digest == resource.sha256 else {
            throw .checksum("SHA-256 mismatch for the bundled weights \(resource.fileName).")
        }
        let noticeFile = resource.license.noticeFile
        guard let noticeURL,
              let notice = try? BoundedInput.readRegularFile(
                  noticeURL, limit: 64 * 1024, limitMessage: "The bundled notice \(noticeFile) exceeds 64 KiB."
              ),
              let text = String(data: notice, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .missing("The bundled notice \(noticeFile) is missing or unreadable.")
        }
        guard runtimeAvailable() else {
            throw .runtime("RNNoise could not initialize from the bundled weights.")
        }
    }
}
