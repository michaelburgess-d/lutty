#if os(macOS)
import Foundation

public struct SceneReview: Codable, Sendable {
    public struct Gap: Codable, Sendable {
        public let from, to: UUID
        public let degrees: Double
    }

    public struct Region: Codable, Sendable {
        public let kind: String
        public let bounds: CGRect
        public let confidence: Float
    }

    public struct Subject: Codable, Sendable {
        public let instance: Int
        public let areaFraction: Double
        public let hotspot: CGPoint
    }

    public struct Evidence: Codable, Sendable {
        public var privacy: [Region] = []
        public var subjects: [Subject] = []
        public var suggestedName: String?
        public var nameConfidence: Float?
        public var failures: [String] = []
    }

    public struct View: Codable, Sendable, Identifiable {
        public let id: UUID
        public let included: Bool
        public let sharpness, similarity, estimatedOverlap: Double?
        public let previousView: UUID?
        public let registered: Bool?
        public let advice: [String]
        public let evidence: Evidence
    }

    public let sessionID: UUID
    public let views: [View]
    public let textures: [Evidence]
    public let modelNameSuggestion: String?

    // A frame label can describe the background or even an occasion. Only
    // offer a rename when independent included views strongly agree.
    static func agreedName(_ views: [View]) -> String? {
        let included = views.filter { $0.included && $0.registered != false }
        let votes = included.compactMap { view -> String? in
            guard let score = view.evidence.nameConfidence, score >= 0.7 else { return nil }
            return view.evidence.suggestedName
        }
        let counts = Dictionary(grouping: votes, by: { $0 })
        return counts.first { $0.value.count >= 3 && $0.value.count * 3 >= included.count * 2 }?.key
    }

    public let measuredGaps: [Gap]?
    public let notes: [String]
    public let seconds: Double
    public private(set) var costUSD = 0.0
    public private(set) var uploadedBytes = 0

    public static func analyze(_ session: SpatialSession, model: URL?) async throws -> Self {
        let start = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        var notes = [
            "Review only. Coordinates use the top-left of each upright image. Hotspots are 2D foreground points.",
            "Inspect textures before sharing. Vision can miss faces, text and codes, especially on split surfaces."
        ]
        var poses: [SpatialCameraPose] = []
        if let model, model.isFileURL {
            do { poses = try SpatialCameraPose.read(for: model) }
            catch { notes.append("Camera poses unreadable. Rebuild to measure coverage.") }
        }
        let ids = Set(session.views.filter(\.included).map(\.id))
        let active = poses.filter { ids.contains($0.viewID) }
        let registered = Set(active.map(\.viewID))
        let gaps = orbitGaps(active)
        notes.append(gaps == nil
            ? "Coverage uncertain. No reliable horizontal orbit. Overlap is an image-based estimate."
            : "Measured camera spacing on a fitted horizontal orbit. Reshoot sectors over 45°. Check unseen surfaces manually.")
        var views: [View] = []
        for view in session.views {
            try Task.checkCancellation()
            let evidence = autoreleasepool { inspect(view) }
            let m = view.metadata
            let overlap = m["overlap"].flatMap(Double.init)
            var advice = [m["highlightWarning"], m["maskSuggestion"]].compactMap { $0 }
            if let reason = view.reason, ["Possible blur or low texture", "Alternate exposure", "Near duplicate"].contains(reason) {
                advice.append(reason)
            }
            if m["registration"] == "Uncertain" { advice.append("Image alignment uncertain. Check for movement or a missing view.") }
            if let overlap, overlap < 0.65 { advice.append("Low estimated overlap. Add an intermediate view.") }
            if !evidence.subjects.isEmpty { advice.append("Check the foreground mask before excluding the background.") }
            let matched = active.isEmpty || !view.included ? nil : registered.contains(view.id)
            if matched == false { advice.append("No matching camera pose. Check registration.") }
            views.append(View(id: view.id, included: view.included, sharpness: view.sharpness,
                              similarity: m["similarity"].flatMap(Double.init), estimatedOverlap: overlap,
                              previousView: m["previousView"].flatMap(UUID.init(uuidString:)),
                              registered: matched, advice: advice, evidence: evidence))
        }
        var textures: [Evidence] = []
        if let model {
            do { textures = try inspectTextures(model) }
            catch { try Task.checkCancellation(); notes.append("Model textures could not be checked.") }
        } else { notes.append("No model. Privacy checks cover source images only.") }
        try Task.checkCancellation()
        return Self(sessionID: session.id, views: views, textures: textures, modelNameSuggestion: agreedName(views), measuredGaps: gaps,
                    notes: notes, seconds: ProcessInfo.processInfo.systemUptime - start)
    }

    /// Solve x² + z² = 2cx·x + 2cz·z + k after subtracting the mean.
    /// Camera coordinates need not be centred on the object.
    static func orbitGaps(_ poses: [SpatialCameraPose]) -> [Gap]? {
        guard poses.count >= 4, poses.allSatisfy({ $0.translation.count == 3 }), Set(poses.map(\.viewID)).count == poses.count else { return nil }
        let points = poses.map { SIMD2(Double($0.translation[0]), Double($0.translation[2])) }
        let mean = points.reduce(.zero, +) / Double(points.count)
        let offsets = points.map { $0 - mean }
        var xx = 0.0, xz = 0.0, zz = 0.0, xr = 0.0, zr = 0.0
        for p in offsets {
            let r = (p * p).sum()
            xx += p.x * p.x
            xz += p.x * p.y
            zz += p.y * p.y
            xr += p.x * r
            zr += p.y * r
        }
        let det = xx * zz - xz * xz
        guard det > 0.005 * (xx + zz) * (xx + zz) else { return nil }
        let centre = SIMD2(zz * xr - xz * zr, xx * zr - xz * xr) / (2 * det)
        let vectors = offsets.map { $0 - centre }
        let radii = vectors.map { hypot($0.x, $0.y) }.sorted()
        let radius = radii[radii.count / 2]
        guard radius > 0, radii.allSatisfy({ abs($0 / radius - 1) < 0.25 }) else { return nil }
        let angles = vectors.map { atan2($0.y, $0.x) * 180 / Double.pi }
        let order = angles.indices.sorted { angles[$0] < angles[$1] }
        var result: [Gap] = []
        var distinct = 0
        for (index, i) in order.enumerated() {
            let j = order[(index + 1) % order.count]
            let span = angles[j] - angles[i] + (index == order.count - 1 ? 360 : 0)
            if span > 1 { distinct += 1 }
            if span > 45.001 { result.append(Gap(from: poses[i].viewID, to: poses[j].viewID, degrees: span)) }
        }
        return distinct >= 4 ? result.sorted { $0.degrees > $1.degrees } : nil
    }
}
#endif
