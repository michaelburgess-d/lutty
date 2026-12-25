import CoreGraphics
import Foundation
import LuttyCore

/// Gesture classification after the pointer travels past the threshold inside a shot's volume grab zone.
public enum NLEShotVolumeDragDecision: Equatable, Hashable, Sendable {
    case pending
    case volume
    case scrub
}

/// Output of one vertical volume drag step.
public struct NLEShotVolumeDragUpdate: Equatable, Sendable {
    public let gainDB: Double
    public let isCaughtAtZero: Bool

    public init(gainDB: Double, isCaughtAtZero: Bool) {
        self.gainDB = gainDB
        self.isCaughtAtZero = isCaughtAtZero
    }
}

/// Pure dB-to-height mapping, hit testing, and gesture decision rules for the single-clip shot volume line.
public enum NLEShotVolumeGeometry {
    public static let range: ClosedRange<Double> = TimelineEdits.shotVolumeRange
    public static let zeroFraction: Double = 0.60
    public static let verticalInset: Double = 2.0
    public static let grabZoneHeight: Double = 24.0
    public static let minimumInteractiveSpanWidth: Double = 24.0
    public static let segmentEndInset: Double = 1.0
    public static let dragDecisionTravel: Double = 3.0
    public static let zeroCatchTravel: Double = 3.0

    /// Maps dB in `-24...12` to `0...1` with 0 dB at `0.60` (matching the existing gain envelope scale).
    public static func normalizedGainHeight(gainDB: Double) -> Double {
        guard gainDB.isFinite else { return zeroFraction }
        let clamped = min(range.upperBound, max(range.lowerBound, gainDB))
        if clamped <= 0 {
            return max(0.0, (clamped + 24.0) / 24.0) * zeroFraction
        }
        return zeroFraction + min(1.0, clamped / 12.0) * (1.0 - zeroFraction)
    }

    /// Maps linear gain to `0...1`, shared with passive gain envelope rendering.
    public static func normalizedGainHeight(gainLinear: Double) -> Double {
        guard gainLinear.isFinite, gainLinear > 1e-4 else { return 0.0 }
        return normalizedGainHeight(gainDB: 20.0 * log10(gainLinear))
    }

    /// Inverse of `normalizedGainHeight(gainDB:)`, clamping out-of-range fractions to `-24...12`.
    public static func gainDB(forNormalizedHeight fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        let clamped = min(1.0, max(0.0, fraction))
        if clamped <= zeroFraction {
            let db = (clamped / zeroFraction) * 24.0 - 24.0
            return abs(db) < 1e-12 ? 0 : db
        }
        return ((clamped - zeroFraction) / (1.0 - zeroFraction)) * 12.0
    }

    /// Lane Y coordinate (origin at top) for `gainDB` inside `drawHeight` (`40, 17.2, 2` for `drawHeight == 42`).
    public static func y(forGainDB gainDB: Double, drawHeight: Double) -> Double {
        let safeHeight = drawHeight.isFinite ? max(1, drawHeight) : 42
        let usable = max(1, safeHeight - verticalInset * 2)
        let fraction = normalizedGainHeight(gainDB: gainDB)
        return (safeHeight - verticalInset) - usable * fraction
    }

    /// Inverse of `y(forGainDB:drawHeight:)`, clamping Y outside the lane to `-24...12`.
    public static func gainDB(forY y: Double, drawHeight: Double) -> Double {
        guard y.isFinite else { return 0 }
        let safeHeight = drawHeight.isFinite ? max(1, drawHeight) : 42
        let usable = max(1, safeHeight - verticalInset * 2)
        let fraction = ((safeHeight - verticalInset) - y) / usable
        return gainDB(forNormalizedHeight: fraction)
    }

    /// Rounds a shot volume to 0.1 dB within `-24...12` and normalizes signed zero.
    public static func roundedGainDB(_ gainDB: Double) -> Double {
        guard gainDB.isFinite else { return 0 }
        let clamped = min(range.upperBound, max(range.lowerBound, gainDB))
        let rounded = (clamped * 10).rounded() / 10
        return rounded == 0 ? 0 : rounded
    }

    /// 24 pt vertical grab zone centred on the line and pushed inward to stay within `0...drawHeight`.
    public static func grabZoneYRange(forGainDB gainDB: Double, drawHeight: Double) -> ClosedRange<Double> {
        let safeHeight = drawHeight.isFinite ? max(1, drawHeight) : 42
        let zoneHeight = min(grabZoneHeight, safeHeight)
        let lineY = y(forGainDB: gainDB, drawHeight: safeHeight)
        let minY = min(max(0, lineY - zoneHeight * 0.5), max(0, safeHeight - zoneHeight))
        let maxY = min(safeHeight, minY + zoneHeight)
        return minY...max(minY, maxY)
    }

