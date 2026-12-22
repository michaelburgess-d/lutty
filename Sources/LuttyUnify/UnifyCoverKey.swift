import Foundation

/// What a reel's cover picture is made from. The cover is drawn again whenever this changes, so it always shows what
/// an export would save: a new grade, style, title or file changes it as much as another time does.
public struct UnifyCoverKey: Equatable, Sendable {
    private let plan: UnifyPlan
    private let options: UnifyOptions
    /// Each source's file revision and grade, in plan order.
    private let sourceFingerprints: [Data]
    private let hundredths: Int
    private let gridOffsetPercent: Int

    public init(plan: UnifyPlan, options: UnifyOptions, sourceFingerprints: [Data], seconds: Double, gridOffset: Double) {
        self.plan = plan
        self.options = options
        self.sourceFingerprints = sourceFingerprints
        hundredths = Int((seconds * 100).rounded())
        gridOffsetPercent = Int((gridOffset * 100).rounded())
    }
}
