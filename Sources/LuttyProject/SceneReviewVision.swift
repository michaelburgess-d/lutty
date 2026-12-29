#if os(macOS)
import CoreVideo
import Foundation
import ImageIO
import ModelIO
import Vision
import simd

extension SceneReview {
    static func thumbnail(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary)
    }

    public static func image(_ view: SpatialView) -> CGImage? {
        guard view.url.isFileURL, view.reason?.hasPrefix("Source changed") != true,
              (try? view.url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let source = CGImageSourceCreateWithURL(view.url as CFURL, nil) else { return nil }
        return thumbnail(source)
    }

    static func inspect(_ view: SpatialView) -> Evidence {
        guard let image = image(view) else { return Evidence(failures: ["Source unavailable or changed. Relink and review again."]) }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        var result = privacy(handler)
        if Task.isCancelled { return result }
        let classification = VNClassifyImageRequest()
        do {
            try handler.perform([classification])
            if let label = classification.results?.max(by: { $0.confidence < $1.confidence }), label.confidence >= 0.3 {
                result.suggestedName = label.identifier.replacingOccurrences(of: "_", with: " ")
                result.nameConfidence = label.confidence
            }
        } catch { result.failures.append("Classification unavailable.") }
        if Task.isCancelled { return result }
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            if let observation = request.results?.first {
                result.subjects = try subjects(observation.instanceMask)
            }
        } catch { result.failures.append("Foreground segmentation unavailable.") }
        return result
    }

    // Use a median foreground pixel so even a hollow object's point lies on the mask.
    static func subjects(_ mask: CVPixelBuffer) throws -> [Subject] {
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { throw CocoaError(.fileReadUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(mask) else { throw CocoaError(.fileReadUnknown) }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        var counts = [Int](repeating: 0, count: 256)
        var seen = counts
        var results = [Subject]()
        for pass in 0...1 {
            for y in 0..<height {
                let row = data.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width where row[x] != 0 {
                    let id = Int(row[x])
                    if pass == 0 { counts[id] += 1; continue }
                    if seen[id] == counts[id] / 2 {
                        let point = CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height))
                        results.append(Subject(instance: id, areaFraction: Double(counts[id]) / Double(width * height), hotspot: point))
                    }
                    seen[id] += 1
                }
            }
        }
        return results.sorted { $0.areaFraction > $1.areaFraction }
    }

    private static func privacy(_ handler: VNImageRequestHandler) -> Evidence {
        var result = Evidence()
        let faces = VNDetectFaceRectanglesRequest()
        let text = VNDetectTextRectanglesRequest()
        let codes = VNDetectBarcodesRequest()
        do {
            try handler.perform([faces, text, codes])
            func add(_ kind: String, _ observations: [VNDetectedObjectObservation]) {
                for item in observations {
                    let box = item.boundingBox
                    let rect = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                    result.privacy.append(Region(kind: kind, bounds: rect, confidence: item.confidence))
                }
            }
            add("Face", faces.results ?? [])
            add("Text", text.results ?? [])
            add("Barcode", codes.results ?? [])
        } catch { result.failures.append("Privacy scan incomplete. Inspect manually.") }
        return result
    }

    static func inspectTextures(_ model: URL) throws -> [Evidence] {
        guard model.isFileURL, model.pathExtension.lowercased() == "usdz" else { throw CocoaError(.fileReadUnsupportedScheme) }
        let asset = MDLAsset(url: model)
        asset.loadTextures()
        let rotation = simd_quatf(from: asset.upAxis, to: SIMD3<Float>(0, 1, 0))
        var textures = [Evidence]()
        for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            try Task.checkCancellation()
            let part = try SpatialMesh(mesh, rotation: rotation)
            for surface in part.surfaces {
                try Task.checkCancellation()
                textures.append(autoreleasepool {
                    guard let source = CGImageSourceCreateWithData(surface.image as CFData, nil),
                          let image = thumbnail(source) else { return Evidence(failures: ["Unreadable texture."]) }
                    return privacy(VNImageRequestHandler(cgImage: image, options: [:]))
                })
            }
        }
        guard !textures.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return textures
    }
}
#endif
