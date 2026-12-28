import Foundation
import LuttyFoundation

/// Compares whole frames only. A missing landmark is neither a blink nor proof of open eyes.
public enum BestMoment {
    /// Vertical lift of the mouth corners relative to the middle of the lips, scaled by
    /// mouth width. Averaging both ends cancels moderate head roll.
    static func cornerLift(_ points: [CGPoint]?) -> Float? {
        guard let points, points.count >= 6,
              let left = points.min(by: { $0.x < $1.x }),
              let right = points.max(by: { $0.x < $1.x }) else { return nil }
        let width = right.x - left.x
        guard width >= 8 else { return nil }
        let middle = points.filter { abs($0.x - (left.x + right.x) / 2) < width * 0.23 }
        guard let top = middle.map(\.y).max(), let bottom = middle.map(\.y).min() else { return nil }
        return CullScoring.clamp01(Float((left.y + right.y - top - bottom) / (2 * width)) * 6)
    }

    public static func score(_ a: CullAnalysis, stars: Int) -> Float {
        guard !a.analysisFailed else { return -1 }
        // Composite includes aesthetics, exposure, focus and blur. Give the subject extra
        // weight and count every measurable face, even outside the largest face's ROI.
        let faces = a.faces.filter(\.isProminentFrontal)
        let blinks = faces.filter(\.eyesClosed).count
        let open = faces.filter { !$0.eyesClosed && $0.leftEyeEAR != nil && $0.rightEyeEAR != nil }
        let lifts = faces.compactMap(\.cornerLift)
        let expression = lifts.reduce(0, +) / Float(max(1, lifts.count))
        let focus = a.faceSharpnessScore ?? a.focusSharpnessScore ?? a.sharpnessScore
        var quality = 0.62 * a.compositeScore + 0.18 * focus
        quality += 0.02 * Float(min(5, max(0, stars))) + 0.04 * expression
        quality += 0.06 * min(1, Float(open.count) / 2)
        quality *= a.isBlurry ? 0.55 : 1
        return quality / (1 + Float(blinks))
    }

    public static func reason(_ a: CullAnalysis, stars: Int) -> String {
        if a.analysisFailed { return "Analysis unavailable" }
        let faces = a.faces.filter(\.isProminentFrontal)
        let open = faces.filter { !$0.eyesClosed && $0.leftEyeEAR != nil && $0.rightEyeEAR != nil }.count
        let focus = a.faceSharpnessScore ?? a.focusSharpnessScore ?? a.sharpnessScore
        let area = a.faceSharpnessScore != nil ? "Face" : a.focusSharpnessScore != nil ? "Subject" : "Frame"
        var parts = ["\(area) sharpness \(Int((CullScoring.clamp01(focus) * 100).rounded()))/100"]
        if a.isBlurry { parts.append("Possible blur") }
        if open > 0 { parts.append("Open eyes on \(open) of \(faces.count) frontal faces") }
        if faces.contains(where: \.eyesClosed) { parts.append("Possible blink") }
        if faces.contains(where: { ($0.cornerLift ?? 0) > 0.5 }) { parts.append("Possible smile") }
        if a.isOverexposed || a.isUnderexposed { parts.append("Check exposure") }
        if stars > 0 { parts.append("\(stars)★ on camera") }
        return parts.joined(separator: " · ")
    }

    /// A swap is one marks operation. Camera ratings remain in the original files.
    public static func keep(_ url: URL, in group: CullGroup, mark: (URL) -> MediaMark) -> [URL: MediaMark] {
        guard group.members.contains(url) else { return [:] }
        var changes: [URL: MediaMark] = [:]
        for member in group.members where member != url && mark(member) == .pick { changes[member] = .unmarked }
        if mark(url) != .pick { changes[url] = .pick }
        return changes
    }

    public static func captureOrder(_ group: CullGroup, analyses: [URL: CullAnalysis]) -> [URL] {
        group.members.sorted {
            let lhs = analyses[$0]?.captureDate ?? .distantFuture
            let rhs = analyses[$1]?.captureDate ?? .distantFuture
            return lhs == rhs ? $0.path < $1.path : lhs < rhs
        }
    }
}
