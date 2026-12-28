import CoreImage
import Foundation

extension GradeEngine {
    /// Measure the same cropped, neutral picture as Auto. Skip small faces and groups
    /// without a clear main subject, since the Shadows control affects the whole frame.
    func enhanceFaceMedian(source: URL, grade: Grade, stills: HeldStills) async throws -> Double? {
        let image = try await gradedImage(source: source, grade: Self.styleControlMeasurementGrade(grade),
                                          editedTime: nil, stills: stills)
        try Task.checkCancellation()
        let scale = min(1, 640 / max(image.extent.width, image.extent.height))
        let proxy = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let faces = FrameCues.detect(in: proxy, mode: .frame, context: context).faces
            .filter { $0.width * $0.height >= 0.01 }
        try Task.checkCancellation()
        guard faces.count == 1, let face = faces.first else { return nil }
        let centre = face.insetBy(dx: face.width * 0.2, dy: face.height * 0.2)
        let extent = proxy.extent
        let patch = CGRect(x: extent.minX + centre.minX * extent.width,
                           y: extent.minY + centre.minY * extent.height,
                           width: centre.width * extent.width, height: centre.height * extent.height)
        let samples = styleControlSamples(proxy.cropped(to: patch.intersection(extent)))
        guard samples.count >= 64 else { return nil }
        let luma = samples.map { pixel -> Float in
            0.2126 * pixel.x + 0.7152 * pixel.y + 0.0722 * pixel.z
        }.sorted()
        return Double(luma[luma.count / 2])
    }
}

extension StyleAutoEstimate {
    /// Lift shadows only for a distinctly backlit face with usable signal. Leave
    /// highlight protection and global exposure alone. Personal Auto follows this.
    func enhancingBacklitFace(median: Double) -> StyleAutoEstimate {
        guard controls.contains(.shadows), measurement.brightest >= 0.85,
              median >= 0.004, median < measurement.median * 0.5 else { return self }
        let exposed = median * exp2(adjustments.exposure)
        guard exposed < 0.08 else { return self }
        let strength = method == .subtle ? 0.2 : 0.4
        let lift = (strength * (1 - exposed / 0.08) * 100).rounded() / 100
        guard lift > adjustments.shadows else { return self }
        var picture = adjustments
        picture.shadows = lift
        let updated = notes.map { note in
            note.control == .shadows
                ? Note(control: .shadows, value: lift, reason: "Lifted shadows for a backlit face.")
                : note
        }
        return .init(method: method, controls: controls, adjustments: picture, notes: updated, measurement: measurement)
    }
}
