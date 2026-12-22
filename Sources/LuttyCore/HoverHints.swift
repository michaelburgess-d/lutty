/// Which short hint to show for the regions the pointer is in. Regions nest, such as a slider inside a panel, so the
/// one entered last wins and leaving it brings back the one around it.
package struct HoverHints: Equatable, Sendable {
    private struct Region: Equatable, Sendable {
        let id: String
        let text: String
    }

    private var regions: [Region] = []

    package init() {}

    package var current: String? { regions.last?.text }

    package mutating func enter(_ id: String, _ text: String) {
        leave(id)
        regions.append(Region(id: id, text: text))
    }

    package mutating func leave(_ id: String) {
        regions.removeAll { $0.id == id }
    }

    /// Up to three parts in one line. Parts whose key the person has turned off are nil and drop out.
    package static func line(_ parts: String?...) -> String? {
        let shown = parts.compactMap { $0 }.prefix(3)
        return shown.isEmpty ? nil : shown.joined(separator: " · ")
    }
}