    /// Editable span horizontally under `x` (including spans narrower than 24 pt so hover still shows the line).
    public static func hoveredSpan(
        atX x: Double,
        in spans: [NLEShotVolumeSpan],
        pixelsPerSecond: Double
    ) -> NLEShotVolumeSpan? {
        guard x.isFinite, pixelsPerSecond.isFinite, pixelsPerSecond > 0 else { return nil }
        for span in spans where span.isEditable {
            let startX = span.timeRange.start * pixelsPerSecond
            let endX = span.timeRange.end * pixelsPerSecond
            if x >= startX && x <= endX {
                return span
            }
        }
        return nil
    }

    /// Editable span whose 24 pt grab zone contains `point`; spans narrower than 24 pt only scrub.
    public static func hitTestSpan(
        at point: CGPoint,
        in spans: [NLEShotVolumeSpan],
        pixelsPerSecond: Double,
        drawHeight: Double
    ) -> NLEShotVolumeSpan? {
        guard point.x.isFinite, point.y.isFinite,
              pixelsPerSecond.isFinite, pixelsPerSecond > 0,
              drawHeight.isFinite, drawHeight > 0 else {
            return nil
        }
        let px = Double(point.x)
        let py = Double(point.y)
        for span in spans where span.isEditable {
            let startX = span.timeRange.start * pixelsPerSecond
            let endX = span.timeRange.end * pixelsPerSecond
            guard endX - startX >= minimumInteractiveSpanWidth,
                  px >= startX, px <= endX else {
                continue
            }
            if grabZoneYRange(forGainDB: span.gainDB, drawHeight: drawHeight).contains(py) {
                return span
            }
        }
        return nil
    }

    /// Decides whether a press inside the grab zone becomes a volume drag or a scrub after 3 pt of travel.
    public static func decideDrag(
        translation: CGSize,
        threshold: Double = dragDecisionTravel
    ) -> NLEShotVolumeDragDecision {
        guard translation.width.isFinite, translation.height.isFinite else { return .pending }
        let dx = abs(Double(translation.width))
        let dy = abs(Double(translation.height))
        let minTravel = threshold.isFinite && threshold > 0 ? threshold : dragDecisionTravel
        guard hypot(dx, dy) >= minTravel else { return .pending }
        return dy > dx ? .volume : .scrub
    }
}

/// Pure vertical volume drag session: measures from the decision point, applies 0.1× fine travel via `ValueDrag`
/// without jumping when toggled, catches at 0 dB for 3 pt on crossing (unless ⌘ or fine), and clamps to `-24...12`.
public struct NLEShotVolumeDragSession: Equatable, Sendable {
    private static let unitTrack = ValueTrack(range: 0...1)

    private let usableHeight: Double
    private let catchTravel: Double
    private var anchorY: Double
    private var valueDrag: ValueDrag
    private var currentFraction: Double
    private var catchActive = false
    private var catchDirection = 0
    private var catchEntryY = 0.0

    public init(
        startGainDB: Double,
        decisionY: Double,
        drawHeight: Double,
        catchTravel: Double = NLEShotVolumeGeometry.zeroCatchTravel
    ) {
        let safeHeight = drawHeight.isFinite ? max(1, drawHeight) : 42
        let usable = max(1, safeHeight - NLEShotVolumeGeometry.verticalInset * 2)
        let startFraction = NLEShotVolumeGeometry.normalizedGainHeight(gainDB: startGainDB)
        self.usableHeight = usable
        self.catchTravel = catchTravel.isFinite ? max(0, catchTravel) : NLEShotVolumeGeometry.zeroCatchTravel
        self.anchorY = decisionY.isFinite ? decisionY : 0
        self.valueDrag = ValueDrag(track: Self.unitTrack, fromFraction: startFraction)
        self.currentFraction = startFraction
    }

