import Foundation

/// A point on the colour wheel, inside a circle of radius 1. `x` runs right and `y` runs down, as on screen.
package struct ColourWheelPoint: Equatable, Sendable {
    package var x: Double
    package var y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Distance from the centre: 0 is neutral and 1 is the rim.
    package var strength: Double { hypot(x, y) }

    /// The same direction, no farther out than the rim.
    package var onWheel: ColourWheelPoint {
        guard x.isFinite, y.isFinite else { return ColourWheelPoint(x: 0, y: 0) }
        let strength = self.strength
        return strength > 1 ? ColourWheelPoint(x: x / strength, y: y / strength) : self
    }

    package func moved(x dx: Double, y dy: Double) -> ColourWheelPoint {
        ColourWheelPoint(x: x + dx, y: y + dy).onWheel
    }

    package func moved(toward direction: ColourWheelDirection, by amount: Double) -> ColourWheelPoint {
        let angle = direction.degrees * .pi / 180
        return moved(x: cos(angle) * amount, y: -sin(angle) * amount)
    }

    /// More or less of the same tint. A neutral wheel has no tint to strengthen, so it starts warmer.
    package func strengthened(by amount: Double) -> ColourWheelPoint {
        let strength = self.strength
        guard strength > 0.0005 else { return amount > 0 ? moved(toward: .warmer, by: amount) : self }
        let next = min(1, max(0, strength + amount))
        return ColourWheelPoint(x: x / strength * next, y: y / strength * next)
    }
}

package enum ColourWheelDirection: CaseIterable, Sendable {
    case warmer, cooler, greener, pinker

    package var title: String {
        switch self {
        case .warmer: "Warmer"
        case .cooler: "Cooler"
        case .greener: "Greener"
        case .pinker: "Pinker"
        }
    }

    /// Anticlockwise from red, which sits at the right of the wheel.
    var degrees: Double {
        switch self {
        case .warmer: 30
        case .greener: 120
        case .cooler: 210
        case .pinker: 300
        }
    }
}

/// Red, green and blue offsets from the colour wheel, in whole per cents.
package struct ColourBalance: Equatable, Sendable {
    package var red: Double
    package var green: Double
    package var blue: Double

    private static let halfRootThree = 0.8660254037844386

    package init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    package init(_ point: ColourWheelPoint) {
        let onWheel = point.onWheel
        let up = -onWheel.y
        func percent(_ value: Double) -> Double {
            let rounded = (min(1, max(-1, value)) * 100).rounded() / 100
            return rounded == 0 ? 0 : rounded
        }
        self.init(red: percent(onWheel.x),
                  green: percent(-0.5 * onWheel.x + Self.halfRootThree * up),
                  blue: percent(-0.5 * onWheel.x - Self.halfRootThree * up))
    }

    package var point: ColourWheelPoint {
        let x = (2.0 / 3.0) * (red - 0.5 * green - 0.5 * blue)
        let up = (2.0 / 3.0) * (Self.halfRootThree * (green - blue))
        return ColourWheelPoint(x: x, y: -up).onWheel
    }

    package var isNeutral: Bool {
        abs(red) <= 0.001 && abs(green) <= 0.001 && abs(blue) <= 0.001
    }

    /// The tint and its strength in words: "Orange, 35%", or "Neutral".
    package var spoken: String {
        let point = self.point
        let percent = Int((point.strength * 100).rounded())
        guard percent > 0 else { return "Neutral" }
        let names = ["Red", "Orange", "Yellow", "Yellow-green", "Green", "Blue-green",
                     "Cyan", "Sky blue", "Blue", "Purple", "Magenta", "Pink"]
        let degrees = atan2(-point.y, point.x) * 180 / .pi
        let index = Int((degrees / 30).rounded())
        return "\(names[(index % 12 + 12) % 12]), \(percent)%"
    }
}

/// One drag on the colour wheel. The puck follows the pointer. With ⌥ or ⇧ it moves a tenth as far, counted from the
/// moment the key goes down, so it never jumps.
package struct ColourWheelDrag: Sendable {
    private var position: ColourWheelPoint
    private let offset: (x: Double, y: Double)
    private var last: ColourWheelPoint?
    private var hasMovedFinely = false

    /// `pointer` is where the puck was picked up, so it doesn't jump to be centred under the pointer. Nil when the
    /// press was elsewhere on the wheel, which brings the puck to the pointer.
    package init(from point: ColourWheelPoint, grabbedAt pointer: ColourWheelPoint? = nil) {
        position = point.onWheel
        offset = pointer.map { (point.x - $0.x, point.y - $0.y) } ?? (0, 0)
    }

    package mutating func move(to pointer: ColourWheelPoint, fine: Bool) -> ColourWheelPoint {
        defer { last = pointer }
        if fine { hasMovedFinely = true }
        guard hasMovedFinely else {
            position = ColourWheelPoint(x: pointer.x + offset.x, y: pointer.y + offset.y).onWheel
            return position
        }
        guard let last else { return position }
        let factor = fine ? ValueDrag.fineFactor : 1
        position = position.moved(x: (pointer.x - last.x) * factor, y: (pointer.y - last.y) * factor)
        return position
    }
}