    public mutating func update(currentY: Double, fine: Bool, commandHeld: Bool) -> NLEShotVolumeDragUpdate {
        guard currentY.isFinite else {
            return NLEShotVolumeDragUpdate(
                gainDB: NLEShotVolumeGeometry.roundedGainDB(
                    NLEShotVolumeGeometry.gainDB(forNormalizedHeight: currentFraction)
                ),
                isCaughtAtZero: catchActive
            )
        }
        let zeroF = NLEShotVolumeGeometry.zeroFraction
        let allowCatch = !fine && !commandHeld && catchTravel > 0

        if catchActive {
            if !allowCatch {
                // Re-anchor cleanly at 0 dB when ⌘ or fine mode suspends the catch mid-hold.
                catchActive = false
                anchorY = currentY
                valueDrag = ValueDrag(track: Self.unitTrack, fromFraction: zeroF)
                currentFraction = zeroF
                return NLEShotVolumeDragUpdate(gainDB: 0, isCaughtAtZero: false)
            }
            let travelFromZero = (catchEntryY - currentY) * Double(catchDirection)
            if travelFromZero >= catchTravel {
                // Carry on from 0 dB after consuming the 3 pt hold so ±0.5 dB stays reachable.
                catchActive = false
                anchorY = catchEntryY - Double(catchDirection) * catchTravel
                valueDrag = ValueDrag(track: Self.unitTrack, fromFraction: zeroF)
                let nextF = valueDrag.move(to: (anchorY - currentY) / usableHeight, fine: false)
                currentFraction = nextF
                return NLEShotVolumeDragUpdate(
                    gainDB: NLEShotVolumeGeometry.roundedGainDB(
                        NLEShotVolumeGeometry.gainDB(forNormalizedHeight: nextF)
                    ),
                    isCaughtAtZero: false
                )
            }
            if travelFromZero < 0 {
                // Reversed back across 0 toward the origin side; release immediately from 0.
                catchActive = false
                anchorY = catchEntryY
                valueDrag = ValueDrag(track: Self.unitTrack, fromFraction: zeroF)
                let nextF = valueDrag.move(to: (anchorY - currentY) / usableHeight, fine: false)
                currentFraction = nextF
                return NLEShotVolumeDragUpdate(
                    gainDB: NLEShotVolumeGeometry.roundedGainDB(
                        NLEShotVolumeGeometry.gainDB(forNormalizedHeight: nextF)
                    ),
                    isCaughtAtZero: false
                )
            }
            currentFraction = zeroF
            return NLEShotVolumeDragUpdate(gainDB: 0, isCaughtAtZero: true)
        }

        let prevF = currentFraction
        let travel = (anchorY - currentY) / usableHeight
        let nextF = valueDrag.move(to: travel, fine: fine)

        if allowCatch {
            let crossedUp = prevF < zeroF && nextF >= zeroF
            let crossedDown = prevF > zeroF && nextF <= zeroF
            if crossedUp || crossedDown {
                // If a single jump already hit either clamp limit, it cleared the 3 pt hold too.
                if nextF <= 0 || nextF >= 1 {
                    currentFraction = nextF
                    return NLEShotVolumeDragUpdate(
                        gainDB: NLEShotVolumeGeometry.roundedGainDB(
                            NLEShotVolumeGeometry.gainDB(forNormalizedHeight: nextF)
                        ),
                        isCaughtAtZero: false
                    )
                }
                let direction = crossedUp ? 1 : -1
                let overshootPts = abs(nextF - zeroF) * usableHeight
                let entryY = currentY + Double(direction) * overshootPts
                if overshootPts < catchTravel {
                    catchActive = true
                    catchDirection = direction
                    catchEntryY = entryY
                    currentFraction = zeroF
                    return NLEShotVolumeDragUpdate(gainDB: 0, isCaughtAtZero: true)
                }
                // A single large jump past the 3 pt hold still carries on from 0 after absorbing the catch.
                anchorY = entryY - Double(direction) * catchTravel
                valueDrag = ValueDrag(track: Self.unitTrack, fromFraction: zeroF)
                let afterCatchF = valueDrag.move(to: (anchorY - currentY) / usableHeight, fine: false)
                currentFraction = afterCatchF
                return NLEShotVolumeDragUpdate(
                    gainDB: NLEShotVolumeGeometry.roundedGainDB(
                        NLEShotVolumeGeometry.gainDB(forNormalizedHeight: afterCatchF)
                    ),
                    isCaughtAtZero: false
                )
            }
        }

        currentFraction = nextF
        return NLEShotVolumeDragUpdate(
            gainDB: NLEShotVolumeGeometry.roundedGainDB(
                NLEShotVolumeGeometry.gainDB(forNormalizedHeight: nextF)
            ),
            isCaughtAtZero: false
        )
    }
}
